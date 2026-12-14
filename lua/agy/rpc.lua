-- 双向 JSON-RPC 2.0 路由引擎（Client <-> Agent 请求匹配、反向回调防死锁、断连 Fail-Fast）
local transport = require("agy.transport")

local M = {}

---@class AgyRpcError
---@field code integer
---@field message string
---@field data any|nil

---@class AgyRpcClient
---@field transport AgyTransport
---@field next_id integer
---@field pending table<integer, fun(err: AgyRpcError|nil, result: any)>
---@field request_handlers table<string, fun(params: table, reply: fun(result: any, err?: AgyRpcError))>
---@field notification_handlers table<string, fun(params: table)>
---@field on_error fun(msg: string)|nil
---@field on_exit fun(code: integer, signal: integer)|nil
local RpcClient = {}
RpcClient.__index = RpcClient

---@param self AgyRpcClient
---@param err_msg string
function RpcClient:_emit_error(err_msg)
	if self.on_error then
		self.on_error(err_msg)
	end
end

---@param self AgyRpcClient
---@param id integer|string
---@param result any
---@param rpc_err AgyRpcError|nil
function RpcClient:_send_response(id, result, rpc_err)
	local frame = {
		jsonrpc = "2.0",
		id = id,
	}
	if rpc_err then
		frame.error = {
			code = rpc_err.code or -32603,
			message = rpc_err.message or "Internal error",
			data = rpc_err.data,
		}
	else
		frame.result = result ~= nil and result or vim.empty_dict()
	end
	local ok, send_err = self.transport:send(frame)
	if not ok then
		self:_emit_error("failed to send RPC response: " .. tostring(send_err))
	end
end

---@param self AgyRpcClient
---@param msg table
function RpcClient:_dispatch(msg)
	-- 1. 收到对本端请求的响应帧（含 id 但不含 method）
	if msg.id ~= nil and msg.method == nil then
		local cb = self.pending[msg.id]
		if not cb then
			return
		end
		self.pending[msg.id] = nil
		if msg.error ~= nil then
			cb(msg.error, nil)
		else
			cb(nil, msg.result)
		end
		return
	end

	-- 2. 收到服务端反向 Request（同时含 id 与 method，必须回传 Response 防 Agent 死锁）
	if msg.id ~= nil and type(msg.method) == "string" then
		local handler = self.request_handlers[msg.method]
		if not handler then
			self:_send_response(msg.id, nil, {
				code = -32601,
				message = "Method not found: " .. msg.method,
			})
			return
		end

		local replied = false
		local function reply(result, rpc_err)
			if replied then
				return
			end
			replied = true
			self:_send_response(msg.id, result, rpc_err)
		end

		local ok, err = xpcall(function()
			handler(type(msg.params) == "table" and msg.params or {}, reply)
		end, debug.traceback)
		if not ok then
			self:_emit_error(string.format("RPC request handler %q crashed: %s", msg.method, tostring(err)))
			if not replied then
				reply(nil, {
					code = -32603,
					message = "Internal error in client handler: " .. tostring(err),
				})
			end
		end
		return
	end

	-- 3. 收到服务端 Notification（无 id，含 method）
	if msg.id == nil and type(msg.method) == "string" then
		local handler = self.notification_handlers[msg.method]
		if not handler then
			return
		end
		local ok, err = xpcall(function()
			handler(type(msg.params) == "table" and msg.params or {})
		end, debug.traceback)
		if not ok then
			self:_emit_error(string.format("RPC notification handler %q crashed: %s", msg.method, tostring(err)))
		end
	end
end

---@param self AgyRpcClient
---@param code integer
---@param signal integer
function RpcClient:_handle_exit(code, signal)
	-- 子进程退出时立即排空所有挂起请求，防止调用方回调永久悬空
	local pending = self.pending
	self.pending = {}
	local exit_err = {
		code = -32099,
		message = string.format("ACP process exited (code=%d, signal=%d)", code, signal),
	}
	for _, cb in pairs(pending) do
		pcall(cb, exit_err, nil)
	end
	if self.on_exit then
		self.on_exit(code, signal)
	end
end

---@return boolean ok, string|nil err
function RpcClient:start()
	return self.transport:start()
end

function RpcClient:stop()
	self.transport:stop()
end

---@return boolean
function RpcClient:is_alive()
	return self.transport:is_alive()
end

---@return string[]
function RpcClient:get_stderr_logs()
	return self.transport:get_stderr_logs()
end

--- 注册服务端反向 Request 处理器
---@param method string
---@param handler fun(params: table, reply: fun(result: any, err?: AgyRpcError))
function RpcClient:on_request(method, handler)
	self.request_handlers[method] = handler
end

--- 注册服务端 Notification 处理器
---@param method string
---@param handler fun(params: table)
function RpcClient:on_notification(method, handler)
	self.notification_handlers[method] = handler
end

--- 发送正向 JSON-RPC Request
---@param method string
---@param params table|nil
---@param cb fun(err: AgyRpcError|nil, result: any)
---@return integer|nil rpc_id
function RpcClient:request(method, params, cb)
	self.next_id = self.next_id + 1
	local id = self.next_id
	self.pending[id] = cb

	local ok, err = self.transport:send({
		jsonrpc = "2.0",
		id = id,
		method = method,
		params = params ~= nil and params or vim.empty_dict(),
	})
	if not ok then
		self.pending[id] = nil
		vim.schedule(function()
			cb({
				code = -32098,
				message = "Failed to write RPC request: " .. tostring(err),
			}, nil)
		end)
		return nil
	end
	return id
end

--- 发送单向 JSON-RPC Notification
---@param method string
---@param params table|nil
---@return boolean ok, string|nil err
function RpcClient:notify(method, params)
	return self.transport:send({
		jsonrpc = "2.0",
		method = method,
		params = params ~= nil and params or vim.empty_dict(),
	})
end

---@param opts { cmd: string, args?: string[], cwd?: string, env?: table<string, string>, stderr_max_lines?: integer, on_error?: fun(msg: string), on_exit?: fun(code: integer, signal: integer) }
---@return AgyRpcClient
function M.new(opts)
	local client = setmetatable({
		transport = nil,
		next_id = 0,
		pending = {},
		request_handlers = {},
		notification_handlers = {},
		on_error = opts.on_error,
		on_exit = opts.on_exit,
	}, RpcClient)

	client.transport = transport.new({
		cmd = opts.cmd,
		args = opts.args,
		cwd = opts.cwd,
		env = opts.env,
		stderr_max_lines = opts.stderr_max_lines,
		callbacks = {
			on_message = function(msg)
				client:_dispatch(msg)
			end,
			on_error = function(err_msg)
				client:_emit_error(err_msg)
			end,
			on_exit = function(code, signal)
				client:_handle_exit(code, signal)
			end,
		},
	})

	return client
end

return M
