-- 状态栏与 Chat Winbar 格式化组件（支持高亮徽章、Spinner 动效与 lualine.nvim 零侵入挂载）
local M = {}

local SPINNER_FRAMES = { "⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏" }

local PHASE_STYLE = {
	IDLE = { label = "Idle", hl = "AgyWinbarBadgeIdle" },
	CONNECTING = { label = "Connecting", hl = "AgyWinbarBadgeRunning" },
	READY = { label = "Ready", hl = "AgyWinbarBadgeReady" },
	RUNNING = { label = "Thinking", hl = "AgyWinbarBadgeRunning" },
	AWAITING_PERMISSION = { label = "Permission?", hl = "AgyWinbarBadgeWarn" },
	CLOSING = { label = "Closing", hl = "AgyWinbarBadgeIdle" },
	DEAD = { label = "Disconnected", hl = "AgyWinbarBadgeDead" },
}

---@param idx integer
---@return string
function M.spinner(idx)
	local i = ((tonumber(idx) or 1) - 1) % #SPINNER_FRAMES + 1
	return SPINNER_FRAMES[i]
end

---@param count integer|nil
---@return string
function M.format_tokens(count)
	local n = tonumber(count) or 0
	if n >= 1000000 then
		return string.format("%.1fM", n / 1000000)
	elseif n >= 1000 then
		return string.format("%.1fk", n / 1000)
	end
	return tostring(math.floor(n))
end

---@param session AgySession
---@param id string
---@return string|nil
local function current_option_label(session, id)
	local opt = session.config_options and session.config_options[id]
	if not opt then
		return nil
	end
	local val = opt.currentValue
	for _, item in ipairs(opt.options or {}) do
		if item.value == val then
			return item.name or val
		end
	end
	return val
end

--- 生成供 lualine.nvim 消费的精简状态文本（未激活会话时返回空字符串以保持状态栏整洁）
---@param session AgySession|nil
---@param spinner_idx integer|nil
---@return string
function M.lualine(session, spinner_idx)
	if not session or (session.phase == "IDLE" and not session.session_id) then
		return ""
	end
	local st = PHASE_STYLE[session.phase] or { label = session.phase }
	if session.phase == "RUNNING" or session.phase == "CONNECTING" then
		return string.format("󰚩 %s %s", M.spinner(spinner_idx or 1), st.label)
	elseif session.phase == "AWAITING_PERMISSION" or session.phase == "DEAD" then
		return string.format("󰚩 %s", st.label)
	end

	local model = current_option_label(session, "model") or "AGY"
	local mode = current_option_label(session, "mode")
	local tokens = session.usage and session.usage.used and session.usage.used > 0
		and (" · " .. M.format_tokens(session.usage.used)) or ""
	if mode then
		return string.format("󰚩 %s (%s)%s", model, mode, tokens)
	end
	return string.format("󰚩 %s%s", model, tokens)
end

--- 生成带高亮分段的 Chat 窗口顶部 Winbar
---@param session AgySession
---@param spinner_idx integer|nil
---@return string
function M.winbar(session, spinner_idx)
	local title = (session.title or "New Session"):gsub("%%", "%%%%")
	if #title > 28 then
		title = title:sub(1, 27) .. "…"
	end

	local st = PHASE_STYLE[session.phase] or { label = session.phase, hl = "AgyWinbarBadgeIdle" }
	local badge_text = st.label
	if session.phase == "RUNNING" or session.phase == "CONNECTING" then
		badge_text = M.spinner(spinner_idx or 1) .. " " .. st.label
	end

	local model = (current_option_label(session, "model") or "-"):gsub("%%", "%%%%")
	local effort = current_option_label(session, "thought_level")
	local mode = (current_option_label(session, "mode") or "-"):gsub("%%", "%%%%")

	local meta = { "󰧑 " .. model }
	if effort then
		table.insert(meta, "⚡ " .. effort:gsub("%%", "%%%%"))
	end
	table.insert(meta, "󰒓 " .. mode)

	local usage_str = ""
	if session.usage and (session.usage.size or 0) > 0 then
		usage_str = string.format(
			" · 󰆼 %s/%s",
			M.format_tokens(session.usage.used),
			M.format_tokens(session.usage.size)
		)
	end

	return string.format(
		"%%#%s# %s %%#AgyWinbarTitle# 󰚩 %s%%#AgyWinbarMeta#  %s%s%%=",
		st.hl,
		badge_text,
		title,
		table.concat(meta, " · "),
		usage_str
	)
end

--- 生成供浮窗边框 title 消费的高亮文本块数组
---@param session AgySession
---@param spinner_idx integer|nil
---@return { [1]: string, [2]: string }[]
function M.float_title_chunks(session, spinner_idx)
	local title = session.title or "New Session"
	if #title > 28 then
		title = title:sub(1, 27) .. "…"
	end

	local st = PHASE_STYLE[session.phase] or { label = session.phase, hl = "AgyWinbarBadgeIdle" }
	local badge_text = st.label
	if session.phase == "RUNNING" or session.phase == "CONNECTING" then
		badge_text = M.spinner(spinner_idx or 1) .. " " .. st.label
	end

	local model = current_option_label(session, "model") or "-"
	local effort = current_option_label(session, "thought_level")
	local mode = current_option_label(session, "mode") or "-"
	local meta = { "󰧑 " .. model }
	if effort then
		table.insert(meta, "⚡ " .. effort)
	end
	table.insert(meta, "󰒓 " .. mode)

	local usage_str = ""
	if session.usage and (session.usage.size or 0) > 0 then
		usage_str = string.format(
			" · 󰆼 %s/%s",
			M.format_tokens(session.usage.used),
			M.format_tokens(session.usage.size)
		)
	end

	return {
		{ " " .. badge_text .. " ", st.hl },
		{ " 󰚩 " .. title .. " ", "AgyWinbarTitle" },
		{ " " .. table.concat(meta, " · ") .. usage_str .. " ", "AgyWinbarMeta" },
	}
end

return M
