-- 交互式选择器：内置居中圆角浮窗选择器（支持 1-9 直选、j/k 移动与 / 过滤）
local i18n = require("agy.i18n")
local loading = require("agy.ui.loading")
local select_ui = require("agy.ui.select")

local M = {}

---@param session AgySession
---@param config_id "model"|"thought_level"|"mode"
---@param title string
---@param on_done fun()|nil
function M.pick_config_option(session, config_id, title, on_done)
	local ready = session.session_id
		and session.rpc
		and session.rpc:is_alive()
		and session.initialized
		and session.phase ~= "DEAD"
	local init_loader = not ready and loading.start(i18n.t("picker.connecting")) or nil

	session:ensure_session(function(err)
		if init_loader then
			init_loader:stop()
		end
		if err then
			vim.notify("[AGY] Failed to initialize session: " .. tostring(err.message), vim.log.levels.ERROR)
			return
		end
		local opt = session.config_options[config_id]
		if not opt or type(opt.options) ~= "table" or #opt.options == 0 then
			vim.notify(string.format("[AGY] Option %q is not available for current model/session", config_id), vim.log.levels.WARN)
			return
		end

		local initial_idx = 1
		for i, item in ipairs(opt.options) do
			if item.value == opt.currentValue then
				initial_idx = i
				break
			end
		end

		local disp_title = i18n.t("picker." .. config_id)
		if disp_title == ("picker." .. config_id) then
			disp_title = title
		end
		local icon = config_id == "model" and "󰧑 " or (config_id == "thought_level" and "⚡ " or "󰒓 ")
		select_ui.open(opt.options, {
			prompt = icon .. "AGY " .. disp_title,
			initial_index = initial_idx,
			filterable = #opt.options > 8,
			format_item = function(item)
				local active = item.value == opt.currentValue and "● " or "  "
				local desc = item.description and (" — " .. item.description) or ""
				return active .. tostring(item.name or item.value) .. desc
			end,
		}, function(choice)
			if not choice then
				return
			end
			local label = tostring(choice.name or choice.value)
			local apply_loader = loading.start(i18n.t("picker.switching", disp_title, label))
			session:set_config_option(config_id, choice.value, function(set_err)
				apply_loader:stop()
				if set_err then
					vim.notify("[AGY] Failed to set " .. config_id .. ": " .. tostring(set_err.message), vim.log.levels.ERROR)
					return
				end
				vim.notify(string.format("[AGY] %s -> %s", disp_title, label), vim.log.levels.INFO)
				if on_done then
					on_done()
				end
			end)
		end)
	end)
end

--- 打开历史会话选择器（优先置顶当前工作区会话，选中后通过 session/load 载入历史并可继续对话）
---@param session AgySession
---@param action "load"|"fork"|nil
---@param on_done fun(session_id: string)|nil
function M.pick_session(session, action, on_done)
	local mode = action or "load"
	local list_loader = loading.start(i18n.t("picker.loading_sessions"))
	session:list_sessions(function(err, sessions)
		list_loader:stop()
		if err then
			vim.notify("[AGY] Failed to list sessions: " .. tostring(err.message), vim.log.levels.ERROR)
			return
		end
		if not sessions or #sessions == 0 then
			vim.notify(i18n.t("picker.no_sessions"), vim.log.levels.INFO)
			return
		end

		local cwd = session.cwd
		table.sort(sessions, function(a, b)
			local a_match = a.cwd == cwd
			local b_match = b.cwd == cwd
			if a_match ~= b_match then
				return a_match
			end
			return tostring(a.updatedAt or "") > tostring(b.updatedAt or "")
		end)

		local prompt = mode == "fork" and i18n.t("picker.fork_title") or i18n.t("picker.load_title")
		select_ui.open(sessions, {
			prompt = prompt,
			filterable = true,
			format_item = function(item)
				local mark = item.cwd == cwd and "★ " or "  "
				local title = (item.title and item.title ~= "") and item.title or item.sessionId
				local ts = tostring(item.updatedAt or ""):sub(1, 16):gsub("T", " ")
				local folder = item.cwd and vim.fn.fnamemodify(item.cwd, ":t") or ""
				return string.format("%s%s  [%s | %s]", mark, title, folder, ts)
			end,
		}, function(choice)
			if not choice or not choice.sessionId then
				return
			end
			local title = (choice.title and choice.title ~= "") and choice.title or choice.sessionId
			if #title > 32 then
				title = title:sub(1, 31) .. "…"
			end
			local open_loader = loading.start(
				(mode == "fork" and i18n.t("picker.forking") or i18n.t("picker.loading_session")) .. title
			)
			local fn = mode == "fork" and session.fork_session or session.load_session
			fn(session, choice.sessionId, choice.cwd or session.cwd, choice.title, function(open_err, sid)
				open_loader:stop()
				if open_err then
					vim.notify("[AGY] Failed to open session: " .. tostring(open_err.message), vim.log.levels.ERROR)
					return
				end
				if on_done and sid then
					on_done(sid)
				end
			end)
		end)
	end)
end

return M
