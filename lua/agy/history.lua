-- Prompt 输入历史跨会话持久化（存储于 stdpath("state")/agy/history.json）
local M = {}

---@return string
function M.storage_path()
	return vim.fs.joinpath(vim.fn.stdpath("state"), "agy", "history.json")
end

---@param max_items integer|nil
---@param path string|nil
---@return string[]
function M.load(max_items, path)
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
	for _, item in ipairs(decoded) do
		if type(item) == "string" and vim.trim(item) ~= "" then
			table.insert(out, item)
		end
	end
	local limit = max_items or 100
	if #out > limit then
		local trimmed = {}
		for i = #out - limit + 1, #out do
			table.insert(trimmed, out[i])
		end
		return trimmed
	end
	return out
end

---@param history string[]
---@param text string
---@param max_items integer|nil
---@return string[]
function M.push(history, text, max_items)
	local trimmed = vim.trim(text or "")
	if trimmed == "" then
		return history
	end
	-- 去重：若历史中已存在相同条目，移至末尾保持 MRU 顺序
	for i = #history, 1, -1 do
		if history[i] == trimmed then
			table.remove(history, i)
		end
	end
	table.insert(history, trimmed)
	local limit = max_items or 100
	while #history > limit do
		table.remove(history, 1)
	end
	return history
end

---@param history string[]
---@param path string|nil
---@return boolean ok
function M.save(history, path)
	local target = path or M.storage_path()
	local dir = vim.fs.dirname(target)
	if dir and dir ~= "" then
		pcall(vim.fn.mkdir, dir, "p")
	end
	local ok, encoded = pcall(vim.json.encode, history or {})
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

return M
