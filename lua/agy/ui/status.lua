-- 状态栏与 Chat Winbar 格式化组件（支持 lualine.nvim 零侵入挂载）
local M = {}

local PHASE_BADGE = {
	IDLE = "Idle",
	CONNECTING = "Connecting...",
	READY = "Ready",
	RUNNING = "Running...",
	AWAITING_PERMISSION = "Permission?",
	CLOSING = "Closing...",
	DEAD = "Disconnected",
}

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
---@return string
function M.lualine(session)
	if not session or (session.phase == "IDLE" and not session.session_id) then
		return ""
	end
	local phase = PHASE_BADGE[session.phase] or session.phase
	if session.phase == "RUNNING" or session.phase == "AWAITING_PERMISSION" or session.phase == "DEAD" then
		return string.format("AGY [%s]", phase)
	end
	local model = current_option_label(session, "model") or "AGY"
	local mode = current_option_label(session, "mode")
	local tokens = session.usage and session.usage.used and session.usage.used > 0
		and (" " .. M.format_tokens(session.usage.used)) or ""
	if mode then
		return string.format("AGY %s (%s)%s", model, mode, tokens)
	end
	return string.format("AGY %s%s", model, tokens)
end

--- 生成 Chat 窗口顶部 Winbar 文本
---@param session AgySession
---@return string
function M.winbar(session)
	local title = (session.title or "New Session"):gsub("%%", "%%%%")
	local phase = PHASE_BADGE[session.phase] or session.phase
	local model = current_option_label(session, "model") or "-"
	local effort = current_option_label(session, "thought_level")
	local mode = current_option_label(session, "mode") or "-"

	local meta = { model }
	if effort then
		table.insert(meta, "Think:" .. effort)
	end
	table.insert(meta, "Mode:" .. mode)

	local usage_str = ""
	if session.usage and (session.usage.size or 0) > 0 then
		usage_str = string.format(" | %s/%s", M.format_tokens(session.usage.used), M.format_tokens(session.usage.size))
	end

	return string.format(" AGY: %s [%s] | %s%s ", title, phase, table.concat(meta, " · "), usage_str)
end

return M
