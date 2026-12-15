local h = require("helpers")
local ask_ui = require("agy.ui.ask_question")
local session_mod = require("agy.session")

h.run_suite("ask_question_spec", {
	{
		"format_answers_single_multi_custom_and_multi_question",
		function()
			local q1 = {
				{
					question = "Pick mode",
					is_multi_select = false,
					options = { "Fast", "Accurate" },
				},
			}
			local p1, d1 = ask_ui.format_answers(q1, { { selected_indices = { 2 }, custom_texts = {} } })
			h.assert_eq("2. Accurate", p1)
			h.assert_eq("2. Accurate", d1)

			local q2 = {
				{
					question = "Select targets",
					is_multi_select = true,
					options = { "API", "UI", "Tests" },
				},
			}
			local p2 = ask_ui.format_answers(q2, {
				{ selected_indices = { 3, 1 }, custom_texts = { "Docs" } },
			})
			h.assert_eq("1. API; 3. Tests; Docs", p2)

			local q_multi = {
				{ question = "Scope", is_multi_select = false, options = { "Core", "All" } },
				{ question = "Style", is_multi_select = false, options = { "Minimal" } },
			}
			local p3 = ask_ui.format_answers(q_multi, {
				{ selected_indices = { 1 }, custom_texts = {} },
				{ selected_indices = {}, custom_texts = { "Custom note" } },
			})
			h.assert_contains("Q1 (Scope): 1. Core", p3)
			h.assert_contains("Q2 (Style): Custom note", p3)
		end,
	},
	{
		"session_emits_live_ask_question_ignores_history_replay_and_clears_on_complete",
		function()
			local sess = session_mod.new({ cwd = vim.uv.cwd() })
			sess.session_id = "sess-ask"

			local asked = {}
			local resolved = {}
			sess:subscribe(function(ev, payload)
				if ev == "ask_question" then
					table.insert(asked, payload)
				elseif ev == "ask_question_resolved" then
					table.insert(resolved, payload)
				end
			end)

			-- 1. 历史回放态（loading_session_id 非空）即使遇到 pending ask_question 也绝不能弹窗
			sess.loading_session_id = "sess-ask"
			sess:_handle_session_update({
				sessionId = "sess-ask",
				update = {
					sessionUpdate = "tool_call",
					toolCallId = "call-hist",
					name = "ask_question",
					status = "pending",
					rawInput = { questions = { { question = "Old?", options = { "A", "B" } } } },
				},
			})
			h.assert_eq(0, #asked, "history replay must not trigger ask_question modal")

			-- 2. 实时会话中收到 ask_question 应立即触发一次，后续同 ID 更新不重复弹窗
			sess.loading_session_id = nil
			sess:_handle_session_update({
				sessionId = "sess-ask",
				update = {
					sessionUpdate = "tool_call",
					toolCallId = "call-live-1",
					name = "ask_question",
					status = "in_progress",
					rawInput = {
						questions = {
							{ question = "Which DB?", is_multi_select = false, options = { "Postgres", "SQLite" } },
						},
					},
				},
			})
			h.assert_eq(1, #asked)
			h.assert_eq("call-live-1", asked[1].id)
			h.assert_true(sess.pending_ask_question ~= nil)

			sess:_handle_session_update({
				sessionId = "sess-ask",
				update = {
					sessionUpdate = "tool_call_update",
					toolCallId = "call-live-1",
					status = "in_progress",
				},
			})
			h.assert_eq(1, #asked, "same toolCallId must not reopen ask_question modal")

			-- 3. tool_call_update 转为 completed 后自动清理并通知关闭弹窗
			sess:_handle_session_update({
				sessionId = "sess-ask",
				update = {
					sessionUpdate = "tool_call_update",
					toolCallId = "call-live-1",
					status = "completed",
					rawOutput = { answer = "1" },
				},
			})
			h.assert_eq(nil, sess.pending_ask_question)
			h.assert_eq({ "call-live-1" }, resolved)
			h.assert_eq("completed", sess.turns[1].tools[2].status)
		end,
	},
})
