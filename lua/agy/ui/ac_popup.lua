-- 输入框正上方锚定的实时模糊补全浮窗（替代受限于前缀匹配与底部空间的原生 pum）
local highlights = require("agy.ui.highlights")

local M = {}

local ns = vim.api.nvim_create_namespace("agy_ac_popup")

local KIND_HL = {
	["[local]"] = "AgySlashCmd",
	["[agy]"] = "AgyPlanHeader",
	["[ctx]"] = "AgyToolDone",
	["[buf]"] = "AgyMention",
	["[rule]"] = "AgyToolRunning",
	["[file]"] = "AgyPermOption",
	["[dir]"] = "AgyPermKey",
}

---@class AgyAcPopup
---@field buf integer|nil
---@field win integer|nil
---@field items table[]
---@field selected integer
---@field trigger_col integer 1-based byte column where trigger (@ or /) starts
---@field trigger_kind "at"|"slash"|nil
local AcPopup = {}
AcPopup.__index = AcPopup

---@param text string
---@param max_cols integer
---@return string
local function truncate_display(text, max_cols)
	local s = (text or ""):gsub("[\r\n]+", " ")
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

---@return boolean
function AcPopup:is_open()
	return self.win ~= nil and vim.api.nvim_win_is_valid(self.win)
end

function AcPopup:close()
	if self.win and vim.api.nvim_win_is_valid(self.win) then
		pcall(vim.api.nvim_win_close, self.win, true)
	end
	self.win = nil
	self.items = {}
	self.selected = 1
	self.trigger_kind = nil
end

---@param self AgyAcPopup
---@param anchor_win integer
function AcPopup:_render(anchor_win)
	if not self.buf or not vim.api.nvim_buf_is_valid(self.buf) then
		local b = vim.api.nvim_create_buf(false, true)
		vim.bo[b].buftype = "nofile"
		vim.bo[b].bufhidden = "hide"
		vim.bo[b].buflisted = false
		vim.bo[b].swapfile = false
		vim.b[b].completion = false
		vim.b[b].snacks_indent = false
		vim.b[b].snacks_words = false
		self.buf = b
	end

	highlights.setup()

	local win_w = math.max(44, vim.api.nvim_win_get_width(anchor_win))
	local max_w = math.min(win_w, math.max(44, vim.o.columns - 6))
	local max_h = math.min(9, #self.items)
	local label_col_w = math.min(34, math.floor(max_w * 0.45))

	local lines = {}
	local hl_specs = {}
	for i, item in ipairs(self.items) do
		local kind_tag = tostring(item.kind or "")
		local abbr = truncate_display(tostring(item.abbr or item.word or ""), label_col_w)
		local desc_budget = math.max(10, max_w - vim.fn.strdisplaywidth(kind_tag) - label_col_w - 6)
		local desc = truncate_display(tostring(item.menu or ""), desc_budget)

		local pad = string.rep(" ", math.max(1, label_col_w - vim.fn.strdisplaywidth(abbr) + 2))
		local row
		if desc ~= "" then
			row = string.format(" %-7s %s%s%s", kind_tag, abbr, pad, desc)
		else
			row = string.format(" %-7s %s", kind_tag, abbr)
		end
		table.insert(lines, row)

		local k_start = 1
		local k_end = 1 + #kind_tag
		local a_start = 9
		local a_end = a_start + #abbr
		table.insert(hl_specs, {
			line = i - 1,
			k_start = k_start,
			k_end = k_end,
			k_hl = KIND_HL[kind_tag] or "AgyPlaceholder",
			a_start = a_start,
			a_end = a_end,
		})
	end

	vim.bo[self.buf].modifiable = true
	vim.api.nvim_buf_set_lines(self.buf, 0, -1, false, lines)
	vim.bo[self.buf].modifiable = false

	vim.api.nvim_buf_clear_namespace(self.buf, ns, 0, -1)
	for _, sp in ipairs(hl_specs) do
		vim.api.nvim_buf_add_highlight(self.buf, ns, sp.k_hl, sp.line, sp.k_start, sp.k_end)
		vim.api.nvim_buf_add_highlight(self.buf, ns, "AgyPermOption", sp.line, sp.a_start, sp.a_end)
		if #lines[sp.line + 1] > sp.a_end then
			vim.api.nvim_buf_add_highlight(self.buf, ns, "AgyPlaceholder", sp.line, sp.a_end, -1)
		end
	end

	-- 计算锚点窗口在屏幕上的位置，贴着 input_win 正上方打开（若上方空间不足则贴下方）
	local pos = vim.api.nvim_win_get_position(anchor_win)
	local anchor_row = pos[1]
	local anchor_col = pos[2]
	local row = anchor_row - max_h - 2
	if row < 0 then
		row = anchor_row + vim.api.nvim_win_get_height(anchor_win) + 1
	end

	local title = self.trigger_kind == "slash"
		and " / Commands & Skills (<Tab>/<CR> apply · <C-j>/<C-k> move · <C-e> hide) "
		or " @ Context & Files (<Tab>/<CR> insert · <C-j>/<C-k> move · <C-e> hide) "

	local win_cfg = {
		relative = "editor",
		row = math.max(0, row),
		col = math.max(0, anchor_col),
		width = max_w,
		height = max_h,
		style = "minimal",
		border = "rounded",
		title = title,
		title_pos = "left",
		focusable = false,
		zindex = 220,
	}

	if self:is_open() then
		pcall(vim.api.nvim_win_set_config, self.win, win_cfg)
	else
		self.win = vim.api.nvim_open_win(self.buf, false, win_cfg)
		vim.wo[self.win].cursorline = true
		vim.wo[self.win].wrap = false
		vim.wo[self.win].winhighlight = "Normal:NormalFloat,FloatBorder:AgyFloatBorder,FloatTitle:AgyWinbarTitle,CursorLine:PmenuSel"
	end

	self.selected = math.max(1, math.min(#self.items, self.selected))
	pcall(vim.api.nvim_win_set_cursor, self.win, { self.selected, 0 })
end

---@param anchor_win integer
---@param kind "at"|"slash"
---@param trigger_col integer 1-based byte position of '@' or '/'
---@param items table[]
function AcPopup:show(anchor_win, kind, trigger_col, items)
	if not items or #items == 0 or not anchor_win or not vim.api.nvim_win_is_valid(anchor_win) then
		self:close()
		return
	end
	if self.trigger_kind ~= kind or self.trigger_col ~= trigger_col then
		self.selected = 1
	end
	self.trigger_kind = kind
	self.trigger_col = trigger_col
	self.items = items
	self.selected = math.max(1, math.min(#items, self.selected))
	self:_render(anchor_win)
end

---@param delta integer
function AcPopup:move(delta)
	if not self:is_open() or #self.items == 0 then
		return
	end
	self.selected = ((self.selected - 1 + delta) % #self.items) + 1
	pcall(vim.api.nvim_win_set_cursor, self.win, { self.selected, 0 })
end

---@return table|nil
function AcPopup:current_item()
	if not self:is_open() then
		return nil
	end
	return self.items[self.selected]
end

---@return AgyAcPopup
function M.new()
	return setmetatable({
		buf = nil,
		win = nil,
		items = {},
		selected = 1,
		trigger_col = 1,
		trigger_kind = nil,
	}, AcPopup)
end

return M
