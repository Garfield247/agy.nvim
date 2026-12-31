-- 原生居中圆角浮窗选择器（彻底告别命令行 inputlist，支持 j/k、<C-j>/<C-k>、1-9 一键直选、/ 实时过滤）
local highlights = require("agy.ui.highlights")
local i18n = require("agy.i18n")

local M = {}

local ns = vim.api.nvim_create_namespace("agy_select_float")

---@class AgySelectOpts
---@field prompt? string
---@field format_item? fun(item: any): string
---@field initial_index? integer
---@field filterable? boolean

---@param items any[]
---@param opts AgySelectOpts|nil
---@param on_choice fun(item: any|nil, idx: integer|nil)
function M.open(items, opts, on_choice)
	opts = opts or {}
	if not items or #items == 0 then
		on_choice(nil, nil)
		return
	end

	-- 无头测试或极窄窗口环境自动走 vim.ui.select（便于单测与降级兼容）
	if #vim.api.nvim_list_uis() == 0 or vim.o.columns < 40 or vim.o.lines < 10 then
		vim.ui.select(items, opts, on_choice)
		return
	end

	highlights.setup()

	local format_item = opts.format_item or tostring
	local all_entries = {}
	for i, item in ipairs(items) do
		table.insert(all_entries, {
			item = item,
			orig_idx = i,
			text = tostring(format_item(item)),
		})
	end

	local filtered = all_entries
	local query = ""
	local filterable = opts.filterable ~= false
	local title_text = " " .. vim.trim((opts.prompt or "Select"):gsub(":%s*$", "")) .. " "
	local default_hint = filterable and i18n.t("select.hint_filter") or i18n.t("select.hint_plain")

	local buf = vim.api.nvim_create_buf(false, true)
	vim.bo[buf].buftype = "nofile"
	vim.bo[buf].bufhidden = "wipe"
	vim.bo[buf].buflisted = false
	vim.bo[buf].swapfile = false
	vim.b[buf].completion = false
	vim.b[buf].snacks_indent = false
	vim.b[buf].snacks_words = false

	local max_w = math.max(54, vim.fn.strdisplaywidth(title_text) + 6, vim.fn.strdisplaywidth(default_hint) + 4)
	for _, entry in ipairs(all_entries) do
		max_w = math.max(max_w, vim.fn.strdisplaywidth(entry.text) + 10)
	end
	local width = math.min(max_w, vim.o.columns - 8)
	local max_list_h = math.max(5, math.min(14, vim.o.lines - 10))
	local footer_lines = 2
	local height = math.min(#all_entries, max_list_h) + footer_lines

	local win = vim.api.nvim_open_win(buf, true, {
		relative = "editor",
		width = width,
		height = height,
		row = math.max(1, math.floor((vim.o.lines - height) / 2) - 1),
		col = math.max(1, math.floor((vim.o.columns - width) / 2)),
		style = "minimal",
		border = "rounded",
		title = title_text,
		title_pos = "center",
		zindex = 210,
	})
	vim.wo[win].cursorline = true
	vim.wo[win].wrap = false
	vim.wo[win].winhighlight = "Normal:NormalFloat,FloatBorder:AgyWinbarBadgeReady,FloatTitle:AgyWinbarTitle,CursorLine:PmenuSel"

	local settled = false
	local function settle(choice, orig_idx)
		if settled then
			return
		end
		settled = true
		if vim.api.nvim_win_is_valid(win) then
			pcall(vim.api.nvim_win_close, win, true)
		end
		on_choice(choice, orig_idx)
	end

	local function render()
		if not vim.api.nvim_buf_is_valid(buf) or not vim.api.nvim_win_is_valid(win) then
			return
		end
		local lines = {}
		local hls = {}

		if #filtered == 0 then
			table.insert(lines, i18n.t("select.empty"))
			table.insert(hls, { line = 0, hl = "AgyPlaceholder" })
		else
			for idx, entry in ipairs(filtered) do
				local key_hint = idx <= 9 and string.format("[%d]", idx) or "   "
				local row = string.format(" %s %s", key_hint, entry.text)
				table.insert(lines, row)
				local is_active = entry.text:find("●", 1, true) ~= nil
					or entry.text:find("★", 1, true) ~= nil
					or entry.text:find("✦", 1, true) ~= nil
				table.insert(hls, {
					line = idx - 1,
					key_end = 4,
					hl = is_active and "AgyToolDone" or "AgyPermOption",
				})
			end
		end

		local list_end = #lines
		table.insert(lines, " " .. string.rep("─", math.max(10, width - 2)))
		local hint = default_hint
		if query ~= "" then
			hint = i18n.t("select.hint_active_filter", query)
		end
		table.insert(lines, " " .. hint)

		vim.bo[buf].modifiable = true
		vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
		vim.bo[buf].modifiable = false

		vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
		for _, h in ipairs(hls) do
			if h.key_end then
				vim.api.nvim_buf_add_highlight(buf, ns, "AgyPermKey", h.line, 1, h.key_end)
				vim.api.nvim_buf_add_highlight(buf, ns, h.hl, h.line, h.key_end + 1, -1)
			else
				vim.api.nvim_buf_add_highlight(buf, ns, h.hl, h.line, 0, -1)
			end
		end
		vim.api.nvim_buf_add_highlight(buf, ns, "AgySeparator", list_end, 0, -1)
		vim.api.nvim_buf_add_highlight(buf, ns, "AgyPlaceholder", #lines - 1, 0, -1)

		local target_h = math.max(3, math.min(max_list_h, math.max(1, #filtered)) + footer_lines)
		if vim.api.nvim_win_get_height(win) ~= target_h then
			pcall(vim.api.nvim_win_set_height, win, target_h)
		end

		local cur = vim.api.nvim_win_get_cursor(win)[1]
		local max_row = math.max(1, #filtered)
		if cur > max_row then
			pcall(vim.api.nvim_win_set_cursor, win, { max_row, 1 })
		end
	end

	local function apply_filter(q)
		query = q or ""
		if query == "" then
			filtered = all_entries
		else
			local low = query:lower()
			filtered = {}
			for _, entry in ipairs(all_entries) do
				if entry.text:lower():find(low, 1, true) then
					table.insert(filtered, entry)
				end
			end
		end
		render()
		if #filtered > 0 and vim.api.nvim_win_is_valid(win) then
			pcall(vim.api.nvim_win_set_cursor, win, { 1, 1 })
		end
	end

	render()
	if opts.initial_index and opts.initial_index >= 1 and opts.initial_index <= #filtered then
		pcall(vim.api.nvim_win_set_cursor, win, { opts.initial_index, 1 })
	end

	local map = function(lhs, fn)
		vim.keymap.set("n", lhs, fn, { buffer = buf, silent = true, nowait = true })
	end

	local function move_cursor(delta)
		if #filtered == 0 or not vim.api.nvim_win_is_valid(win) then
			return
		end
		local cur = vim.api.nvim_win_get_cursor(win)[1]
		local next_row = ((cur - 1 + delta) % #filtered) + 1
		vim.api.nvim_win_set_cursor(win, { next_row, 1 })
	end

	map("j", function()
		move_cursor(1)
	end)
	map("k", function()
		move_cursor(-1)
	end)
	map("J", function()
		move_cursor(5)
	end)
	map("K", function()
		move_cursor(-5)
	end)
	map("S", "<nop>")
	map("<Down>", function()
		move_cursor(1)
	end)
	map("<Up>", function()
		move_cursor(-1)
	end)
	map("<C-j>", function()
		move_cursor(1)
	end)
	map("<C-k>", function()
		move_cursor(-1)
	end)
	map("<C-n>", function()
		move_cursor(1)
	end)
	map("<C-p>", function()
		move_cursor(-1)
	end)

	for i = 1, 9 do
		map(tostring(i), function()
			local entry = filtered[i]
			if entry then
				settle(entry.item, entry.orig_idx)
			end
		end)
	end

	map("<CR>", function()
		if #filtered == 0 then
			return
		end
		local row = vim.api.nvim_win_get_cursor(win)[1]
		local entry = filtered[row]
		if entry then
			settle(entry.item, entry.orig_idx)
		end
	end)

	if filterable then
		map("/", function()
			vim.ui.input({ prompt = i18n.t("select.filter_prompt"), default = query }, function(input)
				if input ~= nil then
					apply_filter(input)
				end
			end)
		end)
		map("r", function()
			apply_filter("")
		end)
	end

	map("<Esc>", function()
		settle(nil, nil)
	end)
	map("q", function()
		settle(nil, nil)
	end)
	map("Q", function()
		settle(nil, nil)
	end)

	vim.api.nvim_create_autocmd("BufWipeout", {
		buffer = buf,
		once = true,
		callback = function()
			if not settled then
				settled = true
				on_choice(nil, nil)
			end
		end,
	})
end

return M
