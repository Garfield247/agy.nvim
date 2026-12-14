-- 双窗流式 Chat UI：顶部 Markdown 对话渲染窗（16ms 节流）+ 底部输入窗（斜杠命令补全）
local config = require("agy.config")
local status = require("agy.ui.status")

local M = {}

local uv = vim.uv or vim.loop

local TOOL_ICON = {
	pending = "○",
	in_progress = "◐",
	completed = "✓",
	failed = "✗",
}

---@class AgyChatUI
---@field session AgySession
---@field chat_buf integer|nil
---@field input_buf integer|nil
---@field chat_win integer|nil
---@field input_win integer|nil
---@field flush_timer uv_timer_t|nil
---@field render_dirty boolean
---@field staged_attachments table[]
---@field staged_tags string[]
---@field handlers table<string, fun()>
local ChatUI = {}
ChatUI.__index = ChatUI

---@param text string
---@param prefix string
---@param out string[]
local function append_prefixed_lines(text, prefix, out)
	local lines = vim.split(text, "\n", { plain = true })
	for _, l in ipairs(lines) do
		table.insert(out, prefix .. l)
	end
end

--- 纯函数：将会话结构化轮次渲染为 Markdown 文本行数组（便于无头单测断言）
---@param session AgySession
---@param show_thoughts boolean|nil
---@return string[]
function M.render_turns(session, show_thoughts)
	local lines = {}
	if not session.turns or #session.turns == 0 then
		table.insert(lines, "# Antigravity ACP")
		table.insert(lines, "")
		table.insert(lines, "_Ready. Type a prompt below or run `:AgySend` from any code buffer._")
		table.insert(lines, "")
		table.insert(lines, "- Shortcuts: `gm` Model · `gM` Mode · `gt` Thinking · `gs` Sessions · `gf` Fork · `gn` New · `<C-c>` Cancel")
		return lines
	end

	for idx, turn in ipairs(session.turns) do
		if idx > 1 then
			table.insert(lines, "")
			table.insert(lines, "---")
			table.insert(lines, "")
		end

		if turn.role == "user" then
			table.insert(lines, "## You")
			table.insert(lines, "")
			append_prefixed_lines(turn.text or "", "", lines)
		else
			table.insert(lines, "## Antigravity")
			table.insert(lines, "")

			if show_thoughts ~= false and turn.thought and turn.thought ~= "" then
				table.insert(lines, "> **[Thinking]**")
				append_prefixed_lines(turn.thought, "> ", lines)
				table.insert(lines, "")
			end

			if turn.plan and #turn.plan > 0 then
				table.insert(lines, "**Plan**")
				for _, step in ipairs(turn.plan) do
					local box = step.status == "completed" and "[x]" or (step.status == "in_progress" and "[~]" or "[ ]")
					table.insert(lines, string.format("- %s %s", box, tostring(step.content or "")))
				end
				table.insert(lines, "")
			end

			if turn.tools and #turn.tools > 0 then
				for _, tool in ipairs(turn.tools) do
					local icon = TOOL_ICON[tool.status] or "•"
					local suffix = tool.summary and (" — `" .. tool.summary:gsub("`", "'") .. "`") or ""
					table.insert(lines, string.format("- `%s` **%s** (%s)%s", icon, tool.title, tool.status, suffix))
				end
				table.insert(lines, "")
			end

			if turn.text and turn.text ~= "" then
				append_prefixed_lines(turn.text, "", lines)
			elseif not turn.stop_reason then
				table.insert(lines, "_Generating..._")
			end
		end
	end

	return lines
end

---@param name string
---@return integer
local function create_named_scratch_buf(name)
	local existing = vim.fn.bufnr("^" .. name .. "$")
	if existing ~= -1 and vim.api.nvim_buf_is_valid(existing) then
		pcall(vim.api.nvim_buf_delete, existing, { force = true })
	end
	local buf = vim.api.nvim_create_buf(false, true)
	vim.api.nvim_buf_set_name(buf, name)
	return buf
end

---@param self AgyChatUI
function ChatUI:_ensure_buffers()
	if not self.chat_buf or not vim.api.nvim_buf_is_valid(self.chat_buf) then
		local buf = create_named_scratch_buf("agy://chat")
		vim.bo[buf].buftype = "nofile"
		vim.bo[buf].bufhidden = "hide"
		vim.bo[buf].swapfile = false
		vim.bo[buf].filetype = "markdown"
		vim.bo[buf].modifiable = false
		self.chat_buf = buf
		self:_bind_chat_keymaps(buf)
	end

	if not self.input_buf or not vim.api.nvim_buf_is_valid(self.input_buf) then
		local ibuf = create_named_scratch_buf("agy://prompt")
		vim.bo[ibuf].buftype = "nofile"
		vim.bo[ibuf].bufhidden = "hide"
		vim.bo[ibuf].swapfile = false
		vim.bo[ibuf].filetype = "markdown"
		self.input_buf = ibuf
		self:_bind_input_keymaps(ibuf)
	end
end

---@param self AgyChatUI
---@param buf integer
function ChatUI:_bind_chat_keymaps(buf)
	local km = config.get().keymaps
	local map = function(lhs, fn, desc)
		if lhs and lhs ~= "" then
			vim.keymap.set("n", lhs, fn, { buffer = buf, silent = true, nowait = true, desc = desc })
		end
	end
	map(km.close, function()
		self:close()
	end, "关闭 AGY 面板")
	map(km.cancel, function()
		self.session:cancel()
	end, "中断 AGY 当前轮次")
	map(km.switch_model, function()
		self:run_action("switch_model")
	end, "切换 AGY 模型")
	map(km.switch_mode, function()
		self:run_action("switch_mode")
	end, "切换 AGY 执行模式")
	map(km.switch_effort, function()
		self:run_action("switch_effort")
	end, "切换 AGY 思考挡位")
	map(km.sessions, function()
		self:run_action("sessions")
	end, "加载 AGY 历史会话")
	map(km.fork, function()
		self:run_action("fork")
	end, "分叉当前 AGY 会话")
	map(km.new_session, function()
		self:run_action("new_session")
	end, "新建 AGY 会话")
	map("i", function()
		self:focus_input(true)
	end, "跳至输入框并进入插入模式")
end

---@param self AgyChatUI
---@param buf integer
function ChatUI:_bind_input_keymaps(buf)
	local km = config.get().keymaps
	local map = function(mode, lhs, fn, desc)
		if lhs and lhs ~= "" then
			vim.keymap.set(mode, lhs, fn, { buffer = buf, silent = true, nowait = true, desc = desc })
		end
	end
	map("n", km.send, function()
		self:submit_input()
	end, "发送 Prompt 至 AGY")
	map("i", km.send_insert, function()
		vim.cmd("stopinsert")
		self:submit_input()
	end, "发送 Prompt 至 AGY")
	map({ "n", "i" }, km.cancel, function()
		self.session:cancel()
	end, "中断 AGY 当前轮次")
	map("n", km.close, function()
		self:close()
	end, "关闭 AGY 面板")

	-- 注册斜杠命令 omnifunc（输入 / 后按 <C-x><C-o> 触发）
	vim.bo[buf].omnifunc = "v:lua.require'agy.ui.chat'.complete_slash_commands"
end

---@param name string
function ChatUI:run_action(name)
	local fn = self.handlers[name]
	if fn then
		fn()
	end
end

---@param self AgyChatUI
function ChatUI:_update_winbars()
	if self.chat_win and vim.api.nvim_win_is_valid(self.chat_win) then
		vim.wo[self.chat_win].winbar = status.winbar(self.session)
	end
	if self.input_win and vim.api.nvim_win_is_valid(self.input_win) then
		local attach = #self.staged_tags > 0 and (" [" .. table.concat(self.staged_tags, " ") .. "]") or ""
		local km = config.get().keymaps
		vim.wo[self.input_win].winbar = string.format(
			" Prompt (%s/%s send · %s cancel)%s ",
			km.send,
			km.send_insert,
			km.cancel,
			attach:gsub("%%", "%%%%")
		)
	end
end

--- 立即刷新 Chat Buffer 内容并安全保持自动滚底
function ChatUI:flush_render()
	self.render_dirty = false
	if not self.chat_buf or not vim.api.nvim_buf_is_valid(self.chat_buf) then
		return
	end

	local prev_count = vim.api.nvim_buf_line_count(self.chat_buf)
	local at_bottom = true
	if self.chat_win and vim.api.nvim_win_is_valid(self.chat_win) then
		local cur = vim.api.nvim_win_get_cursor(self.chat_win)[1]
		at_bottom = cur >= math.max(1, prev_count - 2)
	end

	local lines = M.render_turns(self.session, config.get().ui.show_thoughts)
	vim.bo[self.chat_buf].modifiable = true
	vim.api.nvim_buf_set_lines(self.chat_buf, 0, -1, false, lines)
	vim.bo[self.chat_buf].modifiable = false

	if at_bottom and self.chat_win and vim.api.nvim_win_is_valid(self.chat_win) then
		vim.api.nvim_win_set_cursor(self.chat_win, { math.max(1, #lines), 0 })
	end
	self:_update_winbars()
end

--- 按配置的节流间隔合并高频流式 delta，避免主线程重绘抖动
function ChatUI:schedule_render()
	self.render_dirty = true
	local interval = config.get().ui.flush_interval_ms
	if interval <= 0 then
		self:flush_render()
		return
	end
	if self.flush_timer then
		return
	end
	local timer = uv.new_timer()
	if not timer then
		self:flush_render()
		return
	end
	self.flush_timer = timer
	timer:start(interval, 0, function()
		if not timer:is_closing() then
			timer:close()
		end
		self.flush_timer = nil
		vim.schedule(function()
			if self.render_dirty then
				self:flush_render()
			end
		end)
	end)
end

---@return boolean
function ChatUI:is_open()
	return (self.chat_win ~= nil and vim.api.nvim_win_is_valid(self.chat_win))
		or (self.input_win ~= nil and vim.api.nvim_win_is_valid(self.input_win))
end

---@param focus_input boolean|nil
function ChatUI:open(focus_input)
	if self:is_open() then
		self:flush_render()
		if focus_input and self.input_win and vim.api.nvim_win_is_valid(self.input_win) then
			vim.api.nvim_set_current_win(self.input_win)
		end
		return
	end

	self:_ensure_buffers()
	local cfg = config.get().ui
	local width = cfg.width < 1 and math.floor(vim.o.columns * cfg.width) or math.floor(cfg.width)
	width = math.max(36, math.min(width, math.max(36, vim.o.columns - 10)))

	local split_cmd = cfg.position == "left" and "topleft vsplit" or "botright vsplit"
	vim.cmd(split_cmd)
	local cwin = vim.api.nvim_get_current_win()
	vim.api.nvim_win_set_buf(cwin, self.chat_buf)
	vim.api.nvim_win_set_width(cwin, width)
	vim.wo[cwin].wrap = true
	vim.wo[cwin].linebreak = true
	vim.wo[cwin].number = false
	vim.wo[cwin].relativenumber = false
	vim.wo[cwin].signcolumn = "no"
	vim.wo[cwin].conceallevel = 2
	vim.wo[cwin].winfixwidth = true
	self.chat_win = cwin

	vim.cmd("belowright split")
	local iwin = vim.api.nvim_get_current_win()
	vim.api.nvim_win_set_buf(iwin, self.input_buf)
	vim.api.nvim_win_set_height(iwin, cfg.input_height)
	vim.wo[iwin].wrap = true
	vim.wo[iwin].linebreak = true
	vim.wo[iwin].number = false
	vim.wo[iwin].relativenumber = false
	vim.wo[iwin].signcolumn = "no"
	vim.wo[iwin].winfixheight = true
	self.input_win = iwin

	self:flush_render()
	if focus_input == false and vim.api.nvim_win_is_valid(cwin) then
		vim.api.nvim_set_current_win(cwin)
	end
end

function ChatUI:close()
	if self.input_win and vim.api.nvim_win_is_valid(self.input_win) then
		pcall(vim.api.nvim_win_close, self.input_win, true)
	end
	if self.chat_win and vim.api.nvim_win_is_valid(self.chat_win) then
		pcall(vim.api.nvim_win_close, self.chat_win, true)
	end
	self.input_win = nil
	self.chat_win = nil
end

function ChatUI:toggle()
	if self:is_open() then
		self:close()
	else
		self:open(true)
	end
end

---@param insert_mode boolean|nil
function ChatUI:focus_input(insert_mode)
	if not self:is_open() then
		self:open(true)
	elseif self.input_win and vim.api.nvim_win_is_valid(self.input_win) then
		vim.api.nvim_set_current_win(self.input_win)
	end
	if insert_mode then
		vim.cmd("startinsert!")
	end
end

---@param blocks table[]
---@param tags string[]
---@param send_immediately boolean|nil
function ChatUI:attach_context(blocks, tags, send_immediately)
	for _, b in ipairs(blocks) do
		table.insert(self.staged_attachments, b)
	end
	for _, t in ipairs(tags) do
		table.insert(self.staged_tags, t)
	end
	if send_immediately then
		self:open(false)
		self:submit_input()
	else
		self:focus_input(true)
		self:_update_winbars()
	end
end

function ChatUI:submit_input()
	local text = ""
	if self.input_buf and vim.api.nvim_buf_is_valid(self.input_buf) then
		local raw = vim.api.nvim_buf_get_lines(self.input_buf, 0, -1, false)
		text = vim.trim(table.concat(raw, "\n"))
	end

	if text == "" and #self.staged_attachments == 0 then
		vim.notify("[AGY] Prompt is empty.", vim.log.levels.WARN)
		return
	end

	local context = require("agy.context")
	local blocks, display_text = context.build_prompt(text, self.staged_attachments, self.staged_tags)
	self.staged_attachments = {}
	self.staged_tags = {}

	if self.input_buf and vim.api.nvim_buf_is_valid(self.input_buf) then
		vim.api.nvim_buf_set_lines(self.input_buf, 0, -1, false, { "" })
	end
	self:_update_winbars()
	self.session:prompt(blocks, display_text)
end

---@type AgyChatUI|nil
local active_ui_instance = nil

--- 斜杠命令补全回调（供输入窗 omnifunc 调用）
---@param findstart integer
---@param base string
---@return integer|table[]
function M.complete_slash_commands(findstart, base)
	if findstart == 1 then
		local line = vim.api.nvim_get_current_line()
		local col = vim.api.nvim_win_get_cursor(0)[2]
		local prefix = line:sub(1, col)
		local slash = prefix:match("()/%S*$")
		return slash and (slash - 1) or -3
	end
	local items = {}
	local cmds = active_ui_instance and active_ui_instance.session.available_commands or {}
	local q = base:gsub("^/", "")
	for _, cmd in ipairs(cmds) do
		if type(cmd.name) == "string" and (q == "" or cmd.name:find(q, 1, true) == 1) then
			table.insert(items, {
				word = "/" .. cmd.name,
				menu = tostring(cmd.description or ""),
			})
		end
	end
	return items
end

---@param session AgySession
---@param handlers table<string, fun()>|nil
---@return AgyChatUI
function M.new(session, handlers)
	local ui = setmetatable({
		session = session,
		chat_buf = nil,
		input_buf = nil,
		chat_win = nil,
		input_win = nil,
		flush_timer = nil,
		render_dirty = false,
		staged_attachments = {},
		staged_tags = {},
		handlers = handlers or {},
	}, ChatUI)

	active_ui_instance = ui
	session:subscribe(function(event, payload)
		if event == "error" then
			vim.notify("[AGY] " .. tostring(payload), vim.log.levels.ERROR)
		end
		if ui:is_open() then
			ui:schedule_render()
		end
	end)

	return ui
end

return M
