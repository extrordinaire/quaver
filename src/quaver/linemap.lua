-- Map Lua error positions and traceback frames in Quaver output back to the
-- original files and lines. Standalone: no dependencies, Lua 5.1-5.4 and
-- LuaJIT, so an application (or its logger) can carry it. See docs/LINE_MAPS.md.
local M={}

--- Decode a map from its text (data-only Lua) or accept a decoded table.
--- Maps are trusted build artifacts, evaluated with an empty environment.
function M.load(value)
 if type(value)=='table' then return M.index(value) end
 assert(type(value)=='string','line map must be text or a table')
 local chunk,err
 if setfenv and loadstring then chunk,err=loadstring(value,'=quaver-map');if chunk then setfenv(chunk,{}) end
 else chunk,err=load(value,'=quaver-map','t',{}) end
 assert(chunk,err)
 return M.index(chunk())
end
function M.read(path)
 local file=assert(io.open(path,'rb'));local text=file:read('*a');file:close()
 return M.load(text)
end
function M.index(map)
 assert(type(map)=='table' and map.format=='quaver-line-map','not a Quaver line map')
 assert(map.schema_version==1,'unsupported line map schema '..tostring(map.schema_version))
 if map.keys then return map end
 local keys={};for key in pairs(map.files) do keys[#keys+1]=key end
 table.sort(keys,function(a,b)return #a>#b end)
 map.keys=keys;return map
end

local function normalize(chunk)
 chunk=chunk:gsub('\\','/'):gsub('^@','')
 return chunk
end
--- The map file key a chunk name refers to: an exact match, a path ending in
--- /key, or a "...tail" abbreviation (long chunk names in tracebacks).
--- With `base` (the directory the output runs from), only chunks inside it
--- match, so a dependency's own main.lua is never taken for the app's.
function M.file(map,chunk,base)
 map=M.index(map);chunk=normalize(chunk)
 local tail=chunk:match('^%.%.%.(.*)$')
 if base then
  base=normalize(base):gsub('/+$','')
  for _,key in ipairs(map.keys) do
   local full=base..'/'..key
   if chunk==full or (tail and #tail>0 and full:sub(-#tail)==tail) then return key end
  end
  return nil
 end
 for _,key in ipairs(map.keys) do
  if chunk==key or chunk:sub(-#key-1)=='/'..key then return key end
  if tail and #tail>0 and (key:sub(-#tail)==tail) then return key end
  if tail and #tail>#key and tail:sub(-#key-1)=='/'..key then return key end
 end
end

--- Original position of `line` in output `chunk`, or nil.
---@return {path:string, module:string, line:integer, last_line:integer}?
function M.lookup(map,chunk,line,base)
 map=M.index(map)
 local key=M.file(map,chunk,base);if not key then return nil end
 local rows=map.files[key]
 local lo,hi,found=1,#rows,nil
 while lo<=hi do
  local mid=math.floor((lo+hi)/2)
  if rows[mid][1]<=line then found=rows[mid];lo=mid+1 else hi=mid-1 end
 end
 if not found or line>=found[1]+found[4] then return nil end
 local source=map.sources[found[2]]
 local original=found[3]+(line-found[1])
 return {path=source.path,module=source.module,line=original,last_line=found[5] or original}
end

--- Rewrite every `chunk:line` position (error messages, traceback frames,
--- `<chunk:line>` function locations) that the map knows. A position on a
--- collapsed line becomes `path:first-last`. Returns the text and a count.
--- options.base: directory the output runs from (see M.file);
--- options.root: prefix for the original paths in the result.
function M.rewrite(map,text,options)
 map=M.index(map);options=options or {}
 local prefix=options.root and (options.root:gsub('/$','')..'/') or ''
 local count=0
 local out=text:gsub('([^%s:\'"<>()%[%]]+):(%d+)',function(chunk,digits)
  local found=M.lookup(map,chunk,tonumber(digits),options.base)
  if not found then return nil end
  count=count+1
  local position=found.last_line~=found.line and found.line..'-'..found.last_line or tostring(found.line)
  return prefix..found.path..':'..position
 end)
 return out,count
end
return M
