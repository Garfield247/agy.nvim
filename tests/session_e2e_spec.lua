local h = require("helpers")
local config = require("agy.config")
local session_mod = require("agy.session")

local mock_stream_py = [[
import sys, json

def send(obj):
    sys.stdout.write(json.dumps(obj) + "\n")
    sys.stdout.flush()

for line in sys.stdin:
    msg = json.loads(line)
    m = msg.get("method")
    mid = msg.get("id")
    if m == "initialize":
        send({"jsonrpc": "2.0", "id": mid, "result": {
            "protocolVersion": 1,
            "agentCapabilities": {"loadSession": True},
            "agentInfo": {"name": "Mock ACP", "version": "0.1"}
        }})
    elif m == "session/new":
        send({"jsonrpc": "2.0", "id": mid, "result": {
            "sessionId": "mock-sess-1",
            "configOptions": [
                {"id": "model", "name": "Model", "currentValue": "gemini-4-neon", "options": [{"value": "gemini-4-neon", "name": "Gemini 4 Neon"}]},
                {"id": "thought_level", "name": "Thinking Level", "currentValue": "high", "options": [{"value": "low", "name": "Low"}, {"value": "high", "name": "High"}]},
                {"id": "mode", "name": "Mode", "currentValue": "default", "options": [{"value": "default", "name": "Default"}]}
            ]
        }})
    elif m == "session/prompt":
        sid = msg["params"]["sessionId"]
        send({"jsonrpc": "2.0", "method": "session/update", "params": {
            "sessionId": sid, "update": {"sessionUpdate": "agent_thought_chunk", "content": {"type": "text", "text": "thinking..."}}
        }})
        send({"jsonrpc": "2.0", "method": "session/update", "params": {
            "sessionId": sid, "update": {"sessionUpdate": "tool_call", "toolCallId": "tc1", "title": "Read main.lua", "kind": "read", "status": "in_progress"}
        }})
        send({"jsonrpc": "2.0", "id": "perm-1", "method": "session/request_permission", "params": {
            "sessionId": sid,
            "toolCall": {"toolCallId": "tc1", "title": "Edit main.lua", "kind": "edit"},
            "options": [{"optionId": "allow-once", "name": "Allow once", "kind": "allow_once"}]
        }})
        perm_resp = json.loads(sys.stdin.readline())
        assert perm_resp["result"]["outcome"]["optionId"] == "allow-once"
        send({"jsonrpc": "2.0", "method": "session/update", "params": {
            "sessionId": sid, "update": {"sessionUpdate": "tool_call_update", "toolCallId": "tc1", "status": "completed"}
        }})
        send({"jsonrpc": "2.0", "method": "session/update", "params": {
            "sessionId": sid, "update": {"sessionUpdate": "agent_message_chunk", "content": {"type": "text", "text": "Done!"}}
        }})
        send({"jsonrpc": "2.0", "method": "session/update", "params": {
            "sessionId": sid, "update": {"sessionUpdate": "usage_update", "used": 1234, "size": 100000}
        }})
        send({"jsonrpc": "2.0", "id": mid, "result": {"stopReason": "end_turn"}})
    elif m == "session/load":
        sid = msg["params"]["sessionId"]
        send({"jsonrpc": "2.0", "method": "session/update", "params": {
            "sessionId": sid, "update": {"sessionUpdate": "user_message_chunk", "content": {"type": "text", "text": "Old question"}}
        }})
        send({"jsonrpc": "2.0", "method": "session/update", "params": {
            "sessionId": sid, "update": {"sessionUpdate": "agent_message_chunk", "content": {"type": "text", "text": "Old answer"}}
        }})
        send({"jsonrpc": "2.0", "id": mid, "result": {
            "sessionId": sid,
            "configOptions": []
        }})
    elif m == "session/fork":
        send({"jsonrpc": "2.0", "id": mid, "result": {
            "sessionId": "fork-sess-2",
            "configOptions": []
        }})
    elif m == "session/resume":
        send({"jsonrpc": "2.0", "id": mid, "result": {
            "sessionId": msg["params"]["sessionId"],
            "configOptions": []
        }})
    elif m == "session/close":
        send({"jsonrpc": "2.0", "id": mid, "result": {}})
]]

local mock_cancel_crash_py = [[
import sys, json

def send(obj):
    sys.stdout.write(json.dumps(obj) + "\n")
    sys.stdout.flush()

pending_prompt_id = None
for line in sys.stdin:
    msg = json.loads(line)
    m = msg.get("method")
    mid = msg.get("id")
    if m == "initialize":
        send({"jsonrpc": "2.0", "id": mid, "result": {"protocolVersion": 1, "agentInfo": {"name": "MockCancel", "version": "0.1"}}})
    elif m == "session/new":
        send({"jsonrpc": "2.0", "id": mid, "result": {"sessionId": "cancel-sess-1", "configOptions": []}})
    elif m == "session/prompt":
        txt = msg["params"]["prompt"][0].get("text", "")
        if txt == "hang_and_cancel":
            pending_prompt_id = mid
            sid = msg["params"]["sessionId"]
            send({"jsonrpc": "2.0", "id": "perm-hang", "method": "session/request_permission", "params": {
                "sessionId": sid,
                "toolCall": {"toolCallId": "tc-hang", "title": "Risky op", "kind": "execute"},
                "options": [{"optionId": "allow-once", "name": "Allow once", "kind": "allow_once"}]
            }})
        elif txt == "steer_crash":
            send({"jsonrpc": "2.0", "method": "session/update", "params": {
                "sessionId": msg["params"]["sessionId"],
                "update": {
                    "sessionUpdate": "tool_call",
                    "toolCallId": "ask-crash",
                    "name": "ask_question",
                    "status": "in_progress",
                    "rawInput": {"questions": [{"question": "Q?", "options": ["A", "B"]}]}
                }
            }})
            sys.exit(3)
        elif txt == "steer_follow":
            send({"jsonrpc": "2.0", "id": mid, "result": {"stopReason": "end_turn"}})
    elif m == "session/cancel":
        if pending_prompt_id is not None:
            send({"jsonrpc": "2.0", "id": pending_prompt_id, "result": {"stopReason": "cancelled"}})
            pending_prompt_id = None
]]

h.run_suite("session_e2e_spec", {
	{
		"mock_fsm_streaming_tool_permission_and_usage_aggregation",
		function()
			config.setup({ ui = { auto_warmup = false }, usage = { auto_refresh = false }, history = { persist = false }, preferences = { persist = false } })
			local phases = {}
			local sess = session_mod.new({
				cwd = vim.uv.cwd(),
				override_transport_opts = {
					cmd = "python3",
					args = { "-u", "-c", mock_stream_py },
				},
				broker_hooks = {
					prompt_permission = function(params, decide)
						decide(params.options[1])
					end,
				},
			})
			sess:subscribe(function(ev, data)
				if ev == "phase" then
					table.insert(phases, data)
				end
			end)

			local done_err, done_res
			sess:prompt("Fix bug", nil, function(e, r)
				done_err, done_res = e, r
			end)

			h.wait_until(function()
				return done_res ~= nil or done_err ~= nil
			end, 4000)

			h.assert_eq(nil, done_err)
			h.assert_eq("end_turn", done_res.stopReason)
			h.assert_eq("READY", sess.phase)
			h.assert_eq(2, #sess.turns)
			h.assert_eq("Fix bug", sess.turns[1].text)
			h.assert_eq("thinking...", sess.turns[2].thought)
			h.assert_eq("Done!", sess.turns[2].text)
			h.assert_eq("completed", sess.turns[2].tools[1].status)
			h.assert_eq(1234, sess.usage.used)
			h.assert_true(vim.tbl_contains(phases, "AWAITING_PERMISSION"), "must visit AWAITING_PERMISSION phase")

			-- 回归用例：从已绑定的 mock-sess-1 切换到历史会话 old-sess-9 时必须接纳其回放历史
			local load_err, loaded_sid
			sess:load_session("old-sess-9", vim.uv.cwd(), "History Title", function(e, id)
				load_err, loaded_sid = e, id
			end)
			h.wait_until(function()
				return loaded_sid ~= nil or load_err ~= nil
			end, 3000)
			h.assert_eq(nil, load_err)
			h.assert_eq("old-sess-9", loaded_sid)
			h.assert_eq(2, #sess.turns, "replayed history turns must not be dropped")
			h.assert_eq("Old question", sess.turns[1].text)
			h.assert_eq("Old answer", sess.turns[2].text)
			h.assert_eq("end_turn", sess.turns[2].stop_reason)

			-- 已有对话轮次时，sync_cwd 必须拒绝切换防止污染活跃上下文
			h.assert_eq(false, sess:sync_cwd("/tmp"))

			-- 测试 fork / resume / restart
			local fork_err, fork_sid
			sess:fork_session(nil, nil, function(e, id)
				fork_err, fork_sid = e, id
			end)
			h.wait_until(function()
				return fork_sid ~= nil or fork_err ~= nil
			end, 3000)
			h.assert_eq(nil, fork_err)
			h.assert_eq("fork-sess-2", fork_sid)

			local res_err, res_sid
			sess:resume_session("resumed-77", vim.uv.cwd(), "Resumed", function(e, id)
				res_err, res_sid = e, id
			end)
			h.wait_until(function()
				return res_sid ~= nil or res_err ~= nil
			end, 3000)
			h.assert_eq(nil, res_err)
			h.assert_eq("resumed-77", res_sid)

			local restart_err, restart_sid
			sess:restart(vim.uv.cwd(), function(e, id)
				restart_err, restart_sid = e, id
			end)
			h.wait_until(function()
				return restart_sid ~= nil or restart_err ~= nil
			end, 3000)
			h.assert_eq(nil, restart_err)
			h.assert_eq("mock-sess-1", restart_sid)
			h.assert_eq(0, #sess.turns)
			h.assert_eq(true, sess:sync_cwd("/tmp"))

			sess:shutdown()
			h.assert_eq("IDLE", sess.phase)
			config.setup({})
		end,
	},
	{
		"cancel_releases_permission_and_crash_clears_ask_then_recovers",
		function()
			config.setup({ ui = { auto_warmup = false }, usage = { auto_refresh = false }, history = { persist = false }, preferences = { persist = false } })
			local sess = session_mod.new({
				cwd = vim.uv.cwd(),
				override_transport_opts = {
					cmd = "python3",
					args = { "-u", "-c", mock_cancel_crash_py },
				},
				broker_hooks = {
					-- 故意保持挂起，检验 session:cancel 是否正确释放
					prompt_permission = function() end,
				},
			})

			local p_err, p_res
			sess:prompt("hang_and_cancel", nil, function(e, r)
				p_err, p_res = e, r
			end)
			h.wait_until(function()
				return sess.phase == "AWAITING_PERMISSION"
			end, 3000)

			sess:cancel()
			h.wait_until(function()
				return p_res ~= nil or p_err ~= nil
			end, 3000)
			h.assert_eq(nil, p_err)
			h.assert_eq("cancelled", p_res.stopReason)
			h.assert_eq("READY", sess.phase)
			h.assert_eq(0, sess.broker:pending_permission_count())

			-- 触发子进程带挂起 ask_question 崩溃，必须清除 pending_ask_question 并进入 DEAD，随后可重启恢复
			local crash_err
			sess.loading_session_id = "stale-loading"
			sess:prompt("steer_crash", nil, function(e)
				crash_err = e
			end)
			h.wait_until(function()
				return sess.phase == "DEAD" and crash_err ~= nil
			end, 3000)
			h.assert_eq(nil, sess.pending_ask_question, "crash must clear pending_ask_question")
			h.assert_eq(nil, sess.loading_session_id, "crash must clear loading_session_id")

			local rec_err, rec_sid
			sess:restart(vim.uv.cwd(), function(e, id)
				rec_err, rec_sid = e, id
			end)
			h.wait_until(function()
				return rec_sid ~= nil or rec_err ~= nil
			end, 3000)
			h.assert_eq(nil, rec_err)
			h.assert_eq("READY", sess.phase)

			sess:shutdown()
			config.setup({})
		end,
	},
	{
		"real_agy_acp_handshake_new_config_list_and_close",
		function()
			if vim.fn.executable("agy") ~= 1 then
				io.write("[SKIP] real_agy_acp: agy binary not in PATH\n")
				return
			end
			config.setup({ ui = { auto_warmup = false }, usage = { auto_refresh = false }, history = { persist = false }, preferences = { persist = false } })

			local sess = session_mod.new({
				cwd = "/Users/garfield/.config/nvim",
			})

			local new_err, sid
			sess:new_session("/Users/garfield/.config/nvim", function(e, id)
				new_err, sid = e, id
			end)
			h.wait_until(function()
				return sid ~= nil or new_err ~= nil
			end, 8000)

			h.assert_eq(nil, new_err, "real agy acp session/new should succeed")
			h.assert_true(type(sid) == "string" and #sid > 10, "valid sessionId expected")
			h.wait_until(function()
				return sess.config_options.model ~= nil and sess.config_options.mode ~= nil
			end, 3000)
			h.assert_true(sess.config_options.model ~= nil, "model configOption populated")
			h.assert_true(sess.config_options.mode ~= nil, "mode configOption populated")

			-- 测试动态切换思考挡位
			local cfg_err, cfg_opts
			sess:set_config_option("thought_level", "low", function(e, opts)
				cfg_err, cfg_opts = e, opts
			end)
			h.wait_until(function()
				return cfg_opts ~= nil or cfg_err ~= nil
			end, 5000)
			h.assert_eq(nil, cfg_err)
			h.assert_eq("low", sess.config_options.thought_level.currentValue)

			-- 测试 session/list
			local list_err, sessions
			sess:list_sessions(function(e, list)
				list_err, sessions = e, list
			end)
			h.wait_until(function()
				return sessions ~= nil or list_err ~= nil
			end, 5000)
			h.assert_eq(nil, list_err)
			h.assert_true(type(sessions) == "table" and #sessions > 0, "session/list should return saved sessions")

			-- 测试 session/fork（零 token 创建分叉会话）
			local fork_err, fork_sid
			sess:fork_session(sid, "/Users/garfield/.config/nvim", function(e, id)
				fork_err, fork_sid = e, id
			end)
			h.wait_until(function()
				return fork_sid ~= nil or fork_err ~= nil
			end, 6000)
			h.assert_eq(nil, fork_err, "real agy acp session/fork should succeed")
			h.assert_true(type(fork_sid) == "string" and fork_sid ~= sid, "fork must create new sessionId")

			-- 测试 session/close 与进程回收
			local close_done = false
			sess:close_session(function()
				close_done = true
			end)
			h.wait_until(function()
				return close_done
			end, 5000)
			sess:shutdown()
			config.setup({})
		end,
	},
})
