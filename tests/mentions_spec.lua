local h = require("helpers")
local chat_mod = require("agy.ui.chat")
local config = require("agy.config")
local mentions = require("agy.mentions")
local session_mod = require("agy.session")

h.run_suite("mentions_spec", {
	{
		"slash_local_routing_and_server_merge",
		function()
			h.assert_eq("switch_model", mentions.match_local_command("/model").action)
			h.assert_eq("new_session", mentions.match_local_command("  /clear  ").action)
			h.assert_eq("show_usage", mentions.match_local_command("/usage").action)
			h.assert_eq("restart", mentions.match_local_command("/restart").action)
			-- 故障证伪用例：服务端技能/指令如 /plan 或带参数的 /code-review 绝不能被本地拦截
			h.assert_eq(nil, mentions.match_local_command("/plan"))
			h.assert_eq(nil, mentions.match_local_command("/code-review src/main.go"))

			local items = mentions.complete_slash("/cr", {
				{ name = "code-review", description = "Review code" },
				{ name = "compact", description = "Compact chat" },
			})
			local has_code_review = false
			for _, it in ipairs(items) do
				if it.abbr == "/code-review" then
					has_code_review = true
				end
			end
			h.assert_true(has_code_review, "fuzzy /cr should match /code-review")
		end,
	},
	{
		"at_fuzzy_completion_and_resolution_of_files_buffer_diag_rules",
		function()
			mentions.clear_cache()
			local dir = vim.fn.tempname()
			vim.fn.mkdir(dir .. "/src", "p")
			local file_path = dir .. "/src/demo.lua"
			local f = assert(io.open(file_path, "wb"))
			f:write("local x = 1\nlocal y = 2\nlocal z = 3\nreturn x + y + z\n")
			f:close()
			local rule_path = dir .. "/AGENTS.md"
			local rf = assert(io.open(rule_path, "wb"))
			rf:write("# Project Rules\n")
			rf:close()

			-- 测试 @ 补全能找到相对路径文件、目录与 rules
			local at_items = mentions.complete_at("@dm", dir)
			local found_demo = false
			for _, it in ipairs(at_items) do
				if it.abbr == "@src/demo.lua" then
					found_demo = true
				end
			end
			h.assert_true(found_demo, "fuzzy @dm should match @src/demo.lua")

			local rule_items = mentions.complete_at("@rules:", dir)
			h.assert_true(#rule_items >= 1 and rule_items[1].abbr == "@rules:AGENTS.md", "should discover AGENTS.md")

			-- 准备带诊断的源码 Buffer
			local src_buf = vim.api.nvim_create_buf(false, true)
			vim.bo[src_buf].filetype = "python"
			vim.api.nvim_buf_set_lines(src_buf, 0, -1, false, { "def f():", "    return bad_var" })
			local ns = vim.api.nvim_create_namespace("agy_mentions_diag")
			vim.diagnostic.set(ns, src_buf, {
				{ lnum = 1, col = 11, severity = vim.diagnostic.severity.ERROR, message = "undefined name" },
			})

			-- 测试组合解析：文件行区间 + 目录 + rules + diagnostics + 邮箱忽略 + 未知引用不报错
			local prompt_txt = "Check @src/demo.lua#L2-L3, @src/, @rules:AGENTS.md, @diagnostics, mail a@b.com and @unknown_sym"
			local blocks, tags = mentions.resolve_mentions(prompt_txt, { cwd = dir, prev_buf = src_buf })

			h.assert_true(#blocks >= 5, "expected file, dir, rule, and 2 diagnostic blocks")
			h.assert_eq("resource", blocks[1].type)
			h.assert_eq("local y = 2\nlocal z = 3", blocks[1].resource.text)
			h.assert_contains("#L2-L3", blocks[1].resource.uri)
			h.assert_contains("Referenced directory", blocks[2].text)
			h.assert_contains("# Project Rules", blocks[3].resource.text)
			h.assert_contains("undefined name", blocks[4].text)
			h.assert_true(vim.tbl_contains(tags, "@src/demo.lua#L2-L3"))

			vim.diagnostic.reset(ns, src_buf)
			vim.api.nvim_buf_delete(src_buf, { force = true })
			vim.fn.delete(dir, "rf")
		end,
	},
	{
		"chat_submit_intercepts_local_slash_and_resolves_at_mentions",
		function()
			config.setup({ ui = { auto_warmup = false }, usage = { auto_refresh = false }, history = { persist = false } })
			local sess = session_mod.new({ cwd = "/Users/garfield/Documents/code/agy.nvim" })
			local prompted_payload = nil
			sess.prompt = function(_, blocks, display_text)
				prompted_payload = { blocks = blocks, display = display_text }
			end

			local model_triggered = false
			local ui = chat_mod.new(sess, {
				switch_model = function()
					model_triggered = true
				end,
			})
			ui:open(true)

			-- 1. 输入 /model 应触发本地切换器，不发给大模型
			vim.api.nvim_buf_set_lines(ui.input_buf, 0, -1, false, { "/model" })
			ui:submit_input()
			h.assert_true(model_triggered, "/model must invoke local switch_model handler")
			h.assert_eq(nil, prompted_payload)

			-- 2. 输入 @lua/agy/config.lua 应自动解析出 resource 块并随 prompt 提交
			vim.api.nvim_buf_set_lines(ui.input_buf, 0, -1, false, { "Review @lua/agy/config.lua#L1-L5 please" })
			ui:submit_input()
			h.assert_true(prompted_payload ~= nil, "prompt should be dispatched")
			h.assert_eq(2, #prompted_payload.blocks)
			h.assert_eq("text", prompted_payload.blocks[1].type)
			h.assert_eq("resource", prompted_payload.blocks[2].type)
			h.assert_contains("local M = {}", prompted_payload.blocks[2].resource.text)

			ui:close()
			config.setup({})
		end,
	},
	{
		"ac_popup_fuzzy_update_dir_drilldown_and_local_command_instant_exec",
		function()
			config.setup({ ui = { layout = "float", auto_warmup = false }, usage = { auto_refresh = false }, history = { persist = false } })
			local sess = session_mod.new({ cwd = "/Users/garfield/Documents/code/agy.nvim" })
			sess.available_commands = {
				{ name = "code-review", description = "Review code" },
			}

			local model_called = false
			local ui = chat_mod.new(sess, {
				switch_model = function()
					model_called = true
				end,
			})
			ui:open(true, "float")

			-- 模拟在 input_win 中处于 Insert 模式并输入 @chat（模糊匹配 lua/agy/ui/chat.lua）
			vim.api.nvim_set_current_win(ui.input_win)
			vim.api.nvim_buf_set_lines(ui.input_buf, 0, -1, false, { "Check @ui/ch" })
			vim.api.nvim_win_set_cursor(ui.input_win, { 1, #"Check @ui/ch" })

			-- 无头模式下直接调用核心刷新与接受逻辑（模拟 TextChangedI 在 Insert 态下的状态）
			local orig_mode = vim.fn.mode
			vim.fn.mode = function()
				return "i"
			end
			ui:_update_ac_popup()
			h.wait_until(function()
				return ui.ac_popup:is_open()
			end, 2000)
			h.assert_true(ui.ac_popup:is_open(), "ac_popup must open for fuzzy @ui/ch")
			local first = ui.ac_popup:current_item()
			h.assert_true(first ~= nil and first.abbr:find("chat.lua", 1, true) ~= nil, "fuzzy @ui/ch must rank chat.lua first")

			-- 测试导航移动
			ui.ac_popup:move(1)
			ui.ac_popup:move(-1)
			h.assert_eq(1, ui.ac_popup.selected)

			-- 测试选中目录 @lua/agy/ 后自动续开下级列表
			vim.api.nvim_buf_set_lines(ui.input_buf, 0, -1, false, { "@lua/agy" })
			vim.api.nvim_win_set_cursor(ui.input_win, { 1, #"@lua/agy" })
			ui:_update_ac_popup()
			local dir_item_idx = nil
			for idx, it in ipairs(ui.ac_popup.items) do
				if it.abbr == "@lua/agy/" then
					dir_item_idx = idx
					break
				end
			end
			h.assert_true(dir_item_idx ~= nil, "@lua/agy/ dir item must appear")
			ui.ac_popup.selected = dir_item_idx
			ui:_accept_ac_item()
			h.assert_eq("@lua/agy/", vim.api.nvim_buf_get_lines(ui.input_buf, 0, 1, false)[1])
			h.assert_true(ui.ac_popup:is_open(), "ac_popup must stay open for directory drilldown")

			-- 测试选中本地指令 /model 直接执行而不停留
			vim.api.nvim_buf_set_lines(ui.input_buf, 0, -1, false, { "/mod" })
			vim.api.nvim_win_set_cursor(ui.input_win, { 1, #"/mod" })
			ui:_update_ac_popup()
			h.assert_true(ui.ac_popup:is_open())
			local model_idx = nil
			for idx, it in ipairs(ui.ac_popup.items) do
				if it.abbr == "/model" then
					model_idx = idx
					break
				end
			end
			h.assert_true(model_idx ~= nil, "/model must appear in slash popup")
			ui.ac_popup.selected = model_idx
			ui:_accept_ac_item()
			h.assert_true(model_called, "selecting local /model must trigger handler immediately")
			h.assert_true(not ui.ac_popup:is_open(), "ac_popup must close after local action")

			vim.fn.mode = orig_mode
			ui:close()
			config.setup({})
		end,
	},
	{
		"async_workspace_scan_populates_cache_without_blocking",
		function()
			mentions.clear_cache()
			local dir = vim.fn.tempname()
			vim.fn.mkdir(dir .. "/pkg", "p")
			local fp = dir .. "/pkg/hello.lua"
			local f = assert(io.open(fp, "wb"))
			f:write("return 1\n")
			f:close()

			local done_files = nil
			mentions.scan_workspace_async(dir, function(files)
				done_files = files
			end)
			h.wait_until(function()
				return done_files ~= nil
			end, 4000)
			h.assert_true(vim.tbl_contains(done_files, "pkg/hello.lua"), "async scan must return pkg/hello.lua")

			-- 单飞竞态回归：先无回调预热触发扫描，紧接着有回调请求必须合并到同一次扫描结果
			mentions.clear_cache()
			local fp2 = dir .. "/pkg/second.lua"
			local f2 = assert(io.open(fp2, "wb"))
			f2:write("return 2\n")
			f2:close()
			local cb_files = nil
			mentions.scan_workspace_async(dir, nil)
			mentions.scan_workspace_async(dir, function(files)
				cb_files = files
			end)
			h.wait_until(function()
				return cb_files ~= nil
			end, 4000)
			h.assert_true(vim.tbl_contains(cb_files, "pkg/second.lua"))

			-- 二进制与 >200KB 大文件安全降级为路径提示（不把原始二进制灌入 resource）
			local bin_path = dir .. "/pkg/bin.dat"
			local bf = assert(io.open(bin_path, "wb"))
			bf:write("\0\1\2\3binary")
			bf:close()
			local big_path = dir .. "/pkg/huge.txt"
			local hf = assert(io.open(big_path, "wb"))
			hf:write(string.rep("A", 210 * 1024))
			hf:close()

			local blocks = mentions.resolve_mentions("@pkg/bin.dat @pkg/huge.txt", { cwd = dir })
			h.assert_eq(2, #blocks)
			h.assert_eq("text", blocks[1].type)
			h.assert_contains("Referenced binary file", blocks[1].text)
			h.assert_eq("text", blocks[2].type)
			h.assert_contains("Referenced large file", blocks[2].text)

			vim.fn.delete(dir, "rf")
		end,
	},
	{
		"git_diff_quickfix_mentions_and_slash_prompt_templates",
		function()
			local git_dir = vim.fn.tempname()
			vim.fn.mkdir(git_dir, "p")
			local r1 = vim.system({ "git", "-C", git_dir, "init" }):wait()
			h.assert_eq(0, r1.code)
			vim.system({ "git", "-C", git_dir, "config", "user.email", "test@example.com" }):wait()
			vim.system({ "git", "-C", git_dir, "config", "user.name", "Tester" }):wait()

			local fpath = git_dir .. "/app.lua"
			local f = assert(io.open(fpath, "wb"))
			f:write("return 1\n")
			f:close()
			vim.system({ "git", "-C", git_dir, "add", "app.lua" }):wait()
			vim.system({ "git", "-C", git_dir, "commit", "-m", "init" }):wait()

			-- 制造未暂存 diff 与 Quickfix 条目
			local f_mod = assert(io.open(fpath, "wb"))
			f_mod:write("return 42\n")
			f_mod:close()
			vim.fn.setqflist({ { filename = fpath, lnum = 1, col = 8, type = "E", text = "qf sample error" } })

			local blocks, tags = mentions.resolve_mentions("@git @diff @quickfix", { cwd = git_dir })
			h.assert_eq(3, #blocks)
			h.assert_eq("@git", tags[1])
			h.assert_contains("Git Status", blocks[1].text)
			h.assert_contains("return 42", blocks[2].text)
			h.assert_contains("qf sample error", blocks[3].text)

			-- 补全包含 @git/@diff/@quickfix 与自定义斜杠模板 /review
			local at_items = mentions.complete_at("@gi", git_dir)
			local saw_git = false
			for _, it in ipairs(at_items) do
				if it.abbr == "@git" then
					saw_git = true
				end
			end
			h.assert_true(saw_git, "complete_at must surface @git")

			local slash_items = mentions.complete_slash("/rev", {}, config.get().prompts)
			h.assert_true(#slash_items >= 1 and slash_items[1].abbr == "/review")
			h.assert_eq("[tpl]", slash_items[1].kind)

			local matched = mentions.match_prompt_template("/review focus on memory", config.get().prompts)
			h.assert_true(matched ~= nil and matched.name == "review")
			h.assert_eq("focus on memory", matched.trailing)

			vim.fn.setqflist({})
			vim.fn.delete(git_dir, "rf")
		end,
	},
})
