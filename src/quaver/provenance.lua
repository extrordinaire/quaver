-- Line provenance for text transformations. A line map is
-- {n=<output lines>, first={...}, last={...}}: output line g came from input
-- lines first[g]..last[g]. Transforms build output through a builder that
-- copies verbatim input spans and emits generated glue; maps compose.
-- Line breaks follow Lua's lexer: \n, \r, \r\n and \n\r each count once.
local M={}

local function breaks(text,fn)
 local pos=1
 while true do
  local a=text:find('[\r\n]',pos);if not a then return end
  local c,d=text:sub(a,a),text:sub(a+1,a+1)
  pos=a+1;if (c=='\r' and d=='\n') or (c=='\n' and d=='\r') then pos=a+2 end
  fn(pos)
 end
end
function M.count(text)local n=1;breaks(text,function()n=n+1 end);return n end
local function starts_of(text)local starts={1};breaks(text,function(pos)starts[#starts+1]=pos end);return starts end
local function line_of(starts,offset)
 local lo,hi=1,#starts
 while lo<hi do local mid=math.floor((lo+hi+1)/2);if starts[mid]<=offset then lo=mid else hi=mid-1 end end
 return lo
end

function M.identity(n)
 local first,last={},{};for g=1,n do first[g]=g;last[g]=g end
 return {n=n,first=first,last=last}
end

--- Builder over `source`: copy(i,j) appends source bytes i..j verbatim,
--- emit(text) appends generated text, mark(line) pins the current output
--- line to an input line. finish() returns the text and its line map.
function M.builder(source)
 local starts=starts_of(source)
 local b={parts={},line=1,first={},last={}}
 local function note(g,l)
  if b.first[g]==nil or l<b.first[g] then b.first[g]=l end
  if b.last[g]==nil or l>b.last[g] then b.last[g]=l end
 end
 function b:copy(i,j)
  if j<i then return end
  local text=source:sub(i,j);local l=line_of(starts,i)
  self.parts[#self.parts+1]=text;note(self.line,l)
  breaks(text,function()self.line=self.line+1;l=l+1;note(self.line,l)end)
 end
 function b:emit(text)
  self.parts[#self.parts+1]=text
  breaks(text,function()self.line=self.line+1 end)
 end
 function b:mark(l)note(self.line,l)end
 function b:source_line(offset)return line_of(starts,offset)end
 function b:finish()
  local text=table.concat(self.parts)
  return text,M.fill({n=self.line,first=self.first,last=self.last})
 end
 return b
end

--- Glue-only lines inherit the previous mapped line (or the next one).
function M.fill(map)
 local previous
 for g=1,map.n do
  if map.first[g] then previous=map.last[g] elseif previous then map.first[g]=previous;map.last[g]=previous end
 end
 local following
 for g=map.n,1,-1 do
  if map.first[g] then following=map.first[g] elseif following then map.first[g]=following;map.last[g]=following end
 end
 for g=1,map.n do if not map.first[g] then map.first[g]=1;map.last[g]=1 end end
 return map
end

--- outer maps C->B, inner maps B->A; the result maps C->A.
function M.compose(outer,inner)
 if not outer then return inner end
 if not inner then return outer end
 local first,last={},{}
 for g=1,outer.n do
  local a,b=outer.first[g],outer.last[g]
  local lo,hi
  for l=math.max(1,a),math.min(inner.n,b) do
   local x,y=inner.first[l],inner.last[l]
   if not lo or x<lo then lo=x end
   if not hi or y>hi then hi=y end
  end
  first[g]=lo or inner.first[math.min(inner.n,math.max(1,a))] or 1
  last[g]=hi or first[g]
 end
 return {n=outer.n,first=first,last=last}
end

--- Map of `text` produced from `source` by span edits {start,finish,text},
--- sorted and non-overlapping. Replacement text maps to the edit's lines.
function M.edits(source,edits)
 local b=M.builder(source);local cursor=1
 local starts=starts_of(source)
 for _,edit in ipairs(edits) do
  b:copy(cursor,edit.start-1)
  b:mark(line_of(starts,edit.start))
  local before=b.line
  b:emit(edit.text)
  for g=before,b.line do b.first[g]=b.first[g] or line_of(starts,edit.start);b.last[g]=math.max(b.last[g] or 0,line_of(starts,math.max(edit.start,edit.finish))) end
  cursor=edit.finish+1
 end
 b:copy(cursor,#source)
 return b:finish()
end

--- Run-length rows for an output file: {g, s, o, n} means output lines
--- g..g+n-1 come from lines o..o+n-1 of source s; {g, s, o, 1, last} means
--- output line g holds source lines o..last (collapsed by minification).
--- `lines` is an array of {s=source index, first=, last=} or false.
function M.rows(lines)
 local rows={}
 local current
 for g,entry in ipairs(lines) do
  if entry then
   if entry.first==entry.last and current and not current[5] and current[2]==entry.s and current[1]+current[4]==g and current[3]+current[4]==entry.first then
    current[4]=current[4]+1
   else
    current={g,entry.s,entry.first,1}
    if entry.last~=entry.first then current[5]=entry.last end
    rows[#rows+1]=current
   end
  else current=nil end
 end
 return rows
end

--- Per-output-line entries for a whole module file.
function M.module_lines(map,s)
 local out={}
 for g=1,map.n do out[g]={s=s,first=map.first[g],last=map.last[g]} end
 return out
end
return M
