-- 账户 5h / 7w 配额异步查询与缓存引擎（基于 `agy usage --json`，严禁同步阻塞主线程）
local M = {}

---@class AgyUsageBucket
---@field id string
---@field name string
---@field description string|nil
---@field window "5h"|"weekly"|string
---@field remaining_fraction number
---@field reset_time string|nil

---@class AgyUsageGroup
---@field name string
---@field description string|nil
---@field buckets AgyUsageBucket[]

---@class AgyUsageReport
---@field groups AgyUsageGroup[]
---@field fetched_at integer
---@field description string|nil

---@type AgyUsageReport|nil
local cached_report = nil
local cached_at = 0
local inflight = false
---@type fun(err: string|nil, report: AgyUsageReport|nil, from_cache: boolean)[]
local waiters = {}
---@type fun(report: AgyUsageReport|nil, err: string|nil)[]
local subscribers = {}

---@param text string
---@return AgyUsageReport|nil report, string|nil err
function M.parse_json(text)
	if type(text) ~= "string" or vim.trim(text) == "" then
		return nil, "empty usage output"
	end

	-- 容错剥离 CLI 可能混入的 spinner/前置非 JSON 日志行，定位首个 '{'
	local json_start = text:find("{", 1, true)
	local payload = json_start and text:sub(json_start) or text

	local ok, decoded = pcall(vim.json.decode, payload)
	if not ok or type(decoded) ~= "table" then
		return nil, "failed to decode usage JSON: " .. tostring(decoded)
	end
	if decoded.status and decoded.status ~= "SUCCESS" then
		return nil, "agy usage returned status: " .. tostring(decoded.status)
	end

	local data = decoded.command and decoded.command.data or decoded.data
	if type(data) ~= "table" or type(data.groups) ~= "table" then
		return nil, "unexpected agy usage JSON structure"
	end

	local groups = {}
	for _, g in ipairs(data.groups) do
		if type(g) == "table" and type(g.name) == "string" then
			local buckets = {}
			for _, b in ipairs(type(g.buckets) == "table" and g.buckets or {}) do
				if type(b) == "table" and type(b.remaining_fraction) == "number" then
					table.insert(buckets, {
						id = tostring(b.id or ""),
						name = tostring(b.name or ""),
						description = type(b.description) == "string" and b.description or nil,
						window = tostring(b.window or ""),
						remaining_fraction = b.remaining_fraction,
						reset_time = type(b.reset_time) == "string" and b.reset_time ~= "" and b.reset_time or nil,
					})
				end
			end
			table.insert(groups, {
				name = g.name,
				description = type(g.description) == "string" and g.description or nil,
				buckets = buckets,
			})
		end
	end

	return {
		groups = groups,
		fetched_at = os.time(),
		description = type(data.description) == "string" and data.description or nil,
	},
		nil
end

--- 将 UTC ISO-8601 时间戳转换为本地时区可读格式（MM-DD HH:MM）
---@param iso string|nil
---@return string|nil
function M.format_reset_time(iso)
	if type(iso) ~= "string" or iso == "" then
		return nil
	end
	local y, mo, d, h, mi, s = iso:match("^(%d%d%d%d)-(%d%d)-(%d%d)T(%d%d):(%d%d):(%d%d)")
	if not y then
		return iso
	end
	local now = os.time()
	local local_now = os.date("*t", now)
	local utc_now = os.date("!*t", now)
	utc_now.isdst = local_now.isdst
	local tz_offset = os.difftime(now, os.time(utc_now))

	local utc_tbl = {
		year = tonumber(y),
		month = tonumber(mo),
		day = tonumber(d),
		hour = tonumber(h),
		min = tonumber(mi),
		sec = tonumber(s),
		isdst = local_now.isdst,
	}
	local local_ts = os.time(utc_tbl) + tz_offset
	return os.date("%m-%d %H:%M", local_ts)
end

--- 根据当前激活模型名称/ID 匹配所属配额分组
---@param report AgyUsageReport|nil
---@param model_id string|nil
---@param model_name string|nil
---@return AgyUsageGroup|nil
function M.match_group(report, model_id, model_name)
	if not report or type(report.groups) ~= "table" or #report.groups == 0 then
		return nil
	end

	local candidates = {}
	if type(model_name) == "string" and model_name ~= "" then
		-- 去掉括号内思考挡位后缀（如 "Gemini 4 Neon (High)" -> "Gemini 4 Neon"）提高命中率
		local stripped = vim.trim(model_name:gsub("%s*%b()%s*$", ""))
		table.insert(candidates, model_name:lower())
		if stripped ~= "" and stripped:lower() ~= model_name:lower() then
			table.insert(candidates, stripped:lower())
		end
	end
	if type(model_id) == "string" and model_id ~= "" then
		local normalized_id = model_id:lower():gsub("-", " ")
		table.insert(candidates, normalized_id)
	end

	for _, needle in ipairs(candidates) do
		for _, g in ipairs(report.groups) do
			if type(g.description) == "string" and g.description:lower():find(needle, 1, true) then
				return g
			end
		end
	end

	-- 按模型家族关键词回退匹配
	local combined = table.concat(candidates, " ")
	local want_third_party = combined:find("claude", 1, true)
		or combined:find("gpt", 1, true)
		or combined:find("opus", 1, true)
		or combined:find("sonnet", 1, true)
		or combined:find("haiku", 1, true)
	for _, g in ipairs(report.groups) do
		local gname = g.name:lower()
		if want_third_party and (gname:find("claude", 1, true) or gname:find("gpt", 1, true)) then
			return g
		elseif not want_third_party and gname:find("gemini", 1, true) then
			return g
		end
	end

	return report.groups[1]
end

--- 从配额分组提取 5h 与 weekly(7w) 剩余百分比（0~100）及最低余量
---@param group AgyUsageGroup|nil
---@return { pct_5h?: integer, pct_7w?: integer, reset_5h?: string, reset_7w?: string, min_pct?: integer }|nil
function M.extract_windows(group)
	if not group or type(group.buckets) ~= "table" then
		return nil
	end
	local res = {}
	for _, b in ipairs(group.buckets) do
		local pct = math.max(0, math.min(100, math.floor((tonumber(b.remaining_fraction) or 0) * 100 + 0.5)))
		if b.window == "5h" then
			res.pct_5h = pct
			res.reset_5h = M.format_reset_time(b.reset_time)
		elseif b.window == "weekly" or b.window == "7w" or b.window == "7d" then
			res.pct_7w = pct
			res.reset_7w = M.format_reset_time(b.reset_time)
		end
	end
	if res.pct_5h == nil and res.pct_7w == nil then
		return nil
	end
	if res.pct_5h and res.pct_7w then
		res.min_pct = math.min(res.pct_5h, res.pct_7w)
	else
		res.min_pct = res.pct_5h or res.pct_7w
	end
	return res
end

---@return AgyUsageReport|nil report, integer fetched_at
function M.get_cached()
	return cached_report, cached_at
end

---@param report AgyUsageReport|nil
---@param ts integer|nil
function M._set_cache_for_test(report, ts)
	cached_report = report
	cached_at = ts or (report and os.time() or 0)
end

function M.clear_cache()
	cached_report = nil
	cached_at = 0
end

---@param fn fun(report: AgyUsageReport|nil, err: string|nil)
function M.on_update(fn)
	table.insert(subscribers, fn)
end

---@param err string|nil
---@param report AgyUsageReport|nil
---@param from_cache boolean
local function flush_waiters(err, report, from_cache)
	local list = waiters
	waiters = {}
	for _, cb in ipairs(list) do
		pcall(cb, err, report, from_cache)
	end
	if not from_cache then
		for _, sub in ipairs(subscribers) do
			pcall(sub, report, err)
		end
	end
end

--- 异步执行 `agy usage --json`（带单飞去重与 TTL 冷却缓存）
---@param opts { force?: boolean, ttl_sec?: integer, cmd?: string, env?: table<string, string> }|nil
---@param cb fun(err: string|nil, report: AgyUsageReport|nil, from_cache: boolean)|nil
function M.fetch(opts, cb)
	opts = opts or {}
	local ttl = opts.ttl_sec ~= nil and opts.ttl_sec or 120
	local now = os.time()

	if not opts.force and cached_report and (now - cached_at) < ttl then
		if cb then
			cb(nil, cached_report, true)
		end
		return
	end

	if cb then
		table.insert(waiters, cb)
	end
	if inflight then
		return
	end
	inflight = true

	local cmd = opts.cmd or "agy"
	if vim.fn.executable(cmd) ~= 1 then
		inflight = false
		flush_waiters(string.format("executable %q not found in PATH", cmd), nil, false)
		return
	end

	local sys_opts = { text = true, timeout = 30000 }
	if opts.env and not vim.tbl_isempty(opts.env) then
		sys_opts.env = opts.env
	end

	vim.system({ cmd, "usage", "--json" }, sys_opts, function(res)
		vim.schedule(function()
			inflight = false
			if res.code ~= 0 then
				local detail = vim.trim((res.stderr or "") .. "\n" .. (res.stdout or ""))
				flush_waiters(
					string.format("agy usage exited with code %d%s", res.code, detail ~= "" and (": " .. detail) or ""),
					nil,
					false
				)
				return
			end
			local report, parse_err = M.parse_json(res.stdout or "")
			if not report then
				flush_waiters(parse_err or "failed to parse usage", nil, false)
				return
			end
			cached_report = report
			cached_at = os.time()
			flush_waiters(nil, report, false)
		end)
	end)
end

---@return boolean
function M.is_fetching()
	return inflight
end

return M
