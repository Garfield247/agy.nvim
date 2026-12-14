# project_wiki 技术知识库总导航

本目录是 `agy.nvim` 的架构设计与协议契约单一事实来源（SSOT），采用 Diátaxis 分层编号治理。

---

## 目录索引

### 00_标准与规范 (Reference)
- [00_全局工程红线速查总纲.md](00_标准与规范/00_全局工程红线速查总纲.md)
  - Neovim Lua 异步事件循环红线、子进程生命周期治理、NDJSON 拆包规范、错误处理与模块单向依赖边界。

### 02_架构设计 (Explanation & RFC)
- [01_系统架构与技术方案_RFC_v0.1.md](02_架构设计/01_系统架构与技术方案_RFC_v0.1.md)
  - v0.1 MVP 范围定义、L1->L2->L3 多层级模块拆解、双向 RPC 时序图、会话有限状态机（FSM）、ADR 架构决策与可验证微任务拆解。

### 03_接口契约 (Reference)
- [01_ACP双向通信协议与报文契约.md](03_接口契约/01_ACP双向通信协议与报文契约.md)
  - 基于 `Antigravity ACP Server v1.5.29` 实测采样的 NDJSON 传输帧规范、正向 RPC 方法、反向回调契约、`session/update` 通知字典与错误码映射表。
