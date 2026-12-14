# AGENTS.md — agy.nvim AI 研发规则与上下文地图

本文件为 AI Agent 介入 `agy.nvim` 仓库时的最高优先级工程约束与语义导航索引（控制在 120 行内）。

---

## 1. 技术栈与绝对禁区

- **目标运行时**：Neovim `>= 0.11.0`（主测 `0.12+` / LuaJIT 2.1）+ 本地 `agy acp`（ACP Protocol v1，NDJSON over `stdio`）。
- **零外部运行时依赖**：严禁引入 Node.js、Python、外部 LuaRocks C 扩展或强制绑定第三方重型插件；Picker 与通知统一走 `vim.ui.select` / `vim.ui.input` / `vim.notify`（自动兼容宿主 `fzf-lua` / `snacks.nvim`）。
- **单向分层红线**：`plugin/agy.lua -> lua/agy/init.lua -> {ui, context} -> {session, broker} -> rpc -> transport`，严禁下层 `require` 上层或跨层篡改窗口状态。
- **五大死线（违者直接判定缺陷）**：
  1. `vim.uv` 回调处于 `vim.in_fast_event()`，触碰任何 `vim.api.*` / `vim.fn.*` / `vim.bo` 前必须经 `vim.schedule` 调度；
  2. `stdout` 管道读取必须按 `\n` 维护残余半包缓冲，严禁假设一次 `on_read` 等于一行完整 JSON；
  3. 严禁添加静默自动重试、后台无限重连或空 `pcall` 吞异常；
  4. `fs/write_text_file` 遇到 `vim.bo[buf].modified == true` 的未保存 Buffer 时，严禁静默覆盖；
  5. `VimLeavePre` 必须回收所有派生的 `agy acp` 子进程，零孤儿进程残留。

---

## 2. 自动化验证门禁命令

声称任何功能完成或缺陷修复前，必须真实运行以下命令并取得 `Exit Code = 0`：

```bash
# 1. 代码风格检查（可选，若本机已安装 stylua）
command -v stylua >/dev/null && stylua --check lua/ plugin/ tests/

# 2. 全量无头自动化测试（单测 + agy acp 协议集成测试）
nvim --headless -u scripts/minimal_init.lua -l tests/run_all.lua
```

---

## 3. `project_wiki/` 语义锚点指针地图

修改架构、协议处理或会话状态机前，按以下章节语义锚点与预估行号区间精准调阅，并在代码变更后同频同步对应文档：

- **模块分层与 Neovim 异步安全八大红线**：
  - [00_全局工程红线速查总纲.md#2-neovim-异步与内存安全八大红线](project_wiki/00_标准与规范/00_全局工程红线速查总纲.md)（约 L28-L55，锚点：`## 2. Neovim 异步与内存安全八大红线`）
- **多层级架构拆解与内存状态 Schema**：
  - [01_系统架构与技术方案_RFC_v0.1.md#2-多层级递进分治与内存数据建模](project_wiki/02_架构设计/01_系统架构与技术方案_RFC_v0.1.md)（约 L36-L70，锚点：`## 2. 多层级递进分治与内存数据建模`）
- **双向交互时序图与会话 FSM 状态机**：
  - [01_系统架构与技术方案_RFC_v0.1.md#3-核心交互时序与有限状态机](project_wiki/02_架构设计/01_系统架构与技术方案_RFC_v0.1.md)（约 L74-L148，锚点：`## 3. 核心交互时序与有限状态机`）
- **v0.1 可验证微任务拆解清单 (Task 1 ~ Task 7)**：
  - [01_系统架构与技术方案_RFC_v0.1.md#6-实施路线与可验证微任务拆解-bite-sized-verifiable-tasks](project_wiki/02_架构设计/01_系统架构与技术方案_RFC_v0.1.md)（约 L182-L246，锚点：`## 6. 实施路线与可验证微任务拆解 (Bite-Sized Verifiable Tasks)`）
- **正向 RPC 方法契约 (`initialize` / `session/*`)**：
  - [01_ACP双向通信协议与报文契约.md#2-正向-rpc-请求契约-client---agent](project_wiki/03_接口契约/01_ACP双向通信协议与报文契约.md)（约 L18-L115，锚点：`## 2. 正向 RPC 请求契约 (Client -> Agent)`）
- **`session/update` 11 类流式通知字典**：
  - [01_ACP双向通信协议与报文契约.md#3-反向通知契约sessionupdate-agent---client-notification](project_wiki/03_接口契约/01_ACP双向通信协议与报文契约.md)（约 L119-L137，锚点：`## 3. 反向通知契约：session/update (Agent -> Client Notification)`）
- **反向回调契约 (`request_permission` 双层 `outcome` 与 `fs/*`)**：
  - [01_ACP双向通信协议与报文契约.md#4-反向-rpc-回调契约-agent---client-request](project_wiki/03_接口契约/01_ACP双向通信协议与报文契约.md)（约 L141-L212，锚点：`## 4. 反向 RPC 回调契约 (Agent -> Client Request)`）
