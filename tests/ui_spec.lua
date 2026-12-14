local h = require("helpers")
local chat_mod = require("agy.ui.chat")
local config = require("agy.config")
local highlights = require("agy.ui.highlights")
local select_ui = require("agy.ui.select")
local session_mod = require("agy.session")
local status = require("agy.ui.status")

h.run_suite("ui_spec", {
	{
		"status_formatting_and_lualine_idle_silence",
		function()
			local sess = session_mod.new({ cwd = vim.uv.cwd() })
			h.assert_eq("", status.lualine(sess))

			sess.phase = "READY"
			sess.session_id = "s-1"
			sess.title = "Debug Race"
			sess.usage = { used = 17524, size = 1048576 }
			sess.config_options = {
				model = { currentValue = "gemini-4-neon", options = { { value = "gemini-4-neon", name = "Gemini 4 Neon" } } },
				mode = { currentValue = "plan", options = { { value = "plan", name = "Plan" } } },
			}

			local lualine_txt = status.lualine(sess)
			h.assert_contains("Gemini 4 Neon", lualine_txt)
			h.assert_contains("Plan", lualine_txt)
			h.assert_contains("17.5k", lualine_txt)

			local wb = status.winbar(sess, 2)
			h.assert_contains("Debug Race", wb)
			h.assert_contains("17.5k/1.0M", wb)
			h.assert_contains("AgyWinbarBadgeReady", wb)
		end,
	},
	{
		"chat_render_thoughts_folding_extmarks_and_focus_restore",
		function()
			config.setup({ ui = { auto_warmup = false } })
			highlights.setup()

			local sess = session_mod.new({ cwd = vim.uv.cwd() })
			sess.turns = {
				{ role = "user", text = "Explain", thought = "", tools = {}, tool_index = {}, plan = {} },
				{
					role = "assistant",
					text = "Here is why.",
					thought = "Line 1\nLine 2",
					tools = { { id = "t1", title = "Read rpc.lua", status = "completed", summary = "rpc.lua" } },
					tool_index = { t1 = 1 },
					plan = { { content = "Step A", status = "completed" } },
					stop_reason = "end_turn",
				},
			}

			local lines, marks = chat_mod.render_turns(sess, { show_thoughts = true, collapse_thoughts = false })
			local joined = table.concat(lines, "\n")
			h.assert_contains("You", joined)
			h.assert_contains("▾ [Thinking]", joined)
			h.assert_contains("│ Line 1", joined)
			h.assert_contains("✓ Step A", joined)
			h.assert_contains("✓ Read rpc.lua (completed)", joined)
			h.assert_contains("Here is why.", joined)
			h.assert_true(#marks >= 5, "extmark highlight entries must be produced")

			-- 测试折叠思考链
			local collapsed_lines = chat_mod.render_turns(sess, { show_thoughts = true, collapse_thoughts = true })
			local collapsed_txt = table.concat(collapsed_lines, "\n")
			h.assert_contains("▸ Thinking (2 line(s)", collapsed_txt)

			local origin_win = vim.api.nvim_get_current_win()
			local ui = chat_mod.new(sess)
			ui:open(true)
			h.assert_true(ui:is_open(), "chat window should be open")
			h.assert_true(vim.api.nvim_buf_is_valid(ui.chat_buf), "chat_buf valid")

			-- 外部插件隔离断言：必须禁用 blink.cmp/snacks/cursorword/autopairs 与 statuscolumn
			h.assert_eq(false, vim.b[ui.input_buf].completion, "blink.cmp must be disabled in input_buf")
			h.assert_eq(false, vim.b[ui.input_buf].snacks_indent, "snacks_indent disabled")
			h.assert_eq(false, vim.b[ui.input_buf].snacks_words, "snacks_words disabled")
			h.assert_eq(false, vim.b[ui.input_buf].autopairs_enabled, "autopairs disabled")
			h.assert_eq("agy_prompt", vim.bo[ui.input_buf].filetype)
			h.assert_eq("", vim.wo[ui.input_win].statuscolumn)

			-- 测试输入历史导航与自适应高度
			ui.prompt_history = { "first question", "second\nmultiline\nquestion\nline4" }
			ui:navigate_history(-1)
			local buf_lines = vim.api.nvim_buf_get_lines(ui.input_buf, 0, -1, false)
			h.assert_eq(4, #buf_lines)
			h.assert_eq(5, vim.api.nvim_win_get_height(ui.input_win))

			ui:navigate_history(-1)
			h.assert_eq({ "first question" }, vim.api.nvim_buf_get_lines(ui.input_buf, 0, -1, false))

			-- 单窗口关闭联动断言：手动关闭 chat_win 时伴生 input_win 必须同步退出
			local iwin = ui.input_win
			vim.api.nvim_win_close(ui.chat_win, true)
			h.wait_until(function()
				return not vim.api.nvim_win_is_valid(iwin)
			end, 1000)
			h.assert_true(not ui:is_open(), "paired window must close automatically")
			h.assert_eq(origin_win, vim.api.nvim_get_current_win(), "focus must return to original window on close")

			-- 故障证伪用例：用户外部强杀 Buffer 后触发异步刷新不能抛错崩溃
			ui:open(true)
			vim.api.nvim_buf_delete(ui.chat_buf, { force = true })
			ui:flush_render()
			ui:close()
			h.assert_true(not ui:is_open(), "chat window should be closed")
			h.assert_eq(origin_win, vim.api.nvim_get_current_win(), "focus must return to original window on close")
			config.setup({})
		end,
	},
	{
		"select_ui_handles_empty_and_headless_fallback",
		function()
			local empty_called = false
			select_ui.open({}, { prompt = "Empty" }, function(item, idx)
				empty_called = true
				h.assert_eq(nil, item)
				h.assert_eq(nil, idx)
			end)
			h.assert_true(empty_called, "empty list must immediately callback nil")

			local orig_select = vim.ui.select
			local picked_item = nil
			vim.ui.select = function(items, _, cb)
				cb(items[2], 2)
			end
			select_ui.open({ "a", "b" }, { prompt = "Model" }, function(item, idx)
				picked_item = { item, idx }
			end)
			vim.ui.select = orig_select
			h.assert_eq({ "b", 2 }, picked_item)
		end,
	},
})
