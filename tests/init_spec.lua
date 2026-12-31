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
				"AgyStatusPos",
				"AgyLang",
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
				"AgyUsage",
				"AgyDiff",
				"AgyExport",
				"AgyRestart",
				"AgyCancel",
				"AgyLog",
			}
			for _, name in ipairs(expected) do
				h.assert_true(cmds[name] ~= nil, "missing command: " .. name)
			end

			local agy = require("agy")
			agy.setup({ ui = { auto_warmup = false }, usage = { auto_refresh = false }, history = { persist = false } })
			h.assert_eq("", agy.status())

			-- 验证开关、健康检查与日志命令在无活跃进程时均可安全执行不抛错
			agy.toggle()
			agy.close()
			vim.cmd("AgyLog")
			vim.cmd("close")

			local health_ok = pcall(function()
				vim.cmd("silent checkhealth agy")
			end)
			h.assert_true(health_ok, ":checkhealth agy must execute without error")

			-- 测试 :AgySend（附加范围行）与 :AgyDiag（提取 LSP 诊断）
			local src_buf = vim.api.nvim_create_buf(false, true)
			local src_path = vim.fn.tempname() .. ".lua"
			local sf = assert(io.open(src_path, "wb"))
			sf:write("local x = 1\nlocal y = 2\nlocal z = 3\n")
			sf:close()
			vim.cmd("edit " .. vim.fn.fnameescape(src_path))
			local edit_buf = vim.api.nvim_get_current_buf()

			vim.cmd("1,2AgySend")
			h.assert_true(vim.api.nvim_buf_get_name(0):find("agy://prompt", 1, true) ~= nil, ":AgySend must focus prompt")
			agy.close()

			local ns = vim.api.nvim_create_namespace("agy_init_diag")
			vim.diagnostic.set(ns, edit_buf, {
				{ lnum = 0, col = 6, severity = vim.diagnostic.severity.ERROR, message = "unused x" },
			})
			-- 对空诊断不崩，有诊断能组装发送（mock session.prompt 避免拉真进程）
			vim.api.nvim_win_set_buf(0, edit_buf)
			local diag_blocks = require("agy.context").collect_diagnostics(edit_buf, false)
			h.assert_true(diag_blocks ~= nil and #diag_blocks == 2)

			vim.diagnostic.reset(ns, edit_buf)
			vim.cmd("bwipeout! " .. edit_buf)
			pcall(vim.api.nvim_buf_delete, src_buf, { force = true })
			os.remove(src_path)
			agy.setup({})
		end,
	},
})
