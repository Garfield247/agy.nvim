-- Neovim 用户命令入口（纯延迟注册命令，启动期零子进程开销）
if vim.g.loaded_agy == 1 then
	return
end
vim.g.loaded_agy = 1

local cmd = vim.api.nvim_create_user_command

cmd("AgyToggle", function(opts)
	local arg = vim.trim(opts.args or "")
	require("agy").toggle(arg ~= "" and arg or nil)
end, {
	nargs = "?",
	complete = function()
		return { "float", "split" }
	end,
	desc = "切换显示/隐藏 AGY 对话面板（可选 float/split）",
})

cmd("AgyLayout", function(opts)
	local arg = vim.trim(opts.args or "")
	require("agy").toggle_layout(arg ~= "" and arg or nil)
end, {
	nargs = "?",
	complete = function()
		return { "float", "split" }
	end,
	desc = "在浮窗 (float) 与侧边分屏 (split) 布局间切换",
})

cmd("AgyStatusPos", function(opts)
	local arg = vim.trim(opts.args or "")
	require("agy").toggle_status_position(arg ~= "" and arg or nil)
end, {
	nargs = "?",
	complete = function()
		return { "top", "bottom" }
	end,
	desc = "切换面板状态栏位置（top 顶部 / bottom 底部）",
})

cmd("AgyLang", function(opts)
	local arg = vim.trim(opts.args or "")
	require("agy").set_lang(arg ~= "" and arg or nil)
end, {
	nargs = "?",
	complete = function()
		return { "en", "zh" }
	end,
	desc = "切换 AGY 界面语言（en 英文 / zh 简体中文）",
})

cmd("AgyOpen", function(opts)
	local arg = vim.trim(opts.args or "")
	require("agy").open(arg ~= "" and arg or nil)
end, {
	nargs = "?",
	complete = function()
		return { "float", "split" }
	end,
	desc = "打开并聚焦 AGY 对话面板",
})

cmd("AgyClose", function()
	require("agy").close()
end, { desc = "关闭 AGY 对话面板" })

cmd("AgySend", function(opts)
	require("agy").send({
		range = opts.range,
		line1 = opts.line1,
		line2 = opts.line2,
		text = opts.args,
	})
end, {
	range = true,
	nargs = "*",
	desc = "发送当前文件或选区上下文到 AGY",
})

cmd("AgyDiag", function(opts)
	require("agy").send_diagnostics({
		line_only = opts.bang,
		text = opts.args,
	})
end, {
	bang = true,
	nargs = "*",
	desc = "发送当前 Buffer（加 ! 仅当前行）LSP 诊断到 AGY",
})

cmd("AgySessions", function()
	require("agy").sessions("load")
end, { desc = "选择并加载 AGY 历史会话" })

cmd("AgyNew", function()
	require("agy").new_session()
end, { desc = "新建 AGY 会话" })

cmd("AgyFork", function()
	require("agy").fork_session()
end, { desc = "基于当前 AGY 会话分叉新会话" })

cmd("AgyModel", function()
	require("agy").switch_model()
end, { desc = "切换 AGY 模型" })

cmd("AgyMode", function()
	require("agy").switch_mode()
end, { desc = "切换 AGY 执行模式 (default/accept-edits/auto/plan)" })

cmd("AgyEffort", function()
	require("agy").switch_effort()
end, { desc = "切换 AGY 思考强度 (thought_level)" })

cmd("AgyUsage", function()
	require("agy").show_usage()
end, { desc = "查看 AGY 5h / 7w 账号配额详情" })

cmd("AgyDiff", function()
	require("agy").diff()
end, { desc = "打开当前会话文件改动的原生并排 Diff 审阅" })

cmd("AgyExport", function(opts)
	local arg = vim.trim(opts.args or "")
	require("agy").export(arg ~= "" and arg or nil)
end, {
	nargs = "?",
	complete = "file",
	desc = "导出当前 AGY 对话为 Markdown 文档（可选输出路径）",
})

cmd("AgyRestart", function()
	require("agy").restart()
end, { desc = "重启 agy acp 后台子进程并新建会话" })

cmd("AgyCancel", function()
	require("agy").cancel()
end, { desc = "中断当前 AGY 执行轮次" })

cmd("AgyLog", function()
	require("agy").show_log()
end, { desc = "查看 agy acp 进程 stderr 诊断日志" })
