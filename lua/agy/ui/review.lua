-- 代码审阅、路径直达、原生 Diff 对比、代码块写回、重编辑重发与 Markdown 导出模块
local i18n = require("agy.i18n")
local select_ui = require("agy.ui.select")

local M = {}

---@param session AgySession|nil
---@return AgyToolView[]
local function collect_session_tools(session)
	local tools = {}
	for _, turn in ipairs((session and session.turns) or {}) do
		for _, t in ipairs(turn.tools or {}) do
			table.insert(tools, t)
		end
	end
	return tools
end

---@param path string
---@param cwd string
---@return string|nil abs
local function resolve_existing_path(path, cwd)
	if not path or path == "" then
		return nil
	end
	local clean = path:gsub("^[`'\"]+", ""):gsub("[`'\",.;:!?%)%]]+$", "")
	local expanded = clean:sub(1, 2) == "~/" and vim.fn.expand(clean) or clean
	local abs = expanded:sub(1, 1) == "/" and expanded or vim.fs.joinpath(cwd or (vim.uv or vim.loop).cwd(), expanded)
	if vim.fn.filereadable(abs) == 1 then
		return vim.fn.fnamemodify(abs, ":p")
	end
	return nil
end

--- 纯函数：从光标所在行与工具记录中提取可读文件路径与可选 1-based 行号
---@param line string
---@param cwd string
---@param tools AgyToolView[]|nil
---@return string|nil abs_path, integer|nil line_num
function M.parse_target_under_cursor(line, cwd, tools)
	for _, t in ipairs(tools or {}) do
		if t.title and line:find(t.title, 1, true) and type(t.locations) == "table" then
			for _, loc in ipairs(t.locations) do
				if type(loc) == "table" and type(loc.path) == "string" then
					local abs = resolve_existing_path(loc.path, cwd)
					if abs then
						return abs, tonumber(loc.line) or 1
					end
				end
			end
		end
	end

	-- 依次匹配 path:line(:col)、path#Lline、或独立文件令牌
	for token in tostring(line or ""):gmatch("%S+") do
		local stripped = token:gsub("^[`'\">(%[]+", ""):gsub("[`'\",.;:!?%)%]]+$", "")
		local p1, l1 = stripped:match("^(.-):(%d+):?%d*$")
		if p1 then
			local abs = resolve_existing_path(p1, cwd)
			if abs then
				return abs, tonumber(l1) or 1
			end
		end
		local p2, l2 = stripped:match("^(.-)#L(%d+)")
		if p2 then
			local abs = resolve_existing_path(p2, cwd)
			if abs then
				return abs, tonumber(l2) or 1
			end
		end
		local abs = resolve_existing_path(stripped, cwd)
		if abs then
			return abs, 1
		end
	end
	return nil, nil
end

--- 在代码窗口中打开光标处对应的文件并定位到目标行
---@param ui AgyChatUI
function M.jump_to_target(ui)
	if not ui.chat_buf or not vim.api.nvim_buf_is_valid(ui.chat_buf) then
		return
	end
	local row = 1
	if ui.chat_win and vim.api.nvim_win_is_valid(ui.chat_win) then
		row = vim.api.nvim_win_get_cursor(ui.chat_win)[1]
	end
	local line = vim.api.nvim_buf_get_lines(ui.chat_buf, row - 1, row, false)[1] or ""
	local abs, lnum = M.parse_target_under_cursor(line, ui.session.cwd, collect_session_tools(ui.session))
	if not abs then
		vim.notify(i18n.t("notify.no_file_target"), vim.log.levels.INFO)
		return
	end

	local target_win = ui.prev_win
	if ui.layout == "float" then
		ui:close()
		if not target_win or not vim.api.nvim_win_is_valid(target_win) then
			target_win = vim.api.nvim_get_current_win()
		end
	elseif not target_win or not vim.api.nvim_win_is_valid(target_win) or target_win == ui.chat_win or target_win == ui.input_win then
		target_win = nil
		for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
			local cfg = vim.api.nvim_win_get_config(w)
			if (cfg.relative or "") == "" and w ~= ui.chat_win and w ~= ui.input_win then
				target_win = w
				break
			end
		end
		if not target_win then
			vim.cmd("topleft vnew")
			target_win = vim.api.nvim_get_current_win()
		end
	end

	pcall(vim.api.nvim_set_current_win, target_win)
	vim.cmd("edit " .. vim.fn.fnameescape(abs))
	pcall(vim.api.nvim_win_set_cursor, target_win, { math.max(1, lnum or 1), 0 })
	pcall(vim.cmd, "normal! zz")
end

---@param session AgySession|nil
---@return { path: string, old_text: string, new_text: string, title: string }[]
function M.collect_diffs(session)
	local diffs = {}
	for _, tool in ipairs(collect_session_tools(session)) do
		for _, item in ipairs(tool.raw_content or {}) do
			if type(item) == "table" and item.type == "diff" then
				table.insert(diffs, {
					path = tostring(item.path or tool.title or "file"),
					old_text = tostring(item.oldText or ""),
					new_text = tostring(item.newText or ""),
					title = tostring(tool.title or item.path or tool.id),
				})
			end
		end
	end
	return diffs
end

---@param diff_entry { path: string, old_text: string, new_text: string }
---@param cwd string
local function open_side_by_side_diff_tab(diff_entry, cwd)
	local ft = vim.filetype.match({ filename = diff_entry.path }) or ""
	vim.cmd("tabnew")
	local left_win = vim.api.nvim_get_current_win()
	local left_buf = vim.api.nvim_create_buf(false, true)
	vim.api.nvim_win_set_buf(left_win, left_buf)
	vim.api.nvim_buf_set_lines(left_buf, 0, -1, false, vim.split(diff_entry.old_text, "\n", { plain = true }))
	vim.bo[left_buf].buftype = "nofile"
	vim.bo[left_buf].bufhidden = "wipe"
	vim.bo[left_buf].modifiable = false
	vim.bo[left_buf].filetype = ft
	pcall(vim.api.nvim_buf_set_name, left_buf, "agy://diff-before/" .. vim.fn.fnamemodify(diff_entry.path, ":t"))

	vim.cmd("rightbelow vsplit")
	local right_win = vim.api.nvim_get_current_win()
	local abs = resolve_existing_path(diff_entry.path, cwd)
	local right_buf
	if abs then
		vim.cmd("edit " .. vim.fn.fnameescape(abs))
		right_buf = vim.api.nvim_get_current_buf()
	else
		right_buf = vim.api.nvim_create_buf(false, true)
		vim.api.nvim_win_set_buf(right_win, right_buf)
		vim.api.nvim_buf_set_lines(right_buf, 0, -1, false, vim.split(diff_entry.new_text, "\n", { plain = true }))
		vim.bo[right_buf].buftype = "nofile"
		vim.bo[right_buf].bufhidden = "wipe"
		vim.bo[right_buf].modifiable = false
		vim.bo[right_buf].filetype = ft
	end

	pcall(vim.api.nvim_set_current_win, left_win)
	vim.cmd("diffthis")
	pcall(vim.api.nvim_set_current_win, right_win)
	vim.cmd("diffthis")

	for _, b in ipairs({ left_buf, right_buf }) do
		vim.keymap.set("n", "q", "<cmd>tabclose<cr>", { buffer = b, silent = true, nowait = true })
	end
end

--- 打开当前轮次 Agent 文件改动的原生 Side-by-Side Diff 对比页
---@param ui AgyChatUI
function M.open_diff_preview(ui)
	local diffs = M.collect_diffs(ui.session)
	if #diffs == 0 then
		vim.notify(i18n.t("notify.no_diff_available"), vim.log.levels.INFO)
		return
	end

	local row = (ui.chat_win and vim.api.nvim_win_is_valid(ui.chat_win)) and vim.api.nvim_win_get_cursor(ui.chat_win)[1] or 1
	local cur_line = (ui.chat_buf and vim.api.nvim_buf_is_valid(ui.chat_buf))
			and (vim.api.nvim_buf_get_lines(ui.chat_buf, row - 1, row, false)[1] or "")
		or ""

	for _, d in ipairs(diffs) do
		if d.title ~= "" and cur_line:find(d.title, 1, true) then
			open_side_by_side_diff_tab(d, ui.session.cwd)
			return
		end
	end
	if #diffs == 1 then
		open_side_by_side_diff_tab(diffs[1], ui.session.cwd)
		return
	end

	select_ui.open(diffs, {
		prompt = i18n.t("select.diff_title"),
		filterable = #diffs > 8,
		initial_index = #diffs,
		format_item = function(item)
			return item.path
		end,
	}, function(choice)
		if choice then
			open_side_by_side_diff_tab(choice, ui.session.cwd)
		end
	end)
end

--- 提取代码块并写回至先前编辑的源码窗口（在光标行插入或替换全文件内容）
---@param ui AgyChatUI
---@param extract_fn fun(lines: string[], row: integer): string|nil, string|nil
function M.apply_code_block(ui, extract_fn)
	if not ui.chat_buf or not vim.api.nvim_buf_is_valid(ui.chat_buf) then
		return
	end
	local row = (ui.chat_win and vim.api.nvim_win_is_valid(ui.chat_win)) and vim.api.nvim_win_get_cursor(ui.chat_win)[1] or 1
	local lines = vim.api.nvim_buf_get_lines(ui.chat_buf, 0, -1, false)
	local code = extract_fn(lines, row)
	if not code or code == "" then
		vim.notify(i18n.t("notify.no_code_block"), vim.log.levels.INFO)
		return
	end

	local target_win = ui.prev_win
	local target_buf = ui.prev_buf
	if target_win and vim.api.nvim_win_is_valid(target_win) then
		local wb = vim.api.nvim_win_get_buf(target_win)
		if vim.api.nvim_buf_is_valid(wb) and vim.bo[wb].buftype == "" and vim.bo[wb].modifiable then
			target_buf = wb
		end
	end
	if not target_buf or not vim.api.nvim_buf_is_valid(target_buf) or vim.bo[target_buf].buftype ~= "" or not vim.bo[target_buf].modifiable then
		vim.notify(i18n.t("notify.no_target_buffer"), vim.log.levels.WARN)
		return
	end

	local fname = vim.fn.fnamemodify(vim.api.nvim_buf_get_name(target_buf), ":t")
	if fname == "" then
		fname = "[No Name]"
	end
	local cursor_row = (target_win and vim.api.nvim_win_is_valid(target_win))
			and vim.api.nvim_win_get_cursor(target_win)[1]
		or vim.api.nvim_buf_line_count(target_buf)
	local new_lines = vim.split(code, "\n", { plain = true })

	select_ui.open({
		{ id = "insert", label = i18n.t("select.apply_insert", cursor_row) },
		{ id = "replace", label = i18n.t("select.apply_replace") },
	}, {
		prompt = i18n.t("select.apply_title", fname),
		filterable = false,
		format_item = function(it)
			return it.label
		end,
	}, function(choice)
		if not choice or not vim.api.nvim_buf_is_valid(target_buf) then
			return
		end
		if choice.id == "replace" then
			vim.api.nvim_buf_set_lines(target_buf, 0, -1, false, new_lines)
		else
			local safe_row = math.min(cursor_row, vim.api.nvim_buf_line_count(target_buf))
			vim.api.nvim_buf_set_lines(target_buf, safe_row, safe_row, false, new_lines)
		end
		vim.notify(i18n.t("notify.applied_code", fname), vim.log.levels.INFO)
	end)
end

--- 将上一条用户提问填回输入框以便修改重发
---@param ui AgyChatUI
function M.edit_last_prompt(ui)
	local turns = (ui.session and ui.session.turns) or {}
	local last_text = nil
	for i = #turns, 1, -1 do
		if turns[i].role == "user" and turns[i].text and vim.trim(turns[i].text) ~= "" then
			last_text = turns[i].text
			break
		end
	end
	if not last_text then
		vim.notify(i18n.t("notify.no_last_prompt"), vim.log.levels.INFO)
		return
	end
	ui:focus_input(true, { skip_startup_prompt = true })
	if ui.input_buf and vim.api.nvim_buf_is_valid(ui.input_buf) then
		local split = vim.split(last_text, "\n", { plain = true })
		vim.api.nvim_buf_set_lines(ui.input_buf, 0, -1, false, split)
		ui:_refresh_input_decorations()
	end
end

--- 纯函数：将完整会话轮次渲染为结构化 Markdown 字符串
---@param session AgySession|nil
---@return string
function M.format_markdown(session)
	if not session then
		return ""
	end
	local out = {
		"# " .. tostring(session.title or "AGY Session"),
		"",
		"- Session ID: `" .. tostring(session.session_id or "none") .. "`",
		"- CWD: `" .. tostring(session.cwd or "") .. "`",
		"",
	}
	for idx, turn in ipairs(session.turns or {}) do
		if idx > 1 then
			table.insert(out, "---")
			table.insert(out, "")
		end
		if turn.role == "user" then
			table.insert(out, "## User")
			table.insert(out, "")
			table.insert(out, tostring(turn.text or ""))
			table.insert(out, "")
		else
			table.insert(out, "## Antigravity")
			table.insert(out, "")
			if turn.tools and #turn.tools > 0 then
				for _, t in ipairs(turn.tools) do
					table.insert(out, string.format("- Tool `%s` (%s)", tostring(t.title or t.id), tostring(t.status or "")))
				end
				table.insert(out, "")
			end
			if turn.text and turn.text ~= "" then
				table.insert(out, turn.text)
				table.insert(out, "")
			end
		end
	end
	return table.concat(out, "\n")
end

--- 导出当前对话为 Markdown（提供 path 直接写盘，未提供则在可编辑分屏缓冲区中打开）
---@param session AgySession
---@param path string|nil
function M.export_markdown(session, path)
	local md = M.format_markdown(session)
	if path and vim.trim(path) ~= "" then
		local raw = vim.trim(path)
		local abs = raw:sub(1, 1) == "/" and raw or vim.fs.joinpath(session.cwd or (vim.uv or vim.loop).cwd(), raw)
		vim.fn.mkdir(vim.fn.fnamemodify(abs, ":h"), "p")
		local f = assert(io.open(abs, "wb"))
		f:write(md)
		f:close()
		vim.notify(i18n.t("notify.exported_file", abs), vim.log.levels.INFO)
		return abs
	end

	vim.cmd("botright 18split")
	local buf = vim.api.nvim_create_buf(true, true)
	vim.api.nvim_win_set_buf(0, buf)
	vim.api.nvim_buf_set_lines(buf, 0, -1, false, vim.split(md, "\n", { plain = true }))
	vim.bo[buf].filetype = "markdown"
	pcall(vim.api.nvim_buf_set_name, buf, "agy://export-" .. os.date("%H%M%S") .. ".md")
	return nil
end

return M
