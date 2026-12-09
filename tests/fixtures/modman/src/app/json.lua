local M = {}

function M.encode(value)
	return '"' .. tostring(value) .. '"'
end

return M
