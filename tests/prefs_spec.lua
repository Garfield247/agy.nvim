local h = require("helpers")
local config = require("agy.config")
local prefs = require("agy.prefs")
local session_mod = require("agy.session")

local mock_prefs_py = [[
import sys, json

def send(obj):
    sys.stdout.write(json.dumps(obj) + "\n")
    sys.stdout.flush()

current_model = "gemini-4-neon"
current_thought = "medium"
current_mode = "default"
calls = []

def config_snapshot():
    thoughts = [{"value": "low", "name": "Low"}, {"value": "medium", "name": "Medium"}, {"value": "high", "name": "High"}]
    if current_model == "gemini-4-hydrogen":
        thoughts.append({"value": "xhigh", "name": "Extra"})
    return [
        {
            "id": "model",
            "name": "Model",
            "currentValue": current_model,
            "options": [
                {"value": "gemini-4-neon", "name": "Gemini 4 Neon"},
                {"value": "gemini-4-hydrogen", "name": "Gemini 4 Hydrogen"},
            ],
        },
        {
            "id": "thought_level",
            "name": "Thinking Level",
            "currentValue": current_thought,
            "options": thoughts,
        },
        {
            "id": "mode",
            "name": "Mode",
            "currentValue": current_mode,
            "options": [
                {"value": "default", "name": "Default"},
                {"value": "accept-edits", "name": "Accept edits"},
            ],
        },
    ]

for line in sys.stdin:
    msg = json.loads(line)
    m = msg.get("method")
    mid = msg.get("id")
    if m == "initialize":
        send({"jsonrpc": "2.0", "id": mid, "result": {"protocolVersion": 1, "agentInfo": {"name": "Mock", "version": "0.1"}}})
    elif m == "session/new":
        # 每次新建会话服务端都从默认值起步，验证客户端是否自动按顺序恢复偏好
        current_model = "gemini-4-neon"
        current_thought = "medium"
        current_mode = "default"
        send({"jsonrpc": "2.0", "id": mid, "result": {"sessionId": "s-new", "configOptions": config_snapshot()}})
    elif m == "session/set_config_option":
        cid = msg["params"]["configId"]
        val = msg["params"]["value"]
        calls.append(cid + "=" + val)
        if cid == "model":
            current_model = val
        elif cid == "thought_level":
            current_thought = val
        elif cid == "mode":
            current_mode = val
        send({"jsonrpc": "2.0", "id": mid, "result": {"configOptions": config_snapshot()}})
    elif m == "session/close":
        send({"jsonrpc": "2.0", "id": mid, "result": {}})
]]

h.run_suite("prefs_spec", {
	{
		"save_load_effective_and_corrupted_json_fallback",
		function()
			local path = vim.fn.tempname() .. "/agy/prefs.json"
			h.assert_true(prefs.set("model", "gemini-4-hydrogen", path))
			h.assert_true(prefs.set("thought_level", "xhigh", path))
			-- 非白名单字段不得落盘
			h.assert_eq(false, prefs.set("unknown_key", "bad", path))

			local loaded = prefs.load(path)
			h.assert_eq({ model = "gemini-4-hydrogen", thought_level = "xhigh" }, loaded)

			local eff = prefs.effective({
				preferences = {
					persist = true,
					defaults = { model = "gemini-4-neon", mode = "plan" },
				},
			}, path)
			h.assert_eq("gemini-4-hydrogen", eff.model)
			h.assert_eq("xhigh", eff.thought_level)
			h.assert_eq("plan", eff.mode)

			local eff_no_persist = prefs.effective({
				preferences = {
					persist = false,
					defaults = { model = "gemini-4-neon", mode = "plan" },
				},
			}, path)
			h.assert_eq({ model = "gemini-4-neon", mode = "plan" }, eff_no_persist)

			-- 故障证伪：损坏 JSON 不得抛错
			local f = assert(io.open(path, "wb"))
			f:write("{bad json")
			f:close()
			h.assert_eq({}, prefs.load(path))

			vim.fn.delete(vim.fs.dirname(vim.fs.dirname(path)), "rf")
		end,
	},
	{
		"session_persists_choices_and_restores_model_before_thought_on_new_session",
		function()
			local path = vim.fn.tempname() .. "/agy/prefs.json"
			config.setup({
				ui = { auto_warmup = false },
				usage = { auto_refresh = false },
				history = { persist = false },
				preferences = { persist = true },
			})

			-- 第一个会话：用户切换模型、思考挡位与模式
			local sess1 = session_mod.new({
				cwd = vim.uv.cwd(),
				prefs_path = path,
				override_transport_opts = { cmd = "python3", args = { "-u", "-c", mock_prefs_py } },
			})
			local sid1
			sess1:new_session(nil, function(_, id)
				sid1 = id
			end)
			h.wait_until(function()
				return sid1 ~= nil
			end, 3000)

			local done1, done2, done3 = false, false, false
			sess1:set_config_option("model", "gemini-4-hydrogen", function()
				done1 = true
			end)
			h.wait_until(function()
				return done1
			end, 2000)
			sess1:set_config_option("thought_level", "xhigh", function()
				done2 = true
			end)
			h.wait_until(function()
				return done2
			end, 2000)
			sess1:set_config_option("mode", "accept-edits", function()
				done3 = true
			end)
			h.wait_until(function()
				return done3
			end, 2000)
			sess1:shutdown()

			h.assert_eq({
				model = "gemini-4-hydrogen",
				thought_level = "xhigh",
				mode = "accept-edits",
			}, prefs.load(path))

			-- 第二个新会话（模拟重启 Neovim）：必须先恢复 gemini-4-hydrogen 再恢复 xhigh 与 accept-edits
			local sess2 = session_mod.new({
				cwd = vim.uv.cwd(),
				prefs_path = path,
				override_transport_opts = { cmd = "python3", args = { "-u", "-c", mock_prefs_py } },
			})
			local sid2
			sess2:new_session(nil, function(_, id)
				sid2 = id
			end)
			h.wait_until(function()
				return sid2 ~= nil
			end, 3000)

			h.assert_eq("gemini-4-hydrogen", sess2.config_options.model.currentValue)
			h.assert_eq("xhigh", sess2.config_options.thought_level.currentValue)
			h.assert_eq("accept-edits", sess2.config_options.mode.currentValue)
			sess2:shutdown()

			-- 故障证伪：当持久化了已失效的 model ID 时，new_session 必须安全跳过而不报错中断
			prefs.save({ model = "deprecated-model-999", thought_level = "high", mode = "accept-edits" }, path)
			local sess3 = session_mod.new({
				cwd = vim.uv.cwd(),
				prefs_path = path,
				override_transport_opts = { cmd = "python3", args = { "-u", "-c", mock_prefs_py } },
			})
			local sid3, err3
			sess3:new_session(nil, function(e, id)
				err3, sid3 = e, id
			end)
			h.wait_until(function()
				return sid3 ~= nil or err3 ~= nil
			end, 3000)
			h.assert_eq(nil, err3)
			h.assert_eq("gemini-4-neon", sess3.config_options.model.currentValue)
			h.assert_eq("high", sess3.config_options.thought_level.currentValue)
			h.assert_eq("accept-edits", sess3.config_options.mode.currentValue)
			sess3:shutdown()

			vim.fn.delete(vim.fs.dirname(vim.fs.dirname(path)), "rf")
			config.setup({})
		end,
	},
})
