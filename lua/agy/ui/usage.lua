-- 5h / 7w 账户配额详情居中浮窗（展示全分组进度条、重置时间与覆盖模型，支持 r 键实时强制刷新）
local config = require("agy.config")
local highlights = require("agy.ui.highlights")
local i18n = require("agy.i18n")
local usage = require("agy.usage")

local M = {}

local ns = vim.api.nvim_create_namespace("agy_usage_float")

---@param pct integer
---@param width integer
---@return string
local function progress_bar(pct, width)
	local filled = math.max(0, math.min(width, math.floor((pct / 100) * width + 0.5)))
	return string.rep("█", filled) .. string.rep("░", width - filled)
end

---@param pct integer
---@return string
local function quota_hl(pct)
	if pct <= 5 then
		return "AgyQuotaCrit"
	elseif pct <= 20 then
		return "AgyQuotaWarn"
	end
	return "AgyQuotaOk"
end

---@param session AgySession|nil
---@return string|nil model_id, string|nil model_name
local function active_model_info(session)
	local opt = session and session.config_options and session.config_options.model
	if not opt then
		return nil, nil
	end
	local val = opt.currentValue
	for _, item in ipairs(opt.options or {}) do
		if item.value == val then
			return val, item.name or val
		end
	end
	return val, val
end

---@param session AgySession|nil
function M.open(session)
	highlights.setup()

	local buf = vim.api.nvim_create_buf(false, true)
	vim.bo[buf].buftype = "nofile"
	vim.bo[buf].bufhidden = "wipe"
	vim.bo[buf].buflisted = false
	vim.bo[buf].swapfile = false
	vim.b[buf].completion = false
	vim.b[buf].snacks_indent = false
	vim.b[buf].snacks_words = false

	local width = math.min(72, math.max(54, vim.o.columns - 8))
	local initial_h = 10

	local win = vim.api.nvim_open_win(buf, true, {
		relative = "editor",
		width = width,
		height = initial_h,
		row = math.max(1, math.floor((vim.o.lines - initial_h) / 2) - 1),
		col = math.max(1, math.floor((vim.o.columns - width) / 2)),
		style = "minimal",
		border = "rounded",
		title = i18n.t("usage.title"),
		title_pos = "center",
		zindex = 210,
	})
	vim.wo[win].wrap = true
	vim.wo[win].linebreak = true
	vim.wo[win].cursorline = false
	vim.wo[win].winhighlight = "Normal:NormalFloat,FloatBorder:AgyFloatBorder,FloatTitle:AgyWinbarTitle"

	local last_err = nil

	local function render()
		if not vim.api.nvim_buf_is_valid(buf) or not vim.api.nvim_win_is_valid(win) then
			return
		end

		local report = usage.get_cached()
		local model_id, model_name = active_model_info(session)
		local active_group = usage.match_group(report, model_id, model_name)

		local lines = {}
		local hls = {}

		local function push(txt, hl)
			local idx = #lines
			table.insert(lines, txt)
			if hl then
				table.insert(hls, { line = idx, hl = hl })
			end
		end

		if not report then
			push("", nil)
			if usage.is_fetching() then
				push(i18n.t("usage.fetching"), "AgyGenerating")
			elseif last_err then
				push("  ✗ " .. last_err, "AgyToolFailed")
			else
				push(i18n.t("usage.empty"), "AgyPlaceholder")
			end
			push("", nil)
		else
			for gi, g in ipairs(report.groups) do
				if gi > 1 then
					push("", nil)
				end
				local is_active = active_group and active_group.name == g.name
				local prefix = is_active and " ★ " or "   "
				push(
					prefix .. g.name .. (is_active and i18n.t("usage.active_group") or ""),
					is_active and "AgyToolDone" or "AgyWinbarTitle"
				)

				for _, b in ipairs(g.buckets) do
					local pct = math.max(0, math.min(100, math.floor((tonumber(b.remaining_fraction) or 0) * 100 + 0.5)))
					local wlabel = b.window == "5h" and i18n.t("usage.limit_5h")
						or (b.window == "weekly" and i18n.t("usage.limit_7w") or (b.window .. " "))
					local reset = usage.format_reset_time(b.reset_time)
					local reset_str = reset and (i18n.t("usage.resets") .. reset) or ""
					push(string.format("     %s  [%s] %3d%%%s", wlabel, progress_bar(pct, 16), pct, reset_str), quota_hl(pct))
				end

				if g.description and g.description ~= "" then
					local short_desc = g.description:gsub("^Models within this group:%s*", "")
					push(i18n.t("usage.models_prefix") .. short_desc, "AgyThoughtText")
				end
			end

			push("", nil)
			if last_err then
				push(i18n.t("usage.refresh_err") .. last_err, "AgyToolFailed")
			end
		end

		local status_line
		if usage.is_fetching() then
			status_line = i18n.t("usage.refreshing")
		elseif report then
			status_line = i18n.t("usage.updated", os.date("%H:%M:%S", report.fetched_at))
		else
			status_line = i18n.t("usage.retry")
		end
		push(" " .. string.rep("─", math.max(10, width - 2)), "AgySeparator")
		push(status_line, "AgyPlaceholder")

		vim.bo[buf].modifiable = true
		vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
		vim.bo[buf].modifiable = false

		vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
		for _, item in ipairs(hls) do
			vim.api.nvim_buf_add_highlight(buf, ns, item.hl, item.line, 0, -1)
		end

		local target_h = math.max(6, math.min(vim.o.lines - 6, #lines + 1))
		pcall(vim.api.nvim_win_set_config, win, {
			relative = "editor",
			width = width,
			height = target_h,
			row = math.max(1, math.floor((vim.o.lines - target_h) / 2) - 1),
			col = math.max(1, math.floor((vim.o.columns - width) / 2)),
		})
	end

	local function trigger_refresh(force)
		last_err = nil
		local cfg = config.get()
		usage.fetch({
			force = force,
			ttl_sec = cfg.usage.ttl_sec,
			cmd = cfg.cmd,
			env = cfg.env,
		}, function(err)
			last_err = err
			render()
		end)
		render()
	end

	local map = function(lhs, fn)
		vim.keymap.set("n", lhs, fn, { buffer = buf, silent = true, nowait = true })
	end
	map("r", function()
		trigger_refresh(true)
	end)
	map("q", function()
		if vim.api.nvim_win_is_valid(win) then
			pcall(vim.api.nvim_win_close, win, true)
		end
	end)
	map("<Esc>", function()
		if vim.api.nvim_win_is_valid(win) then
			pcall(vim.api.nvim_win_close, win, true)
		end
	end)

	-- 立即渲染缓存快照并在后台刷新最新数据，避免干等数秒
	render()
	trigger_refresh(true)
end

return M
