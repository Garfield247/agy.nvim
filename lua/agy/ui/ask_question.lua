-- Agent ask_question 居中交互式浮窗：支持单选（1-9 直选）、多选（Space 勾选）、o 自定义输入与多题向导
local highlights = require("agy.ui.highlights")
local i18n = require("agy.i18n")

local M = {}

local ns = vim.api.nvim_create_namespace("agy_ask_question_float")

---@type { id: string|nil, win: integer|nil }
local active_modal = { id = nil, win = nil }

---@class AgyAskQuestionItem
---@field question string
---@field options string[]
---@field is_multi_select boolean|nil

---@class AgyAskAnswer
---@field selected_indices integer[]
---@field custom_texts string[]

--- 将各题答案格式化为投递给 `session/prompt` 的文本与简洁展示文案
---@param questions AgyAskQuestionItem[]
---@param answers AgyAskAnswer[]
---@return string prompt_text, string display_text
function M.format_answers(questions, answers)
	local lines = {}
	for qi, q in ipairs(questions) do
		local ans = answers[qi] or { selected_indices = {}, custom_texts = {} }
		local opts = type(q.options) == "table" and q.options or {}
		local parts = {}

		local indices = vim.deepcopy(ans.selected_indices or {})
		table.sort(indices)
		for _, idx in ipairs(indices) do
			local label = opts[idx]
			if label then
				table.insert(parts, string.format("%d. %s", idx, tostring(label)))
			else
				table.insert(parts, tostring(idx))
			end
		end
		for _, custom in ipairs(ans.custom_texts or {}) do
			if vim.trim(custom) ~= "" then
				table.insert(parts, vim.trim(custom))
			end
		end

		local summary = #parts > 0 and table.concat(parts, "; ") or "(skipped)"
		if #questions == 1 then
			return summary, summary
		end
		table.insert(lines, string.format("Q%d (%s): %s", qi, tostring(q.question or ""), summary))
	end
	local combined = table.concat(lines, "\n")
	return combined, combined
end

---@param tool_call_id string|nil
function M.close_if_id(tool_call_id)
	if active_modal.win and vim.api.nvim_win_is_valid(active_modal.win) then
		if not tool_call_id or active_modal.id == tool_call_id then
			pcall(vim.api.nvim_win_close, active_modal.win, true)
			active_modal.win = nil
			active_modal.id = nil
		end
	end
end

---@param payload { id?: string, questions: AgyAskQuestionItem[] }
---@param on_submit fun(prompt_text: string|nil, display_text: string|nil)
function M.prompt(payload, on_submit)
	local questions = type(payload) == "table" and type(payload.questions) == "table" and payload.questions or {}
	if #questions == 0 then
		on_submit(nil, nil)
		return
	end

	-- 先关闭同会话旧弹窗避免浮窗堆叠
	M.close_if_id(nil)

	-- 无头或极小窗口自动降级为 vim.ui.select（单题单选便利测试/降级）
	if #vim.api.nvim_list_uis() == 0 or vim.o.columns < 40 or vim.o.lines < 12 then
		local q1 = questions[1]
		local opts = type(q1.options) == "table" and q1.options or {}
		if #opts == 0 then
			on_submit(nil, nil)
			return
		end
		vim.ui.select(opts, {
			prompt = tostring(q1.question or "Select option:"),
		}, function(_, idx)
			if not idx then
				on_submit(nil, nil)
				return
			end
			local p, d = M.format_answers({ q1 }, { { selected_indices = { idx }, custom_texts = {} } })
			on_submit(p, d)
		end)
		return
	end

	highlights.setup()

	local answers = {}
	for i = 1, #questions do
		answers[i] = { selected_indices = {}, custom_texts = {} }
	end
	local current_q = 1

	local buf = vim.api.nvim_create_buf(false, true)
	vim.bo[buf].buftype = "nofile"
	vim.bo[buf].bufhidden = "wipe"
	vim.bo[buf].buflisted = false
	vim.bo[buf].swapfile = false
	vim.b[buf].completion = false
	vim.b[buf].snacks_indent = false
	vim.b[buf].snacks_words = false

	local width = math.min(82, math.max(58, vim.o.columns - 10))
	local win = vim.api.nvim_open_win(buf, true, {
		relative = "editor",
		width = width,
		height = 10,
		row = math.max(1, math.floor((vim.o.lines - 10) / 2) - 1),
		col = math.max(1, math.floor((vim.o.columns - width) / 2)),
		style = "minimal",
		border = "rounded",
		title = " 󰋗 Antigravity Question ",
		title_pos = "center",
		zindex = 215,
	})
	vim.wo[win].cursorline = true
	vim.wo[win].wrap = true
	vim.wo[win].linebreak = true
	vim.wo[win].winhighlight = "Normal:NormalFloat,FloatBorder:AgyPermBorder,FloatTitle:AgyPermTitle,CursorLine:PmenuSel"

	active_modal = { id = payload.id, win = win }

	local settled = false
	local option_row_map = {} -- buffer 1-based line -> { kind = "option"|"custom", idx = integer }

	local function finish(prompt_text, display_text)
		if settled then
			return
		end
		settled = true
		if active_modal.win == win then
			active_modal = { id = nil, win = nil }
		end
		if vim.api.nvim_win_is_valid(win) then
			pcall(vim.api.nvim_win_close, win, true)
		end
		on_submit(prompt_text, display_text)
	end

	---@param s string
	---@param max_w integer
	---@return string[]
	local function wrap_text(s, max_w)
		local out = {}
		for _, para in ipairs(vim.split(tostring(s or ""), "\n", { plain = true })) do
			if para == "" then
				table.insert(out, "")
			else
				local cur = ""
				for _, ch in ipairs(vim.fn.split(para, "\\zs")) do
					if vim.fn.strdisplaywidth(cur .. ch) > max_w then
						table.insert(out, cur)
						cur = ch
					else
						cur = cur .. ch
					end
				end
				if cur ~= "" then
					table.insert(out, cur)
				end
			end
		end
		return out
	end

	local function is_checked(ans, idx)
		return vim.tbl_contains(ans.selected_indices, idx)
	end

	local function toggle_index(ans, idx)
		for pos, v in ipairs(ans.selected_indices) do
			if v == idx then
				table.remove(ans.selected_indices, pos)
				return
			end
		end
		table.insert(ans.selected_indices, idx)
	end

	local function render()
		if not vim.api.nvim_buf_is_valid(buf) or not vim.api.nvim_win_is_valid(win) then
			return
		end

		local q = questions[current_q]
		local ans = answers[current_q]
		local opts = type(q.options) == "table" and q.options or {}
		local multi = q.is_multi_select == true

		local lines = {}
		local hls = {}
		option_row_map = {}

		local title = #questions > 1
				and string.format(
					" 󰋗 %s [%d/%d]%s ",
					i18n.t("ask.title"),
					current_q,
					#questions,
					multi and i18n.t("ask.multi_tag") or ""
				)
			or string.format(" 󰋗 %s%s ", i18n.t("ask.title"), multi and i18n.t("ask.multi_tag") or "")

		local q_wrapped = wrap_text(q.question or "Please choose:", width - 4)
		for _, ql in ipairs(q_wrapped) do
			local idx = #lines
			table.insert(lines, " " .. ql)
			table.insert(hls, { line = idx, hl = "AgyPermTitle" })
		end
		table.insert(lines, "")

		local first_opt_row = nil
		for oi, opt_text in ipairs(opts) do
			local key_tag = oi <= 9 and string.format("[%d]", oi) or "   "
			local checked = is_checked(ans, oi)
			local mark = multi and (checked and "[x] " or "[ ] ") or ""
			local opt_wrapped = wrap_text(tostring(opt_text), width - (multi and 12 or 8))
			for wi, seg in ipairs(opt_wrapped) do
				local row_idx = #lines
				if wi == 1 then
					table.insert(lines, string.format("  %s %s%s", key_tag, mark, seg))
					option_row_map[row_idx + 1] = { kind = "option", idx = oi }
					if not first_opt_row then
						first_opt_row = row_idx + 1
					end
					table.insert(hls, {
						line = row_idx,
						key_end = 2 + #key_tag,
						hl = checked and "AgyAskOptionSelected" or "AgyPermOption",
					})
				else
					local indent = string.rep(" ", multi and 10 or 6)
					table.insert(lines, indent .. seg)
					option_row_map[row_idx + 1] = { kind = "option", idx = oi }
					table.insert(hls, { line = row_idx, hl = checked and "AgyAskOptionSelected" or "AgyPermOption" })
				end
			end
		end

		for ci, custom in ipairs(ans.custom_texts) do
			local row_idx = #lines
			table.insert(lines, i18n.t("ask.other_tag") .. custom)
			option_row_map[row_idx + 1] = { kind = "custom", idx = ci }
			table.insert(hls, { line = row_idx, hl = "AgyAskOptionSelected" })
		end

		table.insert(lines, "")
		table.insert(lines, " " .. string.rep("─", math.max(10, width - 2)))
		table.insert(hls, { line = #lines - 1, hl = "AgySeparator" })

		local hint_parts = multi
				and { i18n.t("ask.hint_toggle"), i18n.t("ask.hint_next"), i18n.t("ask.hint_other") }
			or { i18n.t("ask.hint_choose"), i18n.t("ask.hint_confirm"), i18n.t("ask.hint_other") }
		if current_q > 1 then
			table.insert(hint_parts, i18n.t("ask.hint_back"))
		end
		table.insert(hint_parts, i18n.t("ask.hint_hide"))
		table.insert(lines, " " .. table.concat(hint_parts, " · "))
		table.insert(hls, { line = #lines - 1, hl = "AgyPlaceholder" })

		vim.bo[buf].modifiable = true
		vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
		vim.bo[buf].modifiable = false

		vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
		for _, h in ipairs(hls) do
			if h.key_end then
				vim.api.nvim_buf_add_highlight(buf, ns, "AgyPermKey", h.line, 2, h.key_end)
				vim.api.nvim_buf_add_highlight(buf, ns, h.hl, h.line, h.key_end + 1, -1)
			else
				vim.api.nvim_buf_add_highlight(buf, ns, h.hl, h.line, 0, -1)
			end
		end

		local target_h = math.max(8, math.min(vim.o.lines - 6, #lines))
		pcall(vim.api.nvim_win_set_config, win, {
			relative = "editor",
			width = width,
			height = target_h,
			row = math.max(1, math.floor((vim.o.lines - target_h) / 2) - 1),
			col = math.max(1, math.floor((vim.o.columns - width) / 2)),
			title = title,
			title_pos = "center",
		})
		if first_opt_row then
			pcall(vim.api.nvim_win_set_cursor, win, { first_opt_row, 2 })
		end
	end

	local function advance_or_submit()
		if current_q < #questions then
			current_q = current_q + 1
			render()
		else
			local p, d = M.format_answers(questions, answers)
			finish(p, d)
		end
	end

	local function current_option_entry()
		if not vim.api.nvim_win_is_valid(win) then
			return nil
		end
		local row = vim.api.nvim_win_get_cursor(win)[1]
		return option_row_map[row]
	end

	local function move_option(delta)
		if not vim.api.nvim_win_is_valid(win) then
			return
		end
		local total = vim.api.nvim_buf_line_count(buf)
		local cur = vim.api.nvim_win_get_cursor(win)[1]
		local cur_entry = option_row_map[cur]
		for step = 1, total do
			local next_row = ((cur - 1 + delta * step) % total) + 1
			local next_entry = option_row_map[next_row]
			if next_entry and (not cur_entry or next_entry.kind ~= cur_entry.kind or next_entry.idx ~= cur_entry.idx) then
				-- 若跨越多行选项，定位到该选项的第一行
				local first_row = next_row
				while
					first_row > 1
					and option_row_map[first_row - 1]
					and option_row_map[first_row - 1].kind == next_entry.kind
					and option_row_map[first_row - 1].idx == next_entry.idx
				do
					first_row = first_row - 1
				end
				vim.api.nvim_win_set_cursor(win, { first_row, 2 })
				return
			end
		end
	end

	render()

	local map = function(lhs, fn)
		vim.keymap.set("n", lhs, fn, { buffer = buf, silent = true, nowait = true })
	end

	map("j", function()
		move_option(1)
	end)
	map("k", function()
		move_option(-1)
	end)
	map("<Down>", function()
		move_option(1)
	end)
	map("<Up>", function()
		move_option(-1)
	end)
	map("<C-j>", function()
		move_option(1)
	end)
	map("<C-k>", function()
		move_option(-1)
	end)
	map("<C-n>", function()
		move_option(1)
	end)
	map("<C-p>", function()
		move_option(-1)
	end)

	for i = 1, 9 do
		map(tostring(i), function()
			local q = questions[current_q]
			local opts = type(q.options) == "table" and q.options or {}
			if i > #opts then
				return
			end
			local ans = answers[current_q]
			if q.is_multi_select then
				toggle_index(ans, i)
				render()
			else
				ans.selected_indices = { i }
				ans.custom_texts = {}
				advance_or_submit()
			end
		end)
	end

	map("<Space>", function()
		local q = questions[current_q]
		local entry = current_option_entry()
		if not entry then
			return
		end
		local ans = answers[current_q]
		if q.is_multi_select then
			if entry.kind == "option" then
				toggle_index(ans, entry.idx)
				render()
			elseif entry.kind == "custom" then
				table.remove(ans.custom_texts, entry.idx)
				render()
			end
		elseif entry.kind == "option" then
			ans.selected_indices = { entry.idx }
			ans.custom_texts = {}
			advance_or_submit()
		end
	end)

	map("<CR>", function()
		local q = questions[current_q]
		local ans = answers[current_q]
		local entry = current_option_entry()
		if q.is_multi_select then
			if #ans.selected_indices == 0 and #ans.custom_texts == 0 and entry and entry.kind == "option" then
				ans.selected_indices = { entry.idx }
			end
			if #ans.selected_indices == 0 and #ans.custom_texts == 0 then
				vim.notify(i18n.t("ask.need_option"), vim.log.levels.WARN)
				return
			end
			advance_or_submit()
		else
			if entry and entry.kind == "option" then
				ans.selected_indices = { entry.idx }
				ans.custom_texts = {}
			elseif #ans.selected_indices == 0 and #ans.custom_texts == 0 then
				ans.selected_indices = { 1 }
			end
			advance_or_submit()
		end
	end)

	map("o", function()
		vim.ui.input({ prompt = i18n.t("ask.other_prompt") }, function(input)
			if not input or vim.trim(input) == "" then
				return
			end
			local q = questions[current_q]
			local ans = answers[current_q]
			if q.is_multi_select then
				table.insert(ans.custom_texts, vim.trim(input))
				render()
			else
				ans.selected_indices = {}
				ans.custom_texts = { vim.trim(input) }
				advance_or_submit()
			end
		end)
	end)

	map("<BS>", function()
		if current_q > 1 then
			current_q = current_q - 1
			render()
		end
	end)
	map("h", function()
		if current_q > 1 then
			current_q = current_q - 1
			render()
		end
	end)

	map("<Esc>", function()
		finish(nil, nil)
	end)
	map("q", function()
		finish(nil, nil)
	end)

	vim.api.nvim_create_autocmd("BufWipeout", {
		buffer = buf,
		once = true,
		callback = function()
			if not settled then
				settled = true
				if active_modal.win == win then
					active_modal = { id = nil, win = nil }
				end
				on_submit(nil, nil)
			end
		end,
	})
end

return M
