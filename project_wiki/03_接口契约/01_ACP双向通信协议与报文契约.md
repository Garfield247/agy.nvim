# 01 ACP 双向通信协议与报文契约

本文档基于 `Antigravity ACP Server v1.5.29`（`agy acp`）实测采样与 ACP v1 官方规范整理，作为 `lua/agy/transport.lua`、`lua/agy/rpc.lua` 与 `lua/agy/session.lua` 的唯一实现契约。

---

## 1. 传输层帧格式 (Transport Framing)

- **启动命令**：`agy acp --process-per-session`（工作目录 `cwd` 设为当前 Neovim 项目根目录）。
- **通信管道**：
  - `stdin`：Client -> Agent（写入单行 JSON-RPC 2.0 字符串 + `\n`）
  - `stdout`：Agent -> Client（按 `\n` 切分，每行一个完整的 JSON-RPC 2.0 对象）
  - `stderr`：Agent 诊断日志流（仅采集至内存环形日志缓冲供 `:AgyLog` 排障，不参与 JSON 解析）
- **编码格式**：UTF-8 紧凑单行 JSON，帧内禁止包含未转义的原始换行符。

---

## 2. 正向 RPC 请求契约 (Client -> Agent)

### 2.1 `initialize`（协议握手）

- **Request `params`**:
  ```json
  {
    "protocolVersion": 1,
    "clientCapabilities": {
      "fs": {
        "readTextFile": true,
        "writeTextFile": true
      },
      "terminal": false
    },
    "clientInfo": {
      "name": "agy.nvim",
      "title": "agy.nvim",
      "version": "0.1.0"
    }
  }
  ```
- **Response `result`（实测结构）**:
  - `protocolVersion`: `1`
  - `agentInfo`: `{"name": "Antigravity ACP Server", "version": "1.5.29"}`
  - `agentCapabilities`:
    - `loadSession`: `true`
    - `promptCapabilities`: `{"image": true, "audio": true, "embeddedContext": true}`
    - `sessionCapabilities`: `{"resume": {}, "close": {}, "load": {}, "list": {}, "additionalDirectories": {}, "fork": {}}`
    - `mcpCapabilities`: `{"http": true}`
  - `authMethods`: 认证方式列表（`oauth-personal`, `gemini-api-key`, `agent-platform`）

### 2.2 会话生命周期方法

| 方法名 | 核心入参 (`params`) | 核心出参 (`result`) | 语义说明 |
| :--- | :--- | :--- | :--- |
| `session/new` | `{"cwd": "<abs_path>", "mcpServers": []}` | `{"sessionId": "<uuid>", "models": {...}, "modes": {...}, "configOptions": [...], "_meta": {...}}` | 创建新会话并返回初始模型、模式与配置项列表 |
| `session/list` | `{}` | `{"sessions": [{"sessionId": "<uuid>", "cwd": "<path>", "title": "<str>", "updatedAt": "<iso8601>"}]}` | 拉取本地 Antigravity CLI 保存的历史会话清单 |
| `session/resume` | `{"sessionId": "<uuid>", "cwd": "<abs_path>", "mcpServers": []}` | 同 `session/new` | 恢复已有会话（不重放历史流，立即可发新 Prompt） |
| `session/load` | `{"sessionId": "<uuid>", "cwd": "<abs_path>", "mcpServers": []}` | 同 `session/new`（伴随 `session/update` 重放历史消息） | 加载已有会话并回放历史记录 |
| `session/fork` | `{"sessionId": "<uuid>", "cwd": "<abs_path>", "mcpServers": []}` | `{"sessionId": "<new_uuid>", ...}` | 基于现有会话克隆分叉出新会话 ID，互不污染 |
| `session/close` | `{"sessionId": "<uuid>"}` | `{}` | 释放指定会话及其独立 worker 进程 |

### 2.3 `session/prompt`（发送提问 / 上下文 / 运行中 Steering）

> 当会话正处于 `RUNNING` 轮次时再次发送 `session/prompt`，`agy acp` 会将其作为 **Steering** 实时注入当前执行轮次纠偏，而非开启新轮次。

- **Request `params`**:
  ```json
  {
    "sessionId": "2aefe840-bf06-45ed-9de5-976c4e0ca5cb",
    "prompt": [
      {
        "type": "text",
        "text": "请排查这段代码的并发竞态风险"
      },
      {
        "type": "resource",
        "resource": {
          "uri": "file:///Users/garfield/project/service.go#L12-L45",
          "mimeType": "text/x-go",
          "text": "func Process() {\n...\n}"
        }
      }
    ]
  }
  ```
- **Response `result`（在整个 Turn 结束时才返回）**:
  ```json
  {
    "stopReason": "end_turn",
    "usage": {
      "inputTokens": 17484,
      "outputTokens": 40,
      "cachedReadTokens": 0,
      "cachedWriteTokens": 0,
      "thoughtTokens": 37,
      "totalTokens": 17524
    }
  }
  ```
  - `stopReason` 常见取值：`"end_turn"` | `"cancelled"` | `"max_tokens"` | `"refusal"`。

### 2.4 `session/cancel`（中断当前执行轮次）

- **形态**：JSON-RPC Notification（无 `id`）或 Request，推荐发送 Notification `{"jsonrpc": "2.0", "method": "session/cancel", "params": {"sessionId": "<uuid>"}}`；
- **行为**：Agent 终止正在运行的工具调用与挂起的权限审批，随后原挂起的 `session/prompt` 请求以 `stopReason: "cancelled"` 返回。

### 2.5 `session/set_config_option` & `session/set_mode`（动态配置切换）

- **统一配置更新 (`session/set_config_option`)**:
  ```json
  {
    "sessionId": "2aefe840-bf06-45ed-9de5-976c4e0ca5cb",
    "configId": "model",
    "value": "gemini-4-carbon"
  }
  ```
  - 实测支持的三大 `configId`：
    1. `"model"`：切换模型家族（切换后响应的 `configOptions` 会联动更新该模型支持的 `thought_level` 可选项）；
    2. `"thought_level"`：`"none"` | `"low"` | `"medium"` | `"high"` | `"xhigh"` | `"max"`（以当前 `configOptions` 下发的 `options` 列表为准）；
    3. `"mode"`：`"default"` | `"accept-edits"` | `"auto"` | `"plan"`。
  - **Response `result`**：`{"configOptions": [...]}`（最新完整配置项快照）。

---

## 3. 反向通知契约：`session/update` (Agent -> Client Notification)

所有流式事件均通过 `method = "session/update"` 下发，通过 `params.update.sessionUpdate` 字段区分事件子类型：

| `sessionUpdate` 枚举值 | 核心载荷字段 (`params.update`) | UI 消费行为 |
| :--- | :--- | :--- |
| `user_message_chunk` | `content: {type, text}` | `session/load` 历史回放时追加用户历史消息块 |
| `agent_thought_chunk` | `content: {type: "text", text: "..."}` | 追加至当前轮次可折叠的 `> [Thinking]` 引用块 |
| `agent_message_chunk` | `content: {type: "text", text: "..."}`, `messageId` | 流式追加至当前 Agent Markdown 回复正文 |
| `tool_call` | `toolCallId`, `name`, `title`, `kind`, `status`, `locations`, `content`, `rawInput` | 在对话流插入工具调用状态行；当 `name == "ask_question"` 且 `rawInput.questions` 非空且处于活动态时，弹出交互式问答浮窗并用 `session/prompt` 回写用户选项 |
| `tool_call_update` | `toolCallId`, `status` (`in_progress`/`completed`/`failed`), `content`, `rawOutput`, `locations` | 原地更新对应 `toolCallId` 状态图标、详情预览快照与 Diff 摘要；`ask_question` 进入终态时自动收起对应弹窗 |
| `plan` | `entries: [{content, priority, status}]` | 渲染/刷新当前轮次任务步骤 Checklist |
| `session_info_update` | `title: "<str>"` | 更新当前会话标题并刷新 Chat 窗口 Winbar |
| `usage_update` | `used: <int>`, `size: <int>` | 实时刷新上下文窗口占用水位（如 `17.5k / 1048.6k`） |
| `available_commands_update` | `availableCommands: [{name, description}]` | 缓存可用斜杠命令（如 `/goal`, `/compact`, `/plan`）供输入框补全 |
| `config_option_update` | `configOptions: [...]` | 覆盖刷新本地会话的 `model` / `thought_level` / `mode` 当前值与候选集 |
| `current_mode_update` | `currentModeId: "<str>"` | 同步刷新当前会话模式展示 |

---

## 4. 反向 RPC 回调契约 (Agent -> Client Request)

此类消息同时携带 `id` 与 `method`，Client 处理完毕后**必须按相同 `id` 回写 JSON-RPC Response**，否则 Agent 当前轮次将一直挂起等待。

### 4.1 `session/request_permission`（工具与写操作审批）

- **Incoming Request `params`**:
  ```json
  {
    "sessionId": "2aefe840-bf06-45ed-9de5-976c4e0ca5cb",
    "toolCall": {
      "toolCallId": "call_001",
      "title": "Run command: rm -rf ./dist",
      "kind": "execute"
    },
    "options": [
      { "optionId": "allow-once", "name": "Allow once", "kind": "allow_once" },
      { "optionId": "allow-always", "name": "Always allow", "kind": "allow_always" },
      { "optionId": "reject-once", "name": "Deny", "kind": "reject_once" }
    ]
  }
  ```
- **Client Response `result`（注意双层 `outcome` 嵌套结构）**:
  - 用户选中某项时：
    ```json
    {
      "outcome": {
        "outcome": "selected",
        "optionId": "allow-once"
      }
    }
    ```
  - 用户取消弹窗或会话已触发 `session/cancel` 时：
    ```json
    {
      "outcome": {
        "outcome": "cancelled"
      }
    }
    ```

### 4.2 `fs/read_text_file`（编辑器托管文件读取）

- **Incoming Request `params`**:
  - `sessionId` (`string`, 必填)
  - `path` (`string`, 必填，绝对路径)
  - `line` (`integer`, 可选，1-based 起始行号)
  - `limit` (`integer`, 可选，最大读取行数)
- **Client 处理规则**：
  1. 用 `vim.fn.bufnr(path)` 查找是否已加载到 Neovim Buffer（`vim.api.nvim_buf_is_loaded`）；
  2. 若已加载，直接从 `nvim_buf_get_lines` 切片读取（确保 Agent 读到用户未 `:w` 的最新改动）；否则从磁盘读取文件；
  3. 按 `line` 与 `limit` 截取后以 `\n` 拼接返回。
- **Client Response `result`**: `{"content": "<text>"}`（文件不存在时返回标准 JSON-RPC `error`）。

### 4.3 `fs/write_text_file`（编辑器托管文件写入）

- **Incoming Request `params`**:
  - `sessionId` (`string`, 必填)
  - `path` (`string`, 必填，绝对路径)
  - `content` (`string`, 必填，完整文件内容)
- **Client 处理规则**：
  1. 确保父目录存在（`vim.fn.mkdir(parent, "p")`）；
  2. 若目标文件已在 Neovim 打开且**存在本地未保存修改 (`vim.bo[buf].modified == true`)**：弹窗询问用户“覆盖本地未保存修改 / 拒绝写入”，严禁静默冲掉用户未保存手写代码；
  3. 原子写入磁盘并对已打开的干净 Buffer 执行 `vim.cmd("checktime " .. vim.fn.fnameescape(path))` 实时同步编辑器视图。
- **Client Response `result`**: `{}`。

---

## 5. 标准错误码与处置映射

| JSON-RPC Error Code | 触发场景 | `agy.nvim` 确定性处置策略 |
| :---: | :--- | :--- |
| `-32000` | `Authentication required`（本地无有效登录凭据） | 中断会话初始化，通知提示用户在终端执行 `agy` 或 `agy acp --login` 完成授权 |
| `-32002` | `Session not found: <id>`（会话 ID 不存在或属于非 CLI 端会话） | 清理当前失效绑定，提示会话不可恢复并引导打开 `:AgySessions` 或新建会话 |
| `-32601` | `Method not found`（客户端未实现的反向方法） | 对未知反向请求立即回传 `-32601` 错误帧，防止 Agent 无限挂起死锁 |
| `-32602` | `Invalid params`（参数结构不合法） | 记录请求载荷至诊断日志并向用户弹出具体 `error.message` |
