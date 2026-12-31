-- 状态栏与 Chat Winbar 格式化组件（支持高亮徽章、Spinner 动效与 lualine.nvim 零侵入挂载）
local i18n = require("agy.i18n")
local usage = require("agy.usage")

local M = {}

local SPINNER_FRAMES = { "⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏" }

local PHASE_HL = {
	IDLE = "AgyWinbarBadgeIdle",
	CONNECTING = "AgyWinbarBadgeRunning",
	LOADING = "AgyWinbarBadgeRunning",
	READY = "AgyWinbarBadgeReady",
	RUNNING = "AgyWinbarBadgeRunning",
	AWAITING_PERMISSION = "AgyWinbarBadgeWarn",
	CLOSING = "AgyWinbarBadgeIdle",
	DEAD = "AgyWinbarBadgeDead",
}

---@param phase string|nil
---@return { label: string, hl: string }
local function phase_style(phase)
	local hl = PHASE_HL[phase]
	return {
		label = hl and i18n.t("phase." .. phase) or tostring(phase or ""),
		hl = hl or "AgyWinbarBadgeIdle",
	}
end

---@param session AgySession|nil
---@return string
local function session_display_title(session)
	local raw = session and session.title
	if not raw or raw == "" or raw == "New Session" then
		return i18n.t("status.new_session")
	end
	return raw
end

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
	local st = phase_style(session.phase)
	if session.phase == "RUNNING" or session.phase == "CONNECTING" or session.phase == "LOADING" then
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
	local title = session_display_title(session):gsub("%%", "%%%%")
	if #title > 28 then
		title = title:sub(1, 27) .. "…"
	end

	local st = phase_style(session.phase)
	local badge_text = st.label
	if session.phase == "RUNNING" or session.phase == "CONNECTING" or session.phase == "LOADING" then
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
		usage_str =
			string.format(" · 󰆼 %s/%s", M.format_tokens(session.usage.used), M.format_tokens(session.usage.size))
	end

	local quota_str = ""
	local quota_txt, quota_hl = M.quota_summary(session)
	if quota_txt then
		local escaped_q = quota_txt:gsub("%%", "%%%%")
		if quota_hl == "AgyQuotaWarn" or quota_hl == "AgyQuotaCrit" then
			quota_str = string.format(" %%#%s#· %s%%#AgyWinbarMeta#", quota_hl, escaped_q)
		else
			quota_str = " · " .. escaped_q
		end
	end

	return string.format(
		"%%#%s# %s %%#AgyWinbarTitle# 󰚩 %s%%#AgyWinbarMeta#  %s%s%s%%=",
		st.hl,
		badge_text,
		title,
		table.concat(meta, " · "),
		usage_str,
		quota_str
	)
end

--- 计算当前激活模型对应的 5h / 7w 剩余额度简报及告警高亮组
---@param session AgySession|nil
---@return string|nil text, string|nil hl
function M.quota_summary(session)
	local report = usage.get_cached()
	if not report then
		return nil, nil
	end
	local model_opt = session and session.config_options and session.config_options.model
	local model_id = model_opt and model_opt.currentValue or nil
	local model_name = session and current_option_label(session, "model") or nil
	local group = usage.match_group(report, model_id, model_name)
	local win = usage.extract_windows(group)
	if not win then
		return nil, nil
	end
	local parts = {}
	if win.pct_5h ~= nil then
		table.insert(parts, string.format("5h %d%%", win.pct_5h))
	end
	if win.pct_7w ~= nil then
		table.insert(parts, string.format("7w %d%%", win.pct_7w))
	end
	if #parts == 0 then
		return nil, nil
	end
	local hl = "AgyWinbarMeta"
	if win.min_pct ~= nil then
		if win.min_pct <= 5 then
			hl = "AgyQuotaCrit"
		elseif win.min_pct <= 20 then
			hl = "AgyQuotaWarn"
		end
	end
	return table.concat(parts, " · "), hl
end

--- 生成供浮窗边框 title 消费的高亮文本块数组
---@param session AgySession
---@param spinner_idx integer|nil
---@return { [1]: string, [2]: string }[]
function M.float_title_chunks(session, spinner_idx)
	local title = session_display_title(session)
	if #title > 28 then
		title = title:sub(1, 27) .. "…"
	end

	local st = phase_style(session.phase)
	local badge_text = st.label
	if session.phase == "RUNNING" or session.phase == "CONNECTING" or session.phase == "LOADING" then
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
		usage_str =
			string.format(" · 󰆼 %s/%s", M.format_tokens(session.usage.used), M.format_tokens(session.usage.size))
	end

	local chunks = {
		{ " " .. badge_text .. " ", st.hl },
		{ " 󰚩 " .. title .. " ", "AgyWinbarTitle" },
		{ " " .. table.concat(meta, " · ") .. usage_str .. " ", "AgyWinbarMeta" },
	}
	local quota_txt, quota_hl = M.quota_summary(session)
	if quota_txt then
		table.insert(chunks, { "· " .. quota_txt .. " ", quota_hl or "AgyWinbarMeta" })
	end
	return chunks
end

return M
