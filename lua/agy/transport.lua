-- NDJSON over stdio 异步传输层（纯协议/进程职责，严禁在此模块内直接操作任何 UI 或 Buffer）
local M = {}

local uv = vim.uv or vim.loop

--- 追踪所有存活中的 Transport 实例，供 VimLeavePre 统一回收，杜绝孤儿进程
---@type table<integer, AgyTransport>
local active_transports = {}
local next_transport_id = 0
local autocmd_registered = false

---@class AgyTransportCallbacks
---@field on_message fun(msg: table) 收到完整 JSON 对象时触发（经 vim.schedule 投递至主线程）
---@field on_error fun(err_msg: string) NDJSON 解析失败或管道异常时显式上报
---@field on_exit fun(code: integer, signal: integer) 子进程退出时触发（经 vim.schedule 投递）

---@class AgyTransport
---@field id integer
---@field cmd string
---@field args string[]
---@field cwd string
---@field stderr_max_lines integer
---@field stderr_ring string[]
---@field handle uv_process_t|nil
---@field stdin uv_pipe_t|nil
---@field stdout uv_pipe_t|nil
---@field stderr uv_pipe_t|nil
---@field partial_stdout string
---@field partial_stderr string
---@field closed boolean
---@field stopping boolean
---@field callbacks AgyTransportCallbacks
local Transport = {}
Transport.__index = Transport

--- 注册 Neovim 退出前强制清理钩子（只注册一次）
local function ensure_exit_cleanup()
	if autocmd_registered then
		return
	end
	autocmd_registered = true
	local group = vim.api.nvim_create_augroup("AgyTransportCleanup", { clear = true })
	vim.api.nvim_create_autocmd("VimLeavePre", {
		group = group,
		callback = function()
			M.stop_all()
		end,
	})
end

--- 将父进程环境与用户追加环境变量合并为 libuv spawn 所需的 "K=V" 数组
---@param extra_env table<string, string>|nil
---@return string[]|nil
local function build_env_list(extra_env)
	if not extra_env or vim.tbl_isempty(extra_env) then
		return nil
	end
	local merged = {}
	for k, v in pairs(uv.os_environ()) do
		merged[k] = v
	end
	for k, v in pairs(extra_env) do
		if v == false then
			merged[k] = nil
		else
			merged[k] = tostring(v)
		end
	end
	local env_list = {}
	for k, v in pairs(merged) do
		table.insert(env_list, k .. "=" .. v)
	end
	return env_list
end

--- 纯函数：将新到达的 stdout 字节块并入残余缓冲，切分出完整单行并保留尾部未闭合半包
---@param partial string
---@param chunk string
---@return string[] lines, string next_partial
function M._split_ndjson_chunk(partial, chunk)
	local buf = (partial or "") .. (chunk or "")
	local lines = {}
	local start_idx = 1

	while true do
		local nl_idx = buf:find("\n", start_idx, true)
		if not nl_idx then
			break
		end
		local line = buf:sub(start_idx, nl_idx - 1)
		-- 兼容 Windows/伪终端可能携带的 \r\n
		if line:sub(-1) == "\r" then
			line = line:sub(1, -2)
		end
		if line ~= "" then
			table.insert(lines, line)
		end
		start_idx = nl_idx + 1
	end

	return lines, buf:sub(start_idx)
end

---@param pipe uv_pipe_t|nil
local function close_pipe(pipe)
	if pipe and not pipe:is_closing() then
		pipe:close()
	end
end

---@param self AgyTransport
---@param line string
function Transport:_append_stderr(line)
	if #self.stderr_ring >= self.stderr_max_lines then
		table.remove(self.stderr_ring, 1)
	end
	table.insert(self.stderr_ring, line)
end

---@param self AgyTransport
---@param chunk string
function Transport:_handle_stdout_chunk(chunk)
	local lines, rest = M._split_ndjson_chunk(self.partial_stdout, chunk)
	self.partial_stdout = rest

	for _, line in ipairs(lines) do
		local ok, decoded = pcall(vim.json.decode, line)
		if ok and type(decoded) == "table" then
			vim.schedule(function()
				if not self.closed and self.callbacks.on_message then
					self.callbacks.on_message(decoded)
				end
			end)
		else
			-- 严禁静默吞掉损坏的协议帧，必须显式触发错误回调暴露根因
			local snippet = #line > 240 and (line:sub(1, 240) .. "...(truncated)") or line
			local err_msg = string.format("NDJSON decode failed: %s | raw=%s", tostring(decoded), snippet)
			vim.schedule(function()
				if self.callbacks.on_error then
					self.callbacks.on_error(err_msg)
				end
			end)
		end
	end
end

---@param self AgyTransport
---@param chunk string
function Transport:_handle_stderr_chunk(chunk)
	local lines, rest = M._split_ndjson_chunk(self.partial_stderr, chunk)
	self.partial_stderr = rest
	for _, line in ipairs(lines) do
		self:_append_stderr(line)
	end
end

--- 启动子进程并挂载 stdio 异步管道
---@return boolean ok, string|nil err
function Transport:start()
	if self.handle then
		return false, "transport already started"
	end

	local stdin = uv.new_pipe(false)
	local stdout = uv.new_pipe(false)
	local stderr = uv.new_pipe(false)
	self.stdin = stdin
	self.stdout = stdout
	self.stderr = stderr
	self.closed = false
	self.stopping = false

	local spawn_opts = {
		args = self.args,
		cwd = self.cwd,
		stdio = { stdin, stdout, stderr },
		detached = false,
	}
	local env_list = build_env_list(self.env)
	if env_list then
		spawn_opts.env = env_list
	end

	local handle, pid_or_err = uv.spawn(self.cmd, spawn_opts, function(code, signal)
		-- uv.spawn 退出回调处于 libuv fast event，先释放句柄资源，再 schedule 通知上层
		self.closed = true
		active_transports[self.id] = nil
		if self.partial_stderr ~= "" then
			self:_append_stderr(self.partial_stderr)
			self.partial_stderr = ""
		end
		close_pipe(self.stdin)
		close_pipe(self.stdout)
		close_pipe(self.stderr)
		if self.handle and not self.handle:is_closing() then
			self.handle:close()
		end
		self.handle = nil

		vim.schedule(function()
			if self.callbacks.on_exit then
				self.callbacks.on_exit(code or -1, signal or 0)
			end
		end)
	end)

	if not handle then
		self.closed = true
		close_pipe(stdin)
		close_pipe(stdout)
		close_pipe(stderr)
		return false, string.format("failed to spawn %q: %s", self.cmd, tostring(pid_or_err))
	end

	self.handle = handle
	active_transports[self.id] = self

	stdout:read_start(function(err, data)
		if err then
			vim.schedule(function()
				if self.callbacks.on_error then
					self.callbacks.on_error("stdout read error: " .. tostring(err))
				end
			end)
			return
		end
		if data then
			self:_handle_stdout_chunk(data)
		end
	end)

	stderr:read_start(function(err, data)
		if err then
			self:_append_stderr("stderr read error: " .. tostring(err))
			return
		end
		if data then
			self:_handle_stderr_chunk(data)
		end
	end)

	return true, nil
end

--- 将 Lua 表编码为严格单行 NDJSON 并异步写入子进程 stdin
---@param payload table
---@return boolean ok, string|nil err
function Transport:send(payload)
	if self.closed or not self.stdin or self.stdin:is_closing() then
		return false, "transport is not writable"
	end
	local ok, encoded = pcall(vim.json.encode, payload)
	if not ok then
		return false, "JSON encode failed: " .. tostring(encoded)
	end
	-- 防御性检查：标准 JSON 序列化不应含裸换行符，剔除避免破坏 NDJSON 帧边界
	if encoded:find("\n", 1, true) then
		encoded = encoded:gsub("[\r\n]+", "")
	end
	self.stdin:write(encoded .. "\n")
	return true, nil
end

---@return boolean
function Transport:is_alive()
	return not self.closed and self.handle ~= nil and not self.handle:is_closing()
end

---@return string[]
function Transport:get_stderr_logs()
	return vim.deepcopy(self.stderr_ring)
end

--- 优雅关闭子进程：先关 stdin，发 SIGTERM，若 500ms 仍未退出则补 SIGKILL
function Transport:stop()
	if self.stopping or self.closed then
		return
	end
	self.stopping = true
	active_transports[self.id] = nil

	if self.stdin and not self.stdin:is_closing() then
		pcall(function()
			self.stdin:shutdown()
		end)
		close_pipe(self.stdin)
	end

	local proc = self.handle
	if proc and not proc:is_closing() then
		pcall(function()
			proc:kill("sigterm")
		end)
		local timer = uv.new_timer()
		if timer then
			timer:start(500, 0, function()
				if not timer:is_closing() then
					timer:close()
				end
				if proc and not proc:is_closing() then
					pcall(function()
						proc:kill("sigkill")
					end)
				end
			end)
		end
	end
end

--- 创建新的异步传输实例（尚未启动进程，需显式调用 :start()）
---@param opts { cmd: string, args?: string[], cwd?: string, env?: table<string, string>, stderr_max_lines?: integer, callbacks?: AgyTransportCallbacks }
---@return AgyTransport
function M.new(opts)
	ensure_exit_cleanup()
	next_transport_id = next_transport_id + 1
	local self = setmetatable({
		id = next_transport_id,
		cmd = opts.cmd,
		args = opts.args or {},
		cwd = opts.cwd or uv.cwd(),
		env = opts.env,
		stderr_max_lines = opts.stderr_max_lines or 500,
		stderr_ring = {},
		handle = nil,
		stdin = nil,
		stdout = nil,
		stderr = nil,
		partial_stdout = "",
		partial_stderr = "",
		closed = true,
		stopping = false,
		callbacks = opts.callbacks or {},
	}, Transport)
	return self
end

--- 回收全部存活子进程（供 VimLeavePre 与测试清理调用）
function M.stop_all()
	for _, t in pairs(active_transports) do
		t:stop()
	end
end

---@return integer
function M.active_count()
	local n = 0
	for _ in pairs(active_transports) do
		n = n + 1
	end
	return n
end

return M
