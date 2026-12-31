local h = require("helpers")
local config = require("agy.config")
local health = require("agy.health")

h.run_suite("health_spec", {
	{
		"check_reports_ok_for_valid_env_and_error_for_missing_cmd",
		function()
			local orig_health = vim.health
			local records = { start = {}, ok = {}, warn = {}, error = {}, info = {} }
			vim.health = {
				start = function(msg)
					table.insert(records.start, msg)
				end,
				ok = function(msg)
					table.insert(records.ok, msg)
				end,
				warn = function(msg)
					table.insert(records.warn, msg)
				end,
				error = function(msg)
					table.insert(records.error, msg)
				end,
				info = function(msg)
					table.insert(records.info, msg)
				end,
			}

			config.setup({ cmd = "agy" })
			health.check()
			h.assert_eq({ "agy.nvim" }, records.start)
			h.assert_true(#records.ok >= 3, "healthy environment should record ok checks")
			h.assert_eq(0, #records.error, "healthy environment must report 0 errors")

			-- 故障证伪用例：缺失 agy 可执行文件必须显式报 health.error
			records = { start = {}, ok = {}, warn = {}, error = {}, info = {} }
			config.setup({ cmd = "nonexistent-agy-binary-for-health-check" })
			health.check()
			h.assert_true(#records.error >= 1, "missing executable must report health.error")
			h.assert_contains("not found in $PATH", records.error[1])

			vim.health = orig_health
			config.setup({})
		end,
	},
})
