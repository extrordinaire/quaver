-- Closure build of the fixture: shake unreachable modules, keep line maps.
return {
	entry = "main",
	mode = "closure",
	roots = { "tests/fixtures/modman/src" },
	minify = { level = "safe" },
	maps = true,
	report = true,
	keep = {
		{ pattern = "node", reason = "second entry started by a native binary" },
		{ from = "app.cli", pattern = "app.*_cmd", reason = "commands are loaded by name" },
	},
	externals = { "app_native" },
}
