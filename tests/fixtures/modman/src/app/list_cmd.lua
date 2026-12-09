local log = require("app.log")
local M = {}

function M.run(_, session)
	return "list " .. log.encode(session.kind)
end

return M
