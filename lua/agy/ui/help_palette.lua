-- 面板快捷键命令面板（按 ? 呼出，支持实时输入过滤、上下选择、1-9 直选并立即执行）
local highlights = require("agy.ui.highlights")
local mentions = require("agy.mentions")

local M = {}

local list_ns = vim.api.nvim_create_namespace("agy_help_palette_list")
local input_ns = vim.api.nvim_create_namespace("agy_help_palette_input")

---@class AgyPaletteEntry
---@field id string
---@field key string
---@field title string
---@field desc string
---@field keywords? string
---@field run fun()

--- 纯函数：按输入关键词过滤并排序面板动作清单（支持快捷键名、英文标题、中文描述与拼音/缩写模糊匹配）
---@param items AgyPaletteEntry[]
---@param query string|nil
---@return AgyPaletteEntry[]
function M.filter_items(items, query)
	local q = vim.trim(query or "")
	if q == "" then
		return items
	end
	local low = q:lower()
	local scored = {}
	for idx, item in ipairs(items) do
		local k_low = tostring(item.key or ""):lower()
		local t_low = tostring(item.title or ""):lower()
		local d_low = tostring(item.desc or ""):lower()
		local kw_low = tostring(item.keywords or ""):lower()

		local score = nil
		if k_low == low then
			score = 3000
		elseif k_low:find(low, 1, true) then
			score = 2200 - #k_low
		elseif t_low:find(low, 1, true) then
			score = 1800 - t_low:find(low, 1, true)
		elseif d_low:find(low, 1, true) or kw_low:find(low, 1, true) then
			score = 1400
		else
			local f1 = mentions.fuzzy_score(q, item.title or "")
			local f2 = mentions.fuzzy_score(q, item.key or "")
			if f1 or f2 then
				score = math.max(f1 or -9999, f2 or -9999)
			end
		end

		if score then
			table.insert(scored, { item = item, score = score, idx = idx })
		end
	end

	table.sort(scored, function(a, b)
		if a.score ~= b.score then
			return a.score > b.score
		end
		return a.idx < b.idx
	end)

	local out = {}
	for _, entry in ipairs(scored) do
		table.insert(out, entry.item)
	end
	return out
end

---@param text string
---@param max_cols integer
---@return string
local function truncate_display(text, max_cols)
	local s = tostring(text or ""):gsub("[\r\n]+", " ")
	if vim.fn.strdisplaywidth(s) <= max_cols then
		return s
	end
	local out = ""
	for _, ch in ipairs(vim.fn.split(s, "\\zs")) do
		if vim.fn.strdisplaywidth(out .. ch) > max_cols - 1 then
			break
		end
		out = out .. ch
	end
	return out .. "…"
end

---@param items AgyPaletteEntry[]
---@param opts { caller_win?: integer }|nil
function M.open(items, opts)
	opts = opts or {}
	if not items or #items == 0 then
		return
	end

	highlights.setup()

	local caller_win = opts.caller_win or vim.api.nvim_get_current_win()
	local filtered = items
	local selected = 1
	local closing = false

	local width = math.min(78, math.max(46, vim.o.columns - 8))
	local max_list_h = math.max(5, math.min(14, vim.o.lines - 10))
	local total_h = 3 + max_list_h
	local start_row = math.max(1, math.floor((vim.o.lines - total_h) / 2) - 1)
	local start_col = math.max(0, math.floor((vim.o.columns - width) / 2))

	local search_buf = vim.api.nvim_create_buf(false, true)
	local list_buf = vim.api.nvim_create_buf(false, true)
	for _, b in ipairs({ search_buf, list_buf }) do
		vim.bo[b].buftype = "nofile"
		vim.bo[b].bufhidden = "wipe"
		vim.bo[b].buflisted = false
		vim.bo[b].swapfile = false
		vim.b[b].completion = false
		vim.b[b].cmp_enabled = false
		vim.b[b].snacks_indent = false
		vim.b[b].snacks_words = false
		vim.b[b].minicursorword_disable = true
		vim.b[b].autopairs_enabled = false
	end
	vim.bo[list_buf].modifiable = false

	local list_win = vim.api.nvim_open_win(list_buf, false, {
		relative = "editor",
		row = start_row + 3,
		col = start_col,
		width = width,
		height = math.min(max_list_h, #filtered),
		style = "minimal",
		border = "rounded",
		title = " <CR> Run · <C-j>/<C-k> Move · <C-c>/<Esc> Close ",
		title_pos = "right",
		focusable = true,
		zindex = 230,
	})
	vim.wo[list_win].cursorline = true
	vim.wo[list_win].wrap = false
	vim.wo[list_win].statuscolumn = ""
	vim.wo[list_win].winhighlight = "Normal:NormalFloat,FloatBorder:AgyFloatBorder,FloatTitle:AgyPlaceholder,CursorLine:PmenuSel"

	local search_win = vim.api.nvim_open_win(search_buf, true, {
		relative = "editor",
		row = start_row,
		col = start_col,
		width = width,
		height = 1,
		style = "minimal",
		border = "rounded",
		title = " 󰌌 AGY Panel Shortcuts & Actions ",
		title_pos = "center",
		zindex = 231,
	})
	vim.wo[search_win].wrap = false
	vim.wo[search_win].statuscolumn = ""
	vim.wo[search_win].winhighlight = "Normal:NormalFloat,FloatBorder:AgyInputFloatBorder,FloatTitle:AgyWinbarTitle"

	local group = vim.api.nvim_create_augroup("AgyHelpPalette_" .. tostring(search_win), { clear = true })

	local function close_palette(restore_focus)
		if closing then
			return
		end
		closing = true
		pcall(vim.api.nvim_del_augroup_by_id, group)
		if vim.api.nvim_win_is_valid(search_win) then
			pcall(vim.api.nvim_win_close, search_win, true)
		end
		if vim.api.nvim_win_is_valid(list_win) then
			pcall(vim.api.nvim_win_close, list_win, true)
		end
		if restore_focus ~= false and caller_win and vim.api.nvim_win_is_valid(caller_win) then
			pcall(vim.api.nvim_set_current_win, caller_win)
		end
	end

	local function render_search_placeholder()
		if not vim.api.nvim_buf_is_valid(search_buf) then
			return
		end
		local line = vim.api.nvim_buf_get_lines(search_buf, 0, 1, false)[1] or ""
		vim.api.nvim_buf_clear_namespace(search_buf, input_ns, 0, -1)
		if vim.trim(line) == "" then
			vim.api.nvim_buf_set_extmark(search_buf, input_ns, 0, 0, {
				virt_text = {
					{ "󰍉 Type keyword or key to filter (e.g. model / 浮窗 / gm)...", "AgyPlaceholder" },
				},
				virt_text_pos = "overlay",
			})
		end
	end

	local function render_list()
		if not vim.api.nvim_buf_is_valid(list_buf) or not vim.api.nvim_win_is_valid(list_win) then
			return
		end
		local lines = {}
		local hl_rows = {}
		local key_col_w = 10
		local title_col_w = 24
		local desc_budget = math.max(12, width - key_col_w - title_col_w - 8)

		if #filtered == 0 then
			table.insert(lines, "  (No matching shortcuts)")
			table.insert(hl_rows, { line = 0, empty = true })
		else
			for i, item in ipairs(filtered) do
				local key_txt = truncate_display("[" .. tostring(item.key or "") .. "]", key_col_w)
				local title_txt = truncate_display(tostring(item.title or ""), title_col_w)
				local desc_txt = truncate_display(tostring(item.desc or ""), desc_budget)
				local k_pad = string.rep(" ", math.max(1, key_col_w - vim.fn.strdisplaywidth(key_txt) + 1))
				local t_pad = string.rep(" ", math.max(1, title_col_w - vim.fn.strdisplaywidth(title_txt) + 2))
				local row = string.format(" %s%s%s%s%s", key_txt, k_pad, title_txt, t_pad, desc_txt)
				table.insert(lines, row)

				local k_start = 1
				local k_end = 1 + #key_txt
				local t_start = k_end + #k_pad
				local t_end = t_start + #title_txt
				table.insert(hl_rows, {
					line = i - 1,
					k_start = k_start,
					k_end = k_end,
					t_start = t_start,
					t_end = t_end,
				})
			end
		end

		vim.bo[list_buf].modifiable = true
		vim.api.nvim_buf_set_lines(list_buf, 0, -1, false, lines)
		vim.bo[list_buf].modifiable = false

		vim.api.nvim_buf_clear_namespace(list_buf, list_ns, 0, -1)
		for _, hr in ipairs(hl_rows) do
			if hr.empty then
				vim.api.nvim_buf_add_highlight(list_buf, list_ns, "AgyPlaceholder", hr.line, 0, -1)
			else
				vim.api.nvim_buf_add_highlight(list_buf, list_ns, "AgyPermKey", hr.line, hr.k_start, hr.k_end)
				vim.api.nvim_buf_add_highlight(list_buf, list_ns, "AgyPermOption", hr.line, hr.t_start, hr.t_end)
				vim.api.nvim_buf_add_highlight(list_buf, list_ns, "AgyThoughtText", hr.line, hr.t_end, -1)
			end
		end

		local target_h = math.max(1, math.min(max_list_h, math.max(1, #filtered)))
		if vim.api.nvim_win_get_height(list_win) ~= target_h then
			pcall(vim.api.nvim_win_set_height, list_win, target_h)
		end

		selected = math.max(1, math.min(math.max(1, #filtered), selected))
		pcall(vim.api.nvim_win_set_cursor, list_win, { selected, 0 })
	end

	local function refresh_filter()
		if not vim.api.nvim_buf_is_valid(search_buf) then
			return
		end
		local query = vim.api.nvim_buf_get_lines(search_buf, 0, 1, false)[1] or ""
		filtered = M.filter_items(items, query)
		selected = 1
		render_search_placeholder()
		render_list()
	end

	local function move_selection(delta)
		if #filtered == 0 or not vim.api.nvim_win_is_valid(list_win) then
			return
		end
		selected = ((selected - 1 + delta) % #filtered) + 1
		pcall(vim.api.nvim_win_set_cursor, list_win, { selected, 0 })
	end

	local function execute_item(entry)
		if not entry or type(entry.run) ~= "function" then
			return
		end
		if vim.fn.mode() == "i" then
			vim.cmd("stopinsert")
		end
		close_palette(true)
		entry.run()
	end

	local function execute_selected()
		execute_item(filtered[selected])
	end

	render_search_placeholder()
	render_list()

	vim.api.nvim_create_autocmd({ "TextChanged", "TextChangedI" }, {
		group = group,
		buffer = search_buf,
		callback = function()
			refresh_filter()
		end,
	})

	vim.api.nvim_create_autocmd("WinClosed", {
		group = group,
		pattern = { tostring(search_win), tostring(list_win) },
		once = true,
		callback = function()
			vim.schedule(function()
				close_palette(true)
			end)
		end,
	})

	local function bind_common(buf)
		vim.keymap.set({ "i", "n" }, "<CR>", function()
			execute_selected()
		end, { buffer = buf, silent = true, nowait = true })

		vim.keymap.set({ "i", "n" }, "<C-j>", function()
			move_selection(1)
		end, { buffer = buf, silent = true, nowait = true })
		vim.keymap.set({ "i", "n" }, "<C-n>", function()
			move_selection(1)
		end, { buffer = buf, silent = true, nowait = true })
		vim.keymap.set({ "i", "n" }, "<Down>", function()
			move_selection(1)
		end, { buffer = buf, silent = true, nowait = true })

		vim.keymap.set({ "i", "n" }, "<C-k>", function()
			move_selection(-1)
		end, { buffer = buf, silent = true, nowait = true })
		vim.keymap.set({ "i", "n" }, "<C-p>", function()
			move_selection(-1)
		end, { buffer = buf, silent = true, nowait = true })
		vim.keymap.set({ "i", "n" }, "<Up>", function()
			move_selection(-1)
		end, { buffer = buf, silent = true, nowait = true })

		vim.keymap.set({ "i", "n" }, "<C-c>", function()
			vim.cmd("stopinsert")
			close_palette(true)
		end, { buffer = buf, silent = true, nowait = true })
		vim.keymap.set("n", "<Esc>", function()
			close_palette(true)
		end, { buffer = buf, silent = true, nowait = true })
		vim.keymap.set("n", "q", function()
			close_palette(true)
		end, { buffer = buf, silent = true, nowait = true })
	end

	bind_common(search_buf)
	bind_common(list_buf)

	vim.keymap.set("n", "j", function()
		move_selection(1)
	end, { buffer = search_buf, silent = true, nowait = true })
	vim.keymap.set("n", "k", function()
		move_selection(-1)
	end, { buffer = search_buf, silent = true, nowait = true })
	vim.keymap.set("n", "j", function()
		move_selection(1)
	end, { buffer = list_buf, silent = true, nowait = true })
	vim.keymap.set("n", "k", function()
		move_selection(-1)
	end, { buffer = list_buf, silent = true, nowait = true })

	-- 避免在搜索框按 i/a 以外无意义操作外，允许在列表窗按 1-9 快速执行前 9 项
	for i = 1, 9 do
		vim.keymap.set("n", tostring(i), function()
			execute_item(filtered[i])
		end, { buffer = list_buf, silent = true, nowait = true })
	end

	vim.cmd("startinsert")
end

return M
