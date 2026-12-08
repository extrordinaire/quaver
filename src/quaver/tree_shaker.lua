local lexer=require('quaver.lexer')
local facade=require('quaver.facade')
local literal=require('quaver.literal')
local diagnostic=require('quaver.diagnostic')
local contracts=require('quaver.contracts')
local loading=require('quaver.loading')
local M={}
local forbidden = { _G=true,_ENV=true,debug=true,load=true,loadstring=true,loadfile=true,dofile=true,getfenv=true,setfenv=true }
local function sorted_keys(t)
  local out={};for k in pairs(t) do out[#out+1]=k end;table.sort(out);return out
end
local function requires(source, id)
  local ts, deps, seen = lexer.scan(source), {}, {}
  for i,t in ipairs(ts) do
    local before=ts[i-1] and ts[i-1].text
    local after=ts[i+1] and ts[i+1].text
    local table_key=(before=='{' or before==',' or before==';') and after=='='
    if t.kind=='name' and forbidden[t.text] and not table_key and before~='.' and before~=':' then
      error(id..': reflective/dynamic Lua is unsupported ('..t.text..')',0)
    end
    -- A member named require is an ordinary API field, not the Lua loader.
    -- Bare references still reject aliasing and dynamic import arguments.
    if t.kind=='name' and t.text=='require' and before~='.' and before~=':' and not table_key then
      local argument=ts[i+1];local last=i+1
      if argument and argument.text=='(' then argument=ts[i+2];last=i+3
        if not ts[last] or ts[last].text~=')' then error(id..': require must have one literal argument',0) end
      end
      if not argument or argument.kind~='string' then error(id..': dynamic/aliased require is unsupported',0) end
      local name=literal.value(argument)
      if name:find('[/\\%z]') or name:find('..',1,true) or name=='' then error(id..': invalid module name '..name,0) end
      if not seen[name] then seen[name]=true;deps[#deps+1]=name end
    end
  end
  table.sort(deps);return deps
end
M.requires=requires
local function fail_rule(message)
  diagnostic.raise('QV001','Invalid keep rule: '..message,nil,1,'<keep>',
    'A keep rule is a module id or glob, or a table {pattern=..., from=..., line=..., reason=...}.',
    'Use keep={"pkg.*_cmd", {from="pkg.cli", pattern="pkg.*_cmd", reason="command modules"}}.')
end
local function valid_pattern(pattern)
  return type(pattern)=='string' and pattern~='' and pattern:match('^[%w_%.%-%*@]+$')~=nil and not pattern:find('..',1,true)
end
--- Normalize `keep` into rules: {patterns, from?, line?, reason?, origin}.
function M.keep_rules(keep)
  if keep==nil then return {} end
  if type(keep)~='table' then fail_rule('keep must be an array') end
  local rules={}
  for index,entry in ipairs(keep) do
    local rule
    if type(entry)=='string' then rule={patterns={entry},origin='config #'..index}
    elseif type(entry)=='table' then
      for key in pairs(entry) do if key~='pattern' and key~='from' and key~='line' and key~='reason' then fail_rule('unknown field '..tostring(key)) end end
      local patterns=entry.pattern
      if type(patterns)=='string' then patterns={patterns} elseif patterns==nil then patterns={} end
      if type(patterns)~='table' then fail_rule('pattern must be a string or an array of strings') end
      if entry.from~=nil and not valid_pattern(entry.from) then fail_rule('from must be a module id or glob') end
      if entry.line~=nil and (type(entry.line)~='number' or entry.line%1~=0 or entry.line<1) then fail_rule('line must be a positive integer') end
      if entry.line~=nil and entry.from==nil then fail_rule('line needs from') end
      if entry.reason~=nil and type(entry.reason)~='string' then fail_rule('reason must be a string') end
      if #patterns==0 and (entry.from==nil or (entry.reason or '')=='') then fail_rule('a rule without patterns must name from and a reason') end
      rule={patterns=patterns,from=entry.from,line=entry.line,reason=entry.reason,origin='config #'..index}
    else fail_rule('entry #'..index..' must be a string or a table') end
    for _,pattern in ipairs(rule.patterns) do if not valid_pattern(pattern) then fail_rule('bad pattern '..tostring(pattern)) end end
    rules[#rules+1]=rule
  end
  for key in pairs(keep) do if type(key)~='number' then fail_rule('keep must be an array') end end
  return rules
end
local function describe(rule)
  local text=#rule.patterns>0 and table.concat(rule.patterns,' ') or 'no inventory modules'
  return text..' ('..rule.origin..(rule.reason and rule.reason~='' and ': '..rule.reason or '')..')'
end
--- Closed-world module optimization. Facade selection needs an explicit
--- side-effect-free contract; export use is a consumer build profile.
--- Mode 'closure' proves reachability only: literal and optional edges plus
--- keep rules; no export or initializer proofs, so no facade selection.
---@param options {entry:string, modules?:table<string,string>, load?:fun(id:string):string?, facades?:table, externals?:table, keep?:table, dynamic_requires?:'error'|'warn', minify?:boolean}
function M.shake(options)
  assert(type(options)=='table' and type(options.entry)=='string','entry is required')
  local function stage(record,fn)if options._telemetry then return options._telemetry:run(record,fn)end;return fn(record)end
  local mode=options.mode or 'conservative'
  assert(mode=='strict' or mode=='conservative' or mode=='closure','mode must be conservative, strict, or closure')
  local policy=options.dynamic_requires or 'error'
  if policy~='error' and policy~='warn' then diagnostic.raise('QV001','Invalid dynamic_requires policy.',nil,1,options.entry..'.lua','Uncovered dynamic loading either fails the build or is reported as a warning.','Use dynamic_requires="error" (default) or "warn".') end
  local rules=M.keep_rules(options.keep)
  local modules=options.modules or {}
  local originals={};for id,source in pairs(modules) do originals[id]=source end
  local inventory=options.inventory_ids
  if not inventory and options.modules then inventory=sorted_keys(modules) end
  local function read(id)
    local source=originals[id] or originals[id..'.init']
    if source==nil and options.load then
      source=stage({stage='source_load',module=id},function(record)local value=options.load(id);record.output_bytes=value and #value or 0;return value end)
      if source then originals[id]=source end
    end
    return source
  end
  local function path_of(id) return options.paths and options.paths[id] or id..'.lua' end
  local externals=options.externals or {}
  local function external(id)
    if externals[id]==true then return true end
    for key,value in pairs(externals) do
      local pattern=type(key)=='string' and value==true and key or type(key)=='number' and value
      if type(pattern)=='string' and loading.match(pattern,id) then return true end
    end
    return false
  end
  local diagnostics={}
  local sites,optional,roots,reasons,introspection={},{},{},{},{}
  local scans={}
  local function scan(id,source)
    local cached=scans[source];if cached then return cached end
    local ok,result=pcall(loading.scan,source,id)
    if not ok then diagnostic.raise('QV102','Cannot analyze module loading: '..tostring(result),source,1,path_of(id),
      'Strict mode requires literal, unaliased require calls.','Move dynamic discovery behind an explicit runtime boundary.') end
    scans[source]=result;return result
  end
  local function covering(id,s,site)
    for _,annotation in ipairs(s.annotations) do
      if annotation.target==site.line and (annotation.verb=='keep' or annotation.verb=='dynamic') then
        annotation.used=true
        return '--quaver:'..annotation.verb..' at '..path_of(id)..':'..annotation.line..(annotation.patterns and ' ('..table.concat(annotation.patterns,' ')..')' or annotation.reason~='' and ' ('..annotation.reason..')' or '')
      end
    end
    for _,rule in ipairs(rules) do
      if rule.from and loading.match(rule.from,id) and (rule.line==nil or rule.line==site.line) then
        rule.used=true;return 'keep rule '..describe(rule)
      end
    end
  end
  -- Record every site of a module; enforce the mode's policy.
  local checked={}
  local function check(id,source,s,enforce)
    if checked[source] then return end;checked[source]=true
    local starts=loading.line_starts(source)
    local function raise(code,message,line,explanation,suggestion)
      local err=diagnostic.new(code,message,source,starts[line] or 1,path_of(id),explanation,suggestion);err.module=id;error(err,0)
    end
    for _,record in ipairs(s.introspection) do
      introspection[#introspection+1]={module=id,path=path_of(id),line=record.line,name=record.name}
    end
    if enforce and mode=='strict' then
      for _,record in ipairs(s.introspection) do
        raise('QV102','Cannot analyze module loading: '..id..': reflective/dynamic Lua is unsupported ('..record.name:match('^[%w_]+')..')',record.line,
          'Strict proofs cannot rely on code that uses the debug library or the global table.','Use mode="closure" for reachability-only shaking, or a runtime boundary.')
      end
    end
    for _,site in ipairs(s.sites) do
      local record={module=id,path=path_of(id),line=site.line,kind=site.kind,text=site.text,hint=site.hint}
      record.covered_by=covering(id,s,site)
      if not enforce then record.status='preserved'
      elseif mode=='strict' and not loading.require_kinds[site.kind] then
        record.status='rejected';sites[#sites+1]=record
        local name=site.text:match('^[%w_]+') or site.kind
        raise('QV102','Cannot analyze module loading: '..id..': reflective/dynamic Lua is unsupported ('..name..')',site.line,
          'Strict proofs cannot cover reflective or loader access ('..site.kind..').','Use mode="closure" with a keep rule, or move this code behind a runtime boundary.')
      elseif record.covered_by then record.status='covered'
      else
        record.status='uncovered'
        local suggestion='Add keep={{from="'..id..'", pattern="'..(site.hint or '<module glob>')..'"}}, or annotate the line with --quaver:keep '..(site.hint or '<module glob>')..' (or --quaver:dynamic <reason> when it loads nothing from this inventory).'
        local message='Uncovered dynamic loading at '..path_of(id)..':'..site.line..' ('..site.kind..': '..site.text..'): dynamic/aliased require is unsupported without a keep rule'
        if policy=='warn' then
          local note=diagnostic.new('QV102',message,source,starts[site.line] or 1,path_of(id),'dynamic_requires="warn": modules loaded here may be missing from the output.',suggestion,'warning')
          diagnostics[#diagnostics+1]=note
        else
          sites[#sites+1]=record
          raise('QV102',message,site.line,'A tree-shaker cannot see which module this site loads; it would be dropped or renamed silently.',suggestion)
        end
      end
      sites[#sites+1]=record
    end
  end
  local boundaries=options.boundaries or {}
  local boundary_ids=sorted_keys(boundaries)
  for _,id in ipairs(boundary_ids) do
    local boundary=boundaries[id]
    if type(boundary)~='table' or boundary.kind~='runtime' or type(boundary.reason)~='string' or boundary.reason=='' then
      diagnostic.raise('QV001','Invalid runtime boundary: '..id,nil,1,id..'.lua','A boundary must state kind="runtime" and a reason.','Describe why this module needs dynamic runtime behavior.')
    end
  end
  local function preserve(reason)
    local entry=read(options.entry)
    if not entry then diagnostic.raise('QV103','Entry module is unavailable.',nil,1,options.entry..'.lua','Preserving behavior requires the entry source.','Supply the entry module and its source inventory.') end
    -- Inspect literal edges when possible, but never infer a closed graph
    -- from dynamic loading. Every supplied module is retained byte-for-byte.
    local visited={}
    local function discover(id)
      if visited[id] then return end;visited[id]=true
      local source=read(id);if not source then return end
      local ok,deps=pcall(requires,source,id)
      if ok then for _,dep in ipairs(deps) do discover(dep) end end
    end
    discover(options.entry)
    local kept=sorted_keys(originals);local bytes=0
    for _,source in pairs(originals) do bytes=bytes+#source end
    -- Report dynamic loading even though nothing is removed: it is what a
    -- later reachability build would need keep rules for.
    for _,id in ipairs(kept) do
      local ok,s=pcall(loading.scan,originals[id],id)
      if ok then
        check(id,originals[id],s,false)
        for _,e in ipairs(s.edges) do if e.optional then
          optional[#optional+1]={module=id,dependency=e.module,line=e.line,status=originals[e.module] and 'retained' or 'absent'}
        end end
      end
      reasons[id]='Preserved source inventory'
    end
    diagnostics[#diagnostics+1]=diagnostic.new('QV201',reason,entry,1,options.paths and options.paths[options.entry] or options.entry..'.lua',
      'Sources and runtime loading are preserved; declarations do not establish purity.',
      'Use strict mode for verifiable modules, or keep the runtime boundary as ordinary module files.','note')
    return {modules=originals,entry=options.entry,sources=originals,report={mode=mode,retained=kept,removed={},removed_exports={},dependencies={},
      input_bytes=bytes,reachable_input_bytes=bytes,output_bytes=bytes,diagnostics=diagnostics,boundaries=boundary_ids,
      proofs={},preserved=true,complete_inventory=options.modules~=nil,dynamic_sites=sites,optional_dependencies=optional,
      roots={{module=options.entry,reason='Entry module'}},reasons=reasons,keep_rules=#rules,introspection=introspection}}
  end
  if mode=='conservative' and not options.modules then diagnostic.raise('QV203','Conservative mode requires a complete supplied source inventory.',nil,1,options.entry..'.lua','A lazy loader cannot enumerate runtime-discovered modules.','Pass modules explicitly, or use Ballad source assets.') end
  if #boundary_ids>0 and not options.modules then diagnostic.raise('QV203','Runtime boundaries require a complete supplied source inventory.',nil,1,options.entry..'.lua','Dynamic dependencies cannot be enumerated from a lazy loader.','Pass modules explicitly, or use Ballad source assets.') end
  if mode=='conservative' then return preserve('Conservative mode retained the supplied source inventory.') end
  if #boundary_ids>0 then
    return preserve('Declared runtime boundaries prevent a closed-world export proof; no sources were eliminated.')
  end
  if mode=='closure' and next(options.facades or {}) then
    diagnostic.raise('QV001','Facade selection requires strict proofs.',nil,1,options.entry..'.lua','The closure mode proves reachability only; it never removes exports.','Use mode="strict" for export profiles, or drop facades.')
  end
  -- Expand a keep pattern against the inventory. Globs need one.
  local function expand(pattern,origin)
    if not pattern:find('*',1,true) then return {pattern} end
    if not inventory then
      diagnostic.raise('QV203','Keep pattern '..pattern..' needs a complete source inventory.',nil,1,options.entry..'.lua','A lazy loader cannot enumerate modules matching a glob.','Pass modules explicitly (the CLI does this for closure mode or keep rules), or name exact module ids.')
    end
    local out={}
    for _,id in ipairs(inventory) do if loading.match(pattern,id) then out[#out+1]=id end end
    if #out==0 then
      diagnostics[#diagnostics+1]=diagnostic.new('QV112','Keep pattern '..pattern..' matched no module ('..origin..').',nil,1,'<keep>',
        'A keep rule that matches nothing usually means a renamed module or a typo.','Fix the pattern, or remove the rule.','warning')
    end
    return out
  end
  -- Generic traversal: literal and optional edges, keep rules, annotations.
  -- `prepare(id,source)` may transform a module (facade selection) before
  -- its edges are read; `enforce` applies the dynamic-site policy.
  local function traverse(prepare,record_stage,enforce)
    local selected,dependencies,why,order={},{},{},{}
    local queue={}
    for key in pairs(roots) do roots[key]=nil end
    for key in pairs(optional) do optional[key]=nil end
    local function push(id,reason,parent) queue[#queue+1]={id=id,reason=reason,parent=parent} end
    local function visit_item(item)
      local id=item.id
      if selected[id] then return end
      local source,deps,s=record_stage(id,function(record)
        local source=read(id)
        if not source then
          if external(id) then if record then record.counters={external=1} end;return nil end
          if item.optional then return nil end
          diagnostic.raise('QV103','Unresolved module '..id..(item.parent and ' ('..item.reason..')' or ''),nil,1,item.parent and path_of(item.parent) or path_of(id),mode=='closure' and 'The closure mode needs every reached module, or an external declaration.' or 'Strict mode needs a complete literal dependency closure.',
            item.keep and 'Supply this module, or fix the keep rule that names it.' or 'Supply this module, or declare it in externals (globs allowed), or a runtime boundary.')
        end
        source=prepare and prepare(id,source) or source
        local s=scan(id,source)
        if record then record.input_bytes=#source end
        check(id,source,s,enforce)
        local deps={};for _,e in ipairs(s.edges) do deps[#deps+1]=e end
        if record then record.counters={literal_dependencies=#deps} end
        return source,deps,s
      end)
      if not source then
        if item.optional then
          optional[#optional+1]={module=item.parent,dependency=id,line=item.line,status=external(id) and 'external' or 'absent'}
        end
        return
      end
      if item.optional then optional[#optional+1]={module=item.parent,dependency=id,line=item.line,status='retained'} end
      selected[id]=source;why[id]=item.reason;order[#order+1]=id
      local names,seen={},{}
      for _,e in ipairs(deps) do
        if not seen[e.module] and (not e.optional or read(e.module) or external(e.module)) then seen[e.module]=true;names[#names+1]=e.module end
        push(e.module,e.optional and 'Optional dependency of '..id..' (pcall(require) at '..path_of(id)..':'..e.line..')' or 'Literal dependency of '..id,id)
        queue[#queue].optional=e.optional;queue[#queue].line=e.line
      end
      table.sort(names);dependencies[id]=names
      for _,annotation in ipairs(s.annotations) do
        if annotation.verb=='keep' then
          local origin='--quaver:keep at '..path_of(id)..':'..annotation.line
          for _,pattern in ipairs(annotation.patterns) do for _,match in ipairs(expand(pattern,origin)) do
            push(match,'Keep rule '..pattern..' ('..origin..')',id);queue[#queue].keep=true
          end end
        end
      end
      for _,rule in ipairs(rules) do
        if rule.from and loading.match(rule.from,id) then
          for _,pattern in ipairs(rule.patterns) do for _,match in ipairs(expand(pattern,rule.origin)) do
            push(match,'Keep rule '..describe(rule)..' loaded from '..id,id);queue[#queue].keep=true
          end end
        end
      end
    end
    push(options.entry,'Entry module')
    for _,rule in ipairs(rules) do
      if not rule.from then for _,pattern in ipairs(rule.patterns) do for _,match in ipairs(expand(pattern,rule.origin)) do
        push(match,'Keep rule '..describe(rule));queue[#queue].keep=true;queue[#queue].root=true
      end end end
    end
    local index=1
    while queue[index] do
      local item=queue[index]
      if item.id==options.entry and item.reason=='Entry module' or item.root then
        if not selected[item.id] then roots[#roots+1]={module=item.id,reason=item.reason} end
      end
      visit_item(item);index=index+1
    end
    return selected,dependencies,why,order
  end
  local function stage_scan(id,fn)
    local values={stage({stage='dependency_scan',module=id},function(record)return fn(record)end)}
    return values[1],values[2],values[3]
  end
  local function finish(selected,dependencies,why,removed_exports,extra)
    local retained=sorted_keys(selected)
    local removed={};local input_bytes=0;local output_bytes=0;local reachable=0
    for _,id in ipairs(sorted_keys(originals)) do
      input_bytes=input_bytes+#originals[id]
      if not selected[id] then removed[#removed+1]=id;reasons[id]='Unreachable from the entry, keep rules, and verified exports' end
    end
    for id,source in pairs(selected) do output_bytes=output_bytes+#source;reachable=reachable+#(originals[id] or originals[id..'.init'] or source) end
    for id,reason in pairs(why) do reasons[id]=reason end
    for _,annotation_rule in ipairs(rules) do
      if annotation_rule.from and #annotation_rule.patterns==0 and not annotation_rule.used then
        diagnostics[#diagnostics+1]=diagnostic.new('QV112','Keep rule covers no dynamic site ('..annotation_rule.origin..').',nil,1,'<keep>',
          'A rule with from= and no pattern only covers sites; none was found in retained modules.','Remove the rule, or fix from/line.','warning')
      end
    end
    for _,s in pairs(scans) do for _,annotation in ipairs(s.annotations) do
      if annotation.verb~='keep' and annotation.verb~='dynamic' then
        diagnostics[#diagnostics+1]=diagnostic.new('QV001','Unknown annotation --quaver:'..annotation.verb,nil,1,'<annotation>','Quaver understands --quaver:keep and --quaver:dynamic.','Fix the annotation.','warning')
      end
    end end
    local report={mode=mode,retained=retained,removed=removed,removed_exports=removed_exports,dependencies=dependencies,
      input_bytes=input_bytes,reachable_input_bytes=reachable,output_bytes=output_bytes,diagnostics=diagnostics,
      boundaries=boundary_ids,dynamic_sites=sites,optional_dependencies=optional,roots=roots,reasons=reasons,keep_rules=#rules,introspection=introspection}
    for key,value in pairs(extra or {}) do report[key]=value end
    return {modules=selected,entry=options.entry,report=report,sources=originals}
  end
  if mode=='closure' then
    local selected,dependencies,why=traverse(nil,stage_scan,true)
    return finish(selected,dependencies,why,{},{proofs={}})
  end
  -- Verify the original reachable closure before trimming a facade. Static
  -- registration and effects cannot disappear simply because pure=true was set.
  local closure=traverse(nil,stage_scan,true)
  local verifier=contracts.verifier(read,options)
  for _,id in ipairs(sorted_keys(options.facades or {})) do
    local profile=options.facades[id]
    if type(profile.exports)~='table' then diagnostic.raise('QV001','Missing export profile.',nil,1,id..'.lua','Selected exports must be an array of names.','List the exports the consumer uses.') end
    local source=read(id)
    if not source then diagnostic.raise('QV103','Missing facade source: '..id,nil,1,id..'.lua','A profile requires inspectable source.','Supply this module, or retain it without a profile.') end
    stage({stage='export_proof',module=id},function()return verifier.stable(id,source)end)
    stage({stage='initializer_proof',module=id,input_bytes=#source},function(record)
      local before=#sorted_keys(verifier.proofs);local proof=verifier.pure(id)
      record.counters={verified_initializers=#sorted_keys(verifier.proofs)-before};return proof
    end)
  end
  stage({stage='consumer_proof',phase='original'},function()return contracts.consumers(closure,options.facades,read,options)end)
  local removed_exports,line_maps={},{}
  local function prepare(id,source)
    stage({stage='export_proof',module=id},function()return verifier.stable(id,source)end)
    local profile=options.facades and options.facades[id]
    if profile then
      local output,removed,lines=stage({stage='export_selection',module=id,input_bytes=#source},function(record)
      local ok,output,removed,lines=pcall(facade.select,source,profile.exports)
      if not ok then diagnostic.raise('QV101','Cannot select this facade: '..tostring(output),source,1,options.paths and options.paths[id] or id..'.lua','The first selector supports only static require assignments and aliases.','Use the supported facade shape, or retain the full module without a profile.') end
      record.output_bytes=#output;record.counters={removed_exports=#removed};return output,removed,lines
      end)
      removed_exports[id]=removed;line_maps[id]=lines
      return output
    end
    return source
  end
  local selected,dependencies,why=traverse(prepare,function(_,fn)return fn(nil)end,true)
  local consumer_options={};for key,value in pairs(options) do consumer_options[key]=value end
  consumer_options.readonly_imports={}
  for id,proof in pairs(verifier.proofs) do if proof.value_kind=='table' then consumer_options.readonly_imports[id]=true end end
  stage({stage='consumer_proof',phase='retained'},function()return contracts.consumers(selected,options.facades,read,consumer_options)end)
  local analyzed_bytes=0;for _,source in pairs(closure)do analyzed_bytes=analyzed_bytes+#source end
  local result=finish(selected,dependencies,why,removed_exports,{proofs=verifier.proofs,analyzed_closure_bytes=analyzed_bytes,analyzed_closure_modules=#sorted_keys(closure)})
  result.line_maps=line_maps
  return result
end
return M
