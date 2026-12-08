-- Module-loading analysis: literal edges, optional edges, and every site whose
-- loaded module cannot be read from the source. Lexical only; nothing is
-- evaluated. Sites are data: callers decide whether a site is an error.
local lexer=require('quaver.lexer')
local literal=require('quaver.literal')
local M={}

-- Kinds of dynamic sites:
--   computed     require(expr) with a non-literal argument
--   alias        require used as a value (local r=require, pcall(require,name))
--   package      package.searchers/package.loaders, package[...]
--   loader       load, loadstring, loadfile, dofile
--   environment  _G, _ENV, getfenv, setfenv
--   reflection   debug.* other than traceback/getinfo, or bare debug
-- `introspection` records debug.traceback/debug.getinfo and named global
-- reads such as _G.arg: they cannot load modules or touch bindings, so the
-- closure mode accepts them; Strict keeps rejecting debug and _G.
M.require_kinds={computed=true,alias=true,package=true}
local loaders={load=true,loadstring=true,loadfile=true,dofile=true}
local environment={_G=true,_ENV=true,getfenv=true,setfenv=true}
-- package.loaded/preload only read or register modules; they never make the
-- loader search the inventory. Custom searchers can load anything.
local package_tables={searchers=true,loaders=true}
local introspection={traceback=true,getinfo=true}
-- Globals through which _G.<name> could still reach module loading.
local reaches_loading={require=true,package=true,load=true,loadstring=true,loadfile=true,dofile=true,debug=true,
 getfenv=true,setfenv=true,_G=true,_ENV=true,rawget=true,rawset=true,setmetatable=true,getmetatable=true}

local function line_starts(source)
 local starts,pos={1},1
 while true do
  local a=source:find('[\r\n]',pos);if not a then break end
  local c,d=source:sub(a,a),source:sub(a+1,a+1)
  pos=a+1;if (c=='\r' and d=='\n') or (c=='\n' and d=='\r') then pos=a+2 end
  starts[#starts+1]=pos
 end
 return starts
end
M.line_starts=line_starts
local function line_of(starts,offset)
 local lo,hi=1,#starts
 while lo<hi do local mid=math.floor((lo+hi+1)/2);if starts[mid]<=offset then lo=mid else hi=mid-1 end end
 return lo
end
M.line_of=line_of

--- Glob over dotted module ids: `*` matches within one segment, `**` across
--- segments. Everything else is literal.
function M.glob(pattern)
 local out={'^'};local i=1
 while i<=#pattern do
  local c=pattern:sub(i,i)
  if pattern:sub(i,i+1)=='**' then out[#out+1]='.*';i=i+2
  elseif c=='*' then out[#out+1]='[^.]*';i=i+1
  else out[#out+1]=c:gsub('[%^%$%(%)%%%.%[%]%+%-%?]','%%%0');i=i+1 end
 end
 out[#out+1]='$';return table.concat(out)
end
function M.match(pattern,id)
 if not pattern:find('*',1,true) then return pattern==id end
 return id:match(M.glob(pattern))~=nil
end

-- Suggest a glob for require("a." .. x .. "_b"): literals stay, the rest is *.
local function hint(ts,first,last)
 local pieces,depth={},0
 for i=first,last do
  local t=ts[i]
  if t.text=='(' or t.text=='[' or t.text=='{' then depth=depth+1 elseif t.text==')' or t.text==']' or t.text=='}' then depth=depth-1 end
  if depth==0 and t.text=='..' then pieces[#pieces+1]=false
  elseif #pieces==0 or pieces[#pieces]==false then pieces[#pieces+1]=t.kind=='string' and {literal.value(t)} or '*'
  elseif type(pieces[#pieces])=='table' or pieces[#pieces]=='*' then pieces[#pieces]='*' end
 end
 local out={}
 for _,piece in ipairs(pieces) do
  if piece then
   local text=type(piece)=='table' and piece[1] or '*'
   if not(text=='*' and out[#out]=='*') then out[#out+1]=text end
  end
 end
 local result=table.concat(out)
 if result=='*' or result=='' or result:find('[/\\%z]') then return nil end
 return result
end

--- Scan one module. Never raises for dynamic code; raises only for lexical errors.
---@return {edges:table[], sites:table[], introspection:table[], annotations:table[]}
function M.scan(source,id)
 local comments={}
 local ts=lexer.scan(source,comments)
 local starts=line_starts(source)
 local function line(t)return line_of(starts,t.start) end
 local out={edges={},sites={},introspection={},annotations={}}
 local seen={}
 local function edge(name,t,optional)
  if name=='' or name:find('[/\\%z]') or name:find('..',1,true) then error(id..': invalid module name '..name,0) end
  local key=name..(optional and '?' or '')
  if not seen[key] then seen[key]=true;out.edges[#out.edges+1]={module=name,line=line(t),optional=optional or false} end
 end
 local function site(kind,first,last,extra)
  local record={kind=kind,line=line(ts[first]),text=source:sub(ts[first].start,ts[last].finish)}
  for k,v in pairs(extra or {}) do record[k]=v end
  out.sites[#out.sites+1]=record
 end
 local function closing(open)
  local depth=0
  for i=open,#ts do
   local text=ts[i].text
   if text=='(' or text=='[' or text=='{' then depth=depth+1 elseif text==')' or text==']' or text=='}' then depth=depth-1;if depth==0 then return i end end
  end
  return #ts
 end
 for i,t in ipairs(ts) do
  local before=ts[i-1] and ts[i-1].text
  local after=ts[i+1]
  local table_key=(before=='{' or before==',' or before==';') and after and after.text=='='
  if t.kind=='name' and before~='.' and before~=':' and not table_key then
   if t.text=='require' then
    local argument=after
    if argument and argument.kind=='string' then edge(literal.value(argument),t,false)
    elseif argument and argument.text=='(' and ts[i+2] and ts[i+2].kind=='string' and ts[i+3] and ts[i+3].text==')' then
     edge(literal.value(ts[i+2]),t,false)
    elseif argument and argument.text=='(' then
     local close=closing(i+1)
     site('computed',i,close,{hint=hint(ts,i+2,close-1)})
    else
     -- pcall(require, "name"): an optional literal edge.
     local callee=ts[i-2];local pre=ts[i-3]
     if before=='(' and callee and (callee.text=='pcall') and not(pre and (pre.text=='.' or pre.text==':'))
      and after and after.text==',' and ts[i+2] and ts[i+2].kind=='string' and ts[i+3] and ts[i+3].text==')' then
      edge(literal.value(ts[i+2]),t,true)
     elseif before=='(' and callee and callee.text=='pcall' and after and after.text==',' then
      local close=closing(i-1)
      site('alias',i-2,close,{hint=hint(ts,i+2,close-1)})
     else site('alias',i,i) end
    end
   elseif t.text=='package' then
    local field=after and after.text=='.' and ts[i+2] and ts[i+2].text
    if field and package_tables[field] then site('package',i,i+2)
    elseif after and after.text=='[' then site('package',i,closing(i+1)) end
   elseif loaders[t.text] then site('loader',i,i)
   elseif t.text=='_G' and after and after.text=='.' and ts[i+2] and ts[i+2].kind=='name' and not reaches_loading[ts[i+2].text] then
    -- _G.arg, _G.SOME_FLAG: a named global, not a way to reach the loader.
    out.introspection[#out.introspection+1]={name='_G.'..ts[i+2].text,line=line(t)}
   elseif environment[t.text] then site('environment',i,i)
   elseif t.text=='debug' then
    local field=after and after.text=='.' and ts[i+2] and ts[i+2].text
    if field and introspection[field] then out.introspection[#out.introspection+1]={name='debug.'..field,line=line(t)}
    else site('reflection',i,field and i+2 or i) end
   end
  end
 end
 -- --quaver:keep <patterns> / --quaver:dynamic <reason> cover the sites on
 -- their own line, or (on a comment-only line) on the next line with code.
 for _,comment in ipairs(comments) do
  local body=comment.text:gsub('^%-%-%[=*%[',''):gsub('^%-+','')
  local verb,rest=body:match('^%s*quaver:(%a+)%s*(.-)%s*%]?=*%]?%s*$')
  if verb then
   local own=line_of(starts,comment.start);local target
   for _,t in ipairs(ts) do
    if t.start<comment.start and line(t)==own then target=own end
    if not target and t.start>comment.finish then target=line(t);break end
   end
   local annotation={verb=verb,line=own,target=target or own}
   if verb=='keep' then
    annotation.patterns={};for pattern in rest:gmatch('[^%s,]+') do annotation.patterns[#annotation.patterns+1]=pattern end
   elseif verb=='dynamic' then annotation.reason=rest
   end
   out.annotations[#out.annotations+1]=annotation
  end
 end
 return out
end
return M
