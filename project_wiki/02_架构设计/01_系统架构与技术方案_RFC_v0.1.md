# 01 系统架构与技术方案 (RFC v0.1)

## 1. 业务场景与需求收敛

- **需求概述**：为 Neovim 0.11+（主测目标 0.12+）构建零外部运行时依赖的原生 Google Antigravity 插件 `agy.nvim`，基于 `agy acp` 标准进程通信协议实现代码问答、上下文投递、工具审批、文件读写同步与多会话管理。
- **已拍板核心决策**：
  - [x] **技术路线**：纯血自研 Lua 原生插件，基于 `vim.uv.spawn` 异步驱动 `agy acp --process-per-session`；
  - [x] **仓库形态**：独立公开开源仓库 `Garfield247/agy.nvim`（MIT 协议），本地可通过 `lazy.nvim` 的 `dir` 属性挂载联调；
  - [x] **MVP 边界**：锁定核心对话、编辑器上下文投递、权限审批、会话管理与配置切换闭环。
- **设计边界**：
  - **In-Scope (v0.1 MVP)**：
    1. NDJSON 异步传输管道与双向 JSON-RPC 2.0 协议引擎；
    2. 会话全生命周期管理（`new` / `list` / `resume` / `load` / `fork` / `close` / `cancel` / 运行中 Steering）；
    3. 动态会话配置切换器（`model` / `thought_level` / `mode`）；
    4. 编辑器上下文采集（当前文件、Visual 选区行区间、当前 Buffer/行 LSP Diagnostics 组装为 `embeddedContext`）；
    5. 反向安全代理（`session/request_permission` 交互式审批、`fs/read_text_file` 脏 Buffer 直读、`fs/write_text_file` 防冲毁写盘与热刷新）；
    6. 右侧流式 Markdown Chat 面板（思考过程折叠块、Tool 状态卡片、Token 水位 Winbar、斜杠命令补全）与 Lualine 状态组件。
  - **Out-of-Scope (v0.2 演进项)**：
    1. 编辑器内联虚拟行 Diff Hunk 逐块 Accept / Reject；
    2. Neovim 内置本地 HTTP MCP Server（对接 `agy acp --ide-mcp-port`）；
    3. 终端托管能力（`clientCapabilities.terminal = false`，一期由 `agy acp` 内置工具执行终端命令并通过 `request_permission` 鉴权）。
- **性能与质量指标**：
  - 插件冷启动加载耗时 `< 2ms`（按命令/按键懒加载，启动期不拉起 `agy acp` 子进程）；
  - 流式 Token 渲染采取 `16ms`（~60fps）节流合并刷屏，避免高频 `nvim_buf_set_lines` 卡死主界面；
  - 大报文（50KB+ `session/list`）拆包零丢帧、零 JSON 截断报错。

---

## 2. 多层级递进分治与内存数据建模

### 2.1 L1 -> L2 -> L3 递进拆解

1. **L1 宏观全景层 (System Scope)**：
   - 宿主：Neovim 0.11+ LuaJIT 主进程；
   - 外部唯一依赖：本地 `agy` CLI 可执行文件（`agy acp --process-per-session`）；
   - 可选 UI 增强：自动探测 `fzf-lua` / `snacks.nvim`（复用 `vim.ui.select` 与 `vim.notify` 标准接口，未安装时自动退化为原生 UI）。
2. **L2 领域子域层 (Domain Modules)**：
   - **传输子域 (`lua/agy/transport.lua`)**：子进程生命周期（spawn / kill / `VimLeavePre` 回收）、`stdin` 写入队列、`stdout` NDJSON 行切分状态机、`stderr` 固定容量环形日志（默认保留最近 500 行）。
   - **协议子域 (`lua/agy/rpc.lua`)**：自增 `request_id`、挂起请求回调表 `pending_requests[id]`、服务端反向 Request 路由表 `request_handlers[method]`、Notification 订阅分发器 `notification_handlers[method]`。
   - **会话与代理子域 (`lua/agy/session.lua`, `lua/agy/broker/*.lua`)**：维护会话状态机、缓存 `configOptions` / `availableCommands` / `usage`、处理 `fs/*` Buffer 桥接与 `session/request_permission` 挂起队列。
   - **交互与上下文子域 (`lua/agy/context.lua`, `lua/agy/ui/*.lua`)**：提取选区与 LSP 诊断构造 `resource` 块；管理右侧 Chat 展示窗口 + 底部 Prompt 输入窗口双窗联动布局；提供 Lualine 状态查询接口 `require("agy").status()`。
3. **L3 原子内存模型 (In-Memory State Schema)**：

```lua
---@class AgySessionState
---@field session_id string|nil 当前绑定的 ACP sessionId
---@field title string 会话标题（默认 "New Session"，随 session_info_update 动态刷新）
---@field cwd string 会话绑定的工作区根目录
---@field phase "IDLE"|"CONNECTING"|"READY"|"RUNNING"|"AWAITING_PERMISSION"|"CLOSING"|"DEAD"
---@field active_prompt_rpc_id integer|nil 当前正在执行的 session/prompt 请求 ID
---@field config_options table<string, AgyConfigOption> 按 id (model/thought_level/mode) 索引的配置快照
---@field available_commands AgySlashCommand[] 当前可用斜杠命令清单
---@field usage { used: integer, size: integer } 上下文窗口 Token 实时占用
---@field turns AgyTurnView[] 结构化对话轮次列表（驱动 Buffer 增量渲染）
---@field pending_permissions integer[] 当前挂起待决的权限请求 RPC ID 栈
```

---

## 3. 核心交互时序与有限状态机

### 3.1 核心对话、工具审批与文件同步时序图

```mermaid
sequenceDiagram
    autonumber
    participant U as "用户 (Neovim)"
    participant UI as "UI 与 Context 层"
    participant S as "Session 与 Broker 层"
    participant R as "RPC 与 Transport 层"
    participant A as "agy acp 子进程"

    U->>UI: 选中代码并触发 AgySend
    UI->>UI: 采集选区与 LSP 诊断构造 embeddedContext
    UI->>S: ensure_session 并提交 prompt
    alt 尚未启动子进程或未建会话
        S->>R: spawn 进程并发送 initialize
        R->>A: NDJSON initialize
        A-->>R: result agentCapabilities
        S->>R: 发送 session/new
        R->>A: NDJSON session/new
        A-->>R: result sessionId 与 configOptions
    end
    S->>R: 发送 session/prompt
    R->>A: NDJSON session/prompt
    loop 流式思考与工具执行轮次
        A-->>R: session/update (agent_thought_chunk / tool_call)
        R-->>UI: vim.schedule 16ms 节流刷新 Chat Buffer
        opt 触发受控写文件或命令执行
            A->>R: session/request_permission (携带 id 与 options)
            R->>S: 跃迁至 AWAITING_PERMISSION
            S->>UI: vim.ui.select 弹出 Allow / Deny 选项
            U-->>UI: 选择 Allow once
            UI-->>R: 回传 outcome selected 与 optionId
            R-->>A: NDJSON Response (匹配原 id)
        end
        opt Agent 请求写回文件
            A->>R: fs/write_text_file (path 与 content)
            R->>S: 检查目标 Buffer 脏状态并原子写盘 + checktime
            S-->>A: NDJSON Response result {}
        end
        A-->>R: session/update (agent_message_chunk / usage_update)
        R-->>UI: 流式渲染回复与 Winbar Token 水位
    end
    A-->>R: session/prompt 最终 Response (stopReason end_turn)
    R-->>S: 跃迁回 READY 态
```

### 3.2 会话生命周期有限状态机 (FSM)

```mermaid
stateDiagram-v2
    [*] --> IDLE
    IDLE --> CONNECTING: 触发首次会话操作
    CONNECTING --> READY: initialize 与 session 绑定成功
    CONNECTING --> DEAD: 鉴权失败 -32000 或进程启动失败
    READY --> RUNNING: 发送 session/prompt
    RUNNING --> RUNNING: 收到流式 update 或发送 Steering prompt
    RUNNING --> AWAITING_PERMISSION: 收到 session/request_permission
    AWAITING_PERMISSION --> RUNNING: 用户完成 Allow 或 Deny 回包
    AWAITING_PERMISSION --> RUNNING: 用户触发 session/cancel 自动回传 cancelled
    RUNNING --> READY: 收到 session/prompt 结束响应
    RUNNING --> DEAD: 子进程非预期崩溃退出
    READY --> CLOSING: 用户执行关闭或切换新会话或退出 Neovim
    CLOSING --> IDLE: session/close 完成或进程正常回收
    DEAD --> CONNECTING: 用户显式执行重连或新建会话
    IDLE --> [*]
```

---

## 4. 向上整体串联三大闭环审查

| 闭环维度 | 审查结论与落地保障机制 |
| :--- | :--- |
| **契约拓扑闭合** | `context.lua` 采集的 `file://` URI、行号区间与文本直接对齐 ACP `prompt[].resource` 契约；`session/new` 与 `config_option_update` 返回的 `configOptions` 直接驱动 Picker 选项渲染，无需硬编码模型列表。 |
| **逆向补偿闭合** | 1. 当处于 `AWAITING_PERMISSION` 时用户触发 `AgyCancel`：先对本地所有挂起的 `pending_permissions` 逐一回写 `{"outcome": {"outcome": "cancelled"}}` 释放回调锁，再向 Agent 发送 `session/cancel`；<br>2. 当 `fs/write_text_file` 命中本地 `modified == true` 脏 Buffer 时：挂起写盘并弹窗请求用户裁决，拒绝时回传标准 JSON-RPC Error，保护本地手写未保存代码零丢失。 |
| **状态机终态闭合** | 所有中间态（`CONNECTING`、`RUNNING`、`AWAITING_PERMISSION`、`CLOSING`）均具备超时或进程 `on_exit` 兜底逃生路径：一旦底层 `uv_process_t` 退出，`rpc.lua` 立即遍历失败所有 `pending_requests` 并驱动状态机进入 `DEAD` 终态，杜绝 UI 永远卡在“生成中”。 |

---

## 5. 架构决策记录 (ADR)

### ADR-01：传输层选用 `vim.uv.spawn` 而非 `vim.fn.jobstart`
- **Context**：需要长期维持双向 `stdio` 管道，且精确控制字节流拆包与进程信号回收。
- **Decision**：直接使用 `vim.uv.spawn` + `vim.uv.new_pipe(false)` 构建 `transport.lua`。
- **Rejected Alternatives**：`vim.fn.jobstart` —— 其 `on_stdout` 按行切分列表在跨平台处理超长单行 JSON 与尾部空字符串拼接时语义隐晦，且运行在 Vimscript 包装层，不如 `libuv` 原始字节流 + 显式 `\n` 切分确定可控。
- **Consequences**：所有向上层抛出的回调必须统一在 `rpc.lua` 出口处通过 `vim.schedule` 切回主事件循环，避免上层误触 `fast_event` 禁区。

### ADR-02：异常断连不设后台自动重试
- **Context**：`agy acp` 子进程可能因未登录（`-32000`）、网络中断或二进制升级退出。
- **Decision**：进程异常退出或鉴权失败时直接置为 `DEAD` 状态并在 Chat 面板与 Notification 输出精确错误码及 `stderr` 尾部日志，仅在用户显式再次发起会话时重拉进程。
- **Rejected Alternatives**：后台指数退避自动重启子进程 —— 在未登录或配置错误场景下会引发后台进程风暴与错误弹窗刷屏。

---

## 6. 实施路线与可验证微任务拆解 (Bite-Sized Verifiable Tasks)

- [ ] **Task 1: 测试底座、配置契约与 NDJSON 传输层 (`transport.lua`)**
  - **Target Files**: `lua/agy/config.lua`, `lua/agy/transport.lua`, `scripts/minimal_init.lua`, `tests/transport_spec.lua`
  - **Intent & Spec**: 定义默认配置与校验器；实现基于 `vim.uv.spawn` 的子进程管理、NDJSON 粘包/半包切分器（含 64KB 超长单行跨 chunk 拼接）、`stderr` 环形缓冲及 `VimLeavePre` 进程清理。
  - **Automated Verification**:
    ```bash
    nvim --headless -u scripts/minimal_init.lua -c "luafile tests/transport_spec.lua"
    ```
  - **Evidence Gate**: Exit Code = 0；覆盖半包拼接、多帧粘包、非法 JSON 错误捕获与子进程终止回收的故障证伪断言全部通过。

- [ ] **Task 2: 双向 JSON-RPC 2.0 路由引擎 (`rpc.lua`)**
  - **Target Files**: `lua/agy/rpc.lua`, `tests/rpc_spec.lua`
  - **Intent & Spec**: 实现正向 Request/Response 匹配、Notification 分发、反向 Server->Client Request 处理器注册（对未注册方法自动回传 `-32601`）、进程退出时挂起请求全量 Fail-Fast 清理，以及统一 `vim.schedule` 主线程调度包装。
  - **Automated Verification**:
    ```bash
    nvim --headless -u scripts/minimal_init.lua -c "luafile tests/rpc_spec.lua"
    ```
  - **Evidence Gate**: Exit Code = 0；正向调用、反向请求回包、未知方法 `-32601` 防死锁及断连 Fail-Fast 用例全部通过。

- [ ] **Task 3: 文件系统与权限审批安全代理 (`broker.lua`)**
  - **Target Files**: `lua/agy/broker.lua`, `tests/broker_spec.lua`
  - **Intent & Spec**: 实现 `fs/read_text_file`（优先读取已加载脏 Buffer，支持 `line` + `limit` 切片）、`fs/write_text_file`（脏 Buffer 冲突拦截、自动创建父目录、落盘后 `checktime`）与 `session/request_permission`（双层 `outcome` 回包结构及取消态统一批量释放）。
  - **Automated Verification**:
    ```bash
    nvim --headless -u scripts/minimal_init.lua -c "luafile tests/broker_spec.lua"
    ```
  - **Evidence Gate**: Exit Code = 0；验证未保存 Buffer 修改可被优先读取、脏 Buffer 写冲突不静默覆盖、权限选择与取消报文符合双层 `outcome` 契约。

- [ ] **Task 4: 会话状态机与真实 `agy acp` 端到端联调 (`session.lua`)**
  - **Target Files**: `lua/agy/session.lua`, `tests/session_e2e_spec.lua`
  - **Intent & Spec**: 实现 FSM 全状态流转，封装 `initialize`、`session/new`、`list`、`resume`、`load`、`fork`、`close`、`prompt`（含运行中 Steering）、`cancel` 与 `set_config_option`，聚合 `session/update` 11 类事件更新内存状态树。
  - **Automated Verification**:
    ```bash
    nvim --headless -u scripts/minimal_init.lua -c "luafile tests/session_e2e_spec.lua"
    ```
  - **Evidence Gate**: Exit Code = 0；在无头 Neovim 中真实拉起本机 `agy acp` 完成 `initialize -> session/new -> set_config_option -> session/list -> session/close` 端到端闭环断言。

- [ ] **Task 5: 编辑器上下文萃取器 (`context.lua`)**
  - **Target Files**: `lua/agy/context.lua`, `tests/context_spec.lua`
  - **Intent & Spec**: 实现当前 Buffer 全文、Visual 选区精确行区间（携带 `file://<path>#L<start>-L<end>` 与 filetype->mimeType 映射）及当前 Buffer/光标行 `vim.diagnostic.get()` 错误列表萃取为 ACP `resource` 与结构化 Prompt 块。
  - **Automated Verification**:
    ```bash
    nvim --headless -u scripts/minimal_init.lua -c "luafile tests/context_spec.lua"
    ```
  - **Evidence Gate**: Exit Code = 0；选区行号边界、多字节中文字符切片与 LSP 诊断格式化断言全部通过。

- [ ] **Task 6: 双窗流式 Chat UI、Picker 与 Lualine 状态组件 (`ui/*.lua`)**
  - **Target Files**: `lua/agy/ui/chat.lua`, `lua/agy/ui/picker.lua`, `lua/agy/ui/status.lua`, `tests/ui_spec.lua`
  - **Intent & Spec**: 实现右侧 Markdown 消息展示窗（16ms 节流增量刷屏、Thinking 折叠、Tool 状态更新、Winbar 显示标题/模型/模式/Token 水位）+ 底部 Prompt 输入窗（`<CR>`/`<C-s>` 发送、`/` 斜杠命令 `omnifunc` 补全）；实现会话 Resume/Fork 与 Model/Mode/Thinking 切换 Picker（复用 `vim.ui.select` 自动兼容 `fzf-lua`/`snacks`）；导出 `status()` 供 Lualine 挂载。
  - **Automated Verification**:
    ```bash
    nvim --headless -u scripts/minimal_init.lua -c "luafile tests/ui_spec.lua"
    ```
  - **Evidence Gate**: Exit Code = 0；窗口开关切换、流式 chunk 合并渲染、Buffer 销毁防崩及状态栏字符串输出断言全部通过。

- [ ] **Task 7: 用户命令入口、公共门面与代码静态门禁 (`init.lua`, `plugin/agy.lua`)**
  - **Target Files**: `lua/agy/init.lua`, `plugin/agy.lua`, `doc/agy.txt`
  - **Intent & Spec**: 暴露 `require("agy").setup(opts)` 与 `:AgyToggle`、`:AgySend`（支持 range）、`:AgyDiag`、`:AgySessions`、`:AgyFork`、`:AgyModel`、`:AgyMode`、`:AgyEffort`、`:AgyCancel`、`:AgyLog` 用户命令及 vimdoc 帮助文档；执行全量测试回归与 `stylua` 格式校验。
  - **Automated Verification**:
    ```bash
    stylua --check lua/ plugin/ tests/ && nvim --headless -u scripts/minimal_init.lua -c "luafile tests/run_all.lua"
    ```
  - **Evidence Gate**: Exit Code = 0；全套单测与真实 `agy acp` 集成测试 100% 通过，`stylua` 零格式差异，并在 `~/.config/nvim` 提供一键本地联调配置指引。
