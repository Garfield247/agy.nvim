-- 插件全局配置契约与默认值校验
local M = {}

---@class AgyFloatConfig
---@field width number 浮窗宽度（<1 为屏宽比例，>=1 为绝对列数）
---@field height number 浮窗总高度（<1 为屏高比例，>=1 为绝对行数）
---@field border "rounded"|"single"|"double"|"solid"|"none"

---@class AgyUiConfig
---@field layout "split"|"float" 面板布局形式（右侧/左侧分屏 或 居中浮窗）
---@field status_position "top"|"bottom" 面板状态栏位置（顶部或底部）
---@field position "right"|"left" split 布局下的停靠方向
---@field width number split 布局宽度（小数表示占屏比，>=1 表示绝对列宽）
---@field float AgyFloatConfig float 布局几何与边框配置
---@field input_min_height integer 输入框最小高度（行数）
---@field input_max_height integer 输入框最大高度（行数）
---@field show_thoughts boolean 是否展示模型思考过程
---@field collapse_thoughts boolean 是否默认折叠模型思考过程（可通过 zt 随时切换）
---@field auto_warmup boolean 打开面板时是否后台静默预热会话与模型列表
---@field startup_session "new"|"pick"|"resume_latest" 初次打开面板时的会话初始化策略（new 自动新建 / pick 弹窗选择新建或历史 / resume_latest 自动恢复当前目录最近历史）
---@field notify_on_background_done boolean 面板关闭且后台任务结束时是否弹出完成通知
---@field submit_on_enter_insert boolean Insert 模式下按 <CR> 是否直接发送（false 时按 <C-s> 或 Normal <CR> 发送）
---@field flush_interval_ms integer 流式渲染节流间隔（毫秒）
---@field close_if_last_window boolean|"quit"|"enew" 当其它普通窗口全部关闭、仅剩 AGY 窗口时的自动处理策略（false 禁用 / true|"quit" 退出当前 Tab 或 Neovim / "enew" 退回空白缓冲区）

---@class AgyUsageConfig
---@field auto_refresh boolean 是否在打开面板与每轮对话结束后按冷却时间异步刷新 5h/7w 配额
---@field ttl_sec integer 配额缓存冷却时间（秒）

---@class AgyHistoryConfig
---@field persist boolean 是否将输入历史持久化到 stdpath("state")/agy/history.json
---@field max_items integer 最多保留的历史 Prompt 条数

---@class AgyPreferencesDefaults
---@field model string|nil 期望默认模型 ID（未持久化时作初始兜底）
---@field thought_level string|nil 期望默认思考强度
---@field mode string|nil 期望默认执行模式

---@class AgyPreferencesConfig
---@field persist boolean 是否记住用户上次切换的 model / thought_level / mode / layout
---@field defaults AgyPreferencesDefaults

---@class AgyKeymapConfig
---@field send string 输入窗发送键（Normal 模式）
---@field send_insert string 输入窗发送键（Insert 模式）
---@field cancel string 中断当前轮次键
---@field close string 关闭面板键
---@field switch_pane string 在对话窗与输入窗间切换焦点键
---@field toggle_layout string 在分屏与浮窗布局间实时切换键
---@field toggle_thoughts string 展开/折叠思考过程键
---@field attach_file string 附加当前工作区文件/Buffer 上下文键
---@field clear_attachments string 清空已暂存上下文附件键
---@field switch_model string 切换模型键
---@field switch_mode string 切换模式键
---@field switch_effort string 切换思考强度键
---@field sessions string 切换历史会话键
---@field fork string 分叉当前会话键
---@field new_session string 新建会话键
---@field answer_question string 唤起当前挂起的 ask_question 交互浮窗键
---@field copy_code string 对话窗复制光标所在/最近代码块键
---@field inspect_tool string 对话窗查看 Tool 调用完整输入输出与 Diff 浮窗键
---@field jump_file string 对话窗跳转到光标下文件或工具改动位置键
---@field diff_preview string 对话窗打开工具改动原生并排 Diff 键
---@field apply_code string 对话窗将代码块应用写回上次源码窗口键
---@field edit_last_prompt string 对话窗还原上一条提问到输入框重编辑键
---@field usage string 查看 5h/7w 配额详情浮窗键
---@field help string 打开面板快捷键检索浮窗键

---@class AgyConfig
---@field cmd string agy 可执行文件名称或绝对路径
---@field args string[] 启动 ACP 服务的命令行参数
---@field env table<string, string>|nil 透传给子进程的环境变量
---@field lang "en"|"zh"|string 界面语言（支持 "en" 与 "zh"）
---@field stderr_max_lines integer 内存中保留的 stderr 诊断日志最大行数
---@field auto_checktime boolean fs/write_text_file 落盘后是否自动刷新已打开干净 Buffer
---@field usage AgyUsageConfig
---@field history AgyHistoryConfig
---@field preferences AgyPreferencesConfig
---@field ui AgyUiConfig
---@field keymaps AgyKeymapConfig
---@field prompts table<string, { description?: string, prompt: string }> 自定义斜杠提示词模板（输入 /name 自动补全并在提交时展开）

---@type AgyConfig
M.defaults = {
	cmd = "agy",
	args = { "acp", "--process-per-session" },
	env = nil,
	lang = "en",
	stderr_max_lines = 500,
	auto_checktime = true,
	usage = {
		auto_refresh = true,
		ttl_sec = 120,
	},
	history = {
		persist = true,
		max_items = 100,
	},
	preferences = {
		persist = true,
		defaults = {
			model = nil,
			thought_level = nil,
			mode = nil,
		},
	},
	ui = {
		layout = "split",
		status_position = "top",
		position = "right",
		width = 0.42,
		float = {
			width = 0.82,
			height = 0.82,
			border = "rounded",
		},
		input_min_height = 3,
		input_max_height = 10,
		show_thoughts = true,
		collapse_thoughts = false,
		auto_warmup = true,
		startup_session = "new",
		notify_on_background_done = true,
		submit_on_enter_insert = false,
		flush_interval_ms = 16,
		close_if_last_window = false,
	},
	keymaps = {
		send = "<CR>",
		send_insert = "<C-s>",
		cancel = "<C-c>",
		close = "q",
		switch_pane = "<Tab>",
		toggle_layout = "gl",
		toggle_thoughts = "zt",
		attach_file = "<C-g>",
		clear_attachments = "gx",
		switch_model = "gm",
		switch_mode = "gM",
		switch_effort = "gt",
		sessions = "gs",
		fork = "gf",
		new_session = "gn",
		answer_question = "ga",
		copy_code = "gy",
		inspect_tool = "K",
		jump_file = "gd",
		diff_preview = "gD",
		apply_code = "gp",
		edit_last_prompt = "gr",
		usage = "gu",
		help = "?",
	},
	prompts = {
		review = {
			description = "Review current code/diff for bugs & edge cases",
			prompt = "Please review the attached code or changes thoroughly for correctness, edge cases, race conditions, security risks, and maintainability.",
		},
		tests = {
			description = "Write unit & falsification tests for current code",
			prompt = "Please write comprehensive unit tests (including failure/falsification cases) for the attached code.",
		},
		explain = {
			description = "Explain architecture and control flow of current code",
			prompt = "Please explain how the attached code works concisely, focusing on architecture, state transitions, and subtle edge cases.",
		},
	},
}

---@type AgyConfig
local current = vim.deepcopy(M.defaults)

---@param cfg AgyConfig
local function validate(cfg)
	assert(type(cfg.cmd) == "string" and cfg.cmd ~= "", "agy.config: `cmd` must be a non-empty string")
	assert(type(cfg.args) == "table", "agy.config: `args` must be a string list")
	assert(
		type(cfg.stderr_max_lines) == "number" and cfg.stderr_max_lines >= 10,
		"agy.config: `stderr_max_lines` must be >= 10"
	)
	assert(
		cfg.ui.layout == "split" or cfg.ui.layout == "float",
		"agy.config: `ui.layout` must be 'split' or 'float'"
	)
	assert(
		cfg.ui.status_position == "top" or cfg.ui.status_position == "bottom",
		"agy.config: `ui.status_position` must be 'top' or 'bottom'"
	)
	assert(
		cfg.ui.position == "right" or cfg.ui.position == "left",
		"agy.config: `ui.position` must be 'right' or 'left'"
	)
	assert(type(cfg.ui.width) == "number" and cfg.ui.width > 0, "agy.config: `ui.width` must be > 0")
	assert(type(cfg.ui.float.width) == "number" and cfg.ui.float.width > 0, "agy.config: `ui.float.width` must be > 0")
	assert(type(cfg.ui.float.height) == "number" and cfg.ui.float.height > 0, "agy.config: `ui.float.height` must be > 0")
	assert(
		type(cfg.ui.input_min_height) == "number" and cfg.ui.input_min_height >= 2,
		"agy.config: `ui.input_min_height` must be >= 2"
	)
	assert(
		type(cfg.ui.input_max_height) == "number" and cfg.ui.input_max_height >= cfg.ui.input_min_height,
		"agy.config: `ui.input_max_height` must be >= `ui.input_min_height`"
	)
	assert(
		cfg.ui.flush_interval_ms and type(cfg.ui.flush_interval_ms) == "number" and cfg.ui.flush_interval_ms >= 0,
		"agy.config: `ui.flush_interval_ms` must be >= 0"
	)
	local auto_close = cfg.ui.close_if_last_window
	assert(
		auto_close == false or auto_close == true or auto_close == "quit" or auto_close == "enew",
		"agy.config: `ui.close_if_last_window` must be false, true, 'quit', or 'enew'"
	)
	local startup = cfg.ui.startup_session
	assert(
		startup == "new" or startup == "pick" or startup == "resume_latest",
		"agy.config: `ui.startup_session` must be 'new', 'pick', or 'resume_latest'"
	)
	assert(
		type(cfg.usage.ttl_sec) == "number" and cfg.usage.ttl_sec >= 0,
		"agy.config: `usage.ttl_sec` must be >= 0"
	)
	assert(
		type(cfg.history.max_items) == "number" and cfg.history.max_items >= 1,
		"agy.config: `history.max_items` must be >= 1"
	)
	assert(type(cfg.prompts) == "table", "agy.config: `prompts` must be a table")
end

---@param user_opts table|nil
---@return AgyConfig
function M.setup(user_opts)
	local merged = vim.tbl_deep_extend("force", vim.deepcopy(M.defaults), user_opts or {})
	validate(merged)
	current = merged
	return current
end

---@return AgyConfig
function M.get()
	return current
end

return M
