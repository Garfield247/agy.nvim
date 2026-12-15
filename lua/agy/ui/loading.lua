-- 轻量非侵入式异步 Loading 浮窗提示（带防闪烁延迟与 libuv Spinner 动效，无头环境自动静默降级）
local highlights = require("agy.ui.highlights")
local status = require("agy.ui.status")

local M = {}

local uv = vim.uv or vim.loop
local ns = vim.api.nvim_create_namespace("agy_loading_float")

---@class AgyLoadingHandle
---@field update fun(self: AgyLoadingHandle, text: string)
---@field stop fun(self: AgyLoadingHandle)
---@field is_visible fun(self: AgyLoadingHandle): boolean

---@type AgyLoadingHandle|nil
local active_handle = nil

---@param text string
---@param opts { delay_ms?: integer }|nil
---@return AgyLoadingHandle
function M.start(text, opts)
	opts = opts or {}
	if active_handle then
		active_handle:stop()
	end

	local label = tostring(text or "Loading..."):gsub("[\r\n]+", " ")
	local delay_ms = opts.delay_ms ~= nil and opts.delay_ms or 100
	local stopped = false
	local spinner_idx = 1
	local buf = nil
	local win = nil
	local delay_timer = nil
	local spin_timer = nil

	local function headless()
		return #vim.api.nvim_list_uis() == 0 or vim.o.columns < 24 or vim.o.lines < 6
	end

	local function close_win()
		if win and vim.api.nvim_win_is_valid(win) then
			pcall(vim.api.nvim_win_close, win, true)
		end
		win = nil
		buf = nil
	end

	local function stop_timer(t)
		if t and not t:is_closing() then
			t:stop()
			t:close()
		end
	end

	local function render()
		if stopped or headless() then
			return
		end
		local line = string.format(" %s %s ", status.spinner(spinner_idx), label)
		local width = math.min(math.max(24, vim.fn.strdisplaywidth(line)), math.max(24, vim.o.columns - 4))
		local row = 1
		local col = math.max(0, vim.o.columns - width - 2)

		if not buf or not vim.api.nvim_buf_is_valid(buf) then
			buf = vim.api.nvim_create_buf(false, true)
			vim.bo[buf].buftype = "nofile"
			vim.bo[buf].bufhidden = "wipe"
			vim.bo[buf].buflisted = false
			vim.bo[buf].swapfile = false
			vim.b[buf].completion = false
			vim.b[buf].snacks_indent = false
			vim.b[buf].snacks_words = false
		end

		vim.bo[buf].modifiable = true
		vim.api.nvim_buf_set_lines(buf, 0, -1, false, { line })
		vim.bo[buf].modifiable = false

		vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
		vim.api.nvim_buf_add_highlight(buf, ns, "AgyGenerating", 0, 1, 4)
		vim.api.nvim_buf_add_highlight(buf, ns, "AgyWinbarTitle", 0, 4, -1)

		local win_cfg = {
			relative = "editor",
			row = row,
			col = col,
			width = width,
			height = 1,
			style = "minimal",
			border = "rounded",
			focusable = false,
			zindex = 240,
		}
		if win and vim.api.nvim_win_is_valid(win) then
			pcall(vim.api.nvim_win_set_config, win, win_cfg)
		else
			highlights.setup()
			win = vim.api.nvim_open_win(buf, false, win_cfg)
			vim.wo[win].winhighlight = "Normal:NormalFloat,FloatBorder:AgyFloatBorder"
		end
	end

	local function begin_spin()
		if stopped or headless() then
			return
		end
		render()
		spin_timer = uv.new_timer()
		if spin_timer then
			spin_timer:start(90, 90, function()
				spinner_idx = spinner_idx + 1
				vim.schedule(function()
					if not stopped then
						render()
					end
				end)
			end)
		end
	end

	if not headless() then
		if delay_ms <= 0 then
			begin_spin()
		else
			delay_timer = uv.new_timer()
			if delay_timer then
				delay_timer:start(delay_ms, 0, function()
					stop_timer(delay_timer)
					delay_timer = nil
					vim.schedule(function()
						begin_spin()
					end)
				end)
			end
		end
	end

	local handle = {}

	function handle:update(next_text)
		label = tostring(next_text or label):gsub("[\r\n]+", " ")
		if not stopped and win and vim.api.nvim_win_is_valid(win) then
			render()
		end
	end

	function handle:is_visible()
		return win ~= nil and vim.api.nvim_win_is_valid(win)
	end

	function handle:stop()
		if stopped then
			return
		end
		stopped = true
		stop_timer(delay_timer)
		delay_timer = nil
		stop_timer(spin_timer)
		spin_timer = nil
		close_win()
		if active_handle == self then
			active_handle = nil
		end
	end

	active_handle = handle
	return handle
end

return M
