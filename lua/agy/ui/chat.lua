-- 双窗流式 Chat UI：Extmark 高亮渲染、思考折叠、动态 Spinner、自适应高度输入窗与斜杠自动补全
local ac_popup_mod = require("agy.ui.ac_popup")
local ask_question_ui = require("agy.ui.ask_question")
local config = require("agy.config")
local help_palette = require("agy.ui.help_palette")
local highlights = require("agy.ui.highlights")
local history_mod = require("agy.history")
local i18n = require("agy.i18n")
local mentions = require("agy.mentions")
local prefs_mod = require("agy.prefs")
local review = require("agy.ui.review")
local select_ui = require("agy.ui.select")
local status = require("agy.ui.status")
local usage_mod = require("agy.usage")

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
---@field win_generation integer
---@field win_pair_group string|nil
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
	local normalized = tostring(text or ""):gsub("\r\n", "\n"):gsub("\r", "\n")
	local lines = vim.split(normalized, "\n", { plain = true })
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
		-- Neovim nvim_buf_set_lines 严禁单行元素包含 \r 或 \n
		local safe_line = tostring(text or ""):gsub("[\r\n]+", " ")
		table.insert(lines, safe_line)
		if hl then
			table.insert(marks, { line = idx, hl = hl })
		end
	end

	if not session.turns or #session.turns == 0 then
		push(" 󰚩 Antigravity ACP ", "AgyAssistantBadge")
		push("", nil)
		if session.phase == "LOADING" or session.phase == "CONNECTING" then
			local hint = session.loading_session_id and i18n.t("chat.loading_history")
				or (session.phase == "CONNECTING" and i18n.t("chat.connecting") or i18n.t("chat.initializing"))
			push(string.format("  %s %s", status.spinner(spinner_idx), hint), "AgyGenerating")
			return lines, marks
		end
		push(i18n.t("chat.welcome_ready"), "AgyThoughtText")
		push("", nil)
		push(i18n.t("chat.welcome_keys_1"), "AgyPlaceholder")
		push(i18n.t("chat.welcome_keys_2"), "AgyPlaceholder")
		push(i18n.t("chat.welcome_keys_3"), "AgyPlaceholder")
		return lines, marks
	end

	for idx, turn in ipairs(session.turns) do
		if idx > 1 then
			push("", nil)
			push(string.rep("─", 44), "AgySeparator")
			push("", nil)
		end

		if turn.role == "user" then
			push("  " .. i18n.t("chat.you") .. " ", "AgyUserBadge")
			push("", nil)
			append_lines(turn.text or "", "", lines)
		else
			push(" 󰚩 Antigravity ", "AgyAssistantBadge")
			push("", nil)

			if show_thoughts and turn.thought and turn.thought ~= "" then
				local thought_lines = vim.split(turn.thought, "\n", { plain = true })
				if collapse_thoughts then
					push(i18n.t("chat.thought_collapsed", #thought_lines), "AgyThoughtHeader")
				else
					push(i18n.t("chat.thought_expanded"), "AgyThoughtHeader")
					append_lines(turn.thought, "│ ", lines, marks, "AgyThoughtText")
				end
				push("", nil)
			end

			if turn.plan and #turn.plan > 0 then
				push("󰝖 " .. i18n.t("chat.plan_title"), "AgyPlanHeader")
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
					local clean_title = tostring(tool.title or tool.id or ""):gsub("[\r\n]+", " ")
					if #clean_title > 120 then
						clean_title = clean_title:sub(1, 119) .. "…"
					end
					local suffix = tool.summary and (" — " .. tostring(tool.summary):gsub("[\r\n]+", " ")) or ""
					push(string.format("  %s %s (%s)%s", icon, clean_title, tostring(tool.status or ""), suffix), ts.hl)
				end
				push("", nil)
			end

			if turn.text and turn.text ~= "" then
				append_lines(turn.text, "", lines)
			elseif not turn.stop_reason then
				push(string.format("  %s %s", status.spinner(spinner_idx), i18n.t("chat.generating")), "AgyGenerating")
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
		self._last_lines = nil
		self._last_marks = nil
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
	map(km.usage, function()
		self:run_action("show_usage")
	end, "查看 5h/7w 配额详情")
	map(km.answer_question, function()
		self:open_pending_question()
	end, "打开挂起的 ask_question 交互浮窗")
	map(km.copy_code, function()
		self:copy_code_block()
	end, "复制当前或最近代码块")
	map(km.inspect_tool, function()
		self:inspect_tool_under_cursor()
	end, "查看 Tool 完整输出与 Diff")
	map(km.jump_file, function()
		self:jump_to_target()
	end, "跳转到光标处文件或工具位置")
	map(km.diff_preview, function()
		self:open_diff_preview()
	end, "打开本轮改动的原生并排 Diff")
	map(km.apply_code, function()
		self:apply_code_block()
	end, "将代码块写回上次编辑源码窗口")
	map(km.edit_last_prompt, function()
		self:edit_last_prompt()
	end, "将上一条提问还原到输入框编辑重发")
	map(km.help, function()
		self:open_help_palette()
	end, "打开面板快捷键检索浮窗")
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
	map("n", km.answer_question, function()
		self:open_pending_question()
	end, "打开挂起的 ask_question 交互浮窗")
	map("n", km.usage, function()
		self:run_action("show_usage")
	end, "查看 5h/7w 配额详情")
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
	map("n", km.help, function()
		self:open_help_palette()
	end, "打开面板快捷键检索浮窗")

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
			local item = self.ac_popup:current_item()
			local trigger_col = self.ac_popup.trigger_col
			vim.schedule(function()
				self:_accept_ac_item(item, trigger_col)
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
			local item = self.ac_popup:current_item()
			local trigger_col = self.ac_popup.trigger_col
			vim.schedule(function()
				self:_accept_ac_item(item, trigger_col)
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
		local items = mentions.complete_slash(prefix:sub(slash), self.session.available_commands, config.get().prompts)
		self.ac_popup:show(self.input_win, "slash", slash, items)
		return
	end

	local at_pos = prefix:match("^()@[^%s]*$") or prefix:match("%s()@[^%s]*$")
	if at_pos then
		if self.ac_suppressed_col == at_pos then
			return
		end
		self.ac_suppressed_col = nil
		local items = mentions.complete_at(prefix:sub(at_pos), self.session.cwd, function()
			if self:is_open() and self.input_win and vim.api.nvim_win_is_valid(self.input_win) then
				if vim.api.nvim_get_current_win() == self.input_win and vim.fn.mode() == "i" then
					self:_update_ac_popup()
				end
			end
		end)
		self.ac_popup:show(self.input_win, "at", at_pos, items)
		return
	end

	self.ac_suppressed_col = nil
	self.ac_popup:close()
end

--- 确认插入当前选中的补全项；若为无参本地指令则立即执行，若为 @dir/ 则无缝继续钻取子目录
---@param captured_item table|nil
---@param captured_col integer|nil
---@return boolean accepted
function ChatUI:_accept_ac_item(captured_item, captured_col)
	local item = captured_item or self.ac_popup:current_item()
	if not item or not self.input_buf or not vim.api.nvim_buf_is_valid(self.input_buf) then
		return false
	end

	local trigger_col = captured_col or self.ac_popup.trigger_col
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
				{ i18n.t("chat.input_placeholder"), "AgyPlaceholder" },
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
	vim.notify(i18n.t("notify.attach_cleared"), vim.log.levels.INFO)
end

--- 纯函数：从 Markdown 对话文本行提取光标所在或最近的围栏代码块内容
---@param lines string[]
---@param row_1based integer
---@return string|nil code, string|nil lang
function M.extract_code_block_at(lines, row_1based)
	local blocks = {}
	local active = nil
	for i, line in ipairs(lines or {}) do
		local fence_lang = line:match("^%s*```(.*)$")
		if fence_lang then
			if not active then
				active = { start_row = i, lang = vim.trim(fence_lang), content = {} }
			else
				active.end_row = i
				table.insert(blocks, active)
				active = nil
			end
		elseif active then
			table.insert(active.content, line)
		end
	end
	if active then
		active.end_row = #lines
		table.insert(blocks, active)
	end
	if #blocks == 0 then
		return nil, nil
	end

	-- 优先匹配光标所在块，否则回退到光标上方最近块，再回退到最后一个代码块
	for _, b in ipairs(blocks) do
		if row_1based >= b.start_row and row_1based <= b.end_row then
			return table.concat(b.content, "\n"), b.lang
		end
	end
	for i = #blocks, 1, -1 do
		if blocks[i].end_row <= row_1based then
			return table.concat(blocks[i].content, "\n"), blocks[i].lang
		end
	end
	local last = blocks[#blocks]
	return table.concat(last.content, "\n"), last.lang
end

function ChatUI:copy_code_block()
	if not self.chat_buf or not vim.api.nvim_buf_is_valid(self.chat_buf) then
		return
	end
	local lines = vim.api.nvim_buf_get_lines(self.chat_buf, 0, -1, false)
	local row = 1
	if self.chat_win and vim.api.nvim_win_is_valid(self.chat_win) then
		row = vim.api.nvim_win_get_cursor(self.chat_win)[1]
	end
	local code = M.extract_code_block_at(lines, row)
	if not code or code == "" then
		vim.notify(i18n.t("notify.no_code_block"), vim.log.levels.INFO)
		return
	end
	pcall(vim.fn.setreg, "+", code)
	pcall(vim.fn.setreg, '"', code)
	local line_cnt = #vim.split(code, "\n", { plain = true })
	vim.notify(i18n.t("notify.copied_code", line_cnt), vim.log.levels.INFO)
end

function ChatUI:jump_to_target()
	review.jump_to_target(self)
end

function ChatUI:open_diff_preview()
	review.open_diff_preview(self)
end

function ChatUI:apply_code_block()
	review.apply_code_block(self, M.extract_code_block_at)
end

function ChatUI:edit_last_prompt()
	review.edit_last_prompt(self)
end

---@param path string|nil
function ChatUI:export_markdown(path)
	return review.export_markdown(self.session, path)
end

---@param tool AgyToolView
local function open_tool_detail_modal(tool)
	highlights.setup()
	local out_lines = {
		"# " .. tostring(tool.title or tool.id),
		"",
		string.format("- **ID**: `%s`", tostring(tool.id)),
		string.format("- **Kind**: `%s`", tostring(tool.kind or "tool")),
		string.format("- **Status**: `%s`", tostring(tool.status or "unknown")),
	}
	if type(tool.locations) == "table" and #tool.locations > 0 then
		local locs = {}
		for _, loc in ipairs(tool.locations) do
			if type(loc) == "table" and loc.path then
				table.insert(locs, tostring(loc.path))
			end
		end
		if #locs > 0 then
			table.insert(out_lines, i18n.t("tool.locations") .. "`" .. table.concat(locs, "`, `") .. "`")
		end
	end

	local function append_section(heading, val, fence_lang)
		if val == nil then
			return
		end
		table.insert(out_lines, "")
		table.insert(out_lines, "## " .. heading)
		table.insert(out_lines, "")
		table.insert(out_lines, "```" .. (fence_lang or ""))
		local text = type(val) == "string" and val or vim.inspect(val)
		for _, l in ipairs(vim.split(text, "\n", { plain = true })) do
			table.insert(out_lines, l)
		end
		table.insert(out_lines, "```")
	end

	if tool.raw_input ~= nil then
		local encoded = type(tool.raw_input) == "table" and vim.json.encode(tool.raw_input) or tostring(tool.raw_input)
		append_section(i18n.t("tool.input"), encoded, "json")
	end

	if type(tool.raw_content) == "table" and #tool.raw_content > 0 then
		for _, item in ipairs(tool.raw_content) do
			if type(item) == "table" then
				if item.type == "diff" then
					local diff_txt = string.format(
						"--- %s\n+++ %s\n- %s\n+ %s",
						tostring(item.path or "old"),
						tostring(item.path or "new"),
						tostring(item.oldText or ""),
						tostring(item.newText or "")
					)
					append_section("Diff: " .. tostring(item.path or ""), diff_txt, "diff")
				elseif item.type == "content" and type(item.content) == "table" and item.content.text then
					append_section("Content", item.content.text, "")
				end
			end
		end
	end

	if tool.raw_output ~= nil then
		append_section(i18n.t("tool.output"), tool.raw_output, type(tool.raw_output) == "table" and "json" or "")
	end

	local buf = vim.api.nvim_create_buf(false, true)
	vim.bo[buf].buftype = "nofile"
	vim.bo[buf].bufhidden = "wipe"
	vim.bo[buf].buflisted = false
	vim.bo[buf].filetype = "markdown"
	vim.api.nvim_buf_set_lines(buf, 0, -1, false, out_lines)
	vim.bo[buf].modifiable = false

	local width = math.min(100, math.max(56, vim.o.columns - 10))
	local height = math.min(vim.o.lines - 8, math.max(12, #out_lines + 1))
	local win = vim.api.nvim_open_win(buf, true, {
		relative = "editor",
		width = width,
		height = height,
		row = math.max(1, math.floor((vim.o.lines - height) / 2) - 1),
		col = math.max(1, math.floor((vim.o.columns - width) / 2)),
		style = "minimal",
		border = "rounded",
		title = i18n.t("tool.title"),
		title_pos = "center",
		zindex = 210,
	})
	vim.wo[win].wrap = true
	vim.wo[win].linebreak = true
	vim.wo[win].winhighlight = "Normal:NormalFloat,FloatBorder:AgyFloatBorder,FloatTitle:AgyWinbarTitle"

	for _, lhs in ipairs({ "q", "<Esc>" }) do
		vim.keymap.set("n", lhs, function()
			if vim.api.nvim_win_is_valid(win) then
				pcall(vim.api.nvim_win_close, win, true)
			end
		end, { buffer = buf, silent = true, nowait = true })
	end
end

function ChatUI:inspect_tool_under_cursor()
	local all_tools = {}
	for _, turn in ipairs(self.session.turns or {}) do
		for _, t in ipairs(turn.tools or {}) do
			table.insert(all_tools, t)
		end
	end
	if #all_tools == 0 then
		vim.notify(i18n.t("notify.no_tools"), vim.log.levels.INFO)
		return
	end

	local matched = nil
	if self.chat_win and vim.api.nvim_win_is_valid(self.chat_win) and self.chat_buf and vim.api.nvim_buf_is_valid(self.chat_buf) then
		local row = vim.api.nvim_win_get_cursor(self.chat_win)[1]
		local cur_line = vim.api.nvim_buf_get_lines(self.chat_buf, row - 1, row, false)[1] or ""
		for _, t in ipairs(all_tools) do
			if t.title and cur_line:find(t.title, 1, true) then
				matched = t
			end
		end
	end

	if matched then
		open_tool_detail_modal(matched)
		return
	end
	if #all_tools == 1 then
		open_tool_detail_modal(all_tools[1])
		return
	end

	select_ui.open(all_tools, {
		prompt = i18n.t("select.tool_title"),
		filterable = #all_tools > 8,
		initial_index = #all_tools,
		format_item = function(item)
			return string.format("%s (%s)", tostring(item.title or item.id), tostring(item.status or ""))
		end,
	}, function(choice)
		if choice then
			open_tool_detail_modal(choice)
		end
	end)
end

--- 构造当前面板所有可用快捷键与指令条目（键位展示与当前生效配置保持 100% 同步）
---@return AgyPaletteEntry[]
function ChatUI:build_palette_entries()
	local km = config.get().keymaps
	return {
		{
			id = "switch_model",
			key = km.switch_model,
			title = i18n.t("palette.switch_model.title"),
			desc = i18n.t("palette.switch_model.desc"),
			keywords = "model 模型 ai llm",
			run = function()
				self:run_action("switch_model")
			end,
		},
		{
			id = "switch_mode",
			key = km.switch_mode,
			title = i18n.t("palette.switch_mode.title"),
			desc = i18n.t("palette.switch_mode.desc"),
			keywords = "mode 模式 plan auto",
			run = function()
				self:run_action("switch_mode")
			end,
		},
		{
			id = "switch_effort",
			key = km.switch_effort,
			title = i18n.t("palette.switch_effort.title"),
			desc = i18n.t("palette.switch_effort.desc"),
			keywords = "thought effort thinking 思考",
			run = function()
				self:run_action("switch_effort")
			end,
		},
		{
			id = "sessions",
			key = km.sessions,
			title = i18n.t("palette.sessions.title"),
			desc = i18n.t("palette.sessions.desc"),
			keywords = "session history 历史 会话",
			run = function()
				self:run_action("sessions")
			end,
		},
		{
			id = "fork",
			key = km.fork,
			title = i18n.t("palette.fork.title"),
			desc = i18n.t("palette.fork.desc"),
			keywords = "fork branch 分叉",
			run = function()
				self:run_action("fork")
			end,
		},
		{
			id = "new_session",
			key = km.new_session,
			title = i18n.t("palette.new_session.title"),
			desc = i18n.t("palette.new_session.desc"),
			keywords = "new clear reset 新建 清空",
			run = function()
				self:run_action("new_session")
			end,
		},
		{
			id = "show_usage",
			key = km.usage,
			title = i18n.t("palette.show_usage.title"),
			desc = i18n.t("palette.show_usage.desc"),
			keywords = "usage quota 额度 配额",
			run = function()
				self:run_action("show_usage")
			end,
		},
		{
			id = "toggle_layout",
			key = km.toggle_layout,
			title = i18n.t("palette.toggle_layout.title"),
			desc = i18n.t("palette.toggle_layout.desc"),
			keywords = "layout float split 浮窗 分屏 样式",
			run = function()
				self:toggle_layout()
			end,
		},
		{
			id = "toggle_status_pos",
			key = ":AgyStatusPos",
			title = i18n.t("palette.toggle_status_pos.title"),
			desc = i18n.t("palette.toggle_status_pos.desc"),
			keywords = "status position top bottom winbar footer statusline 状态栏 顶部 底部",
			run = function()
				self:toggle_status_position()
			end,
		},
		{
			id = "toggle_lang",
			key = ":AgyLang",
			title = i18n.t("palette.toggle_lang.title"),
			desc = i18n.t("palette.toggle_lang.desc"),
			keywords = "language lang chinese english i18n 语言 中文 英文",
			run = function()
				self:toggle_lang()
			end,
		},
		{
			id = "toggle_thoughts",
			key = km.toggle_thoughts,
			title = i18n.t("palette.toggle_thoughts.title"),
			desc = i18n.t("palette.toggle_thoughts.desc"),
			keywords = "fold thought 折叠 思考",
			run = function()
				self:toggle_thoughts()
			end,
		},
		{
			id = "attach_file",
			key = km.attach_file,
			title = i18n.t("palette.attach_file.title"),
			desc = i18n.t("palette.attach_file.desc"),
			keywords = "attach file context 附件 文件",
			run = function()
				self:pick_file_attachment()
			end,
		},
		{
			id = "clear_attachments",
			key = km.clear_attachments,
			title = i18n.t("palette.clear_attachments.title"),
			desc = i18n.t("palette.clear_attachments.desc"),
			keywords = "clear attach 清空 附件",
			run = function()
				self:clear_attachments()
			end,
		},
		{
			id = "copy_code",
			key = km.copy_code,
			title = i18n.t("palette.copy_code.title"),
			desc = i18n.t("palette.copy_code.desc"),
			keywords = "copy yank code 复制 代码",
			run = function()
				self:copy_code_block()
			end,
		},
		{
			id = "inspect_tool",
			key = km.inspect_tool,
			title = i18n.t("palette.inspect_tool.title"),
			desc = i18n.t("palette.inspect_tool.desc"),
			keywords = "tool diff detail 详情",
			run = function()
				self:inspect_tool_under_cursor()
			end,
		},
		{
			id = "jump_file",
			key = km.jump_file,
			title = i18n.t("palette.jump_file.title"),
			desc = i18n.t("palette.jump_file.desc"),
			keywords = "jump file goto location 跳转 打开 文件",
			run = function()
				self:jump_to_target()
			end,
		},
		{
			id = "diff_preview",
			key = km.diff_preview,
			title = i18n.t("palette.diff_preview.title"),
			desc = i18n.t("palette.diff_preview.desc"),
			keywords = "diff compare review 对比 差异",
			run = function()
				self:open_diff_preview()
			end,
		},
		{
			id = "apply_code",
			key = km.apply_code,
			title = i18n.t("palette.apply_code.title"),
			desc = i18n.t("palette.apply_code.desc"),
			keywords = "apply write insert code 应用 写回 代码",
			run = function()
				self:apply_code_block()
			end,
		},
		{
			id = "edit_last_prompt",
			key = km.edit_last_prompt,
			title = i18n.t("palette.edit_last_prompt.title"),
			desc = i18n.t("palette.edit_last_prompt.desc"),
			keywords = "edit resend retry last prompt 重编辑 重发",
			run = function()
				self:edit_last_prompt()
			end,
		},
		{
			id = "export_chat",
			key = ":AgyExport",
			title = i18n.t("palette.export_chat.title"),
			desc = i18n.t("palette.export_chat.desc"),
			keywords = "export markdown save 导出 保存",
			run = function()
				self:export_markdown()
			end,
		},
		{
			id = "answer_question",
			key = km.answer_question,
			title = i18n.t("palette.answer_question.title"),
			desc = i18n.t("palette.answer_question.desc"),
			keywords = "ask question 问答",
			run = function()
				self:open_pending_question()
			end,
		},
		{
			id = "switch_pane",
			key = km.switch_pane,
			title = i18n.t("palette.switch_pane.title"),
			desc = i18n.t("palette.switch_pane.desc"),
			keywords = "pane window focus 窗口 切换 焦点",
			run = function()
				self:switch_pane()
			end,
		},
		{
			id = "focus_input",
			key = "i",
			title = i18n.t("palette.focus_input.title"),
			desc = i18n.t("palette.focus_input.desc"),
			keywords = "input insert 输入 编辑",
			run = function()
				self:focus_input(true)
			end,
		},
		{
			id = "submit_input",
			key = km.send .. "/" .. km.send_insert,
			title = i18n.t("palette.submit_input.title"),
			desc = i18n.t("palette.submit_input.desc"),
			keywords = "send submit 发送 提交",
			run = function()
				self:submit_input()
			end,
		},
		{
			id = "cancel",
			key = km.cancel,
			title = i18n.t("palette.cancel.title"),
			desc = i18n.t("palette.cancel.desc"),
			keywords = "cancel stop abort 中断 停止",
			run = function()
				self.session:cancel()
			end,
		},
		{
			id = "restart",
			key = ":AgyRestart",
			title = i18n.t("palette.restart.title"),
			desc = i18n.t("palette.restart.desc"),
			keywords = "restart reboot 重启",
			run = function()
				self:run_action("restart")
			end,
		},
		{
			id = "show_log",
			key = ":AgyLog",
			title = i18n.t("palette.show_log.title"),
			desc = i18n.t("palette.show_log.desc"),
			keywords = "log stderr debug 日志",
			run = function()
				self:run_action("show_log")
			end,
		},
		{
			id = "close",
			key = km.close,
			title = i18n.t("palette.close.title"),
			desc = i18n.t("palette.close.desc"),
			keywords = "close quit exit 关闭 退出",
			run = function()
				self:close()
			end,
		},
	}
end

function ChatUI:open_help_palette()
	local caller_win = vim.api.nvim_get_current_win()
	help_palette.open(self:build_palette_entries(), { caller_win = caller_win })
end

function ChatUI:open_pending_question()
	local pending = self.session.pending_ask_question
	if not pending then
		vim.notify(i18n.t("notify.no_pending_question"), vim.log.levels.INFO)
		return
	end
	ask_question_ui.prompt(pending, function(prompt_text, display_text)
		if prompt_text and prompt_text ~= "" then
			self.session:_clear_pending_ask()
			self:open(false, nil, { skip_startup_prompt = true })
			self.session:prompt(prompt_text, display_text)
		end
	end)
end

--- 从已打开 Buffer 或异步工作区文件列表选择附加为上下文
function ChatUI:pick_file_attachment()
	local seen = {}
	local open_candidates = {}

	for _, buf in ipairs(vim.api.nvim_list_bufs()) do
		if vim.api.nvim_buf_is_loaded(buf) and vim.bo[buf].buftype == "" then
			local name = vim.api.nvim_buf_get_name(buf)
			if name ~= "" and not seen[name] then
				seen[name] = true
				table.insert(open_candidates, {
					label = "● " .. vim.fn.fnamemodify(name, ":.") .. i18n.t("select.open_buf_tag"),
					path = name,
					buf = buf,
				})
			end
		end
	end

	local cwd = self.session.cwd
	mentions.scan_workspace_async(cwd, function(files)
		local candidates = vim.deepcopy(open_candidates)
		for _, rel in ipairs(files or {}) do
			local abs = vim.fs.joinpath(cwd, rel)
			if not seen[abs] then
				seen[abs] = true
				table.insert(candidates, {
					label = "  " .. rel,
					path = abs,
					buf = nil,
				})
			end
		end

		if #candidates == 0 then
			vim.notify(i18n.t("notify.no_workspace_files"), vim.log.levels.INFO)
			return
		end

		select_ui.open(candidates, {
			prompt = i18n.t("select.attach_title"),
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
	local is_bottom = self.status_position == "bottom"
	local prompt_bar_txt =
		i18n.t("chat.prompt_bar", km.send, km.send_insert, km.cancel, km.switch_pane, km.toggle_layout, km.help)

	if self.layout == "float" then
		if self.chat_win and vim.api.nvim_win_is_valid(self.chat_win) then
			vim.wo[self.chat_win].winbar = ""
			vim.wo[self.chat_win].statusline = ""
			local status_chunks = status.float_title_chunks(self.session, self.spinner_idx)
			pcall(
				vim.api.nvim_win_set_config,
				self.chat_win,
				is_bottom
						and {
							title = "",
							footer = status_chunks,
							footer_pos = "center",
						}
					or {
						title = status_chunks,
						title_pos = "center",
						footer = "",
					}
			)
		end
		if self.input_win and vim.api.nvim_win_is_valid(self.input_win) then
			vim.wo[self.input_win].winbar = ""
			vim.wo[self.input_win].statusline = ""
			local attach = #self.staged_tags > 0
					and i18n.t("chat.attach_clear_hint", table.concat(self.staged_tags, " "))
				or ""
			local chunks = {
				{ prompt_bar_txt, "AgyInputWinbar" },
			}
			if attach ~= "" then
				table.insert(chunks, { attach .. " ", "AgyInputAttach" })
			end
			pcall(
				vim.api.nvim_win_set_config,
				self.input_win,
				is_bottom
						and {
							title = "",
							footer = chunks,
							footer_pos = "left",
						}
					or {
						title = chunks,
						title_pos = "left",
						footer = "",
					}
			)
		end
		return
	end

	local attach_sl = #self.staged_tags > 0
			and string.format(
				"%%#AgyInputAttach#%s%%*",
				i18n.t("chat.attach_clear_hint", table.concat(self.staged_tags, " ")):gsub("%%", "%%%%")
			)
		or ""
	local input_bar = string.format("%%#AgyInputWinbar#%s%%*%s%%=", prompt_bar_txt:gsub("%%", "%%%%"), attach_sl)
	local chat_bar = status.winbar(self.session, self.spinner_idx)

	if self.chat_win and vim.api.nvim_win_is_valid(self.chat_win) then
		if is_bottom then
			vim.wo[self.chat_win].winbar = ""
			vim.wo[self.chat_win].statusline = chat_bar
		else
			vim.wo[self.chat_win].statusline = ""
			vim.wo[self.chat_win].winbar = chat_bar
		end
	end
	if self.input_win and vim.api.nvim_win_is_valid(self.input_win) then
		if is_bottom then
			vim.wo[self.input_win].winbar = ""
			vim.wo[self.input_win].statusline = input_bar
		else
			vim.wo[self.input_win].statusline = ""
			vim.wo[self.input_win].winbar = input_bar
		end
	end
end

---@param session AgySession
---@return boolean
local function has_active_body_spinner(session)
	if (session.phase == "LOADING" or session.phase == "CONNECTING") and #(session.turns or {}) == 0 then
		return true
	end
	for _, turn in ipairs(session.turns or {}) do
		if turn.role == "assistant" then
			if not turn.stop_reason and (not turn.text or turn.text == "") then
				return true
			end
			for _, step in ipairs(turn.plan or {}) do
				if step.status == "in_progress" then
					return true
				end
			end
			for _, tool in ipairs(turn.tools or {}) do
				if tool.status == "in_progress" then
					return true
				end
			end
		end
	end
	return false
end

---@param prev_lines string[]|nil
---@param next_lines string[]
---@param prev_marks AgyLineMark[]|nil
---@param next_marks AgyLineMark[]
---@return boolean
local function render_snapshot_equal(prev_lines, next_lines, prev_marks, next_marks)
	if not prev_lines or not prev_marks or #prev_lines ~= #next_lines or #prev_marks ~= #next_marks then
		return false
	end
	for i = 1, #next_lines do
		if prev_lines[i] ~= next_lines[i] then
			return false
		end
	end
	for i = 1, #next_marks do
		if prev_marks[i].line ~= next_marks[i].line or prev_marks[i].hl ~= next_marks[i].hl then
			return false
		end
	end
	return true
end

---@param self AgyChatUI
function ChatUI:_sync_spinner()
	local active = self.session.phase == "RUNNING"
		or self.session.phase == "CONNECTING"
		or self.session.phase == "LOADING"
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
				local still_active = self.session.phase == "RUNNING"
					or self.session.phase == "CONNECTING"
					or self.session.phase == "LOADING"
				if not still_active then
					self:_stop_spinner()
					if self:is_open() then
						self:flush_render()
					else
						pcall(vim.cmd, "redrawstatus")
					end
					return
				end
				if self:is_open() then
					-- 正文区无动效行时仅刷新 Winbar，避免每 100ms 触发 Treesitter 全量重解析
					if has_active_body_spinner(self.session) then
						self:flush_render()
					else
						self:_update_winbars()
					end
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

	if not render_snapshot_equal(self._last_lines, lines, self._last_marks, marks) then
		self._last_lines = lines
		self._last_marks = marks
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
---@param open_opts { skip_startup_prompt?: boolean }|nil
function ChatUI:open(focus_input, layout_override, open_opts)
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
		local is_bottom = self.status_position == "bottom"
		local chat_chunks = status.float_title_chunks(self.session, self.spinner_idx)
		local cwin_opts = {
			relative = "editor",
			row = geom.chat_row,
			col = geom.col,
			width = geom.width,
			height = geom.chat_height,
			style = "minimal",
			border = border,
			zindex = 120,
		}
		if is_bottom then
			cwin_opts.footer = chat_chunks
			cwin_opts.footer_pos = "center"
		else
			cwin_opts.title = chat_chunks
			cwin_opts.title_pos = "center"
		end
		cwin = vim.api.nvim_open_win(self.chat_buf, false, cwin_opts)
		vim.wo[cwin].winhighlight = "Normal:NormalFloat,FloatBorder:AgyFloatBorder,FloatFooter:AgyWinbarTitle,CursorLine:NONE"

		local iwin_opts = {
			relative = "editor",
			row = geom.input_row,
			col = geom.col,
			width = geom.width,
			height = geom.input_height,
			style = "minimal",
			border = border,
			zindex = 120,
		}
		local prompt_chunks = { { " 󰭹 Prompt ", "AgyInputWinbar" } }
		if is_bottom then
			iwin_opts.footer = prompt_chunks
			iwin_opts.footer_pos = "left"
		else
			iwin_opts.title = prompt_chunks
			iwin_opts.title_pos = "left"
		end
		iwin = vim.api.nvim_open_win(self.input_buf, true, iwin_opts)
		vim.wo[iwin].winhighlight = "Normal:NormalFloat,FloatBorder:AgyInputFloatBorder,FloatFooter:AgyInputWinbar"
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
	self.win_generation = (self.win_generation or 0) + 1
	local expected_gen = self.win_generation
	local group_name = "AgyWinPair_" .. tostring(cwin)
	self.win_pair_group = group_name

	local win_group = vim.api.nvim_create_augroup(group_name, { clear = true })
	vim.api.nvim_create_autocmd("WinClosed", {
		group = win_group,
		callback = function(ev)
			local closed_win = tonumber(ev.match)
			vim.schedule(function()
				if self.closing or self.win_generation ~= expected_gen then
					return
				end
				if closed_win == cwin or closed_win == iwin then
					self:close()
					return
				end
				self:_maybe_auto_close_if_last_window()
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

	-- 后台静默预热工作区文件索引、会话与 5h/7w 配额：面板立即可见，Winbar 信息自动就绪
	mentions.scan_workspace_async(self.session.cwd)
	local root_cfg = config.get()
	local skip_startup = type(open_opts) == "table" and open_opts.skip_startup_prompt
	local startup_mode = cfg.startup_session or "new"
	local is_virgin_idle = self.session.phase == "IDLE" and not self.session.session_id

	if
		is_virgin_idle
		and not skip_startup
		and (startup_mode == "pick" or startup_mode == "resume_latest")
		and self.handlers.startup_session
	then
		if not self.startup_prompt_active then
			self.startup_prompt_active = true
			self.handlers.startup_session(startup_mode, function()
				self.startup_prompt_active = false
			end)
		end
	elseif cfg.auto_warmup then
		if self.session.phase == "IDLE" and not self.session.session_id then
			self.session:ensure_session(function() end)
		end
	end
	if root_cfg.usage and root_cfg.usage.auto_refresh then
		usage_mod.fetch({
			ttl_sec = root_cfg.usage.ttl_sec,
			cmd = root_cfg.cmd,
			env = root_cfg.env,
		})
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
	local pref_cfg = config.get().preferences
	if pref_cfg and pref_cfg.persist then
		prefs_mod.set("layout", next_layout)
	end
	if was_open then
		self:open(true, nil, { skip_startup_prompt = true })
	end
	vim.notify(i18n.t("notify.layout_changed", next_layout), vim.log.levels.INFO)
end

---@param target "top"|"bottom"|nil
function ChatUI:toggle_status_position(target)
	local next_pos = target
	if next_pos ~= "top" and next_pos ~= "bottom" then
		next_pos = self.status_position == "bottom" and "top" or "bottom"
	end
	self.status_position = next_pos
	config.get().ui.status_position = next_pos
	local pref_cfg = config.get().preferences
	if pref_cfg and pref_cfg.persist then
		prefs_mod.set("status_position", next_pos)
	end
	if self:is_open() then
		self:_update_winbars()
	end
	vim.notify(i18n.t("notify.status_pos_changed", next_pos), vim.log.levels.INFO)
end

---@param target "en"|"zh"|nil
function ChatUI:toggle_lang(target)
	local next_lang = (type(target) == "string" and target ~= "") and i18n.normalize(target)
		or (i18n.get_lang() == "zh" and "en" or "zh")
	i18n.set_lang(next_lang)
	local pref_cfg = config.get().preferences
	if pref_cfg and pref_cfg.persist then
		prefs_mod.set("lang", next_lang)
	end
	if self:is_open() then
		self:flush_render()
		self:_refresh_input_decorations()
		self:_update_winbars()
	end
	vim.notify(i18n.t("notify.lang_changed", next_lang), vim.log.levels.INFO)
end

---@param raw boolean|string|nil
---@return "quit"|"enew"|nil
local function normalize_auto_close_mode(raw)
	if raw == true or raw == "quit" then
		return "quit"
	elseif raw == "enew" then
		return "enew"
	end
	return nil
end

---@return boolean
local function has_unsaved_modified_buffer()
	for _, b in ipairs(vim.api.nvim_list_bufs()) do
		if vim.api.nvim_buf_is_valid(b) and vim.bo[b].buflisted and vim.bo[b].buftype == "" and vim.bo[b].modified then
			return true
		end
	end
	return false
end

--- 判断目标标签页内除浮窗外是否仅剩 AGY 自身窗口
---@param tab integer|nil
---@return boolean
function ChatUI:_only_agy_windows_remain(tab)
	local target_tab = tab
		or (self.chat_win and vim.api.nvim_win_is_valid(self.chat_win) and vim.api.nvim_win_get_tabpage(self.chat_win))
	if not target_tab or not vim.api.nvim_tabpage_is_valid(target_tab) then
		return false
	end
	local agy_count = 0
	for _, w in ipairs(vim.api.nvim_tabpage_list_wins(target_tab)) do
		if vim.api.nvim_win_is_valid(w) then
			local cfg = vim.api.nvim_win_get_config(w)
			if (cfg.relative or "") == "" then
				if w == self.chat_win or w == self.input_win then
					agy_count = agy_count + 1
				else
					return false
				end
			end
		end
	end
	return agy_count > 0
end

--- 释放窗口级 autocmd、补全浮窗与世代号（供 close 与自动关闭共用）
function ChatUI:_release_window_state()
	self.win_generation = (self.win_generation or 0) + 1
	if self.win_pair_group then
		pcall(vim.api.nvim_del_augroup_by_name, self.win_pair_group)
		self.win_pair_group = nil
	end
	self.ac_popup:close()
	self.input_win = nil
	self.chat_win = nil
	self.prev_win = nil
	self:_sync_spinner()
end

--- 当分屏模式下关闭其它窗口至仅剩 AGY 时，按配置执行自动退出或退回空窗口
---@return boolean triggered
function ChatUI:_maybe_auto_close_if_last_window()
	local mode = normalize_auto_close_mode(config.get().ui.close_if_last_window)
	if not mode or self.closing or self.layout ~= "split" or not self:is_open() then
		return false
	end
	if not self:_only_agy_windows_remain() then
		return false
	end

	if mode == "enew" then
		local cwin = self.chat_win
		if cwin and vim.api.nvim_win_is_valid(cwin) then
			pcall(vim.api.nvim_set_current_win, cwin)
		end
		vim.cmd("topleft vnew")
		self.prev_win = vim.api.nvim_get_current_win()
		self:close()
		return true
	end

	-- "quit" 模式：多 Tab 关闭当前标签页，单 Tab 无未保存修改时安全退出 Neovim
	if #vim.api.nvim_list_tabpages() > 1 then
		self.closing = true
		local cwin = self.chat_win
		self:_release_window_state()
		if cwin and vim.api.nvim_win_is_valid(cwin) then
			pcall(vim.api.nvim_set_current_win, cwin)
		end
		self.closing = false
		pcall(vim.cmd, "tabclose")
		return true
	end

	if has_unsaved_modified_buffer() then
		if #vim.api.nvim_list_uis() > 0 then
			local cwin = self.chat_win
			if cwin and vim.api.nvim_win_is_valid(cwin) then
				pcall(vim.api.nvim_set_current_win, cwin)
			end
			pcall(vim.cmd, "confirm qa")
			return true
		end
		vim.notify(i18n.t("notify.auto_close_unsaved"), vim.log.levels.WARN)
		return false
	end

	self.closing = true
	local iwin = self.input_win
	local cwin = self.chat_win
	self:_release_window_state()
	if iwin and vim.api.nvim_win_is_valid(iwin) then
		pcall(vim.api.nvim_win_close, iwin, true)
	end
	if cwin and vim.api.nvim_win_is_valid(cwin) then
		pcall(vim.api.nvim_set_current_win, cwin)
	end
	self.closing = false
	pcall(vim.cmd, "silent! quit")
	return true
end

function ChatUI:close()
	if self.closing then
		return
	end
	self.closing = true
	local prev = self.prev_win
	local iwin = self.input_win
	local cwin = self.chat_win
	self:_release_window_state()
	if iwin and vim.api.nvim_win_is_valid(iwin) then
		pcall(vim.api.nvim_win_close, iwin, true)
	end
	if cwin and vim.api.nvim_win_is_valid(cwin) then
		pcall(vim.api.nvim_win_close, cwin, true)
	end
	if prev and vim.api.nvim_win_is_valid(prev) then
		pcall(vim.api.nvim_set_current_win, prev)
	end
	self.closing = false
end

function ChatUI:toggle()
	if self:is_open() then
		self:close()
	else
		self:open(true)
	end
end

---@param insert_mode boolean|nil
---@param open_opts { skip_startup_prompt?: boolean }|nil
function ChatUI:focus_input(insert_mode, open_opts)
	if not self:is_open() then
		self:open(true, nil, open_opts)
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
		self:open(false, nil, { skip_startup_prompt = true })
		self:submit_input()
	else
		self:focus_input(true, { skip_startup_prompt = true })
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
		vim.notify(i18n.t("notify.prompt_empty"), vim.log.levels.WARN)
		return
	end

	-- 客户端本地快捷指令（如 /model、/new、/fork、/export）直接在本地路由执行，不消耗大模型轮次
	local local_cmd = mentions.match_local_command(text)
	if local_cmd and #self.staged_attachments == 0 then
		if self.input_buf and vim.api.nvim_buf_is_valid(self.input_buf) then
			vim.api.nvim_buf_set_lines(self.input_buf, 0, -1, false, { "" })
			self:_refresh_input_decorations()
		end
		self:run_action(local_cmd.action)
		return
	end

	-- 展开自定义 Prompt 模板（如 /review、/tests、/explain）；未手工指定 @ 时自动附带当前 @buffer
	local tpl = mentions.match_prompt_template(text, config.get().prompts)
	local final_text = text
	local mention_input = text
	if tpl then
		final_text = tpl.trailing ~= "" and (tpl.prompt .. "\n\n" .. tpl.trailing) or tpl.prompt
		if #self.staged_attachments == 0 and not text:find("@", 1, true) then
			mention_input = text .. " @buffer"
		end
	end

	if text ~= "" then
		local h_cfg = config.get().history
		history_mod.push(self.prompt_history, text, h_cfg and h_cfg.max_items or 100)
		if h_cfg and h_cfg.persist then
			history_mod.save(self.prompt_history)
		end
	end
	self.history_cursor = 0
	self.draft_backup = ""

	-- 解析正文中内联的 @file / @buffer / @diagnostics / @git / @diff / @quickfix / @rules:* 为标准 ACP resource 块
	local mention_blocks, mention_tags = mentions.resolve_mentions(mention_input, {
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
	local blocks, display_text = context.build_prompt(final_text, all_attachments, all_tags)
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
	return mentions.complete_slash(base, cmds, config.get().prompts)
end

---@param session AgySession
---@param handlers table<string, fun()>|nil
---@return AgyChatUI
function M.new(session, handlers)
	local root_cfg = config.get()
	local initial_history = {}
	if root_cfg.history and root_cfg.history.persist then
		initial_history = history_mod.load(root_cfg.history.max_items)
	end
	local initial_layout = root_cfg.ui.layout or "split"
	local initial_status_pos = root_cfg.ui.status_position or "top"
	if root_cfg.preferences and root_cfg.preferences.persist then
		local saved_prefs = prefs_mod.load()
		if saved_prefs.layout == "split" or saved_prefs.layout == "float" then
			initial_layout = saved_prefs.layout
		end
		if saved_prefs.status_position == "top" or saved_prefs.status_position == "bottom" then
			initial_status_pos = saved_prefs.status_position
		end
		if saved_prefs.lang == "en" or saved_prefs.lang == "zh" then
			i18n.set_lang(saved_prefs.lang)
		end
	end

	local ui = setmetatable({
		session = session,
		chat_buf = nil,
		input_buf = nil,
		chat_win = nil,
		input_win = nil,
		prev_win = nil,
		prev_buf = nil,
		layout = initial_layout,
		status_position = initial_status_pos,
		win_generation = 0,
		win_pair_group = nil,
		ac_popup = ac_popup_mod.new(),
		ac_suppressed_col = nil,
		flush_timer = nil,
		spinner_timer = nil,
		spinner_idx = 1,
		render_dirty = false,
		_last_lines = nil,
		_last_marks = nil,
		collapse_thoughts = root_cfg.ui.collapse_thoughts,
		staged_attachments = {},
		staged_tags = {},
		prompt_history = initial_history,
		history_cursor = 0,
		draft_backup = "",
		startup_prompt_active = false,
		handlers = handlers or {},
	}, ChatUI)

	active_ui_instance = ui
	usage_mod.on_update(function()
		if ui:is_open() then
			ui:_update_winbars()
		end
	end)

	session:subscribe(function(event, payload)
		if event == "error" then
			vim.notify("[AGY] " .. tostring(payload), vim.log.levels.ERROR)
		end
		if event == "phase" then
			ui:_sync_spinner()
		end
		if event == "ask_question" and type(payload) == "table" then
			ask_question_ui.prompt(payload, function(prompt_text, display_text)
				if prompt_text and prompt_text ~= "" then
					session:_clear_pending_ask()
					ui:open(false, nil, { skip_startup_prompt = true })
					session:prompt(prompt_text, display_text)
				end
			end)
		end
		if event == "ask_question_resolved" then
			ask_question_ui.close_if_id(payload)
		end
		if event == "update" and payload == "prompt_done" then
			local cur_cfg = config.get()
			if cur_cfg.usage and cur_cfg.usage.auto_refresh then
				usage_mod.fetch({
					ttl_sec = cur_cfg.usage.ttl_sec,
					cmd = cur_cfg.cmd,
					env = cur_cfg.env,
				})
			end
			if not ui:is_open() and cur_cfg.ui.notify_on_background_done then
				local last = session.turns[#session.turns]
				local snippet = last and last.text and vim.trim(last.text):gsub("%s+", " ") or ""
				if #snippet > 72 then
					snippet = snippet:sub(1, 71) .. "…"
				end
				local suffix = snippet ~= "" and (": " .. snippet) or ""
				vim.notify(i18n.t("notify.bg_finished") .. suffix, vim.log.levels.INFO)
			end
		end
		if ui:is_open() then
			ui:schedule_render()
		end
	end)

	return ui
end

return M
