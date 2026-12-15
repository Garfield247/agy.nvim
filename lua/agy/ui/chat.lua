-- 双窗流式 Chat UI：Extmark 高亮渲染、思考折叠、动态 Spinner、自适应高度输入窗与斜杠自动补全
local ac_popup_mod = require("agy.ui.ac_popup")
local config = require("agy.config")
local highlights = require("agy.ui.highlights")
local mentions = require("agy.mentions")
local select_ui = require("agy.ui.select")
local status = require("agy.ui.status")

local M = {}

local uv = vim.uv or vim.loop
local chat_ns = vim.api.nvim_create_namespace("agy_chat_ui")
local input_ns = vim.api.nvim_create_namespace("agy_input_ui")

local TOOL_STYLE = {
	pending = { icon = "○", hl = "AgyToolPending" },
	in_progress = { icon = "◐", hl = "AgyToolRunning" },
	completed = { icon = "✓", hl = "AgyToolDone" },
	failed = { icon = "✗", hl = "AgyToolFailed" },
}

---@class AgyLineMark
---@field line integer 0-based 行号
---@field hl string 高亮组名

---@class AgyChatUI
---@field session AgySession
---@field chat_buf integer|nil
---@field input_buf integer|nil
---@field chat_win integer|nil
---@field input_win integer|nil
---@field prev_win integer|nil
---@field prev_buf integer|nil
---@field layout "split"|"float"
---@field ac_popup AgyAcPopup
---@field ac_suppressed_col integer|nil 用户按 <C-e> 主动收起后暂不重新弹出直到光标移出当前 token
---@field flush_timer uv_timer_t|nil
---@field spinner_timer uv_timer_t|nil
---@field spinner_idx integer
---@field render_dirty boolean
---@field collapse_thoughts boolean
---@field staged_attachments table[]
---@field staged_tags string[]
---@field prompt_history string[]
---@field history_cursor integer
---@field draft_backup string
---@field handlers table<string, fun()>
local ChatUI = {}
ChatUI.__index = ChatUI

---@param text string
---@param prefix string
---@param out string[]
---@param marks AgyLineMark[]|nil
---@param hl_group string|nil
local function append_lines(text, prefix, out, marks, hl_group)
	local lines = vim.split(text, "\n", { plain = true })
	for _, l in ipairs(lines) do
		local line_idx = #out
		table.insert(out, prefix .. l)
		if marks and hl_group then
			table.insert(marks, { line = line_idx, hl = hl_group })
		end
	end
end

--- 纯函数：将对话轮次渲染为 Markdown 文本行数组及 Extmark 高亮清单（100% 可单测）
---@param session AgySession
---@param opts { show_thoughts?: boolean, collapse_thoughts?: boolean, spinner_idx?: integer }|boolean|nil
---@return string[] lines, AgyLineMark[] marks
function M.render_turns(session, opts)
	local show_thoughts = true
	local collapse_thoughts = false
	local spinner_idx = 1
	if type(opts) == "boolean" then
		show_thoughts = opts
	elseif type(opts) == "table" then
		if opts.show_thoughts ~= nil then
			show_thoughts = opts.show_thoughts
		end
		collapse_thoughts = opts.collapse_thoughts == true
		spinner_idx = opts.spinner_idx or 1
	end

	local lines = {}
	---@type AgyLineMark[]
	local marks = {}

	local function push(text, hl)
		local idx = #lines
		table.insert(lines, text)
		if hl then
			table.insert(marks, { line = idx, hl = hl })
		end
	end

	if not session.turns or #session.turns == 0 then
		push(" 󰚩 Antigravity ACP ", "AgyAssistantBadge")
		push("", nil)
		push("Ready. Write a prompt below or run `:AgySend` from any code buffer.", "AgyThoughtText")
		push("", nil)
		push("  gm Model · gM Mode · gt Thinking · gs Sessions · gf Fork · gn New", "AgyPlaceholder")
		push("  zt Fold Thinking · <C-g> Attach File · gx Clear Attach · <Tab> Switch Pane", "AgyPlaceholder")
		return lines, marks
	end

	for idx, turn in ipairs(session.turns) do
		if idx > 1 then
			push("", nil)
			push(string.rep("─", 44), "AgySeparator")
			push("", nil)
		end

		if turn.role == "user" then
			push("  You ", "AgyUserBadge")
			push("", nil)
			append_lines(turn.text or "", "", lines)
		else
			push(" 󰚩 Antigravity ", "AgyAssistantBadge")
			push("", nil)

			if show_thoughts and turn.thought and turn.thought ~= "" then
				local thought_lines = vim.split(turn.thought, "\n", { plain = true })
				if collapse_thoughts then
					push(
						string.format("▸ Thinking (%d line(s) · press `zt` to expand)", #thought_lines),
						"AgyThoughtHeader"
					)
				else
					push("▾ [Thinking]", "AgyThoughtHeader")
					append_lines(turn.thought, "│ ", lines, marks, "AgyThoughtText")
				end
				push("", nil)
			end

			if turn.plan and #turn.plan > 0 then
				push("󰝖 Plan", "AgyPlanHeader")
				for _, step in ipairs(turn.plan) do
					local st = step.status
					local box = st == "completed" and "✓" or (st == "in_progress" and status.spinner(spinner_idx) or "○")
					local hl = st == "completed" and "AgyPlanDone" or (st == "in_progress" and "AgyPlanActive" or "AgyToolPending")
					push(string.format("  %s %s", box, tostring(step.content or "")), hl)
				end
				push("", nil)
			end

			if turn.tools and #turn.tools > 0 then
				for _, tool in ipairs(turn.tools) do
					local ts = TOOL_STYLE[tool.status] or { icon = "•", hl = "AgyToolPending" }
					local icon = tool.status == "in_progress" and status.spinner(spinner_idx) or ts.icon
					local suffix = tool.summary and (" — " .. tool.summary:gsub("\n", " ")) or ""
					push(string.format("  %s %s (%s)%s", icon, tool.title, tool.status, suffix), ts.hl)
				end
				push("", nil)
			end

			if turn.text and turn.text ~= "" then
				append_lines(turn.text, "", lines)
			elseif not turn.stop_reason then
				push(string.format("  %s Generating response...", status.spinner(spinner_idx)), "AgyGenerating")
			end
		end
	end

	return lines, marks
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

---@param buf integer
---@param is_input boolean
local function isolate_buffer_from_external_plugins(buf, is_input)
	vim.bo[buf].buflisted = false
	vim.bo[buf].buftype = "nofile"
	vim.bo[buf].bufhidden = "hide"
	vim.bo[buf].swapfile = false

	-- 彻底屏蔽外部补全/高亮/缩进插件在交互面板内的干扰（避免与 /、@ 原生弹窗抢占菜单与按键）
	vim.b[buf].completion = false
	vim.b[buf].cmp_enabled = false
	vim.b[buf].snacks_indent = false
	vim.b[buf].snacks_words = false
	vim.b[buf].minicursorword_disable = true
	if is_input then
		vim.b[buf].autopairs_enabled = false
		pcall(function()
			vim.bo[buf].completeopt = "menu,menuone,noinsert"
		end)
	end
end

---@param self AgyChatUI
function ChatUI:_ensure_buffers()
	highlights.setup()

	if not self.chat_buf or not vim.api.nvim_buf_is_valid(self.chat_buf) then
		local buf = create_named_scratch_buf("agy://chat")
		isolate_buffer_from_external_plugins(buf, false)
		vim.bo[buf].filetype = "markdown"
		vim.bo[buf].modifiable = false
		self.chat_buf = buf
		self:_bind_chat_keymaps(buf)
	end

	if not self.input_buf or not vim.api.nvim_buf_is_valid(self.input_buf) then
		local ibuf = create_named_scratch_buf("agy://prompt")
		isolate_buffer_from_external_plugins(ibuf, true)
		vim.bo[ibuf].filetype = "agy_prompt"
		self.input_buf = ibuf
		self:_bind_input_keymaps(ibuf)
		self:_setup_input_autocmds(ibuf)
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
	map("Q", function()
		self:close()
	end, "关闭 AGY 面板")
	map("S", "<nop>", "禁用只读对话窗保存")
	map(km.cancel, function()
		self.session:cancel()
	end, "中断 AGY 当前轮次")
	map(km.switch_pane, function()
		self:switch_pane()
	end, "切换至输入框")
	map(km.toggle_layout, function()
		self:toggle_layout()
	end, "切换分屏/浮窗布局")
	map(km.toggle_thoughts, function()
		self:toggle_thoughts()
	end, "展开/折叠思考过程")
	map(km.attach_file, function()
		self:pick_file_attachment()
	end, "附加文件上下文")
	map(km.clear_attachments, function()
		self:clear_attachments()
	end, "清空暂存附件")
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
	local cfg = config.get()
	local km = cfg.keymaps
	local map = function(mode, lhs, fn, desc)
		if lhs and lhs ~= "" then
			vim.keymap.set(mode, lhs, fn, { buffer = buf, silent = true, nowait = true, desc = desc })
		end
	end

	map("n", km.send, function()
		self:submit_input()
	end, "发送 Prompt 至 AGY")
	map("i", km.send_insert, function()
		self.ac_popup:close()
		vim.cmd("stopinsert")
		self:submit_input()
	end, "发送 Prompt 至 AGY")

	map({ "n", "i" }, km.cancel, function()
		self.ac_popup:close()
		self.session:cancel()
	end, "中断 AGY 当前轮次")
	map("n", km.close, function()
		self:close()
	end, "关闭 AGY 面板")
	map("n", "Q", function()
		self:close()
	end, "关闭 AGY 面板")
	map("n", "S", function()
		self:submit_input()
	end, "发送 Prompt 至 AGY")
	map("n", km.switch_pane, function()
		self:switch_pane()
	end, "切换至对话窗")
	map("n", km.toggle_layout, function()
		self:toggle_layout()
	end, "切换分屏/浮窗布局")
	map("n", km.attach_file, function()
		self:pick_file_attachment()
	end, "附加文件上下文")
	map("i", "<C-g>", function()
		self.ac_popup:close()
		vim.cmd("stopinsert")
		self:pick_file_attachment()
	end, "附加文件上下文")
	map("n", km.clear_attachments, function()
		self:clear_attachments()
	end, "清空暂存附件")

	-- 对齐补全弹窗按键习惯（由专属 ac_popup 浮窗承接，不与外部插件及原生 pum 冲突）
	vim.keymap.set("i", "<C-j>", function()
		if self.ac_popup:is_open() then
			vim.schedule(function()
				self.ac_popup:move(1)
			end)
			return ""
		end
		return "<C-j>"
	end, { buffer = buf, expr = true, silent = true, desc = "补全下一项" })

	vim.keymap.set("i", "<C-k>", function()
		if self.ac_popup:is_open() then
			vim.schedule(function()
				self.ac_popup:move(-1)
			end)
			return ""
		end
		return "<C-k>"
	end, { buffer = buf, expr = true, silent = true, desc = "补全上一项" })

	vim.keymap.set("i", "<Down>", function()
		if self.ac_popup:is_open() then
			vim.schedule(function()
				self.ac_popup:move(1)
			end)
			return ""
		end
		return "<Down>"
	end, { buffer = buf, expr = true, silent = true, desc = "补全下一项" })

	vim.keymap.set("i", "<Up>", function()
		if self.ac_popup:is_open() then
			vim.schedule(function()
				self.ac_popup:move(-1)
			end)
			return ""
		end
		return "<Up>"
	end, { buffer = buf, expr = true, silent = true, desc = "补全上一项" })

	vim.keymap.set("i", "<Tab>", function()
		if self.ac_popup:is_open() then
			vim.schedule(function()
				self:_accept_ac_item()
			end)
			return ""
		end
		return "<Tab>"
	end, { buffer = buf, expr = true, silent = true, desc = "确认补全选中项" })

	vim.keymap.set("i", "<S-Tab>", function()
		if self.ac_popup:is_open() then
			vim.schedule(function()
				self.ac_popup:move(-1)
			end)
			return ""
		end
		return "<S-Tab>"
	end, { buffer = buf, expr = true, silent = true, desc = "补全上一项" })

	vim.keymap.set("i", "<CR>", function()
		if self.ac_popup:is_open() then
			vim.schedule(function()
				self:_accept_ac_item()
			end)
			return ""
		end
		if cfg.ui.submit_on_enter_insert then
			vim.schedule(function()
				vim.cmd("stopinsert")
				self:submit_input()
			end)
			return ""
		end
		return "<CR>"
	end, { buffer = buf, expr = true, silent = true, desc = "确认补全或换行/发送" })

	vim.keymap.set("i", "<C-e>", function()
		if self.ac_popup:is_open() then
			vim.schedule(function()
				self.ac_suppressed_col = self.ac_popup.trigger_col
				self.ac_popup:close()
			end)
			return ""
		end
		return "<C-e>"
	end, { buffer = buf, expr = true, silent = true, desc = "收起补全弹窗" })

	-- 历史 Prompt 上下回溯（Insert 模式下若补全弹窗开启则让渡给弹窗上下选择）
	vim.keymap.set("n", "<C-p>", function()
		self:navigate_history(-1)
	end, { buffer = buf, silent = true, nowait = true, desc = "上一条历史 Prompt" })
	vim.keymap.set("n", "<C-n>", function()
		self:navigate_history(1)
	end, { buffer = buf, silent = true, nowait = true, desc = "下一条历史 Prompt" })
	vim.keymap.set("i", "<C-p>", function()
		if self.ac_popup:is_open() then
			vim.schedule(function()
				self.ac_popup:move(-1)
			end)
			return ""
		end
		vim.schedule(function()
			self:navigate_history(-1)
		end)
		return ""
	end, { buffer = buf, expr = true, silent = true, desc = "上一条历史 Prompt / 补全上一项" })
	vim.keymap.set("i", "<C-n>", function()
		if self.ac_popup:is_open() then
			vim.schedule(function()
				self.ac_popup:move(1)
			end)
			return ""
		end
		vim.schedule(function()
			self:navigate_history(1)
		end)
		return ""
	end, { buffer = buf, expr = true, silent = true, desc = "下一条历史 Prompt / 补全下一项" })

	vim.bo[buf].omnifunc = "v:lua.require'agy.ui.chat'.complete_slash_commands"
end

--- 检测光标前是否有未闭合的 / 或 @ token 并实时更新浮窗候选集
---@param self AgyChatUI
function ChatUI:_update_ac_popup()
	if not self.input_buf or not vim.api.nvim_buf_is_valid(self.input_buf) then
		return
	end
	if not self.input_win or not vim.api.nvim_win_is_valid(self.input_win) then
		return
	end
	if vim.api.nvim_get_current_win() ~= self.input_win or vim.fn.mode() ~= "i" then
		self.ac_popup:close()
		return
	end

	local row, col = unpack(vim.api.nvim_win_get_cursor(self.input_win))
	local line = vim.api.nvim_buf_get_lines(self.input_buf, row - 1, row, false)[1] or ""
	local prefix = line:sub(1, col)

	local slash = prefix:match("^%s*()/%S*$")
	if slash then
		if self.ac_suppressed_col == slash then
			return
		end
		self.ac_suppressed_col = nil
		local items = mentions.complete_slash(prefix:sub(slash), self.session.available_commands)
		self.ac_popup:show(self.input_win, "slash", slash, items)
		return
	end

	local at_pos = prefix:match("^()@[^%s]*$") or prefix:match("%s()@[^%s]*$")
	if at_pos then
		if self.ac_suppressed_col == at_pos then
			return
		end
		self.ac_suppressed_col = nil
		local items = mentions.complete_at(prefix:sub(at_pos), self.session.cwd)
		self.ac_popup:show(self.input_win, "at", at_pos, items)
		return
	end

	self.ac_suppressed_col = nil
	self.ac_popup:close()
end

--- 确认插入当前选中的补全项；若为无参本地指令则立即执行，若为 @dir/ 则无缝继续钻取子目录
---@return boolean accepted
function ChatUI:_accept_ac_item()
	local item = self.ac_popup:current_item()
	if not item or not self.input_buf or not vim.api.nvim_buf_is_valid(self.input_buf) then
		return false
	end

	local trigger_col = self.ac_popup.trigger_col
	if item.local_action then
		local action = item.local_action
		self.ac_popup:close()
		vim.api.nvim_buf_set_lines(self.input_buf, 0, -1, false, { "" })
		self:_refresh_input_decorations()
		vim.cmd("stopinsert")
		self:run_action(action)
		return true
	end

	local win = self.input_win
	if not win or not vim.api.nvim_win_is_valid(win) then
		return false
	end
	local row, col = unpack(vim.api.nvim_win_get_cursor(win))
	local line = vim.api.nvim_buf_get_lines(self.input_buf, row - 1, row, false)[1] or ""
	local before = line:sub(1, math.max(0, trigger_col - 1))
	local token_end = line:find("%s", col + 1) or (#line + 1)
	local after = line:sub(token_end)
	if item.word:sub(-1) == " " and after:sub(1, 1) == " " then
		after = after:sub(2)
	end
	local new_line = before .. item.word .. after
	local new_col = #before + #item.word

	vim.api.nvim_buf_set_lines(self.input_buf, row - 1, row, false, { new_line })
	vim.api.nvim_win_set_cursor(win, { row, new_col })
	self:_refresh_input_decorations()

	if item.word:match("^@.*/$") then
		self:_update_ac_popup()
	else
		self.ac_popup:close()
	end
	return true
end

---@param self AgyChatUI
---@param buf integer
function ChatUI:_setup_input_autocmds(buf)
	local group = vim.api.nvim_create_augroup("AgyInputUI_" .. tostring(buf), { clear = true })
	vim.api.nvim_create_autocmd({ "TextChanged", "TextChangedI", "BufEnter" }, {
		group = group,
		buffer = buf,
		callback = function()
			self:_refresh_input_decorations()
		end,
	})

	vim.api.nvim_create_autocmd({ "TextChangedI", "CursorMovedI" }, {
		group = group,
		buffer = buf,
		callback = function()
			self:_update_ac_popup()
		end,
	})

	vim.api.nvim_create_autocmd({ "InsertLeave", "BufLeave" }, {
		group = group,
		buffer = buf,
		callback = function()
			self.ac_suppressed_col = nil
			self.ac_popup:close()
		end,
	})
end

--- 根据输入内容自动伸缩输入窗高度、绘制 Placeholder 与 @ / / 行内高亮
---@param self AgyChatUI
function ChatUI:_refresh_input_decorations()
	if not self.input_buf or not vim.api.nvim_buf_is_valid(self.input_buf) then
		return
	end
	local lines = vim.api.nvim_buf_get_lines(self.input_buf, 0, -1, false)
	vim.api.nvim_buf_clear_namespace(self.input_buf, input_ns, 0, -1)

	local is_empty = #lines == 0 or (#lines == 1 and vim.trim(lines[1]) == "")
	if is_empty then
		vim.api.nvim_buf_set_extmark(self.input_buf, input_ns, 0, 0, {
			virt_text = {
				{ "Ask Antigravity... (/ cmd · @ file/buffer/rules · <C-s>/<CR> send)", "AgyPlaceholder" },
			},
			virt_text_pos = "overlay",
		})
	else
		for idx, l in ipairs(lines) do
			local row = idx - 1
			if idx == 1 then
				local s_start, s_end = l:find("^%s*/[%w_%-]+")
				if s_start and s_end then
					vim.api.nvim_buf_set_extmark(self.input_buf, input_ns, row, s_start - 1, {
						end_col = s_end,
						hl_group = "AgySlashCmd",
					})
				end
			end
			local scan_pos = 1
			while true do
				local m_start, m_end = l:find("@[^%s]+", scan_pos)
				if not m_start then
					break
				end
				if m_start == 1 or l:sub(m_start - 1, m_start - 1):match("%s") then
					vim.api.nvim_buf_set_extmark(self.input_buf, input_ns, row, m_start - 1, {
						end_col = m_end,
						hl_group = "AgyMention",
					})
				end
				scan_pos = m_end + 1
			end
		end
	end

	if self.input_win and vim.api.nvim_win_is_valid(self.input_win) then
		local ui_cfg = config.get().ui
		local desired = math.max(ui_cfg.input_min_height, math.min(ui_cfg.input_max_height, #lines + 1))
		if vim.api.nvim_win_get_height(self.input_win) ~= desired then
			if self.layout == "float" then
				self:_relayout_float(desired)
			else
				pcall(vim.api.nvim_win_set_height, self.input_win, desired)
			end
		end
	end
end

---@param delta integer -1 向更早历史翻，+1 向最新翻
function ChatUI:navigate_history(delta)
	if #self.prompt_history == 0 or not self.input_buf or not vim.api.nvim_buf_is_valid(self.input_buf) then
		return
	end
	if self.history_cursor == 0 and delta < 0 then
		self.draft_backup = table.concat(vim.api.nvim_buf_get_lines(self.input_buf, 0, -1, false), "\n")
		self.history_cursor = #self.prompt_history
	elseif self.history_cursor > 0 then
		self.history_cursor = self.history_cursor + delta
		if self.history_cursor < 1 then
			self.history_cursor = 1
		elseif self.history_cursor > #self.prompt_history then
			self.history_cursor = 0
		end
	else
		return
	end

	local text = self.history_cursor > 0 and self.prompt_history[self.history_cursor] or self.draft_backup
	local new_lines = vim.split(text or "", "\n", { plain = true })
	vim.api.nvim_buf_set_lines(self.input_buf, 0, -1, false, new_lines)
	if self.input_win and vim.api.nvim_win_is_valid(self.input_win) then
		local last_line = math.max(1, #new_lines)
		vim.api.nvim_win_set_cursor(self.input_win, { last_line, #new_lines[last_line] })
	end
	self:_refresh_input_decorations()
end

function ChatUI:toggle_thoughts()
	self.collapse_thoughts = not self.collapse_thoughts
	self:flush_render()
end

function ChatUI:clear_attachments()
	self.staged_attachments = {}
	self.staged_tags = {}
	self:_update_winbars()
	vim.notify("[AGY] Cleared staged attachments.", vim.log.levels.INFO)
end

--- 从已打开 Buffer 或当前工作区文件列表选择附加为上下文
function ChatUI:pick_file_attachment()
	local seen = {}
	local candidates = {}

	for _, buf in ipairs(vim.api.nvim_list_bufs()) do
		if vim.api.nvim_buf_is_loaded(buf) and vim.bo[buf].buftype == "" then
			local name = vim.api.nvim_buf_get_name(buf)
			if name ~= "" and not seen[name] then
				seen[name] = true
				table.insert(candidates, {
					label = "● " .. vim.fn.fnamemodify(name, ":.") .. " (open buffer)",
					path = name,
					buf = buf,
				})
			end
		end
	end

	local cwd = self.session.cwd
	local files = vim.fn.globpath(cwd, "**/*", false, true)
	local added = 0
	for _, path in ipairs(files) do
		if added >= 80 then
			break
		end
		if vim.fn.isdirectory(path) == 0 and not seen[path] and not path:find("/.git/", 1, true) then
			seen[path] = true
			added = added + 1
			table.insert(candidates, {
				label = "  " .. vim.fn.fnamemodify(path, ":."),
				path = path,
				buf = nil,
			})
		end
	end

	if #candidates == 0 then
		vim.notify("[AGY] No workspace files found to attach.", vim.log.levels.INFO)
		return
	end

	select_ui.open(candidates, {
		prompt = "󰈙 AGY Attach File Context",
		filterable = true,
		format_item = function(item)
			return item.label
		end,
	}, function(choice)
		if not choice then
			return
		end
		local context = require("agy.context")
		local target_buf = choice.buf
		local temp_loaded = false
		if not target_buf then
			target_buf = vim.fn.bufadd(choice.path)
			vim.fn.bufload(target_buf)
			temp_loaded = true
		end
		local block, tag = context.collect_buffer(target_buf)
		if temp_loaded then
			pcall(vim.api.nvim_buf_delete, target_buf, { force = false })
		end
		self:attach_context({ block }, { tag }, false)
	end)
end

function ChatUI:switch_pane()
	local cur = vim.api.nvim_get_current_win()
	if cur == self.chat_win and self.input_win and vim.api.nvim_win_is_valid(self.input_win) then
		vim.api.nvim_set_current_win(self.input_win)
	elseif self.chat_win and vim.api.nvim_win_is_valid(self.chat_win) then
		vim.cmd("stopinsert")
		vim.api.nvim_set_current_win(self.chat_win)
	end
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
	local km = config.get().keymaps
	if self.layout == "float" then
		if self.chat_win and vim.api.nvim_win_is_valid(self.chat_win) then
			pcall(vim.api.nvim_win_set_config, self.chat_win, {
				title = status.float_title_chunks(self.session, self.spinner_idx),
				title_pos = "center",
			})
		end
		if self.input_win and vim.api.nvim_win_is_valid(self.input_win) then
			local attach = #self.staged_tags > 0 and (" [" .. table.concat(self.staged_tags, " ") .. "] (gx clear)") or ""
			local chunks = {
				{
					string.format(
						" 󰭹 Prompt (%s/%s send · %s cancel · %s pane · %s layout) ",
						km.send,
						km.send_insert,
						km.cancel,
						km.switch_pane,
						km.toggle_layout
					),
					"AgyInputWinbar",
				},
			}
			if attach ~= "" then
				table.insert(chunks, { attach .. " ", "AgyInputAttach" })
			end
			pcall(vim.api.nvim_win_set_config, self.input_win, {
				title = chunks,
				title_pos = "left",
			})
		end
		return
	end

	if self.chat_win and vim.api.nvim_win_is_valid(self.chat_win) then
		vim.wo[self.chat_win].winbar = status.winbar(self.session, self.spinner_idx)
	end
	if self.input_win and vim.api.nvim_win_is_valid(self.input_win) then
		local attach = #self.staged_tags > 0
			and string.format("%%#AgyInputAttach# [%s] (gx clear)%%*", table.concat(self.staged_tags, " "))
			or ""
		vim.wo[self.input_win].winbar = string.format(
			"%%#AgyInputWinbar# 󰭹 Prompt (%s/%s send · %s cancel · %s pane)%%*%s%%=",
			km.send,
			km.send_insert,
			km.cancel,
			km.switch_pane,
			attach:gsub("%%", "%%%%")
		)
	end
end

---@param self AgyChatUI
function ChatUI:_sync_spinner()
	local active = self.session.phase == "RUNNING" or self.session.phase == "CONNECTING"
	if active then
		if self.spinner_timer then
			return
		end
		local timer = uv.new_timer()
		if not timer then
			return
		end
		self.spinner_timer = timer
		timer:start(100, 100, function()
			self.spinner_idx = self.spinner_idx + 1
			vim.schedule(function()
				if self.session.phase ~= "RUNNING" and self.session.phase ~= "CONNECTING" then
					self:_stop_spinner()
					if self:is_open() then
						self:flush_render()
					else
						pcall(vim.cmd, "redrawstatus")
					end
					return
				end
				if self:is_open() then
					self:flush_render()
				else
					-- 面板收起后台运行时，驱动状态栏重绘以保持 Lualine 动效刷新
					pcall(vim.cmd, "redrawstatus")
				end
			end)
		end)
	else
		self:_stop_spinner()
	end
end

---@param self AgyChatUI
function ChatUI:_stop_spinner()
	if self.spinner_timer then
		if not self.spinner_timer:is_closing() then
			self.spinner_timer:stop()
			self.spinner_timer:close()
		end
		self.spinner_timer = nil
	end
end

--- 立即刷新 Chat Buffer 内容、高亮 Extmarks 与智能滚底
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

	local lines, marks = M.render_turns(self.session, {
		show_thoughts = config.get().ui.show_thoughts,
		collapse_thoughts = self.collapse_thoughts,
		spinner_idx = self.spinner_idx,
	})
	vim.bo[self.chat_buf].modifiable = true
	vim.api.nvim_buf_set_lines(self.chat_buf, 0, -1, false, lines)
	vim.bo[self.chat_buf].modifiable = false

	vim.api.nvim_buf_clear_namespace(self.chat_buf, chat_ns, 0, -1)
	for _, m in ipairs(marks) do
		if m.line >= 0 and m.line < #lines then
			vim.api.nvim_buf_set_extmark(self.chat_buf, chat_ns, m.line, 0, {
				line_hl_group = m.hl,
				end_row = m.line,
				end_col = #lines[m.line + 1],
				hl_group = m.hl,
			})
		end
	end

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

--- 纯函数：计算居中双浮窗（上方 Chat + 下方 Input）的精确几何坐标（均含 2 行边框占用）
---@param input_height integer
---@return { width: integer, col: integer, chat_row: integer, chat_height: integer, input_row: integer, input_height: integer }
function M.compute_float_geometry(input_height)
	local cfg = config.get().ui
	local fcfg = cfg.float or { width = 0.82, height = 0.82 }
	local avail_cols = math.max(44, vim.o.columns)
	local avail_lines = math.max(16, vim.o.lines - vim.o.cmdheight - 2)

	local total_w = fcfg.width < 1 and math.floor(avail_cols * fcfg.width) or math.floor(fcfg.width)
	total_w = math.max(46, math.min(total_w, avail_cols - 4))

	local total_h = fcfg.height < 1 and math.floor(avail_lines * fcfg.height) or math.floor(fcfg.height)
	total_h = math.max(14, math.min(total_h, avail_lines - 2))

	local in_h = math.max(cfg.input_min_height, math.min(cfg.input_max_height, tonumber(input_height) or cfg.input_min_height))
	-- 两块浮窗各有上下边框（共 4 行），保留至少 6 行给 Chat 内容区
	local chat_h = math.max(6, total_h - in_h - 4)
	if chat_h + in_h + 4 > avail_lines then
		in_h = math.max(2, avail_lines - chat_h - 4)
	end

	local start_row = math.max(1, math.floor((avail_lines - (chat_h + in_h + 4)) / 2))
	local start_col = math.max(0, math.floor((avail_cols - total_w) / 2))

	return {
		width = total_w,
		col = start_col,
		chat_row = start_row,
		chat_height = chat_h,
		input_row = start_row + chat_h + 2,
		input_height = in_h,
	}
end

---@param self AgyChatUI
---@param input_height integer|nil
function ChatUI:_relayout_float(input_height)
	if self.layout ~= "float" then
		return
	end
	local cfg = config.get().ui
	local border = (cfg.float and cfg.float.border) or "rounded"
	local in_h = input_height
	if not in_h and self.input_buf and vim.api.nvim_buf_is_valid(self.input_buf) then
		local count = vim.api.nvim_buf_line_count(self.input_buf)
		in_h = math.max(cfg.input_min_height, math.min(cfg.input_max_height, count + 1))
	end
	local geom = M.compute_float_geometry(in_h or cfg.input_min_height)

	if self.chat_win and vim.api.nvim_win_is_valid(self.chat_win) then
		pcall(vim.api.nvim_win_set_config, self.chat_win, {
			relative = "editor",
			row = geom.chat_row,
			col = geom.col,
			width = geom.width,
			height = geom.chat_height,
			border = border,
		})
	end
	if self.input_win and vim.api.nvim_win_is_valid(self.input_win) then
		pcall(vim.api.nvim_win_set_config, self.input_win, {
			relative = "editor",
			row = geom.input_row,
			col = geom.col,
			width = geom.width,
			height = geom.input_height,
			border = border,
		})
	end
end

---@param win integer
local function apply_common_win_opts(win)
	vim.wo[win].wrap = true
	vim.wo[win].linebreak = true
	vim.wo[win].number = false
	vim.wo[win].relativenumber = false
	vim.wo[win].signcolumn = "no"
	vim.wo[win].foldcolumn = "0"
	vim.wo[win].statuscolumn = ""
	vim.wo[win].spell = false
	vim.wo[win].list = false
end

---@param focus_input boolean|nil
---@param layout_override "split"|"float"|nil
function ChatUI:open(focus_input, layout_override)
	if layout_override == "split" or layout_override == "float" then
		if self:is_open() and self.layout ~= layout_override then
			self:close()
		end
		self.layout = layout_override
	end

	if self:is_open() then
		self:flush_render()
		self:_refresh_input_decorations()
		if focus_input and self.input_win and vim.api.nvim_win_is_valid(self.input_win) then
			vim.api.nvim_set_current_win(self.input_win)
		end
		return
	end

	-- 记录打开前的源码窗口与源码 Buffer，关闭面板后自动交还焦点，并供 @buffer/@diagnostics 解析
	local caller_win = vim.api.nvim_get_current_win()
	self.prev_win = caller_win
	local caller_buf = vim.api.nvim_win_get_buf(caller_win)
	if vim.api.nvim_buf_is_valid(caller_buf) and vim.bo[caller_buf].buftype == "" then
		self.prev_buf = caller_buf
	end

	self:_ensure_buffers()
	local cfg = config.get().ui
	local cwin, iwin

	if self.layout == "float" then
		local border = (cfg.float and cfg.float.border) or "rounded"
		local geom = M.compute_float_geometry(cfg.input_min_height)
		cwin = vim.api.nvim_open_win(self.chat_buf, false, {
			relative = "editor",
			row = geom.chat_row,
			col = geom.col,
			width = geom.width,
			height = geom.chat_height,
			style = "minimal",
			border = border,
			title = status.float_title_chunks(self.session, self.spinner_idx),
			title_pos = "center",
			zindex = 120,
		})
		vim.wo[cwin].winhighlight = "Normal:NormalFloat,FloatBorder:AgyFloatBorder,CursorLine:NONE"

		iwin = vim.api.nvim_open_win(self.input_buf, true, {
			relative = "editor",
			row = geom.input_row,
			col = geom.col,
			width = geom.width,
			height = geom.input_height,
			style = "minimal",
			border = border,
			title = { { " 󰭹 Prompt ", "AgyInputWinbar" } },
			title_pos = "left",
			zindex = 120,
		})
		vim.wo[iwin].winhighlight = "Normal:NormalFloat,FloatBorder:AgyInputFloatBorder"
	else
		local width = cfg.width < 1 and math.floor(vim.o.columns * cfg.width) or math.floor(cfg.width)
		width = math.max(38, math.min(width, math.max(38, vim.o.columns - 10)))

		local split_cmd = cfg.position == "left" and "topleft vsplit" or "botright vsplit"
		vim.cmd(split_cmd)
		cwin = vim.api.nvim_get_current_win()
		vim.api.nvim_win_set_buf(cwin, self.chat_buf)
		vim.api.nvim_win_set_width(cwin, width)
		vim.wo[cwin].winfixwidth = true

		vim.cmd("belowright split")
		iwin = vim.api.nvim_get_current_win()
		vim.api.nvim_win_set_buf(iwin, self.input_buf)
		vim.api.nvim_win_set_height(iwin, cfg.input_min_height)
		vim.wo[iwin].winfixheight = true
	end

	apply_common_win_opts(cwin)
	vim.wo[cwin].conceallevel = 2
	vim.wo[cwin].cursorline = false
	apply_common_win_opts(iwin)

	self.chat_win = cwin
	self.input_win = iwin

	-- 任一伴生窗口被用户直接 :q / Q 关闭时，自动同步清理另一窗口防止半残布局
	local win_group = vim.api.nvim_create_augroup("AgyWinPair_" .. tostring(cwin), { clear = true })
	vim.api.nvim_create_autocmd("WinClosed", {
		group = win_group,
		pattern = { tostring(cwin), tostring(iwin) },
		once = true,
		callback = function()
			vim.schedule(function()
				if self.closing then
					return
				end
				self:close()
			end)
		end,
	})
	if self.layout == "float" then
		vim.api.nvim_create_autocmd("VimResized", {
			group = win_group,
			callback = function()
				if self:is_open() and self.layout == "float" then
					self:_relayout_float()
				end
			end,
		})
	end

	self:flush_render()
	self:_refresh_input_decorations()
	self:_sync_spinner()

	if focus_input == false and vim.api.nvim_win_is_valid(cwin) then
		vim.api.nvim_set_current_win(cwin)
	end

	-- 后台静默预热会话：面板立即可见，Winbar 模型/模式与斜杠命令自动就绪
	if cfg.auto_warmup and self.session.phase == "IDLE" and not self.session.session_id then
		self.session:ensure_session(function() end)
	end
end

---@param target "split"|"float"|nil
function ChatUI:toggle_layout(target)
	local next_layout = target
	if next_layout ~= "split" and next_layout ~= "float" then
		next_layout = self.layout == "float" and "split" or "float"
	end
	local was_open = self:is_open()
	if was_open then
		self:close()
	end
	self.layout = next_layout
	if was_open then
		self:open(true)
	end
	vim.notify("[AGY] Layout -> " .. next_layout, vim.log.levels.INFO)
end

function ChatUI:close()
	if self.closing then
		return
	end
	self.closing = true
	self.ac_popup:close()
	if self.input_win and vim.api.nvim_win_is_valid(self.input_win) then
		pcall(vim.api.nvim_win_close, self.input_win, true)
	end
	if self.chat_win and vim.api.nvim_win_is_valid(self.chat_win) then
		pcall(vim.api.nvim_win_close, self.chat_win, true)
	end
	self.input_win = nil
	self.chat_win = nil

	if self.prev_win and vim.api.nvim_win_is_valid(self.prev_win) then
		pcall(vim.api.nvim_set_current_win, self.prev_win)
	end
	self.prev_win = nil
	self.closing = false
	self:_sync_spinner()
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

	-- 客户端本地快捷指令（如 /model、/new、/fork）直接在本地路由执行，不消耗大模型轮次
	local local_cmd = mentions.match_local_command(text)
	if local_cmd and #self.staged_attachments == 0 then
		if self.input_buf and vim.api.nvim_buf_is_valid(self.input_buf) then
			vim.api.nvim_buf_set_lines(self.input_buf, 0, -1, false, { "" })
			self:_refresh_input_decorations()
		end
		self:run_action(local_cmd.action)
		return
	end

	if text ~= "" and self.prompt_history[#self.prompt_history] ~= text then
		table.insert(self.prompt_history, text)
	end
	self.history_cursor = 0
	self.draft_backup = ""

	-- 解析正文中内联的 @file / @buffer / @diagnostics / @rules:* 为标准 ACP resource 块
	local mention_blocks, mention_tags = mentions.resolve_mentions(text, {
		cwd = self.session.cwd,
		prev_buf = self.prev_buf,
	})
	local all_attachments = {}
	for _, b in ipairs(self.staged_attachments) do
		table.insert(all_attachments, b)
	end
	for _, b in ipairs(mention_blocks) do
		table.insert(all_attachments, b)
	end
	local all_tags = {}
	for _, t in ipairs(self.staged_tags) do
		table.insert(all_tags, t)
	end
	for _, t in ipairs(mention_tags) do
		if not vim.tbl_contains(all_tags, t) then
			table.insert(all_tags, t)
		end
	end

	local context = require("agy.context")
	local blocks, display_text = context.build_prompt(text, all_attachments, all_tags)
	self.staged_attachments = {}
	self.staged_tags = {}

	if self.input_buf and vim.api.nvim_buf_is_valid(self.input_buf) then
		vim.api.nvim_buf_set_lines(self.input_buf, 0, -1, false, { "" })
		self:_refresh_input_decorations()
	end
	self:_update_winbars()
	self.session:prompt(blocks, display_text)
end

---@type AgyChatUI|nil
local active_ui_instance = nil

--- 斜杠与 @ 引用补全回调（支持输入窗内手工 <C-x><C-o> 或自动补全调用）
---@param findstart integer
---@param base string
---@return integer|table[]
function M.complete_slash_commands(findstart, base)
	if findstart == 1 then
		local line = vim.api.nvim_get_current_line()
		local col = vim.api.nvim_win_get_cursor(0)[2]
		local prefix = line:sub(1, col)
		local slash = prefix:match("^%s*()/%S*$")
		if slash then
			return slash - 1
		end
		local at_pos = prefix:match("^()@[^%s]*$") or prefix:match("%s()@[^%s]*$")
		return at_pos and (at_pos - 1) or -3
	end
	if base:sub(1, 1) == "@" then
		local cwd = active_ui_instance and active_ui_instance.session.cwd or uv.cwd()
		return mentions.complete_at(base, cwd)
	end
	local cmds = active_ui_instance and active_ui_instance.session.available_commands or {}
	return mentions.complete_slash(base, cmds)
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
		prev_win = nil,
		prev_buf = nil,
		layout = config.get().ui.layout or "split",
		ac_popup = ac_popup_mod.new(),
		ac_suppressed_col = nil,
		flush_timer = nil,
		spinner_timer = nil,
		spinner_idx = 1,
		render_dirty = false,
		collapse_thoughts = config.get().ui.collapse_thoughts,
		staged_attachments = {},
		staged_tags = {},
		prompt_history = {},
		history_cursor = 0,
		draft_backup = "",
		handlers = handlers or {},
	}, ChatUI)

	active_ui_instance = ui
	session:subscribe(function(event, payload)
		if event == "error" then
			vim.notify("[AGY] " .. tostring(payload), vim.log.levels.ERROR)
		end
		if event == "phase" then
			ui:_sync_spinner()
		end
		if event == "update" and payload == "prompt_done" and not ui:is_open() and config.get().ui.notify_on_background_done then
			local last = session.turns[#session.turns]
			local snippet = last and last.text and vim.trim(last.text):gsub("%s+", " ") or ""
			if #snippet > 72 then
				snippet = snippet:sub(1, 71) .. "…"
			end
			local suffix = snippet ~= "" and (": " .. snippet) or ""
			vim.notify("[AGY] Background turn finished" .. suffix, vim.log.levels.INFO)
		end
		if ui:is_open() then
			ui:schedule_render()
		end
	end)

	return ui
end

return M
