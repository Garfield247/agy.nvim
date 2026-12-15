-- `:checkhealth agy` 运行环境、CLI 依赖与持久化目录健康检查
local config = require("agy.config")
local history = require("agy.history")
local prefs = require("agy.prefs")

local M = {}

function M.check()
	local h = vim.health
	h.start("agy.nvim")

	-- 1. Neovim 版本检查 (>= 0.11.0)
	if vim.fn.has("nvim-0.11") == 1 then
		local v = vim.version()
		h.ok(string.format("Neovim %d.%d.%d (>= 0.11.0)", v.major, v.minor, v.patch))
	else
		h.error("Neovim >= 0.11.0 is required")
	end

	-- 2. Antigravity CLI (`agy`) 可执行与版本探测
	local cfg = config.get()
	if vim.fn.executable(cfg.cmd) == 1 then
		local res = vim.system({ cfg.cmd, "--version" }, { text = true, timeout = 3000 }):wait()
		if res.code == 0 then
			local ver = vim.trim((res.stdout or "")):gsub("[\r\n]+", " ")
			h.ok(string.format("Found `%s`: %s", cfg.cmd, ver ~= "" and ver or "ok"))
		else
			h.warn(string.format("`%s --version` exited with code %d", cfg.cmd, res.code))
		end

		local acp_help = vim.system({ cfg.cmd, "acp", "--help" }, { text = true, timeout = 3000 }):wait()
		if acp_help.code == 0 then
			h.ok(string.format("`%s acp` subcommand is available", cfg.cmd))
		else
			h.error(string.format("`%s acp --help` failed (ACP support missing)", cfg.cmd))
		end
	else
		h.error(string.format("`%s` not found in $PATH (install Antigravity CLI first)", cfg.cmd))
	end

	-- 3. ripgrep 可选性能依赖
	if vim.fn.executable("rg") == 1 then
		h.ok("Found `rg` (ripgrep) for fast async `@` workspace file completion")
	else
		h.warn("`rg` (ripgrep) not found; falling back to `globpath()` (slower in large repos)")
	end

	-- 4. 历史记录与偏好持久化目录权限检查
	local hist_dir = vim.fs.dirname(history.storage_path())
	local dir_ok = vim.fn.isdirectory(hist_dir) == 1 or pcall(vim.fn.mkdir, hist_dir, "p")
	if dir_ok and vim.fn.filewritable(hist_dir) == 2 then
		h.ok("State directory writable: " .. hist_dir)
		local saved_prefs = prefs.load()
		if next(saved_prefs) ~= nil then
			h.info("Saved user preferences: " .. vim.json.encode(saved_prefs))
		end
	else
		h.warn("State directory is not writable: " .. hist_dir)
	end

	-- 5. 可选生态集成探测
	for _, opt in ipairs({
		{ mod = "lualine", label = "nvim-lualine/lualine.nvim (statusline integration)" },
		{ mod = "snacks", label = "folke/snacks.nvim (enhanced notify/input)" },
	}) do
		if pcall(require, opt.mod) then
			h.ok("Optional integration detected: " .. opt.label)
		else
			h.info("Optional integration not loaded: " .. opt.label)
		end
	end
end

return M
