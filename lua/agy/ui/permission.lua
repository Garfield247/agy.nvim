-- 权限审批居中圆角浮窗：支持数字键 1-9、y/n、光标回车与 Esc 取消
local i18n = require("agy.i18n")

local M = {}

local ns = vim.api.nvim_create_namespace("agy_perm_float")

---@param params table
---@param decide fun(choice: table|nil)
function M.prompt(params, decide)
	local options = type(params.options) == "table" and params.options or {}
	if #options == 0 then
		decide(nil)
		return
	end

	-- 无头或极小屏幕下自动退化为 vim.ui.select
	if #vim.api.nvim_list_uis() == 0 or vim.o.columns < 40 or vim.o.lines < 12 then
		local tool = type(params.toolCall) == "table" and params.toolCall or {}
		vim.ui.select(options, {
			prompt = string.format("AGY Permission [%s] %s:", tostring(tool.kind or "tool"), tostring(tool.title or "")),
			format_item = function(item)
				return tostring(item.name or item.optionId)
			end,
		}, decide)
		return
	end

	local tool = type(params.toolCall) == "table" and params.toolCall or {}
	local kind = tostring(tool.kind or "action")
	local title = tostring(tool.title or "Execute agent action")

	local lines = {
		i18n.t("perm.action") .. title,
		i18n.t("perm.kind") .. kind,
		"",
	}

	local opt_start_line = #lines + 1
	local max_width = math.max(46, #lines[1] + 4)
	for i, opt in ipairs(options) do
		local label = tostring(opt.name or opt.optionId)
		local row = string.format("   [%d] %s", i, label)
		table.insert(lines, row)
		max_width = math.max(max_width, #row + 4)
	end
	table.insert(lines, "")
	table.insert(lines, i18n.t("perm.footer"))
	max_width = math.max(max_width, #lines[#lines] + 2)

	local width = math.min(max_width, vim.o.columns - 6)
	local height = #lines

	local buf = vim.api.nvim_create_buf(false, true)
	vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
	vim.bo[buf].buftype = "nofile"
	vim.bo[buf].bufhidden = "wipe"
	vim.bo[buf].modifiable = false

	vim.api.nvim_buf_add_highlight(buf, ns, "AgyPermTitle", 0, 0, -1)
	vim.api.nvim_buf_add_highlight(buf, ns, "AgyThoughtText", 1, 0, -1)
	for i = 1, #options do
		local lnum = opt_start_line + i - 2
		vim.api.nvim_buf_add_highlight(buf, ns, "AgyPermKey", lnum, 3, 6)
		vim.api.nvim_buf_add_highlight(buf, ns, "AgyPermOption", lnum, 7, -1)
	end
	vim.api.nvim_buf_add_highlight(buf, ns, "AgyPlaceholder", #lines - 1, 0, -1)

	local win = vim.api.nvim_open_win(buf, true, {
		relative = "editor",
		width = width,
		height = height,
		row = math.max(1, math.floor((vim.o.lines - height) / 2) - 1),
		col = math.max(1, math.floor((vim.o.columns - width) / 2)),
		style = "minimal",
		border = "rounded",
		title = i18n.t("perm.title"),
		title_pos = "center",
		zindex = 200,
	})
	vim.wo[win].cursorline = true
	vim.wo[win].winhighlight = "FloatBorder:AgyPermBorder,FloatTitle:AgyPermTitle"
	pcall(vim.api.nvim_win_set_cursor, win, { opt_start_line, 3 })

	local settled = false
	local function settle(choice)
		if settled then
			return
		end
		settled = true
		if vim.api.nvim_win_is_valid(win) then
			pcall(vim.api.nvim_win_close, win, true)
		end
		decide(choice)
	end

	local map = function(lhs, fn)
		vim.keymap.set("n", lhs, fn, { buffer = buf, silent = true, nowait = true })
	end

	for i, opt in ipairs(options) do
		if i <= 9 then
			map(tostring(i), function()
				settle(opt)
			end)
		end
	end

	map("<CR>", function()
		local row = vim.api.nvim_win_get_cursor(win)[1]
		local idx = row - opt_start_line + 1
		settle(options[idx] or options[1])
	end)
	map("y", function()
		for _, opt in ipairs(options) do
			if opt.kind == "allow_once" then
				settle(opt)
				return
			end
		end
		settle(options[1])
	end)
	map("n", function()
		for _, opt in ipairs(options) do
			if opt.kind == "reject_once" then
				settle(opt)
				return
			end
		end
		settle(nil)
	end)
	map("<Esc>", function()
		settle(nil)
	end)
	map("q", function()
		settle(nil)
	end)

	vim.api.nvim_create_autocmd("BufWipeout", {
		buffer = buf,
		once = true,
		callback = function()
			if not settled then
				settled = true
				decide(nil)
			end
		end,
	})
end

return M
