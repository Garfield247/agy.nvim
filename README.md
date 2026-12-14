# ⚡ agy.nvim

面向 **Neovim 0.11+** 的原生 **Google Antigravity (AGY)** 客户端插件。基于官方开放标准 [Agent Client Protocol (ACP)](https://antigravity.google/docs/ide/extensions/acp/) 构建，通过纯 Lua 与 `vim.uv` 异步驱动本地 `agy acp` 子进程，零外部运行时依赖（无需 Node.js / Python 中间层）。

---

## 核心定位

- **原生纯血 Lua 架构**：依托 `vim.uv.spawn` 异步管道与行分隔 JSON-RPC 2.0 (NDJSON) 状态机，直接对接 `agy acp --process-per-session`。
- **CLI 资产 100% 复用**：自动继承本地 `agy` 的 OAuth 登录态、全局/项目级 Rules、Skills、Hooks 与 MCP Servers。
- **全生命周期会话管理**：完整支持 `session/new`、`session/list`、`session/resume`、`session/fork`（会话分叉）与 `session/close`。
- **深度贴合编辑器工作流**：
  - 右侧分屏流式 Markdown 对话面板（支持思考链 `agent_thought_chunk` 折叠、Tool 执行状态卡片、斜杠命令补全与上下文 Token 水位展示）；
  - 一键采集当前 Buffer、Visual 选区、LSP Diagnostics (`vim.diagnostic`) 组装为 `embeddedContext` 投递；
  - 接管 `session/request_permission` 工具与文件变更授权弹窗（Allow / Deny）；
  - 接管 `fs/read_text_file` 与 `fs/write_text_file`，优先读取编辑器未保存脏 Buffer，并在写入后自动触发 `checktime` 热刷新；
  - 运行期支持 `session/cancel` 中断与 **Steering（执行途中实时插话纠偏）**；
  - 动态切换账号可用模型 (`model`)、思考强度 (`thought_level`) 与执行模式 (`default` / `accept-edits` / `auto` / `plan`)。

---

## 环境要求

1. **Neovim**: `>= 0.11.0`（推荐 `0.12+`）
2. **Antigravity CLI (`agy`)**: 已安装并在 `PATH` 中可用（`agy acp --help` 可正常输出），且已完成首次 `agy` 登录（或配置 `GEMINI_API_KEY`）
3. **可选增强插件**（自动探测集成，非强依赖）：
   - [`folke/snacks.nvim`](https://github.com/folke/snacks.nvim) / [`ibhagwan/fzf-lua`](https://github.com/ibhagwan/fzf-lua)：美化 Picker 与输入通知交互
   - [`nvim-lualine/lualine.nvim`](https://github.com/nvim-lualine/lualine.nvim)：状态栏实时展示当前 AGY 模型、模式与上下文 Token 占用

---

## 安装与本地开发挂载 (`lazy.nvim`)

### GitHub 远端安装

```lua
{
	"Garfield247/agy.nvim",
	cmd = { "Agy", "AgyToggle", "AgySend", "AgySessions" },
	keys = {
		{ "<leader>aa", "<cmd>AgyToggle<cr>", desc = "打开/隐藏 AGY 面板" },
		{ "<leader>as", ":AgySend<cr>", mode = { "n", "v" }, desc = "发送选区/上下文至 AGY" },
		{ "<leader>ah", "<cmd>AgySessions<cr>", desc = "AGY 历史会话列表" },
	},
	opts = {
		cmd = "agy",
		args = { "acp", "--process-per-session" },
	},
}
```

### 本地开发目录直挂

```lua
{
	dir = "/Users/garfield/Documents/code/agy.nvim",
	name = "agy.nvim",
	opts = {},
}
```

---

## 常用命令与面板快捷键

| 命令 | 功能说明 |
| :--- | :--- |
| `:AgyToggle` / `:AgyOpen` / `:AgyClose` | 打开、切换或关闭右侧双窗对话面板 |
| `:[range]AgySend [prompt]` | 采集当前文件或 Visual 选区，附加 `[prompt]` 时立即发送 |
| `:AgyDiag[!] [prompt]` | 采集当前 Buffer（加 `!` 仅当前行）LSP Diagnostics 发送排查 |
| `:AgySessions` / `:AgyNew` / `:AgyFork` | 加载历史 CLI 会话、新建会话或分叉当前会话 |
| `:AgyModel` / `:AgyMode` / `:AgyEffort` | 动态切换可用模型、执行模式 (`default`/`accept-edits`/`auto`/`plan`) 与思考挡位 |
| `:AgyCancel` / `:AgyLog` | 中断当前轮次（含挂起权限弹窗）或查看 `agy acp` `stderr` 日志 |

## 路线图 (Roadmap)

- [x] **立项与架构基线 (RFC v0.1)**：完成 `agy acp` 协议实测采样、分层状态机设计与微任务拆解
- [x] **Phase 1 (v0.1 MVP)**：
  - NDJSON 异步传输层与双向 JSON-RPC 2.0 路由器
  - 会话状态机（`new` / `list` / `resume` / `load` / `fork` / `close` / `cancel` / `set_config_option`）
  - `fs/*` 脏 Buffer 读取桥接、写入落盘同步与 `session/request_permission` 授权拦截器
  - 右侧流式 Chat UI + 输入框 + 选区/LSP 诊断上下文注入 + Picker & Lualine 状态组件
- [ ] **Phase 2 (v0.2 增强)**：
  - 编辑器内联 Diff Hunk 逐块审阅（Accept / Reject）
  - 内置轻量 HTTP MCP Server 对接 `agy acp --ide-mcp-port`

---

## 工程文档导航

详细架构设计、ACP 双向报文契约与工程规范请查阅 [`project_wiki/README.md`](project_wiki/README.md)。

## License

[MIT](LICENSE)
