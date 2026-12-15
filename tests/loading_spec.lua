local h = require("helpers")
local chat_mod = require("agy.ui.chat")
local loading = require("agy.ui.loading")
local picker = require("agy.ui.picker")
local session_mod = require("agy.session")
local status = require("agy.ui.status")

h.run_suite("loading_spec", {
	{
		"loading_handle_and_render_states_during_loading_phase",
		function()
			local handle = loading.start("Loading sessions...", { delay_ms = 0 })
			handle:update("Almost ready...")
			handle:stop()
			handle:stop() -- 重复 stop 必须幂等不报错
			h.assert_eq(false, handle:is_visible())

			local sess = session_mod.new({ cwd = vim.uv.cwd() })
			sess.phase = "LOADING"
			sess.session_id = "s-load"
			sess.loading_session_id = "s-load"

			local ll = status.lualine(sess, 2)
			h.assert_contains("Loading", ll)
			local wb = status.winbar(sess, 2)
			h.assert_contains("Loading", wb)

			local lines = chat_mod.render_turns(sess, { spinner_idx = 2 })
			h.assert_contains("Loading session history...", table.concat(lines, "\n"))
		end,
	},
	{
		"picker_starts_and_stops_loading_on_list_load_and_error",
		function()
			local starts = 0
			local stops = 0
			local orig_start = loading.start
			loading.start = function()
				starts = starts + 1
				return {
					update = function() end,
					stop = function()
						stops = stops + 1
					end,
					is_visible = function()
						return false
					end,
				}
			end

			local orig_select = vim.ui.select
			vim.ui.select = function(items, _, cb)
				cb(items[1], 1)
			end

			local sess = session_mod.new({ cwd = vim.uv.cwd() })
			sess.list_sessions = function(_, cb)
				cb(nil, { { sessionId = "hist-1", title = "Past Chat", cwd = vim.uv.cwd() } })
			end
			sess.load_session = function(_, sid, _, _, cb)
				cb(nil, sid)
			end

			local loaded_id = nil
			picker.pick_session(sess, "load", function(sid)
				loaded_id = sid
			end)
			h.assert_eq("hist-1", loaded_id)
			h.assert_eq(2, starts, "must show loading for list_sessions and load_session")
			h.assert_eq(2, stops, "all loading handles must be stopped")

			-- 故障证伪：list_sessions 失败时也必须停止 loading，不得永久挂起
			sess.list_sessions = function(_, cb)
				cb({ code = -32001, message = "network timeout" }, nil)
			end
			local orig_notify = vim.notify
			vim.notify = function() end
			picker.pick_session(sess, "load")
			vim.notify = orig_notify
			h.assert_eq(3, starts)
			h.assert_eq(3, stops, "loading must stop even when list_sessions fails")

			vim.ui.select = orig_select
			loading.start = orig_start
		end,
	},
})
