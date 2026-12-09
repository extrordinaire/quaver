local directory=(arg[0] or ''):match('^(.*[/\\])') or './'
package.path=directory..'?.lua;'..directory..'?/init.lua;'..package.path
local build=require('quaver.build').build
local bundle=require('quaver.bundle').bundle
local version=require('quaver.version')
if arg[1]=='--version' then print(version);return end
local usage='Usage: quaver build config.lua output-path\n       quaver map [--base DIR] [--root DIR] line-map.lua [trace-file]   (reads stdin without trace-file)\n'
if arg[1]=='map' then
 -- Rewrite positions in a traceback or log text to original files and lines.
 local options,positional={},{}
 local index=2
 while arg[index] do
  local value=arg[index]
  if value=='--base' or value=='--root' then
   if not arg[index+1] then io.stderr:write(usage);os.exit(2) end
   options[value:sub(3)]=arg[index+1];index=index+2
  else positional[#positional+1]=value;index=index+1 end
 end
 if not positional[1] or positional[3] then io.stderr:write(usage);os.exit(2) end
 local linemap=require('quaver.linemap')
 local ok,map=pcall(linemap.read,positional[1])
 if not ok then io.stderr:write('quaver map: ',tostring(map),'\n');os.exit(1) end
 local text
 if positional[2] then local f=assert(io.open(positional[2],'rb'));text=f:read('*a');f:close() else text=io.read('*a') end
 io.write((linemap.rewrite(map,text,options)))
 return
end
if arg[1]~='build' or not arg[2] or not arg[3] or arg[4] then
  io.stderr:write(usage);os.exit(2)
end
local function write_files(directory,files)
 local function quote(value)return "'"..value:gsub("'", "'\"'\"'").."'" end
 local paths={};for path in pairs(files)do paths[#paths+1]=path end;table.sort(paths)
 for _,relative in ipairs(paths)do
  local path=directory..'/'..relative
  local ok=os.execute('mkdir -p '..quote(path:match('^(.*)/')));assert(ok==true or ok==0,'cannot create output directory')
  local f=assert(io.open(path,'wb'));assert(f:write(files[relative]));f:close()
 end
end
local failure_path=arg[3]..'.failure.lua'
local last_result
local function write_path(path,bytes)
 local directory=path:match("^(.*)/") or "."
 write_files(directory,{[path:match("([^/]+)$")]=bytes})
end
local function run()
local config=assert(loadfile(arg[2]))()
assert(type(config)=='table','config must return a table')
if config.failure_report~=nil then failure_path=config.failure_report end
if config.host or config.regions then
 if config.format and config.format~='files' then
  require('quaver.diagnostic').raise('QV301','Regional CLI builds emit a directory.',nil,1,arg[2],'A host and its closed artifacts have multiple outputs.','Use format="files", or omit format.')
 end
 local compiler=require('quaver.regions')
 local result=compiler.build(config)
 last_result=result
 local files=compiler.files(result,config)
 if config.trace then
  local trace={host=result.host.trace,regions={}}
  for name,region in pairs(result.regions)do trace.regions[name]=region.trace end
  files['quaver-trace.lua']='return '..require('quaver.report').encode(trace)..'\n'
 end
 write_files(arg[3],files)
 for _,note in ipairs(result.host.report.diagnostics)do io.stderr:write(tostring(note),'\n')end
 local names={};for name in pairs(result.regions)do names[#names+1]=name end;table.sort(names)
 for _,name in ipairs(names)do
  local region=result.regions[name]
  print('Region '..name..': '..#region.report.retained..' retained, '..#region.report.removed..' removed')
 end
 print('Host: preserved '..#result.host.report.retained..' modules')
 return
end
local flavors=require('quaver.flavors')
local context=flavors.context(config)
config.target_context=context
local roots=config.roots or {'src'}
config.paths=config.paths or {}
config.load=function(id)
  local relative=id:gsub('%.','/')
  for _,root in ipairs(roots) do
    if context then
      local chosen=context.variants.resolve(id,context.target,root..'/?.lua;'..root..'/?/init.lua')
      if chosen then config.paths[id]=chosen;local f=assert(io.open(chosen,'rb'));local source=f:read('*a');f:close();return source end
    end
    for _,suffix in ipairs({'.lua','/init.lua'}) do
    local f=io.open(root..'/'..relative..suffix,'rb')
    if f then config.paths[id]=root..'/'..relative..suffix;local source=f:read('*a');f:close();return source end
  end end
end
-- Keep globs and the closure mode need the inventory: enumerate the roots.
if config.inventory or config.mode=='closure' or (config.keep and next(config.keep)) then
 local function quote(value)return "'"..value:gsub("'", "'\"'\"'").."'" end
 config.modules=config.modules or {}
 for _,root in ipairs(roots) do
  local files={}
  local handle=assert(io.popen('find '..quote(root)..' -type f -name "*.lua" 2>/dev/null'))
  for path in handle:lines() do
   local relative=path:sub(#root+2)
   if context or not relative:match('[^/]*@[^/]*$') then
    local f=assert(io.open(path,'rb'));files[relative]=f:read('*a');f:close()
   end
  end
  handle:close()
  local modules,selected
  if context then modules,selected=flavors.select(files,context)
  else
   modules,selected={},{}
   for relative,source in pairs(files) do local id=relative:gsub('%.lua$',''):gsub('/','.');modules[id]=source;selected[id]=relative end
  end
  for id,source in pairs(modules) do
   if config.modules[id]==nil then config.modules[id]=source;config.paths[id]=config.paths[id] or root..'/'..selected[id] end
  end
 end
end
local result=build(config)
last_result=result
if context then print('Target: '..context.target.id..' (runtime '..(context.runtime_known and 'known' or 'unknown')..')') end
local bytes=''
if config.format=='bundle' then
 bytes=bundle(result)
 local f=assert(io.open(arg[3],'wb'));assert(f:write(bytes));f:close()
else
 assert(config.format==nil or config.format=='files','format must be files or bundle')
 local files={}
 for _,id in ipairs(result.report.retained) do
  assert(id:match('^[%w_%.%-]+$') and not id:find('..',1,true),'unsafe output module id')
  files[id:gsub('%.','/')..'.lua']=result.modules[id]
 end
 write_files(arg[3],files)
end
if config.trace then write_path(config.format=='bundle' and arg[3]..'.trace.lua' or arg[3]..'/quaver-trace.lua','return '..require('quaver.report').encode(result.trace)..'\n') end
local map_path
if config.maps then
 local maps=require('quaver.maps')
 local data=config.format=='bundle' and maps.bundle(result,arg[3]:match('([^/]+)$')) or maps.files(result)
 map_path=config.format=='bundle' and arg[3]..'.map.lua' or arg[3]..'/quaver-map.lua'
 write_path(map_path,maps.render(data))
end
if config.report then
 local report=require('quaver.report')
 local header={'Quaver '..version,'entry: '..result.entry,'mode: '..result.report.mode,
  'minification: '..result.report.minification.applied..' (requested '..result.report.minification.requested..')'}
 for _,note in ipairs(result.report.diagnostics) do header[#header+1]=tostring(note) end
 local base=config.format=='bundle' and arg[3]..'.' or arg[3]..'/quaver-'
 write_path(base..'report.txt',report.text(result,{lines=header,bundle_bytes=config.format=='bundle' and #bytes or nil,map=map_path}))
 write_path(base..'contract.lua',report.render(result,config,config.modules))
end
for _,note in ipairs(result.report.diagnostics) do io.stderr:write(tostring(note),'\n') end
print(string.format('Quaver: %d modules, %d reachable source bytes → %d module bytes (%d bundle bytes)',
  #result.report.retained,result.report.reachable_input_bytes,result.report.output_bytes,#bytes))

end
local ok,err=pcall(run)
if not ok then
 if type(err)~='table' or not err.code then err=require('quaver.diagnostic').new('QV900',tostring(err),nil,1,arg[2],'The CLI could not finish the requested operation.','Check paths and configuration.') end
 err.stage=err.stage or (last_result and 'cli_emit' or 'cli_configuration')
 if last_result and not err.partial_report then
  local compiled=last_result.host or last_result
  err.partial_report={status='failed',stages=compiled.report.stages};err.trace=compiled.trace
  if last_result.regions then
   err.completed_scopes={host=last_result.host.report,regions={}}
   for name,region in pairs(last_result.regions)do err.completed_scopes.regions[name]=region.report end
  end
 end
 io.stderr:write(tostring(err),'\n')
 if failure_path~=false then
  local saved,save_error=pcall(write_path,failure_path,require('quaver.report').failure(err))
  if saved then io.stderr:write('Partial report: ',failure_path,'\n')else io.stderr:write('Could not save partial report: ',tostring(save_error),'\n')end
 end
 os.exit(1)
end
