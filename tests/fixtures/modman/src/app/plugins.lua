local M = {}

function M.notes(command)
	local notes = {}
	--quaver:keep app.plugin.*
	local ok, plugin = pcall(require, "app.plugin." .. command)
	if ok then
		notes[#notes + 1] = plugin.note
	end
	return notes
end

return M
