--- Error capture shaped like modman.log and topaz.errors.
local M = {}

-- Optional native helpers: absent in tests, the fallback is used.
local has_native, native = pcall(require, "app_native")
-- Optional sibling module: present in the inventory, so it is kept.
local has_json, json = pcall(require, "app.json")

function M.encode(value)
	if has_json then
		return json.encode(value)
	end
	return tostring(value)
end

function M.main(argv, run)
	local ok, err = xpcall(function()
		return run(argv)
	end, debug.traceback)
	if not ok then
		io.stderr:write(err, "\n")
		return 1
	end
	return has_native and native.status or 0
end

return M
