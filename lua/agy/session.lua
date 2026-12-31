-- 会话有限状态机（FSM）与 ACP 流式状态聚合中心
local broker_mod = require("agy.broker")
local config = require("agy.config")
local prefs_mod = require("agy.prefs")
local rpc_mod = require("agy.rpc")

local M = {}

---@alias AgySessionPhase "IDLE"|"CONNECTING"|"LOADING"|"READY"|"RUNNING"|"AWAITING_PERMISSION"|"CLOSING"|"DEAD"

---@class AgyToolView
---@field id string
---@field name string|nil
---@field title string
---@field kind string
---@field status string
---@field summary string|nil
---@field raw_input any
---@field raw_output any
---@field raw_content table[]|nil
---@field locations table[]|nil

---@class AgyTurnView
---@field role "user"|"assistant"
---@field text string
---@field thought string
---@field tools AgyToolView[]
---@field tool_index table<string, integer>
---@field plan table[]
---@field stop_reason string|nil

---@class AgyPendingAskQuestion
---@field id string
---@field questions table[]

---@class AgySession
---@field cwd string
---@field phase AgySessionPhase
---@field session_id string|nil
---@field loading_session_id string|nil 正在加载/恢复的目标 sessionId，用于接纳 session/load 返回前的历史回放帧
---@field title string
---@field initialized boolean
---@field agent_info table|nil
---@field agent_capabilities table|nil
---@field config_options table<string, table>
---@field config_order string[]
---@field available_commands table[]
---@field usage { used: integer, size: integer }
---@field turns AgyTurnView[]
---@field inflight_prompts integer
---@field pending_ask_question AgyPendingAskQuestion|nil
---@field seen_ask_ids table<string, boolean>
---@field rpc AgyRpcClient|nil
---@field broker AgyBroker
---@field connect_waiters fun(err: table|nil)[]
---@field subscribers table<integer, fun(event: string, data?: any)>
---@field next_sub_id integer
---@field override_transport_opts table|nil 供无头单测注入 mock agent 命令
---@field prefs_path string|nil 可选偏好文件路径（供单测隔离）
local Session = {}
Session.__index = Session

---@param self AgySession
---@param event string
---@param data any|nil
function Session:_emit(event, data)
	for _, fn in pairs(self.subscribers) do
		pcall(fn, event, data)
	end
end

---@param self AgySession
---@param err table|string
---@return string
local function format_rpc_err(err)
	if type(err) == "string" then
		return err
	end
	local code = err.code
	local msg = tostring(err.message or "Unknown ACP error")
	if code == -32000 then
		return "Authentication required (-32000): run `agy` or `agy acp --login` in your terminal."
	elseif code == -32002 then
		return string.format("Session unavailable (-32002): %s", msg)
	end
	return code and string.format("ACP error (%s): %s", tostring(code), msg) or msg
end

---@param self AgySession
---@param list table[]|nil
function Session:_apply_config_options(list)
	if type(list) ~= "table" then
		return
	end
	local map = {}
	local order = {}
	for _, opt in ipairs(list) do
		if type(opt) == "table" and type(opt.id) == "string" then
			map[opt.id] = opt
			table.insert(order, opt.id)
		end
	end
	self.config_options = map
	self.config_order = order
end

---@param self AgySession
---@return AgyTurnView
function Session:_ensure_assistant_turn()
	local last = self.turns[#self.turns]
	if last and last.role == "assistant" and not last.stop_reason then
		return last
	end
	local turn = {
		role = "assistant",
		text = "",
		thought = "",
		tools = {},
		tool_index = {},
		plan = {},
		stop_reason = nil,
	}
	table.insert(self.turns, turn)
	return turn
end

---@param content table|nil
---@return string
local function extract_text_from_content(content)
	if type(content) ~= "table" then
		return ""
	end
	if type(content.text) == "string" then
		return content.text
	end
	if content.type == "resource" and type(content.resource) == "table" then
		return "@" .. tostring(content.resource.uri or "context")
	end
	if vim.islist(content) then
		local parts = {}
		for _, item in ipairs(content) do
			local s = extract_text_from_content(item)
			if s ~= "" then
				table.insert(parts, s)
			end
		end
		return table.concat(parts, "\n")
	end
	return ""
end

---@param raw_content table|nil
---@return string|nil
local function summarize_tool_content(raw_content)
	if type(raw_content) ~= "table" then
		return nil
	end
	local parts = {}
	for _, item in ipairs(raw_content) do
		if type(item) == "table" then
			if item.type == "diff" and type(item.path) == "string" then
				table.insert(parts, "diff: " .. item.path)
			elseif item.type == "content" and type(item.content) == "table" and type(item.content.text) == "string" then
				local line = item.content.text:match("^([^\r\n]+)") or ""
				if line ~= "" then
					table.insert(parts, line)
				end
			end
		end
	end
	if #parts == 0 then
		return nil
	end
	return table.concat(parts, " | ")
end

---@param self AgySession
---@param params table
function Session:_handle_session_update(params)
	-- 切换会话执行 session/load 时，历史回放通知会在 RPC Response 之前到达，必须放行 loading_session_id
	local expected_id = self.loading_session_id or self.session_id
	if params.sessionId and expected_id and params.sessionId ~= expected_id then
		return
	end
	local u = type(params.update) == "table" and params.update or nil
	if not u then
		return
	end

	local kind = u.sessionUpdate
	if kind == "user_message_chunk" then
		local txt = extract_text_from_content(u.content)
		if txt ~= "" then
			local last = self.turns[#self.turns]
			if not last or last.role ~= "user" then
				last = {
					role = "user",
					text = "",
					thought = "",
					tools = {},
					tool_index = {},
					plan = {},
					stop_reason = "done",
				}
				table.insert(self.turns, last)
			end
			last.text = last.text .. txt
		end
	elseif kind == "agent_thought_chunk" then
		local txt = extract_text_from_content(u.content)
		if txt ~= "" then
			local turn = self:_ensure_assistant_turn()
			turn.thought = turn.thought .. txt
		end
	elseif kind == "agent_message_chunk" then
		local txt = extract_text_from_content(u.content)
		if txt ~= "" then
			local turn = self:_ensure_assistant_turn()
			turn.text = turn.text .. txt
		end
	elseif kind == "tool_call" or kind == "tool_call_update" then
		local turn = self:_ensure_assistant_turn()
		local tid = tostring(u.toolCallId or ("tool-" .. tostring(#turn.tools + 1)))
		local idx = turn.tool_index[tid]
		local tool
		if not idx then
			tool = {
				id = tid,
				name = type(u.name) == "string" and u.name or nil,
				title = tostring(u.title or tid),
				kind = tostring(u.kind or "tool"),
				status = tostring(u.status or "pending"),
				summary = summarize_tool_content(u.content),
				raw_input = u.rawInput or u.args,
				raw_output = u.rawOutput,
				raw_content = type(u.content) == "table" and u.content or nil,
				locations = type(u.locations) == "table" and u.locations or nil,
			}
			table.insert(turn.tools, tool)
			turn.tool_index[tid] = #turn.tools
		else
			tool = turn.tools[idx]
			if type(u.name) == "string" and u.name ~= "" then
				tool.name = u.name
			end
			if type(u.title) == "string" and u.title ~= "" then
				tool.title = u.title
			end
			if type(u.kind) == "string" and u.kind ~= "" then
				tool.kind = u.kind
			end
			if type(u.status) == "string" and u.status ~= "" then
				tool.status = u.status
			end
			if u.rawInput ~= nil or u.args ~= nil then
				tool.raw_input = u.rawInput or u.args
			end
			if u.rawOutput ~= nil then
				tool.raw_output = u.rawOutput
			end
			if type(u.content) == "table" then
				tool.raw_content = u.content
			end
			if type(u.locations) == "table" then
				tool.locations = u.locations
			end
			local summary = summarize_tool_content(u.content)
			if summary then
				tool.summary = summary
			end
		end

		local is_ask = tool.name == "ask_question" or tool.title == "Run ask_question"
		if is_ask then
			local finished = tool.status == "completed" or tool.status == "failed" or tool.status == "cancelled"
			if finished then
				if self.pending_ask_question and self.pending_ask_question.id == tid then
					self.pending_ask_question = nil
				end
				self:_emit("ask_question_resolved", tid)
			elseif not self.loading_session_id and not self.seen_ask_ids[tid] then
				local input_tbl = type(tool.raw_input) == "table" and tool.raw_input or nil
				local questions = input_tbl and type(input_tbl.questions) == "table" and input_tbl.questions or nil
				if questions and #questions > 0 then
					self.seen_ask_ids[tid] = true
					self.pending_ask_question = { id = tid, questions = questions }
					self:_emit("ask_question", self.pending_ask_question)
				end
			end
		end
	elseif kind == "plan" then
		if type(u.entries) == "table" then
			local turn = self:_ensure_assistant_turn()
			turn.plan = u.entries
		end
	elseif kind == "session_info_update" then
		if type(u.title) == "string" and u.title ~= "" then
			self.title = u.title
		end
	elseif kind == "usage_update" then
		self.usage = {
			used = tonumber(u.used) or self.usage.used,
			size = tonumber(u.size) or self.usage.size,
		}
	elseif kind == "available_commands_update" then
		if type(u.availableCommands) == "table" then
			self.available_commands = u.availableCommands
		end
	elseif kind == "config_option_update" then
		self:_apply_config_options(u.configOptions)
	elseif kind == "current_mode_update" then
		if type(u.currentModeId) == "string" and self.config_options.mode then
			self.config_options.mode.currentValue = u.currentModeId
		end
	end

	self:_emit("update", kind)
end

---@param self AgySession
---@param err table|nil
function Session:_flush_connect_waiters(err)
	local waiters = self.connect_waiters
	self.connect_waiters = {}
	for _, cb in ipairs(waiters) do
		pcall(cb, err)
	end
end

--- 确保底层 agy acp 进程已拉起并完成 ACP initialize 握手
---@param cb fun(err: table|nil)
function Session:ensure_connected(cb)
	if self.rpc and self.rpc:is_alive() and self.initialized then
		cb(nil)
		return
	end

	table.insert(self.connect_waiters, cb)
	if self.phase == "CONNECTING" then
		return
	end

	self.phase = "CONNECTING"
	self.initialized = false
	self:_emit("phase", self.phase)

	local cfg = config.get()
	local opts = self.override_transport_opts or {}
	local client = rpc_mod.new({
		cmd = opts.cmd or cfg.cmd,
		args = opts.args or cfg.args,
		cwd = self.cwd,
		env = opts.env or cfg.env,
		stderr_max_lines = cfg.stderr_max_lines,
		on_error = function(err_msg)
			self:_emit("error", err_msg)
		end,
		on_exit = function(code, signal)
			self.initialized = false
			self.inflight_prompts = 0
			self.loading_session_id = nil
			self.broker:cancel_all_permissions()
			self:_clear_pending_ask()
			if self.phase ~= "CLOSING" then
				self.phase = "DEAD"
				self:_emit("error", string.format("ACP process exited unexpectedly (code=%d, signal=%d)", code, signal))
			else
				self.phase = "IDLE"
			end
			self:_emit("phase", self.phase)
		end,
	})

	self.broker:attach(client)
	client:on_notification("session/update", function(params)
		self:_handle_session_update(params)
	end)

	local ok, spawn_err = client:start()
	if not ok then
		self.rpc = nil
		self.phase = "DEAD"
		local err = { code = -32097, message = spawn_err or "spawn failed" }
		self:_emit("error", err.message)
		self:_emit("phase", self.phase)
		self:_flush_connect_waiters(err)
		return
	end

	self.rpc = client
	client:request("initialize", {
		protocolVersion = 1,
		clientCapabilities = {
			fs = {
				readTextFile = true,
				writeTextFile = true,
			},
			terminal = false,
		},
		clientInfo = {
			name = "agy.nvim",
			title = "agy.nvim",
			version = "0.1.0",
		},
	}, function(err, result)
		if err then
			self.phase = "DEAD"
			self:_emit("error", format_rpc_err(err))
			self:_emit("phase", self.phase)
			self:_flush_connect_waiters(err)
			return
		end
		self.initialized = true
		self.agent_info = type(result) == "table" and result.agentInfo or nil
		self.agent_capabilities = type(result) == "table" and result.agentCapabilities or nil
		self.phase = "READY"
		self:_emit("phase", self.phase)
		self:_flush_connect_waiters(nil)
	end)
end

---@param self AgySession
function Session:_clear_pending_ask()
	if self.pending_ask_question then
		local tid = self.pending_ask_question.id
		self.pending_ask_question = nil
		self:_emit("ask_question_resolved", tid)
	end
end

---@param self AgySession
---@param result table
---@param preserve_turns boolean
function Session:_bind_session_result(result, preserve_turns)
	self.session_id = (type(result) == "table" and result.sessionId) or self.loading_session_id or self.session_id
	self.loading_session_id = nil
	self:_apply_config_options(result.configOptions)
	self:_clear_pending_ask()
	if not preserve_turns then
		self.turns = {}
		self.title = "New Session"
		self.usage = { used = 0, size = 0 }
		self.seen_ask_ids = {}
	else
		-- 历史回放结束后收口所有 assistant 轮次状态，避免末尾轮次误显示 Generating
		for _, turn in ipairs(self.turns) do
			if turn.role == "assistant" and not turn.stop_reason then
				turn.stop_reason = "end_turn"
			end
		end
	end
	self.phase = "READY"
	self:_emit("session_bound", self.session_id)
	self:_emit("update", "session_loaded")
	self:_emit("phase", self.phase)
end

---@param opt table|nil
---@param value string|nil
---@return boolean
local function option_supports_value(opt, value)
	if not opt or type(value) ~= "string" or value == "" then
		return false
	end
	for _, item in ipairs(opt.options or {}) do
		if item.value == value then
			return true
		end
	end
	return false
end

--- 按 model -> thought_level -> mode 顺序应用持久化/配置偏好（切模型会联动更新 thought_level 候选集）
---@param self AgySession
---@param done fun()
function Session:_apply_preferred_config_options(done)
	local pref = prefs_mod.effective(config.get(), self.prefs_path)
	local rest_keys = { "thought_level", "mode" }

	local function apply_rest(idx)
		if idx > #rest_keys then
			done()
			return
		end
		local k = rest_keys[idx]
		local val = pref[k]
		local opt = self.config_options[k]
		if option_supports_value(opt, val) and opt.currentValue ~= val then
			self:set_config_option(k, val, function()
				apply_rest(idx + 1)
			end, { skip_save = true, silent_error = true })
		else
			apply_rest(idx + 1)
		end
	end

	local m_val = pref.model
	local m_opt = self.config_options.model
	if option_supports_value(m_opt, m_val) and m_opt.currentValue ~= m_val then
		self:set_config_option("model", m_val, function()
			apply_rest(1)
		end, { skip_save = true, silent_error = true })
	else
		apply_rest(1)
	end
end

---@param cwd string|nil
---@param cb fun(err: table|nil, session_id: string|nil)|nil
function Session:new_session(cwd, cb)
	local target_cwd = cwd or self.cwd
	self:ensure_connected(function(conn_err)
		if conn_err then
			if cb then
				cb(conn_err, nil)
			end
			return
		end

		local old_id = self.session_id
		if old_id and self.rpc and self.rpc:is_alive() then
			self.broker:cancel_all_permissions()
			self.rpc:request("session/close", { sessionId = old_id }, function() end)
		end

		self.phase = "LOADING"
		self:_emit("phase", self.phase)

		self.rpc:request("session/new", {
			cwd = target_cwd,
			mcpServers = {},
		}, function(err, result)
			if err then
				if self.phase ~= "DEAD" and self.phase ~= "CLOSING" then
					self.phase = (self.rpc and self.rpc:is_alive() and self.initialized) and "READY" or "DEAD"
					self:_emit("phase", self.phase)
				end
				self:_emit("error", format_rpc_err(err))
				if cb then
					cb(err, nil)
				end
				return
			end
			self.cwd = target_cwd
			self:_bind_session_result(result, false)
			self:_apply_preferred_config_options(function()
				if cb then
					cb(nil, self.session_id)
				end
			end)
		end)
	end)
end

---@param cb fun(err: table|nil, session_id: string|nil)
function Session:ensure_session(cb)
	if self.session_id and self.rpc and self.rpc:is_alive() and self.initialized and self.phase ~= "DEAD" then
		cb(nil, self.session_id)
		return
	end
	self:new_session(self.cwd, cb)
end

---@param cb fun(err: table|nil, sessions: table[]|nil)
function Session:list_sessions(cb)
	self:ensure_connected(function(conn_err)
		if conn_err then
			cb(conn_err, nil)
			return
		end
		self.rpc:request("session/list", vim.empty_dict(), function(err, result)
			if err then
				self:_emit("error", format_rpc_err(err))
				cb(err, nil)
				return
			end
			cb(nil, (type(result) == "table" and result.sessions) or {})
		end)
	end)
end

---@param method "session/resume"|"session/load"|"session/fork"
---@param session_id string
---@param cwd string|nil
---@param title string|nil
---@param cb fun(err: table|nil, session_id: string|nil)|nil
function Session:_open_existing(method, session_id, cwd, title, cb)
	self:ensure_connected(function(conn_err)
		if conn_err then
			if cb then
				cb(conn_err, nil)
			end
			return
		end

		-- session/load 会通过 session/update 回放完整历史，先释放旧会话并登记 loading_session_id 接纳回放帧
		if self.session_id and self.session_id ~= session_id and self.rpc and self.rpc:is_alive() then
			self.broker:cancel_all_permissions()
			self.rpc:request("session/close", { sessionId = self.session_id }, function() end)
		end
		if method == "session/load" then
			self.turns = {}
			self.loading_session_id = session_id
		end
		self.phase = "LOADING"
		self:_emit("phase", self.phase)

		self.rpc:request(method, {
			sessionId = session_id,
			cwd = cwd or self.cwd,
			mcpServers = {},
		}, function(err, result)
			if err then
				self.loading_session_id = nil
				if err.code == -32002 and self.session_id == session_id then
					self.session_id = nil
				end
				if self.phase ~= "DEAD" and self.phase ~= "CLOSING" then
					self.phase = (self.rpc and self.rpc:is_alive() and self.initialized) and "READY" or "DEAD"
					self:_emit("phase", self.phase)
				end
				self:_emit("error", format_rpc_err(err))
				if cb then
					cb(err, nil)
				end
				return
			end
			if cwd then
				self.cwd = cwd
			end
			if type(title) == "string" and title ~= "" then
				self.title = title
			end
			self:_bind_session_result(result, method == "session/load")
			if cb then
				cb(nil, self.session_id)
			end
		end)
	end)
end

---@param session_id string
---@param cwd string|nil
---@param title string|nil
---@param cb fun(err: table|nil, session_id: string|nil)|nil
function Session:resume_session(session_id, cwd, title, cb)
	self:_open_existing("session/resume", session_id, cwd, title, cb)
end

---@param session_id string
---@param cwd string|nil
---@param title string|nil
---@param cb fun(err: table|nil, session_id: string|nil)|nil
function Session:load_session(session_id, cwd, title, cb)
	self:_open_existing("session/load", session_id, cwd, title, cb)
end

---@param session_id string|nil
---@param cwd string|nil
---@param cb fun(err: table|nil, new_session_id: string|nil)|nil
function Session:fork_session(session_id, cwd, cb)
	local target_id = session_id or self.session_id
	if not target_id then
		local err = { code = -32602, message = "No active session to fork" }
		self:_emit("error", err.message)
		if cb then
			cb(err, nil)
		end
		return
	end
	self:_open_existing("session/fork", target_id, cwd, self.title .. " (Fork)", cb)
end

---@param cb fun(err: table|nil)|nil
function Session:close_session(cb)
	self.broker:cancel_all_permissions()
	self:_clear_pending_ask()
	local sid = self.session_id
	self.session_id = nil
	self.turns = {}
	self.usage = { used = 0, size = 0 }
	if sid and self.rpc and self.rpc:is_alive() then
		self.rpc:request("session/close", { sessionId = sid }, function(err)
			if self.phase ~= "DEAD" then
				self.phase = "READY"
			end
			self:_emit("phase", self.phase)
			if cb then
				cb(err)
			end
		end)
		return
	end
	if cb then
		cb(nil)
	end
end

function Session:shutdown()
	self.phase = "CLOSING"
	self.broker:cancel_all_permissions()
	self:_clear_pending_ask()
	if self.rpc then
		self.rpc:stop()
		self.rpc = nil
	end
	self.session_id = nil
	self.initialized = false
	self.phase = "IDLE"
	self:_emit("phase", self.phase)
end

--- 优雅重启底层 agy acp 子进程并按需更新 cwd
---@param new_cwd string|nil
---@param cb fun(err: table|nil, session_id: string|nil)|nil
function Session:restart(new_cwd, cb)
	self:shutdown()
	if new_cwd and new_cwd ~= "" then
		self.cwd = new_cwd
	end
	self:new_session(self.cwd, cb)
end

--- 在尚未产生对话轮次且处于空闲态时同步工作区 cwd
---@param new_cwd string
---@return boolean updated
function Session:sync_cwd(new_cwd)
	if not new_cwd or new_cwd == "" or new_cwd == self.cwd then
		return false
	end
	if #self.turns > 0 or self.inflight_prompts > 0 then
		return false
	end
	self.cwd = new_cwd
	self.session_id = nil
	return true
end

---@param blocks table[]|string
---@param display_text string|nil
---@param cb fun(err: table|nil, result: table|nil)|nil
function Session:prompt(blocks, display_text, cb)
	local prompt_blocks = type(blocks) == "string" and { { type = "text", text = blocks } } or blocks
	local preview = display_text
	if not preview then
		local parts = {}
		for _, b in ipairs(prompt_blocks) do
			if b.type == "text" and type(b.text) == "string" then
				table.insert(parts, b.text)
			elseif b.type == "resource" and type(b.resource) == "table" then
				table.insert(parts, string.format("@%s", tostring(b.resource.uri or "context")))
			end
		end
		preview = table.concat(parts, "\n")
	end

	self:ensure_session(function(sess_err, sid)
		if sess_err or not sid then
			if cb then
				cb(sess_err or { code = -32002, message = "Failed to acquire session" }, nil)
			end
			return
		end

		table.insert(self.turns, {
			role = "user",
			text = preview,
			thought = "",
			tools = {},
			tool_index = {},
			plan = {},
			stop_reason = "done",
		})
		self:_ensure_assistant_turn()
		self.inflight_prompts = self.inflight_prompts + 1
		self.phase = "RUNNING"
		self:_emit("update", "user_prompt")
		self:_emit("phase", self.phase)

		self.rpc:request("session/prompt", {
			sessionId = sid,
			prompt = prompt_blocks,
		}, function(err, result)
			self.inflight_prompts = math.max(0, self.inflight_prompts - 1)
			local last_assistant = self.turns[#self.turns]
			if last_assistant and last_assistant.role == "assistant" and (self.inflight_prompts == 0 or err) then
				last_assistant.stop_reason = err and "error" or (result and result.stopReason) or "end_turn"
			end
			if self.inflight_prompts == 0 and self.phase ~= "DEAD" and self.phase ~= "CLOSING" then
				self.phase = self.broker:pending_permission_count() > 0 and "AWAITING_PERMISSION" or "READY"
			end
			if err then
				self:_emit("error", format_rpc_err(err))
			end
			self:_emit("update", "prompt_done")
			self:_emit("phase", self.phase)
			if cb then
				cb(err, result)
			end
		end)
	end)
end

function Session:cancel()
	self.broker:cancel_all_permissions()
	self:_clear_pending_ask()
	if self.session_id and self.rpc and self.rpc:is_alive() then
		self.rpc:notify("session/cancel", { sessionId = self.session_id })
	end
end

---@param config_id "model"|"thought_level"|"mode"|string
---@param value string
---@param cb fun(err: table|nil, config_options: table[]|nil)|nil
---@param opts { skip_save?: boolean, silent_error?: boolean }|nil
function Session:set_config_option(config_id, value, cb, opts)
	opts = opts or {}
	self:ensure_session(function(sess_err, sid)
		if sess_err or not sid then
			if cb then
				cb(sess_err, nil)
			end
			return
		end
		self.rpc:request("session/set_config_option", {
			sessionId = sid,
			configId = config_id,
			value = value,
		}, function(err, result)
			if err then
				if not opts.silent_error then
					self:_emit("error", format_rpc_err(err))
				end
				if cb then
					cb(err, nil)
				end
				return
			end
			if type(result) == "table" and type(result.configOptions) == "table" then
				self:_apply_config_options(result.configOptions)
			end
			if not opts.skip_save then
				local pref_cfg = config.get().preferences
				if
					pref_cfg
					and pref_cfg.persist
					and (config_id == "model" or config_id == "thought_level" or config_id == "mode")
				then
					prefs_mod.set(config_id, value, self.prefs_path)
				end
			end
			self:_emit("update", "config_option_update")
			if cb then
				cb(nil, result and result.configOptions or nil)
			end
		end)
	end)
end

---@param fn fun(event: string, data?: any)
---@return fun() unsubscribe
function Session:subscribe(fn)
	self.next_sub_id = self.next_sub_id + 1
	local id = self.next_sub_id
	self.subscribers[id] = fn
	return function()
		self.subscribers[id] = nil
	end
end

---@return string[]
function Session:get_stderr_logs()
	if not self.rpc then
		return {}
	end
	return self.rpc:get_stderr_logs()
end

---@param opts { cwd?: string, broker_hooks?: AgyBrokerHooks, override_transport_opts?: table, prefs_path?: string }|nil
---@return AgySession
function M.new(opts)
	opts = opts or {}
	local self = setmetatable({
		cwd = opts.cwd or (vim.uv or vim.loop).cwd(),
		phase = "IDLE",
		session_id = nil,
		loading_session_id = nil,
		title = "New Session",
		initialized = false,
		agent_info = nil,
		agent_capabilities = nil,
		config_options = {},
		config_order = {},
		available_commands = {},
		usage = { used = 0, size = 0 },
		turns = {},
		inflight_prompts = 0,
		pending_ask_question = nil,
		seen_ask_ids = {},
		rpc = nil,
		broker = nil,
		connect_waiters = {},
		subscribers = {},
		next_sub_id = 0,
		override_transport_opts = opts.override_transport_opts,
		prefs_path = opts.prefs_path,
	}, Session)

	local broker_hooks = vim.tbl_extend("force", {}, opts.broker_hooks or {})
	local user_perm_cb = broker_hooks.on_permission_state_change
	broker_hooks.on_permission_state_change = function(pending_count)
		if self.phase ~= "DEAD" and self.phase ~= "CLOSING" then
			if pending_count > 0 then
				self.phase = "AWAITING_PERMISSION"
			elseif self.inflight_prompts > 0 then
				self.phase = "RUNNING"
			elseif self.initialized then
				self.phase = "READY"
			end
			self:_emit("phase", self.phase)
		end
		if user_perm_cb then
			user_perm_cb(pending_count)
		end
	end
	self.broker = broker_mod.new(broker_hooks)

	return self
end

return M
