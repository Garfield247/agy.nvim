-- agy.nvim 公共门面入口：统筹 Session、ChatUI、Context 与 Picker
local config = require("agy.config")
local i18n = require("agy.i18n")
local status = require("agy.ui.status")

local M = {}

---@type AgySession|nil
local active_session = nil
---@type AgyChatUI|nil
local active_ui = nil
local did_setup = false

---@return AgySession, AgyChatUI
local function ensure_runtime()
	if active_session and active_ui then
		return active_session, active_ui
	end

	local session_mod = require("agy.session")
	local chat_mod = require("agy.ui.chat")
	local loading = require("agy.ui.loading")
	local permission = require("agy.ui.permission")
	local picker = require("agy.ui.picker")
	local select_ui = require("agy.ui.select")

	local sess = session_mod.new({
		cwd = (vim.uv or vim.loop).cwd(),
		broker_hooks = {
			prompt_permission = permission.prompt,
			confirm_overwrite = function(target_path, decide)
				select_ui.open({
					"Overwrite unsaved buffer and write to disk",
					"Reject write (keep local unsaved edits)",
				}, {
					prompt = string.format(" Unsaved changes in %s", vim.fn.fnamemodify(target_path, ":t")),
					filterable = false,
				}, function(_, idx)
					decide(idx == 1)
				end)
			end,
		},
	})

	local ui
	ui = chat_mod.new(sess, {
		switch_model = function()
			picker.pick_config_option(sess, "model", "Model", function()
				ui:flush_render()
			end)
		end,
		switch_mode = function()
			picker.pick_config_option(sess, "mode", "Mode", function()
				ui:flush_render()
			end)
		end,
		switch_effort = function()
			picker.pick_config_option(sess, "thought_level", "Thinking Level", function()
				ui:flush_render()
			end)
		end,
		sessions = function()
			picker.pick_session(sess, "load", function()
				ui:open(true)
			end)
		end,
		startup_session = function(mode, on_settled)
			picker.startup_session(sess, mode, {
				is_still_active = function()
					return ui:is_open()
				end,
				on_done = function()
					if on_settled then
						on_settled(true)
					end
					if ui:is_open() then
						ui:flush_render()
						ui:_update_winbars()
						ui:focus_input(false)
					end
				end,
				on_cancel = function()
					if on_settled then
						on_settled(false)
					end
					if ui:is_open() then
						ui:focus_input(false)
					end
				end,
			})
		end,
		fork = function()
			local loader = loading.start("Forking AGY session...")
			sess:fork_session(nil, nil, function(err)
				loader:stop()
				if not err then
					vim.notify(i18n.t("notify.session_forked"), vim.log.levels.INFO)
					ui:open(true)
				end
			end)
		end,
		new_session = function()
			local cwd = (vim.uv or vim.loop).cwd()
			local loader = loading.start("Starting new AGY session...")
			sess:new_session(cwd, function(err)
				loader:stop()
				if not err then
					vim.notify(i18n.t("notify.new_session"), vim.log.levels.INFO)
					ui:open(true)
				end
			end)
		end,
		show_usage = function()
			require("agy.ui.usage").open(sess)
		end,
		restart = function()
			local cwd = (vim.uv or vim.loop).cwd()
			local loader = loading.start("Restarting agy acp...")
			sess:restart(cwd, function(err)
				loader:stop()
				if not err then
					vim.notify(i18n.t("notify.restarted"), vim.log.levels.INFO)
					ui:flush_render()
				end
			end)
		end,
		cancel = function()
			sess:cancel()
		end,
		show_log = function()
			M.show_log()
		end,
		export_chat = function()
			M.export()
		end,
	})

	local dir_group = vim.api.nvim_create_augroup("AgyDirSync", { clear = true })
	vim.api.nvim_create_autocmd("DirChanged", {
		group = dir_group,
		callback = function()
			local new_cwd = (vim.uv or vim.loop).cwd()
			if new_cwd and sess:sync_cwd(new_cwd) and ui:is_open() then
				ui:flush_render()
			end
		end,
	})

	active_session = sess
	active_ui = ui
	return sess, ui
end

---@param opts table|nil
function M.setup(opts)
	config.setup(opts)
	did_setup = true
end

---@param layout_override "split"|"float"|nil
function M.toggle(layout_override)
	local _, ui = ensure_runtime()
	if layout_override == "split" or layout_override == "float" then
		if ui:is_open() and ui.layout == layout_override then
			ui:close()
		else
			ui:open(true, layout_override)
		end
		return
	end
	ui:toggle()
end

---@param target "split"|"float"|nil
function M.toggle_layout(target)
	local _, ui = ensure_runtime()
	ui:toggle_layout(target)
end

---@param target "top"|"bottom"|nil
function M.toggle_status_position(target)
	local _, ui = ensure_runtime()
	ui:toggle_status_position(target)
end

---@param lang "en"|"zh"|nil
function M.set_lang(lang)
	local _, ui = ensure_runtime()
	ui:toggle_lang(lang)
end

---@param layout_override "split"|"float"|nil
function M.open(layout_override)
	local _, ui = ensure_runtime()
	ui:open(true, layout_override)
end

function M.close()
	if active_ui then
		active_ui:close()
	end
end

--- 发送当前文件或选区上下文到 AGY（若附带 text 则直接提交，否则聚焦输入框等待输入问题）
---@param opts { line1?: integer, line2?: integer, range?: integer, text?: string, bufnr?: integer }|nil
function M.send(opts)
	opts = opts or {}
	local buf = opts.bufnr or vim.api.nvim_get_current_buf()
	local context = require("agy.context")

	local s_line, e_line = nil, nil
	if opts.range and opts.range > 0 and opts.line1 and opts.line2 then
		s_line, e_line = opts.line1, opts.line2
	else
		s_line, e_line = context.get_visual_range()
	end

	local block, tag = context.collect_buffer(buf, s_line, e_line)
	local _, ui = ensure_runtime()

	if opts.text and vim.trim(opts.text) ~= "" then
		ui:open(false, nil, { skip_startup_prompt = true })
		local blocks, display_text = context.build_prompt(opts.text, { block }, { tag })
		ui.session:prompt(blocks, display_text)
	else
		ui:attach_context({ block }, { tag }, false)
	end
end

--- 采集当前 Buffer 或光标行的 LSP Diagnostics 发送给 AGY
---@param opts { line_only?: boolean, text?: string, bufnr?: integer }|nil
function M.send_diagnostics(opts)
	opts = opts or {}
	local buf = opts.bufnr or vim.api.nvim_get_current_buf()
	local context = require("agy.context")

	local blocks, tag_or_err = context.collect_diagnostics(buf, opts.line_only)
	if not blocks then
		vim.notify("[AGY] " .. tostring(tag_or_err), vim.log.levels.INFO)
		return
	end

	local _, ui = ensure_runtime()
	local prompt_text = (opts.text and vim.trim(opts.text) ~= "") and opts.text or "Please diagnose and fix these issues."
	local final_blocks, display_text = context.build_prompt(prompt_text, blocks, { tag_or_err })
	ui:open(false, nil, { skip_startup_prompt = true })
	ui.session:prompt(final_blocks, display_text)
end

---@param action "load"|"fork"|nil
function M.sessions(action)
	local _, ui = ensure_runtime()
	local picker = require("agy.ui.picker")
	picker.pick_session(ui.session, action or "load", function()
		ui:open(true)
	end)
end

function M.new_session()
	local _, ui = ensure_runtime()
	ui:run_action("new_session")
end

function M.fork_session()
	local _, ui = ensure_runtime()
	ui:run_action("fork")
end

function M.switch_model()
	local _, ui = ensure_runtime()
	ui:run_action("switch_model")
end

function M.switch_mode()
	local _, ui = ensure_runtime()
	ui:run_action("switch_mode")
end

function M.switch_effort()
	local _, ui = ensure_runtime()
	ui:run_action("switch_effort")
end

function M.show_usage()
	local _, ui = ensure_runtime()
	ui:run_action("show_usage")
end

function M.diff()
	local _, ui = ensure_runtime()
	ui:open_diff_preview()
end

---@param path string|nil
function M.export(path)
	local _, ui = ensure_runtime()
	return ui:export_markdown(path)
end

function M.restart()
	local _, ui = ensure_runtime()
	ui:run_action("restart")
end

function M.cancel()
	if active_session then
		active_session:cancel()
	end
end

--- 打开临时只读窗口展示 agy acp 进程 stderr 诊断日志
function M.show_log()
	local logs = active_session and active_session:get_stderr_logs() or {}
	if #logs == 0 then
		logs = { "(no stderr output captured from agy acp yet)" }
	end
	vim.cmd("botright 12split")
	local win = vim.api.nvim_get_current_win()
	local buf = vim.api.nvim_create_buf(false, true)
	vim.api.nvim_win_set_buf(win, buf)
	vim.api.nvim_buf_set_lines(buf, 0, -1, false, logs)
	vim.bo[buf].buftype = "nofile"
	vim.bo[buf].bufhidden = "wipe"
	vim.bo[buf].modifiable = false
	vim.keymap.set("n", "q", "<cmd>close<cr>", { buffer = buf, silent = true })
end

--- 供 lualine.nvim 直接挂载的状态函数（未建立会话前零开销返回空串）
---@return string
function M.status()
	if not did_setup and not active_session then
		return ""
	end
	local spinner_idx = active_ui and active_ui.spinner_idx or 1
	return status.lualine(active_session, spinner_idx)
end

return M
