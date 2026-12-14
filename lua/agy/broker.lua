-- 客户端反向代理层：托管 fs/read_text_file、fs/write_text_file 与 session/request_permission
local config = require("agy.config")

local M = {}

---@class AgyBrokerHooks
---@field on_permission_state_change? fun(pending_count: integer)
---@field prompt_permission? fun(params: table, decide: fun(option: table|nil))
---@field confirm_overwrite? fun(path: string, decide: fun(allow: boolean))

---@class AgyBroker
---@field hooks AgyBrokerHooks
---@field pending_permissions table<integer, fun(result: any)>
---@field next_perm_token integer
local Broker = {}
Broker.__index = Broker

local uv = vim.uv or vim.loop

---@param path string
---@return string
local function normalize_path(path)
	local abs = vim.fn.fnamemodify(path, ":p")
	-- 兼容 macOS /var -> /private/var 等符号链接路径对齐
	local real = uv.fs_realpath(abs)
	if real then
		return vim.fs.normalize(real)
	end
	local parent = vim.fs.dirname(abs)
	local real_parent = parent and uv.fs_realpath(parent)
	if real_parent then
		return vim.fs.normalize(vim.fs.joinpath(real_parent, vim.fs.basename(abs)))
	end
	return vim.fs.normalize(abs)
end

--- 精确查找当前 Neovim 中已加载且路径完全匹配的 Buffer
---@param norm_path string
---@return integer|nil bufnr
local function find_loaded_buf(norm_path)
	for _, buf in ipairs(vim.api.nvim_list_bufs()) do
		if vim.api.nvim_buf_is_loaded(buf) then
			local name = vim.api.nvim_buf_get_name(buf)
			if name ~= "" and normalize_path(name) == norm_path then
				return buf
			end
		end
	end
	return nil
end

--- 按 1-based line 与 limit 切片文本行数组
---@param lines string[]
---@param line integer|nil
---@param limit integer|nil
---@return string
local function slice_lines(lines, line, limit)
	if not line and not limit then
		return table.concat(lines, "\n")
	end
	local start_idx = math.max(1, tonumber(line) or 1)
	if start_idx > #lines then
		return ""
	end
	local end_idx = #lines
	if limit ~= nil then
		local count = math.max(0, tonumber(limit) or 0)
		if count == 0 then
			return ""
		end
		end_idx = math.min(#lines, start_idx + count - 1)
	end
	local out = {}
	for i = start_idx, end_idx do
		table.insert(out, lines[i])
	end
	return table.concat(out, "\n")
end

---@param text string
---@return string[]
local function split_lines(text)
	if text == "" then
		return {}
	end
	local lines = vim.split(text, "\n", { plain = true })
	-- 若原文件以单个换行结尾，去掉 split 尾部多出的空占位元素以对齐缓冲区行语义
	if #lines > 1 and lines[#lines] == "" then
		table.remove(lines, #lines)
	end
	return lines
end

---@param self AgyBroker
function Broker:_notify_perm_count()
	if self.hooks.on_permission_state_change then
		self.hooks.on_permission_state_change(self:pending_permission_count())
	end
end

---@return integer
function Broker:pending_permission_count()
	local count = 0
	for _ in pairs(self.pending_permissions) do
		count = count + 1
	end
	return count
end

--- 取消所有挂起未决的权限请求（用于用户执行 session/cancel 或会话关闭时立刻解挂 Agent）
function Broker:cancel_all_permissions()
	local pending = self.pending_permissions
	self.pending_permissions = {}
	for _, finish in pairs(pending) do
		finish({
			outcome = {
				outcome = "cancelled",
			},
		})
	end
	self:_notify_perm_count()
end

--- 处理 fs/read_text_file：优先读取编辑器内存中（含未保存修改）的 Buffer
---@param params table
---@param reply fun(result: any, err?: AgyRpcError)
function Broker:handle_read_text_file(params, reply)
	if type(params.path) ~= "string" or params.path == "" then
		reply(nil, { code = -32602, message = "fs/read_text_file: missing required `path`" })
		return
	end

	local norm_path = normalize_path(params.path)
	local buf = find_loaded_buf(norm_path)
	if buf then
		local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
		local content = slice_lines(lines, params.line, params.limit)
		if not params.line and not params.limit and vim.bo[buf].eol and #lines > 0 then
			content = content .. "\n"
		end
		reply({ content = content })
		return
	end

	local f, open_err = io.open(norm_path, "rb")
	if not f then
		reply(nil, {
			code = -32001,
			message = string.format("Failed to read file %q: %s", norm_path, tostring(open_err)),
		})
		return
	end
	local raw = f:read("*a") or ""
	f:close()

	if params.line or params.limit then
		local lines = split_lines(raw)
		reply({ content = slice_lines(lines, params.line, params.limit) })
	else
		reply({ content = raw })
	end
end

---@param norm_path string
---@param content string
---@param target_buf integer|nil
---@param reset_modified boolean
---@return boolean ok, string|nil err
local function write_disk_and_refresh(norm_path, content, target_buf, reset_modified)
	local parent = vim.fs.dirname(norm_path)
	if parent and parent ~= "" then
		vim.fn.mkdir(parent, "p")
	end

	local f, open_err = io.open(norm_path, "wb")
	if not f then
		return false, string.format("Failed to write file %q: %s", norm_path, tostring(open_err))
	end
	local ok, write_err = f:write(content)
	f:close()
	if not ok then
		return false, string.format("Failed writing bytes to %q: %s", norm_path, tostring(write_err))
	end

	if target_buf and vim.api.nvim_buf_is_valid(target_buf) then
		if reset_modified then
			vim.bo[target_buf].modified = false
		end
		if config.get().auto_checktime then
			pcall(vim.cmd, "silent! checktime " .. vim.fn.fnameescape(norm_path))
		end
	end
	return true, nil
end

--- 处理 fs/write_text_file：检测到未保存脏 Buffer 时强制征求用户确认，严禁静默覆盖
---@param params table
---@param reply fun(result: any, err?: AgyRpcError)
function Broker:handle_write_text_file(params, reply)
	if type(params.path) ~= "string" or params.path == "" or type(params.content) ~= "string" then
		reply(nil, { code = -32602, message = "fs/write_text_file: `path` and `content` are required" })
		return
	end

	local norm_path = normalize_path(params.path)
	local buf = find_loaded_buf(norm_path)

	if buf and vim.bo[buf].modified then
		local confirm_fn = self.hooks.confirm_overwrite
			or function(target_path, decide)
				vim.ui.select({
					"Overwrite unsaved buffer and write to disk",
					"Reject write (keep local unsaved edits)",
				}, {
					prompt = string.format("[AGY] Unsaved changes in %s:", vim.fn.fnamemodify(target_path, ":t")),
				}, function(_, idx)
					decide(idx == 1)
				end)
			end

		confirm_fn(norm_path, function(allow)
			if not allow then
				reply(nil, {
					code = -32003,
					message = "Write rejected: target buffer has unsaved local modifications",
				})
				return
			end
			local ok, write_err = write_disk_and_refresh(norm_path, params.content, buf, true)
			if not ok then
				reply(nil, { code = -32001, message = write_err or "write failed" })
				return
			end
			reply(vim.empty_dict())
		end)
		return
	end

	local ok, write_err = write_disk_and_refresh(norm_path, params.content, buf, false)
	if not ok then
		reply(nil, { code = -32001, message = write_err or "write failed" })
		return
	end
	reply(vim.empty_dict())
end

--- 处理 session/request_permission：展示审批选项并严格按双层 outcome 契约回传
---@param params table
---@param reply fun(result: any, err?: AgyRpcError)
function Broker:handle_request_permission(params, reply)
	self.next_perm_token = self.next_perm_token + 1
	local token = self.next_perm_token
	local settled = false

	local function finish(result)
		if settled then
			return
		end
		settled = true
		self.pending_permissions[token] = nil
		self:_notify_perm_count()
		reply(result)
	end

	self.pending_permissions[token] = finish
	self:_notify_perm_count()

	local options = type(params.options) == "table" and params.options or {}
	if #options == 0 then
		finish({ outcome = { outcome = "cancelled" } })
		return
	end

	local prompt_fn = self.hooks.prompt_permission
		or function(req_params, decide)
			local tool = type(req_params.toolCall) == "table" and req_params.toolCall or {}
			local title = tool.title or "Execute agent action"
			local kind = tool.kind and ("[" .. tostring(tool.kind) .. "] ") or ""
			vim.ui.select(options, {
				prompt = string.format("AGY Permission %s%s:", kind, title),
				format_item = function(item)
					return string.format("%s (%s)", tostring(item.name or item.optionId), tostring(item.kind or ""))
				end,
			}, function(choice)
				decide(choice)
			end)
		end

	prompt_fn(params, function(choice)
		if settled then
			return
		end
		if type(choice) == "table" and type(choice.optionId) == "string" then
			finish({
				outcome = {
					outcome = "selected",
					optionId = choice.optionId,
				},
			})
		else
			finish({
				outcome = {
					outcome = "cancelled",
				},
			})
		end
	end)
end

--- 将反向请求处理器挂载到指定 RpcClient
---@param rpc_client AgyRpcClient
function Broker:attach(rpc_client)
	rpc_client:on_request("fs/read_text_file", function(params, reply)
		self:handle_read_text_file(params, reply)
	end)
	rpc_client:on_request("fs/write_text_file", function(params, reply)
		self:handle_write_text_file(params, reply)
	end)
	rpc_client:on_request("session/request_permission", function(params, reply)
		self:handle_request_permission(params, reply)
	end)
end

---@param hooks AgyBrokerHooks|nil
---@return AgyBroker
function M.new(hooks)
	return setmetatable({
		hooks = hooks or {},
		pending_permissions = {},
		next_perm_token = 0,
	}, Broker)
end

return M
