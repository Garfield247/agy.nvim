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
---@param opts { action?: "load"|"fork", include_new?: boolean, prompt?: string, empty_fallback_new?: boolean, is_still_active?: fun(): boolean, on_cancel?: fun() }|"load"|"fork"|nil
---@param on_done fun(session_id: string)|nil
function M.pick_session(session, opts, on_done)
	local o = type(opts) == "table" and opts or { action = opts or "load" }
	local mode = o.action or "load"
	local list_loader = loading.start(i18n.t("picker.loading_sessions"))
	session:list_sessions(function(err, sessions)
		list_loader:stop()
		if o.is_still_active and not o.is_still_active() then
			if o.on_cancel then
				o.on_cancel()
			end
			return
		end
		if err then
			vim.notify("[AGY] Failed to list sessions: " .. tostring(err.message), vim.log.levels.ERROR)
			if o.on_cancel then
				o.on_cancel()
			end
			return
		end

		sessions = sessions or {}
		if #sessions == 0 then
			if o.empty_fallback_new then
				local new_loader = loading.start(i18n.t("picker.new_session_starting"))
				session:new_session(session.cwd, function(new_err, sid)
					new_loader:stop()
					if new_err then
						vim.notify("[AGY] Failed to create session: " .. tostring(new_err.message), vim.log.levels.ERROR)
						if o.on_cancel then
							o.on_cancel()
						end
						return
					end
					if on_done and sid then
						on_done(sid)
					end
				end)
				return
			end
			vim.notify(i18n.t("picker.no_sessions"), vim.log.levels.INFO)
			if o.on_cancel then
				o.on_cancel()
			end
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

		local entries = {}
		if o.include_new then
			table.insert(entries, { is_new = true })
		end
		for _, item in ipairs(sessions) do
			table.insert(entries, item)
		end

		local prompt = o.prompt or (mode == "fork" and i18n.t("picker.fork_title") or i18n.t("picker.load_title"))
		select_ui.open(entries, {
			prompt = prompt,
			filterable = true,
			format_item = function(item)
				if item.is_new then
					return i18n.t("picker.new_session_item")
				end
				local mark = item.cwd == cwd and "★ " or "  "
				local title = (item.title and item.title ~= "") and item.title or item.sessionId
				local ts = tostring(item.updatedAt or ""):sub(1, 16):gsub("T", " ")
				local folder = item.cwd and vim.fn.fnamemodify(item.cwd, ":t") or ""
				return string.format("%s%s  [%s | %s]", mark, title, folder, ts)
			end,
		}, function(choice)
			if not choice then
				if o.on_cancel then
					o.on_cancel()
				end
				return
			end
			if choice.is_new then
				local new_loader = loading.start(i18n.t("picker.new_session_starting"))
				session:new_session(session.cwd, function(new_err, sid)
					new_loader:stop()
					if new_err then
						vim.notify("[AGY] Failed to create session: " .. tostring(new_err.message), vim.log.levels.ERROR)
						if o.on_cancel then
							o.on_cancel()
						end
						return
					end
					vim.notify(i18n.t("notify.new_session"), vim.log.levels.INFO)
					if on_done and sid then
						on_done(sid)
					end
				end)
				return
			end
			if not choice.sessionId then
				if o.on_cancel then
					o.on_cancel()
				end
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
					if o.on_cancel then
						o.on_cancel()
					end
					return
				end
				if on_done and sid then
					on_done(sid)
				end
			end)
		end)
	end)
end

--- 启动时根据配置执行会话选择（"pick"）或自动恢复当前工作区最近一次历史会话（"resume_latest"）
---@param session AgySession
---@param mode "pick"|"resume_latest"
---@param hooks { is_still_active?: fun(): boolean, on_done?: fun(sid: string), on_cancel?: fun() }|nil
function M.startup_session(session, mode, hooks)
	hooks = hooks or {}
	if mode ~= "resume_latest" then
		M.pick_session(session, {
			action = "load",
			include_new = true,
			prompt = i18n.t("picker.startup_title"),
			empty_fallback_new = true,
			is_still_active = hooks.is_still_active,
			on_cancel = hooks.on_cancel,
		}, hooks.on_done)
		return
	end

	local list_loader = loading.start(i18n.t("picker.loading_sessions"))
	session:list_sessions(function(err, sessions)
		list_loader:stop()
		if hooks.is_still_active and not hooks.is_still_active() then
			if hooks.on_cancel then
				hooks.on_cancel()
			end
			return
		end
		if err then
			vim.notify("[AGY] Failed to list sessions: " .. tostring(err.message), vim.log.levels.ERROR)
			if hooks.on_cancel then
				hooks.on_cancel()
			end
			return
		end

		local cwd = session.cwd
		local latest = nil
		for _, item in ipairs(sessions or {}) do
			if item.cwd == cwd and item.sessionId then
				if not latest or tostring(item.updatedAt or "") > tostring(latest.updatedAt or "") then
					latest = item
				end
			end
		end

		if not latest then
			local new_loader = loading.start(i18n.t("picker.new_session_starting"))
			session:new_session(cwd, function(new_err, sid)
				new_loader:stop()
				if new_err then
					vim.notify("[AGY] Failed to create session: " .. tostring(new_err.message), vim.log.levels.ERROR)
					if hooks.on_cancel then
						hooks.on_cancel()
					end
					return
				end
				if hooks.on_done and sid then
					hooks.on_done(sid)
				end
			end)
			return
		end

		local title = (latest.title and latest.title ~= "") and latest.title or latest.sessionId
		if #title > 32 then
			title = title:sub(1, 31) .. "…"
		end
		local resume_loader = loading.start(i18n.t("picker.resuming_latest") .. title)
		session:load_session(latest.sessionId, latest.cwd or cwd, latest.title, function(load_err, sid)
			resume_loader:stop()
			if load_err then
				vim.notify("[AGY] Failed to resume session: " .. tostring(load_err.message), vim.log.levels.ERROR)
				if hooks.on_cancel then
					hooks.on_cancel()
				end
				return
			end
			if hooks.on_done and sid then
				hooks.on_done(sid)
			end
		end)
	end)
end

return M
