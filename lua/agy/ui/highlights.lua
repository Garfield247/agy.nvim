-- agy.nvim 专属视觉高亮组（采用 default = true，兼容 Catppuccin Mocha 及任意暗色/亮色主题）
local M = {}

local autocmd_ready = false

---@param name string
---@param val table
local function hl(name, val)
	val.default = true
	vim.api.nvim_set_hl(0, name, val)
end

function M.apply()
	hl("AgyUserBadge", { fg = "#1e1e2e", bg = "#89b4fa", bold = true })
	hl("AgyAssistantBadge", { fg = "#1e1e2e", bg = "#94e2d5", bold = true })
	hl("AgyThoughtHeader", { fg = "#9399b2", italic = true, bold = true })
	hl("AgyThoughtText", { fg = "#7f849c", italic = true })
	hl("AgyToolPending", { fg = "#9399b2" })
	hl("AgyToolRunning", { fg = "#f9e2af", bold = true })
	hl("AgyToolDone", { fg = "#a6e3a1" })
	hl("AgyToolFailed", { fg = "#f38ba8", bold = true })
	hl("AgyPlanHeader", { fg = "#cba6f7", bold = true })
	hl("AgyPlanDone", { fg = "#a6e3a1" })
	hl("AgyPlanActive", { fg = "#89b4fa", bold = true })
	hl("AgySeparator", { fg = "#45475a" })
	hl("AgyPlaceholder", { fg = "#6c7086", italic = true })
	hl("AgyGenerating", { fg = "#f9e2af", italic = true })
	hl("AgyMention", { fg = "#89dceb", bold = true })
	hl("AgySlashCmd", { fg = "#cba6f7", bold = true })

	hl("AgyWinbarTitle", { fg = "#cdd6f4", bg = "#1e1e2e", bold = true })
	hl("AgyWinbarBadgeIdle", { fg = "#1e1e2e", bg = "#9399b2", bold = true })
	hl("AgyWinbarBadgeReady", { fg = "#1e1e2e", bg = "#a6e3a1", bold = true })
	hl("AgyWinbarBadgeRunning", { fg = "#1e1e2e", bg = "#f9e2af", bold = true })
	hl("AgyWinbarBadgeWarn", { fg = "#1e1e2e", bg = "#fab387", bold = true })
	hl("AgyWinbarBadgeDead", { fg = "#1e1e2e", bg = "#f38ba8", bold = true })
	hl("AgyWinbarMeta", { fg = "#a6adc8", bg = "#1e1e2e" })
	hl("AgyQuotaOk", { fg = "#a6e3a1", bg = "#1e1e2e" })
	hl("AgyQuotaWarn", { fg = "#f9e2af", bg = "#1e1e2e", bold = true })
	hl("AgyQuotaCrit", { fg = "#f38ba8", bg = "#1e1e2e", bold = true })
	hl("AgyInputWinbar", { fg = "#89dceb", bg = "#181825", bold = true })
	hl("AgyInputAttach", { fg = "#f9e2af", bg = "#181825", bold = true })

	hl("AgyPermBorder", { fg = "#fab387" })
	hl("AgyPermTitle", { fg = "#fab387", bold = true })
	hl("AgyPermOption", { fg = "#cdd6f4" })
	hl("AgyPermKey", { fg = "#89b4fa", bold = true })
	hl("AgyAskOptionSelected", { fg = "#a6e3a1", bold = true })
	hl("AgyFloatBorder", { fg = "#89b4fa" })
	hl("AgyInputFloatBorder", { fg = "#94e2d5" })
end

function M.setup()
	M.apply()
	if autocmd_ready then
		return
	end
	autocmd_ready = true
	local group = vim.api.nvim_create_augroup("AgyHighlights", { clear = true })
	vim.api.nvim_create_autocmd("ColorScheme", {
		group = group,
		callback = function()
			M.apply()
		end,
	})
end

return M
