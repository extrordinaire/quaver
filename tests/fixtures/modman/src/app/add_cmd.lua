local M = {}

local function check(argv)
	if argv[2] == "--crash" then
		local nothing = nil
		return nothing.forced_crash
	end
	return true
end

function M.run(argv, session)
	check(argv)
	return "added " .. tostring(argv[2]) .. " via " .. session.kind
end

return M
