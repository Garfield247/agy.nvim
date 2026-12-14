-- 轻量断言与无头异步等待工具集（零外部测试框架依赖）
local M = {}

---@param cond any
---@param msg string|nil
function M.assert_true(cond, msg)
	if not cond then
		error("ASSERT FAILED: " .. (msg or "expected truthy value"), 2)
	end
end

---@param expected any
---@param actual any
---@param msg string|nil
function M.assert_eq(expected, actual, msg)
	if not vim.deep_equal(expected, actual) then
		error(
			string.format(
				"ASSERT EQ FAILED (%s):\n  expected: %s\n  actual:   %s",
				msg or "",
				vim.inspect(expected),
				vim.inspect(actual)
			),
			2
		)
	end
end

---@param needle string
---@param haystack string
---@param msg string|nil
function M.assert_contains(needle, haystack, msg)
	if type(haystack) ~= "string" or not haystack:find(needle, 1, true) then
		error(
			string.format(
				"ASSERT CONTAINS FAILED (%s): %q not found in %q",
				msg or "",
				tostring(needle),
				tostring(haystack)
			),
			2
		)
	end
end

---@param fn fun(): boolean
---@param timeout_ms integer|nil
---@param interval_ms integer|nil
function M.wait_until(fn, timeout_ms, interval_ms)
	local ok = vim.wait(timeout_ms or 5000, fn, interval_ms or 10)
	if not ok then
		error("WAIT TIMEOUT after " .. tostring(timeout_ms or 5000) .. "ms", 2)
	end
end

---@param suite_name string
---@param cases { [1]: string, [2]: fun() }[]
---@return boolean
function M.run_suite(suite_name, cases)
	local passed = 0
	local failures = {}
	for _, case in ipairs(cases) do
		local name, fn = case[1], case[2]
		local ok, err = pcall(fn)
		if ok then
			passed = passed + 1
			io.write(string.format("[PASS] %s :: %s\n", suite_name, name))
		else
			table.insert(failures, { name = name, err = tostring(err) })
			io.write(string.format("[FAIL] %s :: %s\n       %s\n", suite_name, name, tostring(err)))
		end
	end
	io.write(string.format("===> %s: %d/%d passed\n", suite_name, passed, #cases))
	if #failures > 0 then
		error(string.format("Suite %s failed (%d failure(s))", suite_name, #failures), 0)
	end
	return true
end

return M
