local h = require("helpers")
local chat_mod = require("agy.ui.chat")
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

			local wb = status.winbar(sess)
			h.assert_contains("Debug Race", wb)
			h.assert_contains("17.5k/1.0M", wb)
		end,
	},
	{
		"chat_render_toggle_and_destroyed_buffer_safety",
		function()
			local sess = session_mod.new({ cwd = vim.uv.cwd() })
			sess.turns = {
				{ role = "user", text = "Explain", thought = "", tools = {}, tool_index = {}, plan = {} },
				{
					role = "assistant",
					text = "Here is why.",
					thought = "Checking callers",
					tools = { { id = "t1", title = "Read rpc.lua", status = "completed", summary = "rpc.lua" } },
					tool_index = { t1 = 1 },
					plan = { { content = "Step A", status = "completed" } },
					stop_reason = "end_turn",
				},
			}

			local lines = chat_mod.render_turns(sess, true)
			local joined = table.concat(lines, "\n")
			h.assert_contains("## You", joined)
			h.assert_contains("> **[Thinking]**", joined)
			h.assert_contains("- [x] Step A", joined)
			h.assert_contains("**Read rpc.lua** (completed)", joined)
			h.assert_contains("Here is why.", joined)

			local ui = chat_mod.new(sess)
			ui:open(true)
			h.assert_true(ui:is_open(), "chat window should be open")
			h.assert_true(vim.api.nvim_buf_is_valid(ui.chat_buf), "chat_buf valid")

			-- 故障证伪用例：用户外部强杀 Buffer 后触发异步刷新不能抛错崩溃
			vim.api.nvim_buf_delete(ui.chat_buf, { force = true })
			ui:flush_render()
			ui:close()
			h.assert_true(not ui:is_open(), "chat window should be closed")
		end,
	},
})
