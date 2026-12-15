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
    elif m == "session/close":
        send({"jsonrpc": "2.0", "id": mid, "result": {}})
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

			sess:shutdown()
			h.assert_eq("IDLE", sess.phase)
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
