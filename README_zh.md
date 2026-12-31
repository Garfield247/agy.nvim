<div align="center">

# ⚡ agy.nvim

**面向 Neovim 0.11+ 的原生 [Google Antigravity (AGY)](https://antigravity.google/) 客户端插件**

基于官方开放协议 [Agent Client Protocol (ACP)](https://antigravity.google/docs/ide/extensions/acp/) 构建 —— 纯 Lua 与 `vim.uv` 异步驱动，零外部运行时依赖。

[![Neovim](https://img.shields.io/badge/Neovim-0.11%2B-57A143?logo=neovim&logoColor=white)](https://neovim.io/)
[![Lua](https://img.shields.io/badge/Lua-LuaJIT%202.1-2C2D72?logo=lua&logoColor=white)](https://www.lua.org/)
[![Protocol](https://img.shields.io/badge/ACP-v1-4285F4)](https://antigravity.google/docs/ide/extensions/acp/)
[![License](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)

[English](README.md) | **简体中文**

<br />
<br />

<img src="doc/assets/demo.gif" alt="agy.nvim 1080P 实机演示动图" width="100%" />

</div>

<details>
<summary>📸 更多 1080P 实机截图（居中浮窗、分屏布局、<code>@</code>/<code>/</code> 补全、启动会话选择、<code>?</code> 快捷键面板、配额监控）</summary>

| 居中双浮窗对话、计划与工具流 | 侧边分屏布局与即时通知 |
| :---: | :---: |
| ![居中双浮窗](doc/assets/float-chat.png) | ![侧边分屏](doc/assets/split-layout.png) |
| **`@` / `/` 原生浮窗模糊补全** | **启动会话选择（新建 / 历史恢复）** |
| ![补全浮窗](doc/assets/ac-popup.png) | ![启动会话选择](doc/assets/startup-pick.png) |
| **`?` 面板快捷键检索浮窗** | **5h / 7w 账号额度详情 (`gu`)** |
| ![快捷键面板](doc/assets/help-palette.png) | ![配额详情](doc/assets/usage-modal.png) |

</details>

---

## ✨ 核心特性

- **纯 Lua 零中间层**：通过 `vim.uv.spawn` 异步管道与行分隔 JSON-RPC 2.0 (NDJSON) 直接驱动本地 `agy acp --process-per-session`，无需 Node.js 或 Python 桥接进程。
- **100% 复用本地 CLI 资产**：自动继承本机 `agy` 的 OAuth 登录态、全局/项目级 Rules、Skills、Hooks 与 MCP Servers。
- **分屏与居中双浮窗布局**：支持右侧/左侧分屏与居中双浮窗实时切换（`:AgyLayout` / `gl`），内置高度自适应输入框、思考链折叠（`zt`）、Tool/Plan 实时执行进度、面板关闭后的后台完成通知，以及拉取会话列表、回放历史和冷启动时的非侵入式异步 Loading 提示。
- **`@` 上下文引用与 `/` 斜杠指令补全**：输入窗正上方浮窗实时模糊补全（由异步 `rg` 扫描驱动）`@buffer`、`@diagnostics`、`@file`、`@file#L10-L20`、`@dir/`（支持目录逐级下钻）与 `@rules:*`，同时聚合本地快捷指令（`/model`、`/mode`、`/effort`、`/usage`、`/restart`、`/new`、`/fork`、`/sessions` 等）与服务端暴露的 CLI 指令及 Skills。
- **5h / 7w 账号额度实时显示**：对话窗 Winbar 与浮窗标题栏实时展示当前所选模型分组的剩余额度（`5h XX% · 7w YY%`）并在低余量时变色告警；执行 `:AgyUsage` / `/usage` / `gu` 可打开全分组进度条与本地重置时间详情浮窗。
- **交互式 `ask_question`、权限审批与选择器浮窗**：居中圆角浮窗承接 `session/request_permission` 权限审批（`1-9`、`y`/`n`、`<CR>`、`<Esc>`）、Agent 发起的 `ask_question` 问答（单选 `1-9` 直选、多选 `<Space>` 勾选、`o` 自定义输入、多题进度导航、`ga` 随时重开）以及支持 `/` 过滤的模型/模式（`default` / `accept-edits` / `auto` / `plan`）/思考强度/历史会话选择器。
- **偏好记忆与高频增强**：自动记住模型、思考强度、执行模式与面板布局偏好（`stdpath("state")/agy/prefs.json`）、跨会话输入历史持久化（`history.json`）、代码块一键复制（`gy`）、Tool 完整输入输出与 Diff 浮窗预览（`K`）、`:AgyRestart` 进程重启、`DirChanged` 工作区同步与 `:checkhealth agy` 环境诊断。
- **深度贴合 Neovim Buffer 工作流**：
  - 一键采集当前文件、Visual 选区或 LSP Diagnostics 发送给 Agent（`:AgySend`、`:AgyDiag`）。
  - 接管 `fs/read_text_file`，优先读取 Neovim 内存中包含未保存修改的 Buffer。
  - 接管 `fs/write_text_file`，遇到未保存脏 Buffer 时强制弹窗确认（严禁静默覆盖），干净 Buffer 落盘后自动触发 `checktime` 热刷新。
- **全生命周期会话管理与 Steering**：完整支持新建、列表、加载、分叉、中断与执行途中实时插话纠偏（Steering），并提供零启动开销的 `lualine.nvim` 状态栏组件。

---

## 📋 环境要求

- **Neovim** `>= 0.11.0`（主测 `0.12+`）
- **Antigravity CLI (`agy`)**：已安装并在 `PATH` 中可用（`agy acp --help` 可正常输出），且已完成登录（或配置 `GEMINI_API_KEY`）
- **可选增强**：
  - [`ripgrep`](https://github.com/BurntSushi/ripgrep) (`rg`)：驱动 `@` 补全与 `<C-g>` 附件选择器的非阻塞高速工作区文件扫描（未安装时自动回退至 `globpath`）
  - [Nerd Font](https://www.nerdfonts.com/)：正常渲染 Winbar 与状态图标
  - [`nvim-lualine/lualine.nvim`](https://github.com/nvim-lualine/lualine.nvim)：状态栏实时展示 AGY 状态、模型与 Token 消耗
  - [`folke/snacks.nvim`](https://github.com/folke/snacks.nvim) 或 [`rcarriga/nvim-notify`](https://github.com/rcarriga/nvim-notify)：美化 `vim.notify` 与 `vim.ui.input` 提示体验

---

## 📦 安装

### [lazy.nvim](https://github.com/folke/lazy.nvim)

```lua
{
	"Garfield247/agy.nvim",
	cmd = {
		"AgyToggle",
		"AgyLayout",
		"AgyStatusPos",
		"AgyLang",
		"AgyOpen",
		"AgyClose",
		"AgySend",
		"AgyDiag",
		"AgySessions",
		"AgyNew",
		"AgyFork",
		"AgyModel",
		"AgyMode",
		"AgyEffort",
		"AgyUsage",
		"AgyRestart",
		"AgyCancel",
		"AgyLog",
	},
	keys = {
		{ "<leader>aa", "<cmd>AgyToggle<cr>", desc = "打开/隐藏 AGY 面板" },
		{ "<leader>af", "<cmd>AgyToggle float<cr>", desc = "打开/隐藏 AGY 居中浮窗" },
		{ "<leader>as", ":AgySend<cr>", mode = { "n", "v" }, desc = "发送当前文件或选区至 AGY" },
		{ "<leader>ad", "<cmd>AgyDiag<cr>", desc = "发送 LSP 诊断至 AGY" },
		{ "<leader>ah", "<cmd>AgySessions<cr>", desc = "浏览并加载 AGY 历史会话" },
	},
	opts = {},
}
```

<details>
<summary>其他插件管理器（<code>vim.pack</code> / <code>mini.deps</code>）</summary>

**Neovim 0.12+ 内置 `vim.pack`：**

```lua
vim.pack.add({ "https://github.com/Garfield247/agy.nvim" })
require("agy").setup({})
```

**`mini.deps`：**

```lua
MiniDeps.add({ source = "Garfield247/agy.nvim" })
require("agy").setup({})
```

</details>

---

## ⚙️ 配置

插件开箱即用，无需手动配置即可运行。如需自定义，可通过 `lazy.nvim` 的 `opts` 或 `require("agy").setup({ ... })` 覆写任意字段。

<details>
<summary>完整默认配置（点击展开）</summary>

```lua
require("agy").setup({
	cmd = "agy", -- agy 可执行文件名称或绝对路径
	args = { "acp", "--process-per-session" }, -- 启动 ACP 服务的命令行参数
	env = nil, -- 透传给子进程的额外环境变量 table<string, string>
	lang = "en", -- 界面语言："en" | "zh"（简体中文）
	stderr_max_lines = 500, -- 内存中保留的 stderr 诊断日志最大行数
	auto_checktime = true, -- fs/write_text_file 落盘后自动刷新已打开的干净 Buffer
	usage = {
		auto_refresh = true, -- 打开面板与每轮对话结束后按冷却时间异步刷新 5h/7w 配额
		ttl_sec = 120, -- 后台 `agy usage --json` 请求冷却间隔（秒）
	},
	history = {
		persist = true, -- 持久化输入历史至 `stdpath("state")/agy/history.json`
		max_items = 100, -- 最多保留的输入历史条数
	},
	preferences = {
		persist = true, -- 记住上次切换的 model / thought_level / mode / layout
		defaults = {
			model = nil, -- 可选默认模型 ID 兜底（如 "gemini-4-hydrogen"）
			thought_level = nil, -- 可选默认思考强度兜底（如 "high"）
			mode = nil, -- 可选默认执行模式兜底（如 "accept-edits"）
		},
	},
	ui = {
		layout = "split", -- 面板布局："split" | "float"
		status_position = "top", -- 状态栏位置："top"（顶部）| "bottom"（底部）
		position = "right", -- split 布局停靠方向："right" | "left"
		width = 0.42, -- split 宽度：< 1 表示占屏比例，>= 1 表示绝对列宽
		float = {
			width = 0.82, -- 浮窗宽度：< 1 为屏宽比例，>= 1 为绝对列数
			height = 0.82, -- 浮窗总高度：< 1 为屏高比例，>= 1 为绝对行数
			border = "rounded", -- "rounded" | "single" | "double" | "solid" | "none"
		},
		input_min_height = 3, -- 输入框最小高度（行数）
		input_max_height = 10, -- 输入框自适应展开最大高度（行数）
		show_thoughts = true, -- 是否展示模型思考过程
		collapse_thoughts = false, -- 是否默认折叠思考过程（可通过 zt 随时切换）
		auto_warmup = true, -- 打开面板时后台静默预热会话与模型列表
		startup_session = "new", -- 首次打开面板会话策略："new"（直接新建）| "pick"（弹窗选择新建或历史）| "resume_latest"（自动续接最近历史）
		notify_on_background_done = true, -- 面板关闭且后台轮次完成时弹出通知
		submit_on_enter_insert = false, -- Insert 模式下按 <CR> 是否直接发送（false 时按 <C-s> 或 Normal <CR> 发送）
		flush_interval_ms = 16, -- 流式渲染节流间隔（毫秒）
		close_if_last_window = false, -- 其它窗口关闭仅剩 AGY 时自动处理：false 禁用 / true|"quit" 退出当前 Tab 或 Neovim / "enew" 退回空白窗口
	},
	keymaps = {
		send = "<CR>", -- 输入窗发送键（Normal 模式）
		send_insert = "<C-s>", -- 输入窗发送键（Insert 模式）
		cancel = "<C-c>", -- 中断当前轮次与挂起权限弹窗
		close = "q", -- 关闭面板并恢复焦点至先前窗口
		switch_pane = "<Tab>", -- 在对话窗与输入窗之间切换焦点
		toggle_layout = "gl", -- 在分屏与居中浮窗布局间切换
		toggle_thoughts = "zt", -- 展开/折叠思考过程
		attach_file = "<C-g>", -- 选择并附加工作区文件或已打开 Buffer 作为上下文
		clear_attachments = "gx", -- 清空已暂存的上下文附件
		switch_model = "gm", -- 切换模型
		switch_mode = "gM", -- 切换执行模式
		switch_effort = "gt", -- 切换思考强度（thought_level）
		sessions = "gs", -- 加载历史 CLI 会话
		fork = "gf", -- 分叉当前会话
		new_session = "gn", -- 新建会话
		answer_question = "ga", -- 重开挂起的 `ask_question` 交互浮窗
		copy_code = "gy", -- 复制光标所在或最近代码块
		inspect_tool = "K", -- 查看 Tool 调用完整输入输出与 Diff
		usage = "gu", -- 打开 5h/7w 配额详情浮窗
	},
})
```

</details>

### Lualine 状态栏集成

`require("agy").status` 在未建立会话前返回空字符串（零启动开销），激活后实时显示执行阶段、当前模型、执行模式与上下文 Token 占用：

```lua
require("lualine").setup({
	sections = {
		lualine_x = {
			{ require("agy").status },
			"encoding",
			"filetype",
		},
	},
})
```

### 自定义高亮组

<details>
<summary>内置高亮组列表（全部使用 <code>default = true</code>，支持任意配色主题覆盖）</summary>

所有高亮组均监听 `ColorScheme` 自动重应用，且不覆盖用户或主题的自定义配置：

| 高亮组 | 用途 |
| :--- | :--- |
| `AgyUserBadge` / `AgyAssistantBadge` | 用户与助手角色徽章 |
| `AgyThoughtHeader` / `AgyThoughtText` | 思考链标题与正文 |
| `AgyToolPending` / `AgyToolRunning` / `AgyToolDone` / `AgyToolFailed` | Tool 执行状态行 |
| `AgyPlanHeader` / `AgyPlanActive` / `AgyPlanDone` | Agent 执行计划清单 |
| `AgyMention` / `AgySlashCmd` | 输入框内 `@` 引用与 `/` 指令高亮 |
| `AgyWinbarTitle` / `AgyWinbarMeta` / `AgyWinbarBadge*` | 对话窗 Winbar 与浮窗标题状态徽章 |
| `AgyQuotaOk` / `AgyQuotaWarn` / `AgyQuotaCrit` | 5h / 7w 额度余量指示与低余量告警色 |
| `AgyInputWinbar` / `AgyInputAttach` | 输入窗标题栏与已暂存附件标签 |
| `AgyFloatBorder` / `AgyInputFloatBorder` | 浮窗对话区与输入区边框 |
| `AgyPermBorder` / `AgyPermTitle` / `AgyPermKey` / `AgyPermOption` | 权限审批与问答交互浮窗样式 |
| `AgyAskOptionSelected` | `ask_question` 多选已勾选项高亮 |

</details>

---

## 🚀 使用指南

在 Neovim 中执行 `:help agy` 可随时查阅内置 Vimdoc 帮助文档，执行 `:checkhealth agy` 可快速诊断运行环境。

### 用户命令

| 命令 | 说明 |
| :--- | :--- |
| `:AgyToggle [float\|split]` | 切换显示/隐藏 AGY 面板（可选指定 `float` 或 `split` 布局） |
| `:AgyLayout [float\|split]` | 在分屏与居中浮窗布局间实时切换 |
| `:AgyStatusPos [top\|bottom]` | 切换状态栏位置（`top` 顶部 / `bottom` 底部） |
| `:AgyLang [en\|zh]` | 实时切换界面语言（`en` 英文 / `zh` 简体中文） |
| `:AgyOpen [float\|split]` | 打开并聚焦 AGY 输入窗口 |
| `:AgyClose` | 关闭 AGY 面板并归还焦点至先前窗口 |
| `:[range]AgySend [prompt]` | 采集当前 Buffer 或 Visual 选区作为上下文；附带 `[prompt]` 时直接发送 |
| `:AgyDiag[!] [prompt]` | 采集当前 Buffer（加 `!` 仅当前行）LSP Diagnostics 发送排查 |
| `:AgySessions` | 选择并加载已保存的 AGY CLI 历史会话 |
| `:AgyNew` | 新建 AGY 会话 |
| `:AgyFork` | 基于当前会话分叉新会话 |
| `:AgyModel` | 动态切换可用模型 |
| `:AgyMode` | 动态切换执行模式（`default` / `accept-edits` / `auto` / `plan`） |
| `:AgyEffort` | 动态切换思考强度（`thought_level`） |
| `:AgyUsage` | 打开 5h / 7w 账号配额详情浮窗 |
| `:AgyDiff` | 打开本轮工具文件改动的原生并排 Diff 审阅标签页 |
| `:AgyExport [path]` | 导出当前 AGY 对话为结构化 Markdown 文档 |
| `:AgyRestart` | 重启 `agy acp` 后台进程并新建会话 |
| `:AgyCancel` | 中断当前轮次与挂起的权限审批弹窗 |
| `:AgyLog` | 打开只读分屏查看 `agy acp` 进程的 `stderr` 诊断日志 |

### 面板快捷键

| 快捷键 | 模式 | 功能 |
| :--- | :--- | :--- |
| `<CR>` | Normal（输入框） | 发送 Prompt |
| `<C-s>` | Insert（输入框） | 发送 Prompt |
| `<C-p>` / `<C-n>` | Normal / Insert（输入框） | 翻阅持久化 Prompt 历史（补全弹窗开启时用于上下选择） |
| `<C-j>` / `<C-k>` / `<Tab>` / `<C-e>` | Insert（`@`/`/` 补全弹窗） | 上下移动候选 / 确认选中项（`<Tab>`/`<CR>`） / 收起弹窗 |
| `i` | Normal（对话窗） | 跳至输入框并直接进入 Insert 模式 |
| `<Tab>` | Normal | 在对话窗与输入窗间切换焦点 |
| `q` | Normal | 关闭面板并恢复先前窗口焦点 |
| `gl` | Normal | 切换分屏 / 居中浮窗布局 |
| `zt` | Normal | 展开 / 折叠思考过程 |
| `gy` | Normal（对话窗） | 复制光标所在（或最近）围栏代码块 |
| `gp` | Normal（对话窗） | 将代码块应用写回先前源码窗口（插入或全文件替换） |
| `K` | Normal（对话窗） | 浮窗预览 Tool 完整输入输出与 Diff |
| `gd` | Normal（对话窗） | 在源码窗中跳转打开光标处路径或工具位置 |
| `gD` | Normal（对话窗） | 打开原生并排 Diff 对比页审阅改动（按 `q` 关闭） |
| `gr` | Normal（对话窗） | 将上一条用户提问填回输入框修改并重发 |
| `gu` | Normal | 打开 5h / 7w 配额详情浮窗（浮窗内按 `r` 强制刷新） |
| `ga` | Normal | 重开当前挂起的 `ask_question` 交互浮窗 |
| `<C-g>` | Normal / Insert | 附加工作区文件或已打开 Buffer 作为上下文 |
| `gx` | Normal | 清空已暂存的上下文附件 |
| `<C-c>` | Normal / Insert | 中断当前执行轮次 |
| `gm` / `gM` / `gt` | Normal | 切换模型 / 执行模式 / 思考强度 |
| `gs` / `gf` / `gn` | Normal | 加载历史会话 / 分叉会话 / 新建会话 |
| `1-9` / `y` / `n` / `<Esc>` | 权限审批浮窗 | 选择对应项 / 允许本次 / 拒绝本次 / 取消 |
| `1-9` / `<Space>` / `o` / `<BS>` / `<Esc>` | 问答交互浮窗 | 单选直选 / 多选勾选 / 自定义输入 / 返回上一题 / 隐藏（`ga` 重开） |

### `@` 上下文引用与 `/` 斜杠指令

在输入窗口键入 `@` 或 `/` 即可触发实时模糊补全：

- **`@` 上下文引用**：
  - `@buffer` — 嵌入先前聚焦的源码 Buffer（包含未保存修改）
  - `@diagnostics` — 嵌入先前源码 Buffer 的 LSP Diagnostics
  - `@git` / `@diff` / `@staged` — 嵌入仓库分支状态与近期提交、未暂存改动或已暂存 `git diff`
  - `@quickfix` — 嵌入当前 Neovim Quickfix 报错或检索条目列表
  - `@path/to/file` / `@path/to/file#L10-L20` — 嵌入指定文件或行区间（文件已打开时优先读取内存 Buffer）
  - `@dir/` — 引用工作区目录路径
  - `@rules:<name>` — 嵌入项目或全局规则文件（`AGENTS.md`、`.agents/rules/*.md`、`~/.gemini/config/rules/*.md`）
- **`/` 斜杠指令**：
  - **本地快捷指令**：`/new`、`/clear`、`/fork`、`/sessions`、`/model`、`/mode`、`/effort`、`/usage`、`/export`、`/restart`、`/cancel`、`/log`
  - **自定义 Prompt 模板（`prompts`）**：内置 `/review`、`/tests`、`/explain`（未手动加 `@` 时自动附带当前 `@buffer`），可在 `setup({ prompts = ... })` 扩展
  - **服务端指令与 Skills**：自动同步自 `agy acp` 的 `available_commands_update` 推送列表

### 偏好记忆、配额监控与环境诊断

- **偏好持久化**（`stdpath("state")/agy/prefs.json`）：启用 `preferences.persist = true` 时，切换模型（`gm`）、思考强度（`gt`）、执行模式（`gM`）或布局（`gl`）会自动落盘。新建会话按 `model -> thought_level -> mode` 顺序自动恢复，加载历史会话则保留原会话自身配置。
- **5h / 7w 账号额度（`:AgyUsage` / `/usage` / `gu`）**：通过 `agy usage --json` 异步拉取（内置单飞去重与 120 秒冷却 `usage.ttl_sec`）。对话窗 Winbar 与浮窗标题按当前模型分组展示 `5h XX% · 7w YY%`，余量 `≤ 20%` 黄色预警、`≤ 5%` 红色告警。
- **环境健康检查（`:checkhealth agy`）**：一键核验 Neovim 版本、`agy` 与 `agy acp` 可用性、`rg`、状态目录写权限、已保存偏好及可选插件集成状态。

---

## 🗺️ 路线图 (Roadmap)

- [x] **v0.1 MVP**：
  - 纯 Lua NDJSON 异步传输层与双向 JSON-RPC 2.0 路由器
  - 完整会话状态机（`new` / `list` / `load` / `resume` / `fork` / `close` / `cancel` / `set_config_option`）
  - 支持脏 Buffer 的 `fs/read_text_file`、防静默覆盖的 `fs/write_text_file` 与居中浮窗 `session/request_permission` 拦截
  - 分屏/双浮窗 UI、异步 `@`/`/` 浮窗补全、`ask_question` 交互弹窗、5h/7w 配额显示、偏好与历史持久化、异步 Loading 提示、`:checkhealth agy` 及 `lualine.nvim` 状态组件
- [ ] **v0.2 增强计划**：
  - 编辑器内联 Diff Hunk 逐块审阅（Accept / Reject）
  - 内置轻量 HTTP MCP Server 对接 `agy acp --ide-mcp-port`

---

## 🧪 开发与测试

```bash
# 运行全量无头自动化测试（单元测试 + ACP 协议集成测试）
nvim --headless -u scripts/minimal_init.lua -l tests/run_all.lua

# 检查 Lua 代码格式（需安装 stylua）
stylua --check lua/ plugin/ tests/
```

详细系统架构设计、ACP 双向报文契约与工程规范请查阅 [`project_wiki/README.md`](project_wiki/README.md)。

---

## 📄 License

[MIT](LICENSE)
