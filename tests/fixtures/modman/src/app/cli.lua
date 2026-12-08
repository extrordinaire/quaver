--- Command dispatch by computed module name: the pattern a tree-shaker
--- cannot see. The build config covers it with a keep rule.
local plugins = require("app.plugins")
local session = require("app.session_io")
local M = {}

function M.run(argv)
	local name = argv[1] or "list"
	local command = require("app." .. name .. "_cmd")
	local result = command.run(argv, session)
	for _, line in ipairs(plugins.notes(name)) do
		result = result .. "\n" .. line
	end
	print(result)
	return 0
end

return M
