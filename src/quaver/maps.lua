-- Line map emission. The format is plain Lua data read by quaver.linemap
-- (docs/LINE_MAPS.md); it records lines only, because Lua tracebacks and
-- error positions carry lines and no columns.
local provenance=require('quaver.provenance')
local M={}
M.format='quaver-line-map'
local function sources(result)
 local out={}
 for index,id in ipairs(result.report.retained) do
  out[index]={module=id,path=result.paths and result.paths[id] or id:gsub('%.','/')..'.lua'}
 end
 return out
end
local function header(result)
 return {schema_version=1,format=M.format,compiler_version=require('quaver.version'),entry=result.entry,mode=result.report.mode,
  minification=result.report.minification and result.report.minification.applied or 'none',sources=sources(result),files={}}
end
--- Map for module-file output: one file per retained module, keyed by its
--- output path relative to the output directory.
function M.files(result)
 local data=header(result)
 for index,id in ipairs(result.report.retained) do
  local map=result.line_maps and result.line_maps[id] or provenance.identity(provenance.count(result.modules[id]))
  data.files[id:gsub('%.','/')..'.lua']=provenance.rows(provenance.module_lines(map,index))
 end
 return data
end
--- Map for a bundle emitted by quaver.bundle (call bundle first).
function M.bundle(result,name)
 assert(result.bundle_lines,'emit the bundle before its line map')
 local data=header(result)
 data.files[name or 'app.lua']=provenance.rows(result.bundle_lines)
 return data
end
local function encode(value,indent)
 local kind=type(value)
 if kind=='string' then return string.format('%q',value) end
 if kind=='number' or kind=='boolean' then return tostring(value) end
 local n=#value
 local plain=n>0
 for key,item in pairs(value) do if type(key)~='number' or type(item)=='table' then plain=false end end
 if plain then local parts={};for i=1,n do parts[i]=tostring(value[i]) end;return '{'..table.concat(parts,',')..'}' end
 local keys={};for key in pairs(value) do keys[#keys+1]=key end
 table.sort(keys,function(a,b)if type(a)==type(b) then return a<b end;return type(a)<type(b) end)
 local out={}
 for _,key in ipairs(keys) do
  local k=type(key)=='number' and '' or '['..string.format('%q',key)..']='
  out[#out+1]=indent..' '..k..encode(value[key],indent..' ')
 end
 return '{\n'..table.concat(out,',\n')..'\n'..indent..'}'
end
--- Deterministic, data-only Lua source.
function M.render(data) return 'return '..encode(data,'')..'\n' end
return M
