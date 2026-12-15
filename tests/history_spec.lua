local h = require("helpers")
local history = require("agy.history")

h.run_suite("history_spec", {
	{
		"push_dedups_caps_and_persists_safely",
		function()
			local path = vim.fn.tempname() .. "/agy/history.json"
			local items = {}
			history.push(items, "  first  ", 3)
			history.push(items, "second", 3)
			history.push(items, "first", 3)
			h.assert_eq({ "second", "first" }, items)

			history.push(items, "third", 3)
			history.push(items, "fourth", 3)
			h.assert_eq({ "first", "third", "fourth" }, items)

			h.assert_true(history.save(items, path))
			local loaded = history.load(3, path)
			h.assert_eq({ "first", "third", "fourth" }, loaded)

			-- 故障证伪：损坏 JSON 文件不得抛错崩溃，应安全回退为空数组
			local f = assert(io.open(path, "wb"))
			f:write("{corrupted json")
			f:close()
			h.assert_eq({}, history.load(3, path))

			vim.fn.delete(vim.fs.dirname(vim.fs.dirname(path)), "rf")
		end,
	},
})
