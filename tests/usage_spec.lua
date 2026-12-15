local h = require("helpers")
local session_mod = require("agy.session")
local status = require("agy.ui.status")
local usage = require("agy.usage")

local sample_json = [[
⠋ Fetching usage...
{"conversation_id":"","status":"SUCCESS","command":{"name":"usage","data":{"description":"Quota description","groups":[{"name":"Gemini Models","description":"Models within this group: Gemini 4 Neon, Gemini 4 Carbon, Gemini 4 Hydrogen","buckets":[{"id":"gemini-weekly","name":"Weekly Limit Remaining","window":"weekly","remaining_fraction":0.18,"reset_time":"2026-12-21T06:26:47Z"},{"id":"gemini-5h","name":"Five Hour Limit Remaining","window":"5h","remaining_fraction":0.93,"reset_time":"2026-12-15T05:51:33Z"}]},{"name":"Claude and GPT models","description":"Models within this group: Claude Opus 5.5, Claude Sonnet 5.5","buckets":[{"id":"3p-weekly","name":"Weekly Limit Remaining","window":"weekly","remaining_fraction":1.0},{"id":"3p-5h","name":"Five Hour Limit Remaining","window":"5h","remaining_fraction":0.04}]}]}}}
]]

h.run_suite("usage_spec", {
	{
		"parse_json_extract_windows_and_match_model_group",
		function()
			usage.clear_cache()

			local report, err = usage.parse_json(sample_json)
			h.assert_eq(nil, err)
			h.assert_eq(2, #report.groups)

			local g_gemini = usage.match_group(report, "gemini-4-neon-high", "Gemini 4 Neon (High)")
			h.assert_eq("Gemini Models", g_gemini.name)
			local w_gemini = usage.extract_windows(g_gemini)
			h.assert_eq(93, w_gemini.pct_5h)
			h.assert_eq(18, w_gemini.pct_7w)
			h.assert_eq(18, w_gemini.min_pct)
			h.assert_true(type(w_gemini.reset_5h) == "string" and #w_gemini.reset_5h == 11, "formatted local reset time")

			local g_claude = usage.match_group(report, "claude-opus-5.5", "Claude Opus 5.5")
			h.assert_eq("Claude and GPT models", g_claude.name)
			local w_claude = usage.extract_windows(g_claude)
			h.assert_eq(4, w_claude.pct_5h)
			h.assert_eq(100, w_claude.pct_7w)

			-- 故障证伪：非 SUCCESS 状态或损坏 JSON 必须显式返回错误
			local bad_rep, bad_err = usage.parse_json('{"status":"ERROR"}')
			h.assert_eq(nil, bad_rep)
			h.assert_true(bad_err ~= nil, "non-SUCCESS must error")

			local bad_json, bad_jerr = usage.parse_json("not json")
			h.assert_eq(nil, bad_json)
			h.assert_true(bad_jerr ~= nil, "invalid JSON must error")
		end,
	},
	{
		"winbar_and_float_title_show_quota_with_warn_crit_while_lualine_stays_clean",
		function()
			local report = assert(usage.parse_json(sample_json))
			usage._set_cache_for_test(report, os.time())

			local sess = session_mod.new({ cwd = vim.uv.cwd() })
			sess.phase = "READY"
			sess.session_id = "s-quota"
			sess.title = "Quota Check"
			sess.config_options = {
				model = {
					currentValue = "gemini-4-neon-high",
					options = { { value = "gemini-4-neon-high", name = "Gemini 4 Neon (High)" } },
				},
				mode = { currentValue = "default", options = { { value = "default", name = "Default" } } },
			}

			local q_txt, q_hl = status.quota_summary(sess)
			h.assert_eq("5h 93% · 7w 18%", q_txt)
			h.assert_eq("AgyQuotaWarn", q_hl)

			local wb = status.winbar(sess, 1)
			h.assert_contains("5h 93%% · 7w 18%%", wb)
			h.assert_contains("AgyQuotaWarn", wb)

			-- 切到 5h=4% 的 Claude 组，告警升级为 AgyQuotaCrit
			sess.config_options.model = {
				currentValue = "claude-opus-5.5",
				options = { { value = "claude-opus-5.5", name = "Claude Opus 5.5" } },
			}
			local q_txt2, q_hl2 = status.quota_summary(sess)
			h.assert_eq("5h 4% · 7w 100%", q_txt2)
			h.assert_eq("AgyQuotaCrit", q_hl2)

			local chunks = status.float_title_chunks(sess, 1)
			h.assert_eq("· 5h 4% · 7w 100% ", chunks[#chunks][1])
			h.assert_eq("AgyQuotaCrit", chunks[#chunks][2])

			-- 用户明确要求不进 Lualine
			local ll = status.lualine(sess, 1)
			h.assert_true(ll:find("5h", 1, true) == nil, "lualine must not include 5h/7w quota")

			usage.clear_cache()
		end,
	},
	{
		"fetch_uses_ttl_cache_and_reports_missing_executable",
		function()
			local report = assert(usage.parse_json(sample_json))
			usage._set_cache_for_test(report, os.time())

			local got_rep, from_cache
			usage.fetch({ ttl_sec = 120, cmd = "nonexistent-agy-bin" }, function(err, rep, cached)
				h.assert_eq(nil, err)
				got_rep = rep
				from_cache = cached
			end)
			h.assert_eq(true, from_cache)
			h.assert_eq(2, #got_rep.groups)

			usage.clear_cache()
			local err_msg
			usage.fetch({ force = true, cmd = "nonexistent-agy-bin-xyz" }, function(err)
				err_msg = err
			end)
			h.assert_true(type(err_msg) == "string" and err_msg:find("not found", 1, true) ~= nil)
		end,
	},
})
