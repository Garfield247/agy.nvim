local h = require("helpers")
local rpc = require("agy.rpc")

local mock_agent_py = [[
import sys, json

def send(obj):
    sys.stdout.write(json.dumps(obj) + "\n")
    sys.stdout.flush()

for line in sys.stdin:
    msg = json.loads(line)
    method = msg.get("method")
    if method == "ping_with_reverse_call":
        # 先向客户端发一个反向请求和一个未知方法请求，检验路由与 -32601 防死锁
        send({"jsonrpc": "2.0", "id": "srv-1", "method": "client/echo", "params": {"v": 42}})
        r1 = json.loads(sys.stdin.readline())
        send({"jsonrpc": "2.0", "id": "srv-2", "method": "client/unknown_method", "params": {}})
        r2 = json.loads(sys.stdin.readline())
        send({"jsonrpc": "2.0", "method": "session/update", "params": {"ok": True}})
        send({"jsonrpc": "2.0", "id": msg["id"], "result": {"r1": r1, "r2": r2}})
    elif method == "crash_now":
        sys.exit(2)
]]

h.run_suite("rpc_spec", {
	{
		"bidirectional_request_notification_and_unknown_method_guard",
		function()
			local notifs = {}
			local client = rpc.new({
				cmd = "python3",
				args = { "-u", "-c", mock_agent_py },
			})

			client:on_request("client/echo", function(params, reply)
				reply({ echoed = params.v * 2 })
			end)
			client:on_notification("session/update", function(params)
				table.insert(notifs, params)
			end)

			local ok, err = client:start()
			h.assert_true(ok, err)

			local resp_err, resp_res
			client:request("ping_with_reverse_call", {}, function(e, r)
				resp_err, resp_res = e, r
			end)

			h.wait_until(function()
				return resp_res ~= nil or resp_err ~= nil
			end, 3000)

			h.assert_eq(nil, resp_err)
			h.assert_eq(84, resp_res.r1.result.echoed)
			-- 未知反向方法必须收到 -32601，防止 Agent 死锁
			h.assert_eq(-32601, resp_res.r2.error.code)
			h.assert_eq({ { ok = true } }, notifs)

			client:stop()
		end,
	},
	{
		"fail_fast_pending_requests_on_unexpected_exit",
		function()
			local exited = false
			local client = rpc.new({
				cmd = "python3",
				args = { "-u", "-c", mock_agent_py },
				on_exit = function()
					exited = true
				end,
			})
			local ok, err = client:start()
			h.assert_true(ok, err)

			local req_err = nil
			client:request("crash_now", {}, function(e)
				req_err = e
			end)

			h.wait_until(function()
				return req_err ~= nil and exited
			end, 3000)

			h.assert_eq(-32099, req_err.code)
			h.assert_contains("exited", req_err.message)
		end,
	},
})
