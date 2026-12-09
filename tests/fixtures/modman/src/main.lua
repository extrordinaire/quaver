-- Entry point shaped like modman's src/main.lua: find this file through the
-- debug library, put its directory on package.path, then run the CLI.
local source = debug.getinfo(1, "S").source:sub(2)
local src_dir = source:match("^(.*[/\\])") or "./src/"
package.path = src_dir .. "?.lua;" .. src_dir .. "?/init.lua;" .. package.path

-- Commands come from the process arguments, like modman's config module reads _G.arg.
local argv = _G.arg or {}
local log = require("app.log")
local status = log.main(argv, function(args)
	return require("app.cli").run(args)
end)
io.write("exit ", tostring(status), "\n")
