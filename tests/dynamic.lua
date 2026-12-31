-- Dynamic loading (keep rules, detection, closure mode) and line maps.
-- The fixture in tests/fixtures/modman mirrors modman's loading patterns.
local build=require('quaver.build').build
local bundle=require('quaver.bundle').bundle
local loading=require('quaver.loading')
local maps=require('quaver.maps')
local linemap=require('quaver.linemap')
local report=require('quaver.report')
local count=0
local function test(name,fn)fn();count=count+1;print('PASS dynamic: '..name)end
local function read(path)local f=assert(io.open(path,'rb'));local s=f:read('*a');f:close();return s end
local function rejects(fn,code,needle)
 local ok,err=pcall(fn);assert(not ok,'expected rejection')
 assert(type(err)=='table' and err.code==code,tostring(err))
 if needle then assert(tostring(err):find(needle,1,true),tostring(err)) end
 return err
end
local root='tests/fixtures/modman/src'
local function fixture()
 local modules,paths={},{}
 local handle=assert(io.popen('find '..root..' -type f -name "*.lua"'))
 for path in handle:lines() do
  local relative=path:sub(#root+2)
  if not relative:find('@',1,true) then
   local id=relative:gsub('%.lua$',''):gsub('/','.')
   modules[id]=read(path);paths[id]=path
  end
 end
 handle:close();return modules,paths
end
local keep={{pattern='node',reason='second entry'},{from='app.cli',pattern='app.*_cmd',reason='commands'}}
local function sorted(list)local out={};for _,v in ipairs(list)do out[#out+1]=v end;table.sort(out);return table.concat(out,',')end
local interpreter=arg and arg[-1] or 'lua'
do local i=-1;while arg and arg[i-1] do i=i-1 end;interpreter=arg and arg[i] or 'lua' end

test('the scanner classifies literal, optional and dynamic loading with lines',function()
 local source=table.concat({
  'local a=require("a")',                       -- 1 literal
  'local ok,b=pcall(require,"b")',              -- 2 optional
  'local c=require("cmd." .. name .. "_cmd")',  -- 3 computed
  'local r=require',                            -- 4 alias
  'local ok2,d=pcall(require,"p." .. x)',       -- 5 alias via pcall
  'table.insert(package.searchers,1,f)',        -- 6 package
  'local f=load("return 1")',                   -- 7 loader
  'local g=_G[name]',                           -- 8 environment
  'local v=debug.getlocal(1,1)',                -- 9 reflection
  'local t=debug.traceback("x")',               -- 10 introspection
  'local argv=_G.arg',                          -- 11 introspection
  'local loaded=package.loaded.a',              -- 12 not a site
  'local h=require(name) --quaver:keep h.*',    -- 13 annotation, same line
  '--quaver:dynamic loads an external plugin',  -- 14 annotation for the next code line
  '',
  'local p=require(plugin)',                    -- 16
  'local api={require=require}',                -- 17 alias (value), key ignored
  'return api.require("not a loader")',         -- 18 member: ignored
 },'\n')
 local s=loading.scan(source,'sample')
 assert(#s.edges==2 and s.edges[1].module=='a' and not s.edges[1].optional and s.edges[2].module=='b' and s.edges[2].optional and s.edges[2].line==2)
 local kinds={}
 for _,site in ipairs(s.sites)do kinds[#kinds+1]=site.line..':'..site.kind end
 assert(table.concat(kinds,' ')=='3:computed 4:alias 5:alias 6:package 7:loader 8:environment 9:reflection 13:computed 16:computed 17:alias',table.concat(kinds,' '))
 assert(s.sites[1].hint=='cmd.*_cmd' and s.sites[1].text=='require("cmd." .. name .. "_cmd")')
 assert(s.sites[3].hint=='p.*' and s.sites[3].text=='pcall(require,"p." .. x)')
 assert(s.introspection[1].name=='debug.traceback' and s.introspection[1].line==10 and s.introspection[2].name=='_G.arg')
 assert(s.annotations[1].verb=='keep' and s.annotations[1].target==13 and s.annotations[1].patterns[1]=='h.*')
 assert(s.annotations[2].verb=='dynamic' and s.annotations[2].target==16 and s.annotations[2].reason=='loads an external plugin')
 assert(loading.match('app.*_cmd','app.add_cmd') and not loading.match('app.*_cmd','app.sub.add_cmd'))
 assert(loading.match('clingy.**','clingy.presentation.host') and not loading.match('clingy.**','clingyx.a'))
 assert(loading.match('exact.id','exact.id') and not loading.match('exact.id','exactxid'))
end)

test('closure mode keeps entries, keep-rule and annotated modules and drops the rest',function()
 local modules,paths=fixture()
 local result=build({mode='closure',entry='main',modules=modules,paths=paths,keep=keep,externals={'app_native'},minify={level='safe'}})
 assert(sorted(result.report.retained)=='app.add_cmd,app.cli,app.json,app.list_cmd,app.log,app.node,app.plugin.add,app.plugins,app.session_io,main,node',sorted(result.report.retained))
 assert(sorted(result.report.removed)=='app.unused')
 local reasons={}
 for _,decision in ipairs(result.report.decisions)do reasons[decision.module]=decision.reason end
 assert(reasons['app.add_cmd']:find('Keep rule app.*_cmd',1,true) and reasons['app.add_cmd']:find('commands',1,true))
 assert(reasons['app.plugin.add']:find('--quaver:keep at '..root..'/app/plugins.lua:5',1,true))
 assert(reasons.node:find('second entry',1,true) and reasons['app.json']:find('Optional dependency of app.log',1,true))
 local sites=result.report.dynamic_sites
 assert(#sites==2 and sites[1].status=='covered' and sites[1].path==root..'/app/cli.lua' and sites[1].line==9 and sites[1].hint=='app.*_cmd')
 assert(sites[2].covered_by:find('--quaver:keep',1,true) and sites[2].line==6)
 local optional={}
 for _,dep in ipairs(result.report.optional_dependencies)do optional[dep.dependency]=dep.status end
 assert(optional.app_native=='external' and optional['app.json']=='retained')
 local names={};for _,r in ipairs(result.report.introspection)do names[#names+1]=r.name end
 assert(table.concat(names,',')=='debug.traceback,debug.getinfo,_G.arg' or #names==3)
 assert(result.report.module_stats.main.source_bytes==#modules.main and result.report.module_stats.main.output_bytes<#modules.main)
 assert(result.report.removed_stats['app.unused'].source_bytes==#modules['app.unused'])
 local text=report.text(result)
 for _,needle in ipairs({'drop app.unused -- ','keep app.add_cmd -- Keep rule','dynamic loading: 2 covered','app/cli.lua:9: computed','kept: 11 modules','dropped: 1 modules','optional dependencies','introspection'})do
  assert(text:find(needle,1,true),needle)
 end
 local contract=assert((loadstring or load)(report.render(result,{},modules)))()
 assert(#contract.dynamic_sites==2 and contract.removed_stats['app.unused'] and contract.mode=='closure')
end)

test('an uncovered dynamic require fails with its location, or warns when asked',function()
 local modules,paths=fixture()
 local err=rejects(function()build({mode='closure',entry='main',modules=modules,paths=paths,externals={'app_native'}})end,'QV102','app/cli.lua:9')
 assert(err.path==root..'/app/cli.lua' and err.line==9 and err.suggestion:find('app.*_cmd',1,true))
 local result=build({mode='closure',entry='main',modules=modules,paths=paths,externals={'app_native'},dynamic_requires='warn'})
 local warned=false
 for _,note in ipairs(result.report.diagnostics)do if note.code=='QV102' and note.severity=='warning' then warned=true end end
 assert(warned and not result.modules['app.add_cmd'],'warn mode reports and does not invent modules')
 rejects(function()build({mode='closure',entry='app',modules={app='return require(x)'},dynamic_requires='maybe'})end,'QV001')
end)

test('--quaver:dynamic and from-only rules cover sites that load nothing from the inventory',function()
 local app='local name=...\n--quaver:dynamic third-party plugins outside this artifact\nreturn require(name)'
 local result=build({mode='closure',entry='app',modules={app=app}})
 assert(result.report.dynamic_sites[1].status=='covered' and result.report.dynamic_sites[1].covered_by:find('third-party',1,true))
 local plain='return require(...)'
 local covered=build({mode='closure',entry='app',modules={app=plain},keep={{from='app',reason='host plugins'}}})
 assert(covered.report.dynamic_sites[1].covered_by:find('host plugins',1,true))
 local by_line=build({mode='closure',entry='app',modules={app=plain},keep={{from='app',line=1,reason='host plugins'}}})
 assert(by_line.report.dynamic_sites[1].status=='covered')
 rejects(function()build({mode='closure',entry='app',modules={app=plain},keep={{from='app',line=2,reason='wrong line'}}})end,'QV102')
end)

test('keep rules are validated and report unmatched patterns',function()
 rejects(function()build({mode='closure',entry='app',modules={app='return 1'},keep={{from='app'}}})end,'QV001','reason')
 rejects(function()build({mode='closure',entry='app',modules={app='return 1'},keep={{pattern='a/b'}}})end,'QV001')
 rejects(function()build({mode='closure',entry='app',modules={app='return 1'},keep={{pattern='a',extra=1}}})end,'QV001')
 rejects(function()build({mode='closure',entry='app',modules={app='return 1'},keep='app'})end,'QV001')
 local result=build({mode='closure',entry='app',modules={app='return 1'},keep={'missing.*'}})
 assert(result.report.diagnostics[1].code=='QV112' and result.report.diagnostics[1].severity=='warning')
 rejects(function()build({mode='closure',entry='app',modules={app='return 1'},keep={'missing'}})end,'QV103','keep rule')
 rejects(function()build({mode='strict',entry='app',load=function(id)if id=='app' then return 'return 1' end end,keep={'x.*'}})end,'QV203')
end)

test('externals accept globs; optional dependencies may be absent at runtime',function()
 local app='local ok,native=pcall(require,"native")\nlocal clingy=require("clingy.presentation.host")\nreturn function() return ok,native,clingy end'
 local result=build({mode='closure',entry='app',modules={app=app},externals={'clingy.**'}})
 assert(result.report.optional_dependencies[1].status=='absent' and #result.report.retained==1)
 assert(sorted(result.report.dependencies.app)=='clingy.presentation.host')
 rejects(function()build({mode='closure',entry='app',modules={app=app}})end,'QV103','clingy.presentation.host')
 local strict=build({mode='strict',entry='app',modules={app=app,native='return {}'},externals={['clingy.**']=true}})
 assert(sorted(strict.report.retained)=='app,native')
end)

test('Strict accepts covered require sites and keeps rejecting reflection',function()
 local modules={app='local name=...\nlocal command=require("cmd." .. name)\nreturn function() return command end',['cmd.a']='return 1',['cmd.b']='return 2',other='return 3'}
 local result=build({mode='strict',entry='app',modules=modules,keep={{from='app',pattern='cmd.*'}}})
 assert(sorted(result.report.retained)=='app,cmd.a,cmd.b' and sorted(result.report.removed)=='other')
 rejects(function()build({mode='strict',entry='app',modules=modules})end,'QV102','dynamic/aliased')
 rejects(function()build({mode='strict',entry='app',modules={app='return debug.traceback("x")'}})end,'QV102','(debug)')
 rejects(function()build({mode='strict',entry='app',modules={app='return _G.arg'}})end,'QV102','(_G)')
 rejects(function()build({mode='strict',entry='app',modules={app='return load("x")'},keep={{from='app',reason='no'}}})end,'QV102','(load)')
 local closure=build({mode='closure',entry='app',modules={app='return load("return 1")'},keep={{from='app',reason='evaluates literal code only'}}})
 assert(closure.report.dynamic_sites[1].kind=='loader' and closure.report.dynamic_sites[1].status=='covered')
 rejects(function()build({mode='closure',entry='app',modules={app='return 1'},facades={app={exports={}}}})end,'QV001','strict')
 rejects(function()bundle(build({mode='closure',entry='app',modules={app='return 1'}}))end,'QV110')
end)

test('Conservative mode reports dynamic sites without failing',function()
 local modules,paths=fixture()
 local result=build({entry='main',modules=modules,paths=paths})
 assert(result.report.preserved and #result.report.removed==0)
 assert(#result.report.dynamic_sites==2 and result.report.dynamic_sites[1].status=='preserved')
end)

test('Moonstone flavor selection feeds the closure inventory',function()
 local flavors=require('quaver.flavors')
 local files={}
 local handle=assert(io.popen('find '..root..' -type f -name "*.lua"'))
 for path in handle:lines()do files[path:sub(#root+2)]=read(path)end
 handle:close()
 local context=flavors.context({host_target={id='lua54-aarch64-macos',family='lua',level=54,os='macos',arch='aarch64'},
  flavor='luajit-x86_64-linux',variants=require('moonstone.variants'),getenv=function()return nil end})
 local modules,selected=flavors.select(files,context)
 assert(selected['app.session_io']=='app/session_io@luajit.lua')
 local result=build({mode='closure',entry='main',modules=modules,keep=keep,externals={'app_native'}})
 assert(result.modules['app.session_io']:find('LuaJIT flavor',1,true))
end)

-- Line maps ---------------------------------------------------------------

-- Errors inside module initialization cross the bundle loader's pcall and
-- lose their frames; the entry returns a function so frames stay visible.
local function run_traceback(source,chunkname)
 local f=assert((loadstring or load)(source,chunkname))()
 local ok,err=xpcall(f,debug.traceback)
 assert(not ok);return err
end

test('safe module-file maps are exact and map paths back to sources',function()
 local modules,paths=fixture()
 local result=build({mode='closure',entry='main',modules=modules,paths=paths,keep=keep,externals={'app_native'},minify={level='safe'}})
 local map=linemap.load(maps.render(maps.files(result)))
 for _,id in ipairs(result.report.retained)do
  local lines=select(2,modules[id]:gsub('\n',''))+1
  for line=1,lines do
   local found=linemap.lookup(map,'/opt/dist/'..id:gsub('%.','/')..'.lua',line)
   assert(found and found.line==line and found.last_line==line and found.path==paths[id],id..':'..line)
   -- Without a base, /opt/app/node.lua would also read as app/node.lua.
   found=linemap.lookup(map,'/opt/app/'..id:gsub('%.','/')..'.lua',line,'/opt/app')
   assert(found and found.path==paths[id],id)
  end
 end
 local text='/opt/app/app/add_cmd.lua:6: boom\n\t/opt/app/app/add_cmd.lua:12: in function <...pt/app/app/cli.lua:7>\n\t/deps/clingy/app.lua:3: in ?'
 local rewritten,n=linemap.rewrite(map,text)
 assert(n==3 and rewritten:find(root..'/app/add_cmd.lua:6: boom',1,true) and rewritten:find('<'..root..'/app/cli.lua:7>',1,true))
 assert(rewritten:find('/deps/clingy/app.lua:3',1,true),'unknown files are left alone')
 local based=linemap.rewrite(map,'/elsewhere/main.lua:3: x\n/opt/app/main.lua:3: y',{base='/opt/app'})
 assert(based=='/elsewhere/main.lua:3: x\n'..root..'/main.lua:3: y',based)
end)

test('compact maps report the collapsed line range',function()
 local source='local a=1\n\n-- note\nlocal b=2\nreturn a+b'
 local result=build({mode='closure',entry='app',modules={app=source},minify={level='compact'}})
 local found=linemap.lookup(maps.files(result),'app.lua',1)
 assert(found.line==1 and found.last_line==5)
 assert(linemap.rewrite(maps.files(result),'app.lua:1: x')=='app.lua:1-5: x')
end)

test('a Strict bundle traceback maps to original modules and lines',function()
 local lib=table.concat({'-- library','local M={}','','--- doc','function M.fail(value)','  -- comment','  error("bad value: "..tostring(value))','end','return M'},'\n')
 local app='local lib=require("lib")\n\n\nreturn function() lib.fail(42) end'
 for _,level in ipairs({'none','safe','compact','mangle'})do
  local result=build({mode='strict',entry='app',modules={app=app,lib=lib},minify={level=level},paths={app='src/app.lua',lib='src/lib.lua'}})
  local source=bundle(result)
  local map=maps.bundle(result,'app.lua')
  local trace=run_traceback(source,'@/srv/dist/app.lua')
  local mapped=linemap.rewrite(map,trace)
  if level=='none' or level=='safe' then
   assert(mapped:find('src/lib.lua:7: bad value: 42',1,true),mapped)
   assert(mapped:find('src/app.lua:4:',1,true),mapped)
  elseif level=='compact' then
   -- Each module is one bundle line: the right file, with a range.
   local first,last=mapped:match('src/lib.lua:(%d+)%-(%d+): bad value')
   assert(first and tonumber(first)<=7 and tonumber(last)>=7,mapped)
   assert(mapped:find('src/app.lua:1-4:',1,true),mapped)
  else
   -- Mangle compacts the whole bundle onto one line holding every module:
   -- it cannot be attributed, so the position is left as it was.
   assert(mapped:find('/srv/dist/app.lua:1: bad value',1,true) and not mapped:find('src/',1,true),mapped)
  end
 end
end)

test('facade selection keeps provenance for the lines it keeps',function()
 local modules={app='local api=require("api")\nreturn function() return api.used end',
  api='local api={}\napi.unused=require("unused")\n\napi.used=require("used")\nreturn api',
  used='return 1',unused='return 2'}
 local result=build({mode='strict',entry='app',modules=modules,facades={api={exports={'used'}}}})
 local map=maps.files(result)
 assert(result.modules.api=='local api={}\napi.used=require("used")\nreturn api',result.modules.api)
 assert(linemap.lookup(map,'api.lua',1).line==1 and linemap.lookup(map,'api.lua',2).line==4 and linemap.lookup(map,'api.lua',3).line==5)
end)

test('flavor specialization keeps provenance across removed branches',function()
 local flavors=require('quaver.flavors')
 local host={id='lua54-aarch64-macos',family='lua',level=54,os='macos',arch='aarch64',runtime={name='lua',version='5.4.9',abi='5.4'}}
 local context=flavors.context({host_target=host,flavor='luajit-x86_64-linux',variants=require('moonstone.variants'),getenv=function()return nil end})
 local source=table.concat({'local target=require("moonstone.target")','local value','if target.os=="windows" then','  value="win"','  value=value..1','else','  value="posix"','end','',"return function() return value end"},'\n')
 local result=build({mode='strict',entry='app',modules={app=source},target_context=context})
 local text=result.modules.app
 assert(not text:find('"win"',1,true),text)
 local map=maps.files(result)
 local n=1
 for line in (text..'\n'):gmatch('(.-)\n')do
  if line:find('"posix"',1,true) then assert(linemap.lookup(map,'app.lua',n).line==7) end
  if line:find('return value',1,true) then assert(linemap.lookup(map,'app.lua',n).line==10) end
  n=n+1
 end
end)

test('line maps load from text on every interpreter and reject other data',function()
 local data=maps.files(build({mode='closure',entry='app',modules={app='return 1'}}))
 local text=maps.render(data)
 assert(text:sub(1,7)=='return ' and linemap.load(text).format=='quaver-line-map')
 assert(not pcall(linemap.load,'return {format="other"}'))
 assert(not pcall(linemap.load,'return os.exit()'),'maps run without globals')
 assert(linemap.lookup(data,'app.lua',2)==nil and linemap.lookup(data,'other.lua',1)==nil)
end)

test('the CLI builds the fixture, runs it, and maps its crash back to the source',function()
 local out=os.tmpname();os.remove(out)
 local function sh(command)local h=assert(io.popen(command..' 2>&1'));local text=h:read('*a');h:close();return text end
 local built=sh('lua src/main.lua build tests/fixtures/modman/quaver.config.lua '..out)
 assert(built:find('Quaver: 11 modules',1,true),built)
 local reported=read(out..'/quaver-report.txt')
 assert(reported:find('drop app.unused',1,true) and reported:find('line map: '..out..'/quaver-map.lua',1,true))
 assert(read(out..'/quaver-map.lua'):find('quaver-line-map',1,true) and read(out..'/quaver-contract.lua'):find('dynamic_sites',1,true))
 local kind=require('moonstone.target').family=='luajit' and 'luajit' or 'portable'
 -- Use the same variant selection for unbundled source and generated output.
 local original=sh('cd /tmp && '..interpreter..[[ -e 'require("moonstone.variants").install()' ]]..os.getenv('PWD')..'/'..root..'/main.lua add x')
 local minified=sh('cd /tmp && '..interpreter..' '..out..'/main.lua add x')
 assert(minified==original and minified:find('added x via '..kind..'\nplugin: add\nexit 0',1,true),minified)
 assert(sh('cd /tmp && '..interpreter..' '..out..'/main.lua list'):find('list "'..kind..'"',1,true))
 local crash=sh('cd /tmp && '..interpreter..' '..out..'/main.lua add --crash')
 assert(crash:find('add_cmd.lua:6:',1,true),crash)
 local trace=out..'.trace.txt';local f=assert(io.open(trace,'wb'));f:write(crash);f:close()
 local mapped=sh('lua src/main.lua map --base '..out..' '..out..'/quaver-map.lua '..trace)
 assert(mapped:find(root..'/app/add_cmd.lua:6: attempt to index',1,true),mapped)
 assert(mapped:find(root..'/app/add_cmd.lua:12: in function',1,true) and mapped:find(root..'/main.lua:10:',1,true),mapped)
 os.execute('rm -rf '..out..' '..trace)
end)

print(count..' dynamic loading and line map tests passed')
