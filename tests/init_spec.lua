local h = require("helpers")

h.run_suite("init_spec", {
	{
		"plugin_commands_registered_and_idle_status_empty",
		function()
			vim.cmd("runtime plugin/agy.lua")
			local cmds = vim.api.nvim_get_commands({})
			local expected = {
				"AgyToggle",
				"AgyLayout",
				"AgyOpen",
				"AgyClose",
				"AgySend",
				"AgyDiag",
				"AgySessions",
				"AgyNew",
				"AgyFork",
				"AgyModel",
				"AgyMode",
				"AgyEffort",
				"AgyCancel",
				"AgyLog",
			}
			for _, name in ipairs(expected) do
				h.assert_true(cmds[name] ~= nil, "missing command: " .. name)
			end

			local agy = require("agy")
			agy.setup({ ui = { auto_warmup = false } })
			h.assert_eq("", agy.status())

			-- 验证开关与日志命令在无活跃进程时均可安全执行不抛错
			agy.toggle()
			agy.close()
			vim.cmd("AgyLog")
			vim.cmd("close")
			agy.setup({})
		end,
	},
})
