-- 中英双语国际化词典（支持 "en" 与 "zh"，默认遵循 config.get().lang）
local config = require("agy.config")

local M = {}

local STRINGS = {
	en = {
		["phase.IDLE"] = "Idle",
		["phase.CONNECTING"] = "Connecting",
		["phase.LOADING"] = "Loading",
		["phase.READY"] = "Ready",
		["phase.RUNNING"] = "Thinking",
		["phase.AWAITING_PERMISSION"] = "Permission?",
		["phase.CLOSING"] = "Closing",
		["phase.DEAD"] = "Disconnected",

		["status.new_session"] = "New Session",
		["status.think_prefix"] = "Think:",
		["status.mode_prefix"] = "Mode:",

		["chat.loading_history"] = "Loading session history...",
		["chat.connecting"] = "Connecting to agy acp...",
		["chat.initializing"] = "Initializing AGY session...",
		["chat.welcome_ready"] = "Ready. Write a prompt below or run `:AgySend` from any code buffer.",
		["chat.welcome_keys_1"] = "  gm Model · gM Mode · gt Thinking · gs Sessions · gf Fork · gn New",
		["chat.welcome_keys_2"] = "  zt Fold Thinking · gy Copy Code · K Tool Detail · gu Usage · ga Answer",
		["chat.welcome_keys_3"] = "  <C-g> Attach File · gx Clear Attach · gl Layout · <Tab> Pane · ? Shortcuts",
		["chat.you"] = "You",
		["chat.thought_collapsed"] = "▸ Thinking (%d line(s) · press `zt` to expand)",
		["chat.thought_expanded"] = "▾ [Thinking]",
		["chat.plan_title"] = "Plan",
		["chat.generating"] = "Generating response...",
		["chat.input_placeholder"] = "Ask Antigravity... (/ cmd · @ file/buffer/rules · <C-s>/<CR> send)",
		["chat.prompt_bar"] = " 󰭹 Prompt (%s/%s send · %s cancel · %s pane · %s layout · %s help) ",
		["chat.attach_clear_hint"] = " [%s] (gx clear)",

		["notify.prompt_empty"] = "[AGY] Prompt is empty.",
		["notify.attach_cleared"] = "[AGY] Cleared staged attachments.",
		["notify.no_code_block"] = "[AGY] No code block found in chat.",
		["notify.copied_code"] = "[AGY] Copied %d line(s) from code block.",
		["notify.no_tools"] = "[AGY] No tool calls in current session.",
		["notify.no_pending_question"] = "[AGY] No pending ask_question in current session.",
		["notify.no_workspace_files"] = "[AGY] No workspace files found to attach.",
		["notify.layout_changed"] = "[AGY] Layout -> %s",
		["notify.status_pos_changed"] = "[AGY] Status position -> %s",
		["notify.lang_changed"] = "[AGY] Language -> %s",
		["notify.bg_finished"] = "[AGY] Background turn finished",
		["notify.session_forked"] = "[AGY] Session forked.",
		["notify.new_session"] = "[AGY] New session started.",
		["notify.restarted"] = "[AGY] ACP runtime restarted.",
		["notify.auto_close_unsaved"] = "[AGY] Unsaved modified buffer(s) exist; save or run `:qa!` to quit.",

		["tool.title"] = " 󰒓 Tool Detail (q/<Esc> close) ",
		["tool.locations"] = "- **Locations**: ",
		["tool.input"] = "Input",
		["tool.output"] = "Output",

		["ac.slash_title"] = " / Commands & Skills (<Tab>/<CR> apply · <C-j>/<C-k> move · <C-e> hide) ",
		["ac.at_title"] = " @ Context & Files (<Tab>/<CR> insert · <C-j>/<C-k> move · <C-e> hide) ",

		["select.empty"] = "  (No matching items)",
		["select.hint_filter"] = "<1-9> Select · <CR> Confirm · / Filter · <Esc>/q Cancel",
		["select.hint_plain"] = "<1-9> Select · <CR> Confirm · <Esc>/q Cancel",
		["select.hint_active_filter"] = "Filter: %s  (r reset · <CR> confirm · <Esc> cancel)",
		["select.filter_prompt"] = "Filter: ",
		["select.attach_title"] = "󰈙 AGY Attach File Context",
		["select.open_buf_tag"] = " (open buffer)",
		["select.tool_title"] = "󰒓 Select Tool Call to Inspect",

		["picker.connecting"] = "Connecting AGY session...",
		["picker.switching"] = "Switching %s -> %s...",
		["picker.loading_sessions"] = "Loading AGY sessions...",
		["picker.no_sessions"] = "[AGY] No saved CLI sessions found.",
		["picker.fork_title"] = "󰘬 AGY Fork Session",
		["picker.load_title"] = "󰋚 AGY Load Session",
		["picker.forking"] = "Forking session: ",
		["picker.loading_session"] = "Loading session: ",
		["picker.startup_title"] = "󰚩 AGY Start Session",
		["picker.new_session_item"] = "✦ + New Session — Start a fresh conversation",
		["picker.new_session_starting"] = "Starting new AGY session...",
		["picker.resuming_latest"] = "Resuming latest session: ",
		["picker.model"] = "Model",
		["picker.mode"] = "Mode",
		["picker.thought_level"] = "Thinking Level",

		["perm.title"] = " 󰒃 Antigravity Permission Request ",
		["perm.action"] = "   Action: ",
		["perm.kind"] = " 󰒓  Kind:   ",
		["perm.footer"] = "  <1-9> Choose · <CR> Confirm · <Esc>/q Cancel",

		["ask.title"] = "Antigravity Question",
		["ask.multi_tag"] = " (Multi)",
		["ask.other_tag"] = "  [*] [Other] ",
		["ask.other_prompt"] = "Other (custom answer): ",
		["ask.need_option"] = "[AGY] Please select at least one option (or press `o` for custom input).",
		["ask.hint_toggle"] = "<1-9>/<Space> Toggle",
		["ask.hint_next"] = "<CR> Next/Submit",
		["ask.hint_choose"] = "<1-9> Choose",
		["ask.hint_confirm"] = "<CR> Confirm",
		["ask.hint_other"] = "o Other",
		["ask.hint_back"] = "<BS> Back",
		["ask.hint_hide"] = "<Esc>/q Hide (ga reopen)",

		["usage.title"] = " 󰄪 Antigravity Quota Usage (5h / 7w) ",
		["usage.fetching"] = "  ⠋ Fetching account quota from `agy usage --json`...",
		["usage.empty"] = "  No quota snapshot yet. Press `r` to refresh.",
		["usage.active_group"] = " (active model group)",
		["usage.limit_5h"] = "5h Limit ",
		["usage.limit_7w"] = "7w Limit ",
		["usage.resets"] = "  resets ",
		["usage.models_prefix"] = "     Models: ",
		["usage.refresh_err"] = "  ⚠ Refresh error: ",
		["usage.refreshing"] = "  ⠋ Refreshing in background... · q/<Esc> Close",
		["usage.updated"] = "  Updated %s · r Force Refresh · q/<Esc> Close",
		["usage.retry"] = "  r Retry · q/<Esc> Close",

		["palette.title"] = " 󰌌 AGY Panel Shortcuts & Actions ",
		["palette.footer"] = " <CR> Run · <C-j>/<C-k> Move · <C-c>/<Esc> Close ",
		["palette.placeholder"] = "󰍉 Type keyword or key to filter (e.g. model / layout / gm)...",
		["palette.empty"] = "  (No matching shortcuts)",

		["palette.switch_model.title"] = "Switch Model",
		["palette.switch_model.desc"] = "Select active AI model",
		["palette.switch_mode.title"] = "Switch Mode",
		["palette.switch_mode.desc"] = "Select execution mode (default/accept-edits/auto/plan)",
		["palette.switch_effort.title"] = "Switch Thinking Level",
		["palette.switch_effort.desc"] = "Select reasoning effort (thought_level)",
		["palette.sessions.title"] = "Load History Session",
		["palette.sessions.desc"] = "Browse and load saved CLI sessions",
		["palette.fork.title"] = "Fork Session",
		["palette.fork.desc"] = "Fork current session into a new thread",
		["palette.new_session.title"] = "New Session",
		["palette.new_session.desc"] = "Start a fresh AGY session",
		["palette.show_usage.title"] = "Quota Usage (5h/7w)",
		["palette.show_usage.desc"] = "Inspect 5h & 7w account quota limits",
		["palette.toggle_layout.title"] = "Toggle Float / Split",
		["palette.toggle_layout.desc"] = "Switch between floating and split layout",
		["palette.toggle_status_pos.title"] = "Toggle Status Top / Bottom",
		["palette.toggle_status_pos.desc"] = "Move status bar between top and bottom",
		["palette.toggle_lang.title"] = "Switch Language (EN / 中文)",
		["palette.toggle_lang.desc"] = "Toggle UI language between English and Chinese",
		["palette.toggle_thoughts.title"] = "Toggle Thinking Fold",
		["palette.toggle_thoughts.desc"] = "Expand or collapse thinking blocks",
		["palette.attach_file.title"] = "Attach File Context",
		["palette.attach_file.desc"] = "Attach open buffer or workspace file",
		["palette.clear_attachments.title"] = "Clear Attachments",
		["palette.clear_attachments.desc"] = "Clear staged context attachments",
		["palette.copy_code.title"] = "Copy Code Block",
		["palette.copy_code.desc"] = "Copy code block under cursor or latest",
		["palette.inspect_tool.title"] = "Inspect Tool Detail",
		["palette.inspect_tool.desc"] = "View full tool input, output and diff",
		["palette.answer_question.title"] = "Answer Pending Question",
		["palette.answer_question.desc"] = "Reopen pending ask_question dialog",
		["palette.switch_pane.title"] = "Switch Pane Focus",
		["palette.switch_pane.desc"] = "Toggle focus between chat and prompt panes",
		["palette.focus_input.title"] = "Focus Prompt & Insert",
		["palette.focus_input.desc"] = "Jump to prompt window and enter Insert mode",
		["palette.submit_input.title"] = "Submit Prompt",
		["palette.submit_input.desc"] = "Send prompt and staged attachments",
		["palette.cancel.title"] = "Cancel Active Turn",
		["palette.cancel.desc"] = "Interrupt running turn and close pending dialogs",
		["palette.restart.title"] = "Restart ACP Process",
		["palette.restart.desc"] = "Restart agy acp subprocess and start fresh session",
		["palette.show_log.title"] = "View ACP Logs",
		["palette.show_log.desc"] = "Inspect agy acp stderr diagnostic logs",
		["palette.close.title"] = "Close Panel",
		["palette.close.desc"] = "Close AGY panel and restore previous window",
	},
	zh = {
		["phase.IDLE"] = "空闲",
		["phase.CONNECTING"] = "连接中",
		["phase.LOADING"] = "加载中",
		["phase.READY"] = "就绪",
		["phase.RUNNING"] = "思考中",
		["phase.AWAITING_PERMISSION"] = "待授权",
		["phase.CLOSING"] = "关闭中",
		["phase.DEAD"] = "已断开",

		["status.new_session"] = "新会话",
		["status.think_prefix"] = "思考:",
		["status.mode_prefix"] = "模式:",

		["chat.loading_history"] = "正在加载历史会话...",
		["chat.connecting"] = "正在连接 agy acp...",
		["chat.initializing"] = "正在初始化 AGY 会话...",
		["chat.welcome_ready"] = "已就绪。请在下方输入提问，或在任意代码窗口运行 `:AgySend`。",
		["chat.welcome_keys_1"] = "  gm 模型 · gM 模式 · gt 思考深度 · gs 历史会话 · gf 分叉 · gn 新建",
		["chat.welcome_keys_2"] = "  zt 折叠思考 · gy 复制代码 · K 工具详情 · gu 额度 · ga 问答",
		["chat.welcome_keys_3"] = "  <C-g> 附加文件 · gx 清空附件 · gl 布局 · <Tab> 切窗 · ? 快捷键面板",
		["chat.you"] = "你",
		["chat.thought_collapsed"] = "▸ 思考过程（共 %d 行 · 按 `zt` 展开）",
		["chat.thought_expanded"] = "▾ [思考过程]",
		["chat.plan_title"] = "任务计划",
		["chat.generating"] = "正在生成回复...",
		["chat.input_placeholder"] = "向 Antigravity 提问... (/ 指令 · @ 文件/缓冲/规则 · <C-s>/<CR> 发送)",
		["chat.prompt_bar"] = " 󰭹 输入框 (%s/%s 发送 · %s 中断 · %s 切窗 · %s 布局 · %s 快捷键) ",
		["chat.attach_clear_hint"] = " [%s] (gx 清空)",

		["notify.prompt_empty"] = "[AGY] 输入内容为空。",
		["notify.attach_cleared"] = "[AGY] 已清空暂存附件。",
		["notify.no_code_block"] = "[AGY] 当前对话中未找到代码块。",
		["notify.copied_code"] = "[AGY] 已复制 %d 行代码块。",
		["notify.no_tools"] = "[AGY] 当前会话暂无工具调用记录。",
		["notify.no_pending_question"] = "[AGY] 当前没有挂起的提问弹窗。",
		["notify.no_workspace_files"] = "[AGY] 当前工作区未找到可附加文件。",
		["notify.layout_changed"] = "[AGY] 布局已切换 -> %s",
		["notify.status_pos_changed"] = "[AGY] 状态栏位置 -> %s",
		["notify.lang_changed"] = "[AGY] 界面语言 -> %s",
		["notify.bg_finished"] = "[AGY] 后台任务已完成",
		["notify.session_forked"] = "[AGY] 已分叉出新会话。",
		["notify.new_session"] = "[AGY] 已开启新会话。",
		["notify.restarted"] = "[AGY] agy acp 后台进程已重启。",
		["notify.auto_close_unsaved"] = "[AGY] 存在未保存的修改缓冲区，已取消自动退出；请先保存或执行 `:qa!`。",

		["tool.title"] = " 󰒓 工具调用详情 (q/<Esc> 关闭) ",
		["tool.locations"] = "- **关联文件**: ",
		["tool.input"] = "输入参数",
		["tool.output"] = "输出结果",

		["ac.slash_title"] = " / 指令与技能 (<Tab>/<CR> 应用 · <C-j>/<C-k> 选择 · <C-e> 收起) ",
		["ac.at_title"] = " @ 文件与上下文 (<Tab>/<CR> 插入 · <C-j>/<C-k> 选择 · <C-e> 收起) ",

		["select.empty"] = "  (无匹配项)",
		["select.hint_filter"] = "<1-9> 直选 · <CR> 确认 · / 过滤 · <Esc>/q 取消",
		["select.hint_plain"] = "<1-9> 直选 · <CR> 确认 · <Esc>/q 取消",
		["select.hint_active_filter"] = "过滤: %s  (r 重置 · <CR> 确认 · <Esc> 取消)",
		["select.filter_prompt"] = "过滤关键词: ",
		["select.attach_title"] = "󰈙 AGY 附加文件上下文",
		["select.open_buf_tag"] = " (已打开缓冲区)",
		["select.tool_title"] = "󰒓 选择要查看的工具调用",

		["picker.connecting"] = "正在连接 AGY 会话...",
		["picker.switching"] = "正在切换 %s -> %s...",
		["picker.loading_sessions"] = "正在加载历史会话...",
		["picker.no_sessions"] = "[AGY] 暂无已保存的 CLI 历史会话。",
		["picker.fork_title"] = "󰘬 AGY 分叉会话",
		["picker.load_title"] = "󰋚 AGY 加载历史会话",
		["picker.forking"] = "正在分叉会话: ",
		["picker.loading_session"] = "正在加载会话: ",
		["picker.startup_title"] = "󰚩 选择 AGY 会话",
		["picker.new_session_item"] = "✦ + 新建会话 — 开启全新 AGY 对话",
		["picker.new_session_starting"] = "正在开启新 AGY 会话...",
		["picker.resuming_latest"] = "正在恢复最近会话: ",
		["picker.model"] = "模型",
		["picker.mode"] = "执行模式",
		["picker.thought_level"] = "思考强度",

		["perm.title"] = " 󰒃 Antigravity 权限审批 ",
		["perm.action"] = "   操作: ",
		["perm.kind"] = " 󰒓  类型: ",
		["perm.footer"] = "  <1-9> 选择 · <CR> 确认 · <Esc>/q 取消",

		["ask.title"] = "Antigravity 提问向导",
		["ask.multi_tag"] = " (多选)",
		["ask.other_tag"] = "  [*] [自定义] ",
		["ask.other_prompt"] = "自定义回答: ",
		["ask.need_option"] = "[AGY] 请至少选择一项（或按 `o` 输入自定义内容）。",
		["ask.hint_toggle"] = "<1-9>/<Space> 勾选",
		["ask.hint_next"] = "<CR> 下一题/提交",
		["ask.hint_choose"] = "<1-9> 单选",
		["ask.hint_confirm"] = "<CR> 确认",
		["ask.hint_other"] = "o 自定义",
		["ask.hint_back"] = "<BS> 上一题",
		["ask.hint_hide"] = "<Esc>/q 暂隐 (ga 重开)",

		["usage.title"] = " 󰄪 Antigravity 额度余量 (5h / 7w) ",
		["usage.fetching"] = "  ⠋ 正在执行 `agy usage --json` 查询配额...",
		["usage.empty"] = "  暂无配额快照，按 `r` 刷新。",
		["usage.active_group"] = " (当前模型分组)",
		["usage.limit_5h"] = "5小时额度",
		["usage.limit_7w"] = "7天额度  ",
		["usage.resets"] = "  重置 ",
		["usage.models_prefix"] = "     包含模型: ",
		["usage.refresh_err"] = "  ⚠ 刷新失败: ",
		["usage.refreshing"] = "  ⠋ 后台刷新中... · q/<Esc> 关闭",
		["usage.updated"] = "  更新于 %s · r 强制刷新 · q/<Esc> 关闭",
		["usage.retry"] = "  r 重试 · q/<Esc> 关闭",

		["palette.title"] = " 󰌌 AGY 面板快捷键与指令 ",
		["palette.footer"] = " <CR> 执行 · <C-j>/<C-k> 移动 · <C-c>/<Esc> 关闭 ",
		["palette.placeholder"] = "󰍉 输入中英文关键词或快捷键检索 (如 模型 / 浮窗 / gm)...",
		["palette.empty"] = "  (无匹配快捷键)",

		["palette.switch_model.title"] = "切换模型",
		["palette.switch_model.desc"] = "选择当前使用的 AI 模型",
		["palette.switch_mode.title"] = "切换执行模式",
		["palette.switch_mode.desc"] = "切换默认/自动改文件/沙箱/计划模式",
		["palette.switch_effort.title"] = "切换思考深度",
		["palette.switch_effort.desc"] = "调节模型推理思考挡位 (thought_level)",
		["palette.sessions.title"] = "加载历史会话",
		["palette.sessions.desc"] = "浏览并恢复本地保存的 CLI 历史会话",
		["palette.fork.title"] = "分叉当前会话",
		["palette.fork.desc"] = "从当前会话克隆分叉出全新独立线程",
		["palette.new_session.title"] = "新建会话",
		["palette.new_session.desc"] = "清空当前对话并开启全新 AGY 会话",
		["palette.show_usage.title"] = "查看额度余量 (5h/7w)",
		["palette.show_usage.desc"] = "展示当前账户 5 小时与 7 天配额进度条",
		["palette.toggle_layout.title"] = "切换浮窗 / 分屏布局",
		["palette.toggle_layout.desc"] = "在居中双浮窗与侧边分屏之间原地切换",
		["palette.toggle_status_pos.title"] = "切换状态栏位置 (顶部/底部)",
		["palette.toggle_status_pos.desc"] = "将面板状态栏在顶部与底部之间切换",
		["palette.toggle_lang.title"] = "切换界面语言 (中文 / EN)",
		["palette.toggle_lang.desc"] = "在简体中文与英文界面之间即时切换",
		["palette.toggle_thoughts.title"] = "折叠 / 展开思考过程",
		["palette.toggle_thoughts.desc"] = "切换是否折叠模型思考推理文本块",
		["palette.attach_file.title"] = "附加文件上下文",
		["palette.attach_file.desc"] = "从已打开缓冲区或工作区选择文件附加",
		["palette.clear_attachments.title"] = "清空暂存附件",
		["palette.clear_attachments.desc"] = "清除待发送的上下文附件标签",
		["palette.copy_code.title"] = "复制代码块",
		["palette.copy_code.desc"] = "复制光标所在或最近一条 Markdown 代码块",
		["palette.inspect_tool.title"] = "查看工具调用详情",
		["palette.inspect_tool.desc"] = "查看 Tool 调用完整入参、输出与 Diff",
		["palette.answer_question.title"] = "回答挂起提问",
		["palette.answer_question.desc"] = "重新打开尚未回答的 ask_question 浮窗",
		["palette.switch_pane.title"] = "切换面板焦点",
		["palette.switch_pane.desc"] = "在对话展示窗与 Prompt 输入窗间互跳",
		["palette.focus_input.title"] = "跳至输入框并编辑",
		["palette.focus_input.desc"] = "聚焦输入框并立即进入插入模式",
		["palette.submit_input.title"] = "发送提问",
		["palette.submit_input.desc"] = "提交当前输入框内容与附加上下文",
		["palette.cancel.title"] = "中断当前轮次",
		["palette.cancel.desc"] = "终止正在运行的 Agent 轮次并释放审批浮窗",
		["palette.restart.title"] = "重启 ACP 进程",
		["palette.restart.desc"] = "重启 agy acp 后台子进程并新建会话",
		["palette.show_log.title"] = "查看协议日志",
		["palette.show_log.desc"] = "打开 agy acp 进程 stderr 诊断日志窗",
		["palette.close.title"] = "关闭 AGY 面板",
		["palette.close.desc"] = "收起面板并将光标交还打开前的源码窗口",
	},
}

---@param raw string|nil
---@return "en"|"zh"
function M.normalize(raw)
	if type(raw) ~= "string" then
		return "en"
	end
	local low = raw:lower()
	if low:find("^zh") or low == "cn" or low == "chinese" then
		return "zh"
	end
	return "en"
end

---@return "en"|"zh"
function M.get_lang()
	local cfg = config.get()
	return M.normalize(cfg and cfg.lang)
end

---@param raw string|nil
---@return "en"|"zh"
function M.set_lang(raw)
	local normalized = M.normalize(raw)
	config.get().lang = normalized
	return normalized
end

---@param key string
---@param ... any
---@return string
function M.t(key, ...)
	local lang = M.get_lang()
	local dict = STRINGS[lang] or STRINGS.en
	local tmpl = dict[key] or STRINGS.en[key] or key
	if select("#", ...) > 0 then
		return string.format(tmpl, ...)
	end
	return tmpl
end

return M
