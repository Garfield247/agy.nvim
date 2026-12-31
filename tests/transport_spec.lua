local h = require("helpers")
local config = require("agy.config")
local transport = require("agy.transport")

h.run_suite("transport_spec", {
	{
		"config_validation_rejects_invalid_cmd",
		function()
			local ok = pcall(config.setup, { cmd = "" })
			h.assert_true(not ok, "empty cmd must be rejected")
			local cfg = config.setup({ ui = { width = 0.35 } })
			h.assert_eq(0.35, cfg.ui.width)
			config.setup({})
		end,
	},
	{
		"ndjson_splitter_handles_partial_and_multi_frames",
		function()
			local lines1, p1 = transport._split_ndjson_chunk("", '{"a":1}\n{"b":')
			h.assert_eq({ '{"a":1}' }, lines1)
			h.assert_eq('{"b":', p1)

			-- 模拟跨包发送 70KB 超长 JSON 行
			local big = string.rep("x", 70000)
			local chunk2 = '"long","data":"' .. big .. '"}\r\n{"c":3}\n'
			local lines2, p2 = transport._split_ndjson_chunk(p1, chunk2)
			h.assert_eq(2, #lines2)
			h.assert_eq('{"b":"long","data":"' .. big .. '"}', lines2[1])
			h.assert_eq('{"c":3}', lines2[2])
			h.assert_eq("", p2)
		end,
	},
	{
		"spawn_echo_ndjson_and_stderr_ring_buffer",
		function()
			local received = {}
			local errors = {}
			local exited_code = nil

			local py_script = [[
import sys, json
sys.stderr.write("boot line 1\nboot line 2\n")
sys.stderr.flush()
for line in sys.stdin:
    obj = json.loads(line)
    if obj.get("mode") == "bad_json":
        sys.stdout.write("{broken json\n")
    else:
        sys.stdout.write(json.dumps({"echo": obj["payload"]}) + "\n")
    sys.stdout.flush()
]]

			local t = transport.new({
				cmd = "python3",
				args = { "-u", "-c", py_script },
				stderr_max_lines = 10,
				callbacks = {
					on_message = function(msg)
						table.insert(received, msg)
					end,
					on_error = function(err)
						table.insert(errors, err)
					end,
					on_exit = function(code)
						exited_code = code
					end,
				},
			})

			local ok, err = t:start()
			h.assert_true(ok, err)
			h.assert_true(t:is_alive(), "process should be alive")

			-- 测试超过 65KB 的真实管道收发
			local huge = string.rep("z", 70000)
			local sent_ok = t:send({ payload = huge })
			h.assert_true(sent_ok, "send huge payload")
			-- 故障证伪用例：服务端输出坏 JSON 时必须显式回调 on_error，不得静默吞掉
			t:send({ mode = "bad_json" })

			h.wait_until(function()
				return #received == 1 and #errors == 1
			end, 3000)

			h.assert_eq(huge, received[1].echo)
			h.assert_contains("NDJSON decode failed", errors[1])

			local logs = t:get_stderr_logs()
			h.assert_eq({ "boot line 1", "boot line 2" }, logs)

			t:stop()
			h.wait_until(function()
				return exited_code ~= nil
			end, 3000)
			h.assert_true(not t:is_alive(), "process must be dead after stop")
			h.assert_eq(0, transport.active_count())
		end,
	},
	{
		"spawn_missing_cmd_fails_explicitly_and_stop_all_cleans_env_processes",
		function()
			local bad_t = transport.new({
				cmd = "nonexistent-agy-cmd-xyz-999",
			})
			local bad_ok, bad_err = bad_t:start()
			h.assert_eq(false, bad_ok)
			h.assert_contains("failed to spawn", bad_err)

			local got_env = nil
			local exited = 0
			local py_env = [[
import os, sys, json
sys.stdout.write(json.dumps({"val": os.environ.get("AGY_TEST_ENV_KEY")}) + "\n")
sys.stdout.flush()
sys.stdin.read()
]]
			local t1 = transport.new({
				cmd = "python3",
				args = { "-u", "-c", py_env },
				env = { AGY_TEST_ENV_KEY = "env_ok_123" },
				callbacks = {
					on_message = function(msg)
						got_env = msg.val
					end,
					on_exit = function()
						exited = exited + 1
					end,
				},
			})
			local t2 = transport.new({
				cmd = "python3",
				args = { "-u", "-c", "import sys; sys.stdin.read()" },
				callbacks = {
					on_exit = function()
						exited = exited + 1
					end,
				},
			})
			h.assert_true(t1:start())
			h.assert_true(t2:start())
			h.assert_eq(2, transport.active_count())

			h.wait_until(function()
				return got_env == "env_ok_123"
			end, 3000)

			transport.stop_all()
			h.wait_until(function()
				return exited == 2 and transport.active_count() == 0
			end, 3000)
		end,
	},
})
