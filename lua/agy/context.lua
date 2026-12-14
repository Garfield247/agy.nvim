-- 编辑器上下文萃取器：采集当前 Buffer、Visual 选区与 LSP Diagnostics 组装为 ACP resource 块
local M = {}

local MIME_BY_FT = {
	lua = "text/x-lua",
	go = "text/x-go",
	python = "text/x-python",
	javascript = "text/javascript",
	typescript = "text/typescript",
	javascriptreact = "text/javascript",
	typescriptreact = "text/typescript",
	rust = "text/x-rust",
	php = "text/x-php",
	sh = "text/x-shellscript",
	bash = "text/x-shellscript",
	zsh = "text/x-shellscript",
	json = "application/json",
	yaml = "application/yaml",
	toml = "application/toml",
	markdown = "text/markdown",
	sql = "application/sql",
	html = "text/html",
	css = "text/css",
}

local SEVERITY_LABEL = {
	[vim.diagnostic.severity.ERROR] = "ERROR",
	[vim.diagnostic.severity.WARN] = "WARN",
	[vim.diagnostic.severity.INFO] = "INFO",
	[vim.diagnostic.severity.HINT] = "HINT",
}

---@param filetype string|nil
---@return string
function M.filetype_to_mime(filetype)
	if type(filetype) ~= "string" or filetype == "" then
		return "text/plain"
	end
	return MIME_BY_FT[filetype] or "text/plain"
end

---@param buf integer
---@return string uri_base, string short_label
local function buffer_identity(buf)
	local name = vim.api.nvim_buf_get_name(buf)
	if name == "" then
		local id = "untitled://buffer-" .. tostring(buf)
		return id, "[No Name]"
	end
	local abs = vim.fn.fnamemodify(name, ":p")
	local uri = vim.uri_from_fname(abs)
	local rel = vim.fn.fnamemodify(abs, ":.")
	return uri, rel ~= "" and rel or vim.fs.basename(abs)
end

--- 提取指定 Buffer 的全量或 1-based 行区间内容为 ACP resource 块
---@param buf integer
---@param start_line integer|nil 1-based
---@param end_line integer|nil 1-based
---@return table resource_block, string tag
function M.collect_buffer(buf, start_line, end_line)
	local total = vim.api.nvim_buf_line_count(buf)
	local s = math.max(1, math.min(total, tonumber(start_line) or 1))
	local e = math.max(s, math.min(total, tonumber(end_line) or total))
	local lines = vim.api.nvim_buf_get_lines(buf, s - 1, e, false)

	local uri_base, short_label = buffer_identity(buf)
	local has_range = start_line ~= nil or end_line ~= nil
	local uri = has_range and string.format("%s#L%d-L%d", uri_base, s, e) or uri_base
	local tag = has_range and string.format("@%s#L%d-L%d", short_label, s, e) or ("@" .. short_label)

	return {
		type = "resource",
		resource = {
			uri = uri,
			mimeType = M.filetype_to_mime(vim.bo[buf].filetype),
			text = table.concat(lines, "\n"),
		},
	}, tag
end

--- 获取当前 Visual 选区的 1-based 起止行号（仅在 Visual/Select 模式有效）
---@return integer|nil start_line, integer|nil end_line
function M.get_visual_range()
	local mode = vim.fn.mode()
	if mode ~= "v" and mode ~= "V" and mode ~= "\22" then
		return nil, nil
	end
	local v_pos = vim.fn.getpos("v")[2]
	local cur_pos = vim.fn.getpos(".")[2]
	if v_pos <= 0 or cur_pos <= 0 then
		return nil, nil
	end
	return math.min(v_pos, cur_pos), math.max(v_pos, cur_pos)
end

--- 采集指定 Buffer（或仅当前光标行）的 LSP Diagnostics
---@param buf integer
---@param line_only boolean|nil
---@return table[]|nil blocks, string|nil err_or_summary
function M.collect_diagnostics(buf, line_only)
	local filter = nil
	if line_only then
		local lnum = vim.api.nvim_win_get_cursor(0)[1] - 1
		filter = { lnum = lnum }
	end
	local diags = vim.diagnostic.get(buf, filter)
	if not diags or #diags == 0 then
		return nil, "No diagnostics found in target scope"
	end

	table.sort(diags, function(a, b)
		if a.lnum ~= b.lnum then
			return a.lnum < b.lnum
		end
		return (a.col or 0) < (b.col or 0)
	end)

	local _, short_label = buffer_identity(buf)
	local lines = { string.format("LSP Diagnostics for %s (%d item(s)):", short_label, #diags) }
	for _, d in ipairs(diags) do
		local sev = SEVERITY_LABEL[d.severity] or "DIAG"
		local src = d.source and ("[" .. d.source .. "] ") or ""
		local code = d.code and (" (" .. tostring(d.code) .. ")") or ""
		table.insert(
			lines,
			string.format("- %s L%d:%d %s%s%s", sev, (d.lnum or 0) + 1, (d.col or 0) + 1, src, d.message, code)
		)
	end

	local res_block, tag = M.collect_buffer(buf)
	return {
		{ type = "text", text = table.concat(lines, "\n") },
		res_block,
	}, string.format("%s (%d diagnostics)", tag, #diags)
end

--- 组装最终提交给 session/prompt 的块数组与可读摘要文本
---@param user_text string|nil
---@param attachments table[]|nil
---@param tags string[]|nil
---@return table[] blocks, string display_text
function M.build_prompt(user_text, attachments, tags)
	local blocks = {}
	local trimmed = user_text and vim.trim(user_text) or ""
	if trimmed ~= "" then
		table.insert(blocks, { type = "text", text = trimmed })
	end
	for _, item in ipairs(attachments or {}) do
		table.insert(blocks, item)
	end

	local preview_parts = {}
	if tags and #tags > 0 then
		table.insert(preview_parts, table.concat(tags, " "))
	end
	if trimmed ~= "" then
		table.insert(preview_parts, trimmed)
	end
	return blocks, table.concat(preview_parts, "\n")
end

return M
