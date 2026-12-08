-- Stable, data-only Lua reports. A proof record is evidence from this verifier,
-- not a security attestation. Callers provide the content hash implementation.
local M={}
local function encode(value)
 local kind=type(value)
 if kind=='string' then return string.format('%q',value) end
 if kind=='boolean' or kind=='number' then return tostring(value) end
 assert(kind=='table','report values must be plain data')
 local keys={};for key in pairs(value) do keys[#keys+1]=key end
 table.sort(keys,function(a,b)if type(a)==type(b) then return a<b end;return type(a)<type(b) end)
 local out={'{'}
 for _,key in ipairs(keys) do out[#out+1]='['..encode(key)..']='..encode(value[key])..',' end
 out[#out+1]='}';return table.concat(out)
end
M.encode=encode
function M.render(result,options,inputs,hash)
 options=options or {};local digests,outputs={},{}
 if hash then
  for id,source in pairs(inputs or {}) do digests[id]=hash(source) end
  for id,source in pairs(result.modules) do outputs[id]=hash(source) end
 end
 local profiles={}
 for id,profile in pairs(options.facades or {}) do
  local exports={};for _,name in ipairs(profile.exports or {}) do exports[#exports+1]=name end;table.sort(exports);profiles[id]=exports
 end
 return 'return '..encode({schema_version=1,compiler_version=require('quaver.version'),mode=result.report.mode,
  entry=result.entry,source_hashes=digests,output_hashes=outputs,hash_algorithm=hash and 'blake3' or 'not_recorded',
  minification=result.report.minification or {requested='none',applied='none'},before_minify_bytes=result.report.before_minify_bytes or result.report.output_bytes,
  input_bytes=result.report.input_bytes,analyzed_closure_bytes=result.report.analyzed_closure_bytes,analyzed_closure_modules=result.report.analyzed_closure_modules,output_bytes=result.report.output_bytes,
  bundle_stats=result.report.bundle_stats or {},
  stages=result.report.stages or {},decisions=result.report.decisions or {},module_stats=result.report.module_stats or {},
  profiles=profiles,boundaries=options.boundaries or {},proofs=result.report.proofs,
  retained=result.report.retained,removed=result.report.removed,preserved=result.report.preserved or false,
  removed_stats=result.report.removed_stats or {},dynamic_sites=result.report.dynamic_sites or {},
  optional_dependencies=result.report.optional_dependencies or {},roots=result.report.roots or {},introspection=result.report.introspection or {},
  target=result.report.target or 'unspecified'})..'\n'
end
local function percent(before,after)
 if before==0 then return '0%' end
 return string.format('%+.1f%%',(after-before)*100/before)
end
--- Human-readable report: what was kept or dropped and why, every dynamic
--- loading site and its coverage, optional dependencies, and sizes.
---@param extra? {lines?:string[], bundle_bytes?:integer, selected?:table<string,string>, map?:string}
function M.text(result,extra)
 extra=extra or {};local r=result.report;local out={}
 for _,line in ipairs(extra.lines or {}) do out[#out+1]=line end
 local function add(line) out[#out+1]=line end
 local stats=r.module_stats or {};local removed_stats=r.removed_stats or {}
 local kept_source,removed_source=0,0
 for _,id in ipairs(r.retained) do kept_source=kept_source+((stats[id] and stats[id].source_bytes) or 0) end
 for _,id in ipairs(r.removed) do removed_source=removed_source+((removed_stats[id] and removed_stats[id].source_bytes) or 0) end
 add('')
 add('sizes:')
 add('  inventory: '..(#r.retained+#r.removed)..' modules, '..(r.input_bytes or 0)..' bytes')
 add('  kept: '..#r.retained..' modules, '..kept_source..' source bytes -> '..(r.output_bytes or 0)..' output bytes ('..percent(kept_source,r.output_bytes or 0)..')')
 add('  dropped: '..#r.removed..' modules, '..removed_source..' source bytes')
 if extra.bundle_bytes then add('  bundle: '..extra.bundle_bytes..' bytes') end
 add('  total: '..(r.input_bytes or 0)..' -> '..(extra.bundle_bytes or r.output_bytes or 0)..' bytes ('..percent(r.input_bytes or 0,extra.bundle_bytes or r.output_bytes or 0)..')')
 if extra.map then add('  line map: '..extra.map) end
 add('')
 add('roots:')
 for _,root in ipairs(r.roots or {}) do add('  '..root.module..' ('..root.reason..')') end
 local sites=r.dynamic_sites or {}
 local counts={}
 for _,site in ipairs(sites) do counts[site.status]=(counts[site.status] or 0)+1 end
 local summary={}
 for _,status in ipairs({'covered','uncovered','preserved','rejected'}) do if counts[status] then summary[#summary+1]=counts[status]..' '..status end end
 add('')
 add('dynamic loading: '..(#sites==0 and 'none found' or table.concat(summary,', ')))
 for _,site in ipairs(sites) do
  add('  '..site.path..':'..site.line..': '..site.kind..' '..site.text..' ['..site.status..']'
   ..(site.covered_by and ' covered by '..site.covered_by or '')..(site.hint and ' (suggested keep: '..site.hint..')' or ''))
 end
 local introspection=r.introspection or {}
 if #introspection>0 then
  add('')
  add('introspection (cannot load modules; accepted by the closure mode, rejected by Strict):')
  for _,record in ipairs(introspection) do add('  '..record.path..':'..record.line..': '..record.name) end
 end
 local optional=r.optional_dependencies or {}
 if #optional>0 then
  add('')
  add('optional dependencies (pcall(require)):')
  for _,dep in ipairs(optional) do add('  '..dep.dependency..' from '..tostring(dep.module)..(dep.line and ':'..dep.line or '')..' ['..dep.status..']') end
 end
 local reasons={};for _,decision in ipairs(r.decisions or {}) do if decision.action~='remove_export' then reasons[decision.module]=decision.reason end end
 add('')
 for _,id in ipairs(r.retained) do
  local stat=stats[id] or {}
  add('keep '..id..' -- '..(reasons[id] or 'retained')..'; '..(stat.source_bytes or '?')..' -> '..(stat.output_bytes or '?')..' bytes')
  if extra.selected and extra.selected[id] then add('select '..id..' <- '..extra.selected[id]) end
 end
 for _,id in ipairs(r.removed) do
  add('drop '..id..' -- '..(reasons[id] or 'unreachable')..'; '..((removed_stats[id] and removed_stats[id].source_bytes) or '?')..' bytes')
 end
 for _,id in ipairs(r.retained) do for _,field in ipairs((r.removed_exports or {})[id] or {}) do add('drop export '..id..'.'..field) end end
 return table.concat(out,'\n')..'\n'
end
function M.failure(err)
 return 'return '..encode({schema_version=1,status='failed',created_at_utc=os.date('!%Y-%m-%dT%H:%M:%SZ'),diagnostic={code=err.code,message=err.message,
  stage=err.stage,module=err.module,region=err.region,path=err.path,line=err.line,column=err.column,suggestion=err.suggestion},
  partial_report=err.partial_report or {},trace=err.trace or {},completed_scopes=err.completed_scopes or {}})..'\n'
end
return M
