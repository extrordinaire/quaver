-- Second entry, started by a native binary in modman (build.zig): nothing
-- in the CLI's graph requires it, so it needs a keep rule.
local node = require("app.node")
return node.serve
