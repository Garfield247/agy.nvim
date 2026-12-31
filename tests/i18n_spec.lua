local h = require("helpers")
local config = require("agy.config")
local i18n = require("agy.i18n")
local status = require("agy.ui.status")
local chat_mod = require("agy.ui.chat")
local session_mod = require("agy.session")

h.run_suite("i18n_spec", {
	{
		"normalize_and_switch_languages_between_en_and_zh",
		function()
			h.assert_eq("en", i18n.normalize(nil))
			h.assert_eq("en", i18n.normalize("en-US"))
			h.assert_eq("zh", i18n.normalize("zh"))
			h.assert_eq("zh", i18n.normalize("zh_CN"))
			h.assert_eq("zh", i18n.normalize("cn"))

			config.setup({ lang = "en" })
			h.assert_eq("en", i18n.get_lang())
			h.assert_eq("Ready", i18n.t("phase.READY"))
			h.assert_contains("Model", i18n.t("chat.welcome_keys_1"))

			config.setup({ lang = "zh" })
			h.assert_eq("zh", i18n.get_lang())
			h.assert_eq("就绪", i18n.t("phase.READY"))
			h.assert_contains("模型", i18n.t("chat.welcome_keys_1"))

			-- 未知 key 原样透传，避免静默丢失诊断信息
			h.assert_eq("unknown.key.sample", i18n.t("unknown.key.sample"))

			i18n.set_lang("en")
			h.assert_eq("en", i18n.get_lang())
			config.setup({})
		end,
	},
	{
		"status_chat_and_palette_render_bilingual_strings_dynamically",
		function()
			config.setup({
				lang = "zh",
				ui = { layout = "split", auto_warmup = false },
				usage = { auto_refresh = false },
				history = { persist = false },
				preferences = { persist = false },
			})
			local sess = session_mod.new({ cwd = vim.uv.cwd() })
			sess.phase = "RUNNING"
			sess.config_options.model = {
				currentValue = "gemini-4-neon",
				options = { { value = "gemini-4-neon", name = "Gemini 4 Neon" } },
			}

			local wb = status.winbar(sess, 1)
			h.assert_contains("思考中", wb)
			h.assert_contains("新会话", wb)

			local chunks = status.float_title_chunks(sess, 1)
			h.assert_contains("思考中", chunks[1][1])
			h.assert_contains("新会话", chunks[2][1])

			local ui = chat_mod.new(sess)
			ui:open(false, "split")
			ui:flush_render()
			local welcome_zh = table.concat(vim.api.nvim_buf_get_lines(ui.chat_buf, 0, -1, false), "\n")
			h.assert_contains("已就绪", welcome_zh)

			sess.turns = {
				{ role = "user", text = "hi" },
				{ role = "assistant", thought = "deep thought", text = "", tools = {} },
			}
			ui:flush_render()
			local joined_zh = table.concat(vim.api.nvim_buf_get_lines(ui.chat_buf, 0, -1, false), "\n")
			h.assert_contains("你", joined_zh)
			h.assert_contains("思考过程", joined_zh)
			h.assert_contains("正在生成回复", joined_zh)

			local entries_zh = ui:build_palette_entries()
			local saw_zh_model = false
			for _, e in ipairs(entries_zh) do
				if e.id == "switch_model" and e.title == "切换模型" then
					saw_zh_model = true
				end
			end
			h.assert_true(saw_zh_model, "palette must render Chinese titles in zh mode")

			-- 实时切换回英文后无需重建对象即刻生效
			ui:toggle_lang("en")
			h.assert_eq("en", i18n.get_lang())
			h.assert_contains("Thinking", status.winbar(sess, 1))
			local joined_en = table.concat(vim.api.nvim_buf_get_lines(ui.chat_buf, 0, -1, false), "\n")
			h.assert_contains("You", joined_en)
			h.assert_contains("Generating response", joined_en)
			local entries_en = ui:build_palette_entries()
			local saw_en_model = false
			for _, e in ipairs(entries_en) do
				if e.id == "switch_model" and e.title == "Switch Model" then
					saw_en_model = true
				end
			end
			h.assert_true(saw_en_model, "palette must switch back to English immediately")

			ui:close()
			config.setup({})
		end,
	},
	{
		"config_validation_rejects_invalid_status_position",
		function()
			local ok = pcall(config.setup, { ui = { status_position = "middle" } })
			h.assert_true(not ok, "invalid status_position must fail fast")
			config.setup({})
		end,
	},
})
