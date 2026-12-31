-- @ 上下文引用（文件/目录/行区间/Buffer/Diagnostics/Rules）与 / 本地指令解析引擎
local context = require("agy.context")

local M = {}

local MAX_EMBED_BYTES = 200 * 1024

---@type table<string, { ts: number, files: string[], dirs: string[] }>
local workspace_cache = {}
---@type table<string, { active: boolean, cbs: fun(files: string[], dirs: string[])[] }>
local inflight_scans = {}
local CACHE_TTL_SEC = 10

---@class AgyLocalCommand
---@field name string
---@field description string
---@field action string

---@type AgyLocalCommand[]
M.LOCAL_COMMANDS = {
	{ name = "new", description = "Start a fresh AGY session", action = "new_session" },
	{ name = "clear", description = "Clear chat and start a fresh AGY session", action = "new_session" },
	{ name = "fork", description = "Fork the current AGY session", action = "fork" },
	{ name = "sessions", description = "Browse and load saved AGY CLI sessions", action = "sessions" },
	{ name = "model", description = "Switch active AI model", action = "switch_model" },
	{ name = "mode", description = "Switch execution mode (default/accept-edits/auto/plan)", action = "switch_mode" },
	{ name = "effort", description = "Switch reasoning effort level (thought_level)", action = "switch_effort" },
	{ name = "usage", description = "Show 5h/7w account quota usage", action = "show_usage" },
	{ name = "export", description = "Export current conversation to Markdown", action = "export_chat" },
	{ name = "restart", description = "Restart agy acp background process", action = "restart" },
	{ name = "cancel", description = "Cancel current turn", action = "cancel" },
	{ name = "log", description = "Show agy acp stderr diagnostic logs", action = "show_log" },
}

local LOCAL_CMD_MAP = {}
for _, cmd in ipairs(M.LOCAL_COMMANDS) do
	LOCAL_CMD_MAP[cmd.name] = cmd
end

--- 匹配并识别是否为客户端本地快捷指令（如 `/model`、`/new`、`/fork`）
---@param text string
---@return AgyLocalCommand|nil
function M.match_local_command(text)
	local trimmed = vim.trim(text or "")
	local cmd_name = trimmed:match("^/([%w_%-]+)%s*$")
	if not cmd_name then
		return nil
	end
	return LOCAL_CMD_MAP[cmd_name]
end

--- 匹配用户在配置 prompts 中定义的斜杠模板（支持 `/review [补充要求]`）
---@param text string
---@param prompts table<string, { description?: string, prompt: string }>|nil
---@return { name: string, prompt: string, trailing: string }|nil
function M.match_prompt_template(text, prompts)
	if type(prompts) ~= "table" then
		return nil
	end
	local trimmed = vim.trim(text or "")
	local name, rest = trimmed:match("^/([%w_%-]+)%s*(.*)$")
	if not name then
		return nil
	end
	local tpl = prompts[name]
	if type(tpl) ~= "table" or type(tpl.prompt) ~= "string" or tpl.prompt == "" then
		return nil
	end
	return {
		name = name,
		prompt = tpl.prompt,
		trailing = vim.trim(rest or ""),
	}
end

--- 模糊匹配评分：支持连续子串与按序子序列匹配，返回分数（nil 表示不匹配）
---@param query string
---@param target string
---@return integer|nil score
function M.fuzzy_score(query, target)
	if query == "" then
		return 100
	end
	local q = query:lower()
	local t = target:lower()
	local sub_pos = t:find(q, 1, true)
	if sub_pos then
		return 1000 - sub_pos - (#t - #q)
	end

	-- 按序子序列回溯（如 bkjs -> bookmarks.js）
	local ti = 1
	local score = 0
	local last_hit = 0
	for qi = 1, #q do
		local ch = q:sub(qi, qi)
		local found = t:find(ch, ti, true)
		if not found then
			return nil
		end
		if found == last_hit + 1 then
			score = score + 10
		elseif found == 1 or t:sub(found - 1, found - 1):match("[%p%s_]") then
			-- 路径分隔符或连字符后的首字母（如 code-review 中的 r）给予词界加权
			score = score + 15
		else
			score = score + 1
		end
		last_hit = found
		ti = found + 1
	end
	return score - #t
end

---@param cwd string
---@param raw_paths string[]
---@return string[] files, string[] dirs
local function index_workspace_paths(cwd, raw_paths)
	local files = {}
	local prefix = cwd:sub(-1) == "/" and cwd or (cwd .. "/")
	for _, p in ipairs(raw_paths) do
		if p ~= "" then
			local rel = p
			if p:sub(1, #prefix) == prefix then
				rel = p:sub(#prefix + 1)
			end
			if rel ~= "" then
				table.insert(files, rel)
			end
		end
	end

	local dir_set = {}
	local dirs = {}
	for _, f in ipairs(files) do
		local dir = vim.fs.dirname(f)
		while dir and dir ~= "." and dir ~= "" do
			if not dir_set[dir] then
				dir_set[dir] = true
				table.insert(dirs, dir .. "/")
			end
			local next_dir = vim.fs.dirname(dir)
			if next_dir == dir then
				break
			end
			dir = next_dir
		end
	end
	table.sort(dirs)
	table.sort(files)
	return files, dirs
end

---@param cwd string
---@return string[]
local function build_rg_args(cwd)
	return {
		"rg",
		"--files",
		"--hidden",
		"--glob",
		"!.git/*",
		"--glob",
		"!node_modules/*",
		"--glob",
		"!.venv/*",
		"--glob",
		"!dist/*",
		cwd,
	}
end

---@param cwd string
---@return string[] files, string[] dirs
local function glob_fallback_paths(cwd)
	local raw = vim.fn.globpath(cwd, "**/*", false, true)
	local filtered = {}
	for _, p in ipairs(raw) do
		if #filtered >= 500 then
			break
		end
		if
			vim.fn.isdirectory(p) == 0
			and not p:find("/.git/", 1, true)
			and not p:find("/node_modules/", 1, true)
			and not p:find("/.venv/", 1, true)
		then
			table.insert(filtered, p)
		end
	end
	return index_workspace_paths(cwd, filtered)
end

--- 异步扫描工作区文件与目录（带单飞去重与缓存，避免输入框键入 @ 阻塞主线程）
---@param cwd string
---@param cb fun(files: string[], dirs: string[])|nil
function M.scan_workspace_async(cwd, cb)
	local now = os.time()
	local cached = workspace_cache[cwd]
	if cached and (now - cached.ts) < CACHE_TTL_SEC then
		if cb then
			cb(cached.files, cached.dirs)
		end
		return
	end

	local entry = inflight_scans[cwd]
	if entry then
		if cb then
			table.insert(entry.cbs, cb)
		end
		return
	end

	inflight_scans[cwd] = {
		active = true,
		cbs = cb and { cb } or {},
	}

	local function finish(files, dirs)
		workspace_cache[cwd] = { ts = os.time(), files = files, dirs = dirs }
		local finished = inflight_scans[cwd]
		inflight_scans[cwd] = nil
		for _, fn in ipairs((finished and finished.cbs) or {}) do
			pcall(fn, files, dirs)
		end
	end

	if vim.fn.executable("rg") == 1 then
		vim.system(build_rg_args(cwd), { text = true, timeout = 5000 }, function(res)
			vim.schedule(function()
				if res.code == 0 and type(res.stdout) == "string" then
					local out = vim.split(res.stdout, "\n", { plain = true, trimempty = true })
					local files, dirs = index_workspace_paths(cwd, out)
					finish(files, dirs)
				else
					local files, dirs = glob_fallback_paths(cwd)
					finish(files, dirs)
				end
			end)
		end)
		return
	end

	vim.schedule(function()
		local files, dirs = glob_fallback_paths(cwd)
		finish(files, dirs)
	end)
end

---@param cwd string
---@return string[] files, string[] dirs
local function scan_workspace_paths(cwd)
	local now = os.time()
	local cached = workspace_cache[cwd]
	if cached and (now - cached.ts) < CACHE_TTL_SEC then
		return cached.files, cached.dirs
	end

	local files, dirs = {}, {}
	if vim.fn.executable("rg") == 1 then
		local out = vim.fn.systemlist(build_rg_args(cwd))
		if vim.v.shell_error == 0 then
			files, dirs = index_workspace_paths(cwd, out)
		end
	end

	if #files == 0 then
		files, dirs = glob_fallback_paths(cwd)
	end

	workspace_cache[cwd] = { ts = now, files = files, dirs = dirs }
	return files, dirs
end

--- 扫描项目与全局 Rules 文件（AGENTS.md / .agents/rules / ~/.gemini/config/rules）
---@param cwd string
---@return { word: string, path: string, desc: string }[]
function M.discover_rules(cwd)
	local out = {}
	local seen = {}
	local function add_rule(label, path)
		if not seen[path] and vim.fn.filereadable(path) == 1 then
			seen[path] = true
			table.insert(out, {
				word = "rules:" .. label,
				path = path,
				desc = vim.fn.fnamemodify(path, ":~"),
			})
		end
	end

	add_rule("AGENTS.md", vim.fs.joinpath(cwd, "AGENTS.md"))
	for _, dir in ipairs({
		vim.fs.joinpath(cwd, ".agents", "rules"),
		vim.fs.joinpath(vim.fn.expand("~/.gemini/config/rules")),
	}) do
		if vim.fn.isdirectory(dir) == 1 then
			for _, p in ipairs(vim.fn.globpath(dir, "*.md", false, true)) do
				add_rule(vim.fs.basename(p), p)
			end
		end
	end
	return out
end

--- 生成 `/` 指令补全项（合并 ACP 服务端指令/Skills 与客户端本地快捷指令）
---@param query string
---@param server_commands table[]|nil
--- 生成 `/` 斜杠指令与自定义 Prompt 模板补全项
---@param query string
---@param server_commands table[]|nil
---@param prompts table<string, { description?: string, prompt: string }>|nil
---@return table[] items
function M.complete_slash(query, server_commands, prompts)
	local q = (query or ""):gsub("^/", "")
	local items = {}
	local seen = {}

	local function push_item(name, desc, kind_tag, local_action, boost)
		if seen[name] then
			return
		end
		local score = M.fuzzy_score(q, name)
		if score then
			seen[name] = true
			table.insert(items, {
				score = score + (boost or (local_action and 20 or 0)),
				word = "/" .. name .. " ",
				abbr = "/" .. name,
				kind = kind_tag,
				menu = tostring(desc or ""),
				local_action = local_action,
			})
		end
	end

	for _, cmd in ipairs(M.LOCAL_COMMANDS) do
		push_item(cmd.name, cmd.description, "[local]", cmd.action, 20)
	end
	if type(prompts) == "table" then
		for name, tpl in pairs(prompts) do
			if type(name) == "string" and type(tpl) == "table" and type(tpl.prompt) == "string" then
				push_item(name, tpl.description or tpl.prompt:sub(1, 48), "[tpl]", nil, 15)
			end
		end
	end
	for _, cmd in ipairs(server_commands or {}) do
		if type(cmd.name) == "string" then
			push_item(cmd.name, cmd.description, "[agy]", nil, 0)
		end
	end

	table.sort(items, function(a, b)
		if a.score ~= b.score then
			return a.score > b.score
		end
		return a.abbr < b.abbr
	end)
	for _, item in ipairs(items) do
		item.score = nil
	end
	return items
end

--- 生成 `@` 上下文补全项（支持 @buffer / @diagnostics / @rules:* / 打开的 Buffer / 工作区文件与目录）
--- 当传入 on_async_ready 回调时采用非阻塞异步扫描：先立即返回已缓存/内存候选，扫描就绪后再回调刷新
---@param query string
---@param cwd string
---@param on_async_ready fun()|nil
---@return table[] items
function M.complete_at(query, cwd, on_async_ready)
	local q = (query or ""):gsub("^@", "")
	local scored = {}
	local seen_words = {}

	local function add(word, kind_tag, menu, boost)
		if seen_words[word] then
			return
		end
		local s = M.fuzzy_score(q, word)
		if s then
			seen_words[word] = true
			local prefix_boost = (q ~= "" and word:sub(1, #q):lower() == q:lower()) and 350 or 0
			table.insert(scored, {
				score = s + (boost or 0) + prefix_boost,
				word = "@" .. word .. (word:sub(-1) == "/" and "" or " "),
				abbr = "@" .. word,
				kind = kind_tag,
				menu = menu or "",
			})
		end
	end

	add("buffer", "[ctx]", "Current active source buffer", 250)
	add("diagnostics", "[ctx]", "Current buffer LSP diagnostics", 240)
	add("git", "[ctx]", "Git branch status & recent commits", 235)
	add("diff", "[ctx]", "Unstaged git diff in workspace", 232)
	add("staged", "[ctx]", "Staged git diff (--cached)", 230)
	add("quickfix", "[ctx]", "Current Neovim quickfix list items", 225)

	for _, r in ipairs(M.discover_rules(cwd)) do
		add(r.word, "[rule]", r.desc, 220)
	end

	for _, buf in ipairs(vim.api.nvim_list_bufs()) do
		if vim.api.nvim_buf_is_loaded(buf) and vim.bo[buf].buftype == "" then
			local name = vim.api.nvim_buf_get_name(buf)
			if name ~= "" then
				local rel = name
				if name:sub(1, #cwd) == cwd then
					rel = name:sub(#cwd + 2)
				else
					rel = vim.fn.fnamemodify(name, ":~")
				end
				add(rel, "[buf]", "Open buffer", 180)
			end
		end
	end

	local files, dirs = {}, {}
	if on_async_ready then
		local cached = workspace_cache[cwd]
		if cached then
			files, dirs = cached.files, cached.dirs
			if (os.time() - cached.ts) >= CACHE_TTL_SEC then
				M.scan_workspace_async(cwd, function()
					on_async_ready()
				end)
			end
		else
			M.scan_workspace_async(cwd, function()
				on_async_ready()
			end)
		end
	else
		files, dirs = scan_workspace_paths(cwd)
	end

	for _, f in ipairs(files) do
		add(f, "[file]", "", 0)
	end
	for _, d in ipairs(dirs) do
		add(d, "[dir]", "Directory", -20)
	end

	table.sort(scored, function(a, b)
		if a.score ~= b.score then
			return a.score > b.score
		end
		return a.abbr < b.abbr
	end)

	local out = {}
	for i = 1, math.min(50, #scored) do
		scored[i].score = nil
		table.insert(out, scored[i])
	end
	return out
end

---@param path string
---@param start_line integer|nil
---@param end_line integer|nil
---@return table|nil block, string|nil tag
local function collect_file_path(path, start_line, end_line)
	local abs = vim.fn.fnamemodify(path, ":p")
	if vim.fn.filereadable(abs) ~= 1 then
		return nil, nil
	end

	-- 若已在 Neovim 中打开，直接复用内存 Buffer（包含未保存修改）
	local norm_target = vim.fs.normalize((vim.uv or vim.loop).fs_realpath(abs) or abs)
	for _, buf in ipairs(vim.api.nvim_list_bufs()) do
		if vim.api.nvim_buf_is_loaded(buf) then
			local bname = vim.api.nvim_buf_get_name(buf)
			if bname ~= "" and vim.fs.normalize((vim.uv or vim.loop).fs_realpath(bname) or bname) == norm_target then
				return context.collect_buffer(buf, start_line, end_line)
			end
		end
	end

	local stat = (vim.uv or vim.loop).fs_stat(abs)
	if stat and stat.size > MAX_EMBED_BYTES and not (start_line and end_line) then
		return {
			type = "text",
			text = string.format("[Referenced large file (%d KB): %s]", math.floor(stat.size / 1024), abs),
		}, "@" .. vim.fn.fnamemodify(abs, ":.")
	end

	local f = io.open(abs, "rb")
	if not f then
		return nil, nil
	end
	local raw = f:read("*a") or ""
	f:close()

	-- 简易二进制检测（前 1KB 含 NUL 字节则仅传路径引用）
	if raw:sub(1, 1024):find("\0", 1, true) then
		return {
			type = "text",
			text = "[Referenced binary file: " .. abs .. "]",
		}, "@" .. vim.fn.fnamemodify(abs, ":.")
	end

	local text = raw
	local uri = vim.uri_from_fname(abs)
	if start_line then
		local lines = vim.split(raw, "\n", { plain = true })
		local s = math.max(1, math.min(#lines, start_line))
		local e = math.max(s, math.min(#lines, end_line or s))
		local slice = {}
		for i = s, e do
			table.insert(slice, lines[i])
		end
		text = table.concat(slice, "\n")
		uri = string.format("%s#L%d-L%d", uri, s, e)
	end

	local ft = vim.filetype.match({ filename = abs })
	return {
		type = "resource",
		resource = {
			uri = uri,
			mimeType = context.filetype_to_mime(ft),
			text = text,
		},
	}, "@" .. vim.fn.fnamemodify(abs, ":.")
end

local MAX_GIT_BYTES = 24 * 1024

---@param cwd string
---@param args string[]
---@return boolean ok, string stdout
local function run_git_sync(cwd, args)
	local cmd = { "git", "-C", cwd }
	for _, a in ipairs(args) do
		table.insert(cmd, a)
	end
	local res = vim.system(cmd, { text = true, timeout = 3000 }):wait()
	if not res or res.code ~= 0 then
		return false, vim.trim((res and res.stderr) or "")
	end
	return true, res.stdout or ""
end

---@param cwd string
---@param kind "git"|"diff"|"staged"
---@return table|nil block, string|nil tag
local function collect_git_context(cwd, kind)
	if kind == "git" then
		local ok_st, st_out = run_git_sync(cwd, { "status", "-sb" })
		if not ok_st then
			return nil, nil
		end
		local ok_log, log_out = run_git_sync(cwd, { "log", "-n", "5", "--oneline" })
		local body = "### Git Status\n```text\n" .. vim.trim(st_out) .. "\n```"
		if ok_log and vim.trim(log_out) ~= "" then
			body = body .. "\n\n### Recent Commits\n```text\n" .. vim.trim(log_out) .. "\n```"
		end
		return { type = "text", text = body }, "@git"
	end

	local args = kind == "staged" and { "diff", "--cached" } or { "diff" }
	local ok, out = run_git_sync(cwd, args)
	if not ok then
		return nil, nil
	end
	local text = vim.trim(out)
	if text == "" then
		text = kind == "staged" and "(no staged changes)" or "(no unstaged changes)"
	elseif #text > MAX_GIT_BYTES then
		text = text:sub(1, MAX_GIT_BYTES) .. "\n... [diff truncated at 24KB] ..."
	end
	return {
		type = "text",
		text = string.format("### Git %s\n```diff\n%s\n```", kind == "staged" and "Staged Diff" or "Diff", text),
	}, "@" .. kind
end

---@param cwd string
---@return table|nil block, string|nil tag
local function collect_quickfix_context(cwd)
	local qf = vim.fn.getqflist({ title = 1, items = 1 })
	local items = qf and qf.items or {}
	if #items == 0 then
		return nil, nil
	end
	local lines = { string.format("Quickfix List (%s, %d item(s)):", tostring(qf.title or "quickfix"), #items) }
	for i = 1, math.min(#items, 100) do
		local it = items[i]
		local fname = it.bufnr and it.bufnr > 0 and vim.api.nvim_buf_get_name(it.bufnr) or ""
		if fname ~= "" and fname:sub(1, #cwd) == cwd then
			fname = fname:sub(#cwd + 2)
		end
		local kind = (it.type and it.type ~= "") and (" [" .. it.type .. "]") or ""
		table.insert(lines, string.format("- %s:%d:%d%s %s", fname ~= "" and fname or "<nofile>", it.lnum or 0, it.col or 0, kind, vim.trim(it.text or "")))
	end
	return { type = "text", text = table.concat(lines, "\n") }, "@quickfix"
end

--- 从用户输入文本中提取全部 @ 引用并解析为 ACP resource/text 上下文块
---@param text string
---@param opts { cwd: string, prev_buf?: integer|nil }
---@return table[] blocks, string[] resolved_tags
function M.resolve_mentions(text, opts)
	local cwd = opts.cwd or (vim.uv or vim.loop).cwd()
	local blocks = {}
	local tags = {}
	local seen = {}

	-- 匹配行首或空白后的 @token（排除邮箱等中间 @）
	local padded = " " .. (text or "")
	for token in padded:gmatch("%s@([^%s]+)") do
		-- 剥离末尾常见标点
		local clean = token:gsub("[,.;:!?%)%]]+$", "")
		if clean ~= "" and not seen[clean] then
			seen[clean] = true
			if clean == "buffer" then
				local pbuf = opts.prev_buf
				if pbuf and vim.api.nvim_buf_is_valid(pbuf) and vim.bo[pbuf].buftype == "" then
					local b, t = context.collect_buffer(pbuf)
					table.insert(blocks, b)
					table.insert(tags, t)
				end
			elseif clean == "diagnostics" then
				local pbuf = opts.prev_buf
				if pbuf and vim.api.nvim_buf_is_valid(pbuf) then
					local dblocks, summary = context.collect_diagnostics(pbuf, false)
					if dblocks then
						for _, db in ipairs(dblocks) do
							table.insert(blocks, db)
						end
						table.insert(tags, summary or "@diagnostics")
					end
				end
			elseif clean == "git" or clean == "diff" or clean == "staged" then
				local b, t = collect_git_context(cwd, clean)
				if b then
					table.insert(blocks, b)
					table.insert(tags, t)
				end
			elseif clean == "quickfix" then
				local b, t = collect_quickfix_context(cwd)
				if b then
					table.insert(blocks, b)
					table.insert(tags, t)
				end
			elseif clean:match("^rules:") then
				local target_name = clean:sub(7)
				for _, r in ipairs(M.discover_rules(cwd)) do
					if r.word == clean or vim.fs.basename(r.path) == target_name then
						local b, t = collect_file_path(r.path)
						if b then
							table.insert(blocks, b)
							table.insert(tags, t or ("@" .. clean))
						end
						break
					end
				end
			else
				local path_part, s_str, e_str = clean:match("^(.-)#L(%d+)%-L?(%d+)$")
				if not path_part then
					path_part, s_str = clean:match("^(.-)#L(%d+)$")
				end
				path_part = path_part or clean
				local s_line = s_str and tonumber(s_str) or nil
				local e_line = e_str and tonumber(e_str) or s_line

				local expanded = path_part:sub(1, 2) == "~/" and vim.fn.expand(path_part) or path_part
				local candidate = (expanded:sub(1, 1) == "/") and expanded or vim.fs.joinpath(cwd, expanded)

				if vim.fn.isdirectory(candidate) == 1 then
					table.insert(blocks, {
						type = "text",
						text = "[Referenced directory: " .. vim.fn.fnamemodify(candidate, ":p") .. "]",
					})
					table.insert(tags, "@" .. clean)
				else
					local b, t = collect_file_path(candidate, s_line, e_line)
					if b then
						table.insert(blocks, b)
						table.insert(tags, "@" .. clean)
					end
				end
			end
		end
	end

	return blocks, tags
end

--- 清除工作区文件扫描缓存（供测试或文件变更后刷新）
function M.clear_cache()
	workspace_cache = {}
	inflight_scans = {}
end

return M
