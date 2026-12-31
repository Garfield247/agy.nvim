-- 用户模型 / 思考强度 / 执行模式 / 布局偏好持久化（存储于 stdpath("state")/agy/prefs.json）
local M = {}

local ALLOWED_KEYS = {
	model = true,
	thought_level = true,
	mode = true,
	layout = true,
	status_position = true,
	lang = true,
}

---@return string
function M.storage_path()
	return vim.fs.joinpath(vim.fn.stdpath("state"), "agy", "prefs.json")
end

---@param path string|nil
---@return table<string, string>
function M.load(path)
	local target = path or M.storage_path()
	local f = io.open(target, "rb")
	if not f then
		return {}
	end
	local raw = f:read("*a") or ""
	f:close()
	if vim.trim(raw) == "" then
		return {}
	end
	local ok, decoded = pcall(vim.json.decode, raw)
	if not ok or type(decoded) ~= "table" then
		return {}
	end
	local out = {}
	for k, v in pairs(decoded) do
		if ALLOWED_KEYS[k] and type(v) == "string" and v ~= "" then
			out[k] = v
		end
	end
	return out
end

---@param prefs table<string, string>
---@param path string|nil
---@return boolean ok
function M.save(prefs, path)
	local target = path or M.storage_path()
	local dir = vim.fs.dirname(target)
	if dir and dir ~= "" then
		pcall(vim.fn.mkdir, dir, "p")
	end
	local sanitized = {}
	for k, v in pairs(prefs or {}) do
		if ALLOWED_KEYS[k] and type(v) == "string" and v ~= "" then
			sanitized[k] = v
		end
	end
	local ok, encoded = pcall(vim.json.encode, sanitized)
	if not ok or type(encoded) ~= "string" then
		return false
	end
	local f = io.open(target, "wb")
	if not f then
		return false
	end
	local w_ok = f:write(encoded)
	f:close()
	return w_ok ~= nil
end

---@param key "model"|"thought_level"|"mode"|"layout"
---@param value string
---@param path string|nil
---@return boolean ok
function M.set(key, value, path)
	if not ALLOWED_KEYS[key] or type(value) ~= "string" or value == "" then
		return false
	end
	local cur = M.load(path)
	if cur[key] == value then
		return true
	end
	cur[key] = value
	return M.save(cur, path)
end

--- 计算生效偏好（显式配置 defaults 兜底，启用 persist 时叠加用户上次保存的选择）
---@param cfg table
---@param path string|nil
---@return table<string, string>
function M.effective(cfg, path)
	local pref_cfg = cfg and cfg.preferences or {}
	local out = {}
	for k, v in pairs(pref_cfg.defaults or {}) do
		if ALLOWED_KEYS[k] and type(v) == "string" and v ~= "" then
			out[k] = v
		end
	end
	if pref_cfg.persist then
		for k, v in pairs(M.load(path)) do
			out[k] = v
		end
	end
	return out
end

return M
