<div align="center">

# ⚡ agy.nvim

**Native [Google Antigravity (AGY)](https://antigravity.google/) client for Neovim 0.11+**

Built on the open [Agent Client Protocol (ACP)](https://antigravity.google/docs/ide/extensions/acp/) — pure Lua & `vim.uv`, zero external runtime dependencies.

[![Neovim](https://img.shields.io/badge/Neovim-0.11%2B-57A143?logo=neovim&logoColor=white)](https://neovim.io/)
[![Lua](https://img.shields.io/badge/Lua-LuaJIT%202.1-2C2D72?logo=lua&logoColor=white)](https://www.lua.org/)
[![Protocol](https://img.shields.io/badge/ACP-v1-4285F4)](https://antigravity.google/docs/ide/extensions/acp/)
[![License](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)

**English** | [简体中文](README_zh.md)

<br />
<br />

<img src="doc/assets/demo.gif" alt="agy.nvim 1080P live demo" width="100%" />

</div>

<details>
<summary>📸 More 1080P Screenshots (Floating UI, Split Layout, <code>@</code>/<code>/</code> Completion, Startup Picker, <code>?</code> Palette, Quota)</summary>

| Floating Dual-Pane & Plan/Tools | Side Split & Notifications |
| :---: | :---: |
| ![Floating Dual-Pane Chat](doc/assets/float-chat.png) | ![Split Layout](doc/assets/split-layout.png) |
| **`@` / `/` Anchored Completion** | **Startup Session Picker (`New` / `History`)** |
| ![Autocomplete Popup](doc/assets/ac-popup.png) | ![Startup Session Picker](doc/assets/startup-pick.png) |
| **`?` Searchable Shortcut Palette** | **5h / 7w Quota Usage Modal (`gu`)** |
| ![Shortcut Palette](doc/assets/help-palette.png) | ![Quota Usage Modal](doc/assets/usage-modal.png) |

</details>

---

## ✨ Features

- **Pure Lua, Zero Middleware**: Drives `agy acp --process-per-session` directly over stdio NDJSON JSON-RPC 2.0 via `vim.uv.spawn` — no Node.js or Python bridge required.
- **100% CLI Asset Reuse**: Automatically inherits your local `agy` OAuth session, global/project Rules, Skills, Hooks, and MCP servers.
- **Dual-Pane Split & Floating UI**: Toggle seamlessly between a side split (`right`/`left`) and a centered floating dual-pane layout (`:AgyLayout` / `gl`), with auto-resizing input, collapsible thinking blocks (`zt`), live tool/plan progress, background completion notifications, and non-blocking async loading indicators during session listing, history replay, and cold startup.
- **`@` Context Mentions & `/` Slash Commands**: Centered fuzzy completion popup above the input pane (powered by async `rg` scanning) for `@buffer`, `@diagnostics`, `@file`, `@file#L10-L20`, `@dir/` (with recursive drill-down), and `@rules:*`, alongside local quick commands (`/model`, `/mode`, `/effort`, `/usage`, `/restart`, `/new`, `/fork`, `/sessions`, ...) and server-provided CLI commands/skills.
- **5h / 7w Quota Visibility**: Displays active model group remaining quota (`5h XX% · 7w YY%`) in the chat winbar/float title with low-quota color alerts, plus `:AgyUsage` / `/usage` / `gu` floating breakdown with local reset timestamps.
- **Interactive `ask_question`, Permission & Picker Modals**: Centered rounded floating dialogs for `session/request_permission` (`1-9`, `y`/`n`, `<CR>`, `<Esc>`), agent `ask_question` prompts (single-select, multi-select with `<Space>`, custom `o` input, multi-question navigation, `ga` to reopen), and filterable pickers for models, modes (`default` / `accept-edits` / `auto` / `plan`), thinking effort (`thought_level`), and saved CLI sessions.
- **Persistent Preferences & History**: Automatically remembers your preferred model, thinking level, execution mode, and panel layout (`stdpath("state")/agy/prefs.json`), alongside persistent prompt history (`history.json`), one-key code block copy (`gy`), floating tool input/output/diff inspector (`K`), `:AgyRestart`, `DirChanged` workspace sync, and `:checkhealth agy`.
- **Deep Neovim Buffer Bridge**:
  - Send visual selections, current files, or buffer/line LSP diagnostics straight to the agent (`:AgySend`, `:AgyDiag`).
  - Handles `fs/read_text_file` directly from in-memory buffers (including unsaved edits).
  - Guards unsaved dirty buffers on `fs/write_text_file` with an explicit confirmation prompt (never silently overwrites) and auto-reloads clean buffers via `checktime`.
- **Full Session Lifecycle & Steering**: Supports creating, listing, loading, forking, cancelling, and mid-turn steering of sessions, plus a zero-overhead `lualine.nvim` status component.

---

## 📋 Requirements

- **Neovim** `>= 0.11.0` (tested on `0.12+`)
- **Antigravity CLI (`agy`)** available in your `PATH` (`agy acp --help` works) and signed in (or `GEMINI_API_KEY` configured)
- **Optional**:
  - [`ripgrep`](https://github.com/BurntSushi/ripgrep) (`rg`) for fast non-blocking workspace file scanning in `@` completion and `<C-g>` attachment picker (falls back to `globpath`)
  - A [Nerd Font](https://www.nerdfonts.com/) for winbar and status icons
  - [`nvim-lualine/lualine.nvim`](https://github.com/nvim-lualine/lualine.nvim) for statusline integration
  - [`folke/snacks.nvim`](https://github.com/folke/snacks.nvim) or [`rcarriga/nvim-notify`](https://github.com/rcarriga/nvim-notify) for enhanced `vim.notify` / `vim.ui.input` presentation

---

## 📦 Installation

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
		{ "<leader>aa", "<cmd>AgyToggle<cr>", desc = "Toggle AGY panel" },
		{ "<leader>af", "<cmd>AgyToggle float<cr>", desc = "Toggle AGY floating panel" },
		{ "<leader>as", ":AgySend<cr>", mode = { "n", "v" }, desc = "Send buffer/selection to AGY" },
		{ "<leader>ad", "<cmd>AgyDiag<cr>", desc = "Send LSP diagnostics to AGY" },
		{ "<leader>ah", "<cmd>AgySessions<cr>", desc = "Browse AGY sessions" },
	},
	opts = {},
}
```

<details>
<summary>Other package managers (<code>vim.pack</code> / <code>mini.deps</code>)</summary>

**Neovim 0.12+ built-in `vim.pack`:**

```lua
vim.pack.add({ "https://github.com/Garfield247/agy.nvim" })
require("agy").setup({})
```

**`mini.deps`:**

```lua
MiniDeps.add({ source = "Garfield247/agy.nvim" })
require("agy").setup({})
```

</details>

---

## ⚙️ Configuration

`agy.nvim` works out of the box with sensible defaults. Pass any overrides to `opts` (in `lazy.nvim`) or `require("agy").setup({ ... })`.

<details>
<summary>Default configuration (click to expand)</summary>

```lua
require("agy").setup({
	cmd = "agy", -- Executable name or absolute path
	args = { "acp", "--process-per-session" }, -- Arguments passed to `agy`
	env = nil, -- Optional table<string, string> of extra env vars
	lang = "en", -- UI language: "en" | "zh"
	stderr_max_lines = 500, -- Max stderr diagnostic lines retained in memory
	auto_checktime = true, -- Auto-reload clean open buffers after `fs/write_text_file`
	usage = {
		auto_refresh = true, -- Refresh 5h/7w quota on panel open & turn end (respecting ttl_sec)
		ttl_sec = 120, -- Cooldown between background `agy usage --json` calls
	},
	history = {
		persist = true, -- Persist prompt history to `stdpath("state")/agy/history.json`
		max_items = 100, -- Max prompt history entries kept
	},
	preferences = {
		persist = true, -- Remember last selected model / thought_level / mode / layout
		defaults = {
			model = nil, -- Optional default model ID fallback (e.g. "gemini-4-hydrogen")
			thought_level = nil, -- Optional default thinking level fallback (e.g. "high")
			mode = nil, -- Optional default execution mode fallback (e.g. "accept-edits")
		},
	},
	ui = {
		layout = "split", -- "split" | "float"
		status_position = "top", -- "top" | "bottom"
		position = "right", -- "right" | "left" (used in split layout)
		width = 0.42, -- < 1: ratio of screen width; >= 1: fixed columns
		float = {
			width = 0.82, -- < 1: ratio of screen width; >= 1: fixed columns
			height = 0.82, -- < 1: ratio of screen height; >= 1: fixed rows
			border = "rounded", -- "rounded" | "single" | "double" | "solid" | "none"
		},
		input_min_height = 3, -- Minimum prompt window height (rows)
		input_max_height = 10, -- Maximum auto-expanded prompt height (rows)
		show_thoughts = true, -- Render model reasoning blocks
		collapse_thoughts = false, -- Start with reasoning blocks collapsed (toggle with `zt`)
		auto_warmup = true, -- Silently warm up session & model list when opening panel
		startup_session = "new", -- First-open strategy: "new" | "pick" (New or History selector) | "resume_latest"
		notify_on_background_done = true, -- Notify when a turn finishes while panel is closed
		submit_on_enter_insert = false, -- Submit on `<CR>` in Insert mode (otherwise `<C-s>` or Normal `<CR>`)
		flush_interval_ms = 16, -- Streaming render throttle interval (ms)
		close_if_last_window = false, -- false | true / "quit" (quit tab/Neovim) | "enew" (close AGY to empty buffer)
	},
	keymaps = {
		send = "<CR>", -- Send prompt (Normal mode in input pane)
		send_insert = "<C-s>", -- Send prompt (Insert mode in input pane)
		cancel = "<C-c>", -- Cancel active turn & pending permissions
		close = "q", -- Close AGY panel and restore previous window focus
		switch_pane = "<Tab>", -- Switch focus between chat and prompt panes
		toggle_layout = "gl", -- Toggle between split and floating layouts
		toggle_thoughts = "zt", -- Fold/unfold reasoning blocks
		attach_file = "<C-g>", -- Pick & attach a workspace file/buffer as context
		clear_attachments = "gx", -- Clear staged context attachments
		switch_model = "gm", -- Switch active model
		switch_mode = "gM", -- Switch execution mode
		switch_effort = "gt", -- Switch reasoning effort (`thought_level`)
		sessions = "gs", -- Load a saved CLI session
		fork = "gf", -- Fork the current session
		new_session = "gn", -- Start a fresh session
		answer_question = "ga", -- Reopen pending `ask_question` modal
		copy_code = "gy", -- Copy fenced code block under cursor / latest
		inspect_tool = "K", -- Preview full tool call input/output/diff
		usage = "gu", -- Open 5h/7w quota modal
	},
})
```

</details>

### Lualine Integration

`require("agy").status` returns an empty string before a session starts (zero startup overhead) and displays the live phase, model, mode, and token usage once active:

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

### Highlight Groups

<details>
<summary>Customizable highlight groups (all defined with <code>default = true</code>)</summary>

All highlight groups respect user/colorscheme overrides and automatically re-apply on `ColorScheme`:

| Group | Usage |
| :--- | :--- |
| `AgyUserBadge` / `AgyAssistantBadge` | User and assistant role badges |
| `AgyThoughtHeader` / `AgyThoughtText` | Collapsible thinking block header and body |
| `AgyToolPending` / `AgyToolRunning` / `AgyToolDone` / `AgyToolFailed` | Tool execution status lines |
| `AgyPlanHeader` / `AgyPlanActive` / `AgyPlanDone` | Agent plan checklist |
| `AgyMention` / `AgySlashCmd` | `@` mentions and `/` commands in prompt input |
| `AgyWinbarTitle` / `AgyWinbarMeta` / `AgyWinbarBadge*` | Chat winbar & floating title status badges |
| `AgyQuotaOk` / `AgyQuotaWarn` / `AgyQuotaCrit` | 5h / 7w quota indicators & low-quota warnings |
| `AgyInputWinbar` / `AgyInputAttach` | Input title bar and staged attachment tags |
| `AgyFloatBorder` / `AgyInputFloatBorder` | Floating chat and prompt window borders |
| `AgyPermBorder` / `AgyPermTitle` / `AgyPermKey` / `AgyPermOption` | Permission & question approval dialogs |
| `AgyAskOptionSelected` | Checked options in `ask_question` multi-select dialog |

</details>

---

## 🚀 Usage

See `:help agy` inside Neovim for built-in Vimdoc documentation, and run `:checkhealth agy` to verify your environment.

### Commands

| Command | Description |
| :--- | :--- |
| `:AgyToggle [float\|split]` | Toggle the AGY panel (optionally forcing a layout) |
| `:AgyLayout [float\|split]` | Switch dynamically between `split` and `float` layouts |
| `:AgyStatusPos [top\|bottom]` | Switch status bar position between `top` and `bottom` |
| `:AgyLang [en\|zh]` | Switch UI language dynamically between English and Simplified Chinese |
| `:AgyOpen [float\|split]` | Open and focus the AGY prompt window |
| `:AgyClose` | Close the AGY panel and restore previous window focus |
| `:[range]AgySend [prompt]` | Attach current buffer or visual selection; submits immediately if `[prompt]` is given |
| `:AgyDiag[!] [prompt]` | Send LSP diagnostics for current buffer (`!` for current line only) |
| `:AgySessions` | Browse and load a saved AGY CLI session |
| `:AgyNew` | Start a fresh AGY session |
| `:AgyFork` | Fork the current AGY session |
| `:AgyModel` | Switch active AI model |
| `:AgyMode` | Switch execution mode (`default` / `accept-edits` / `auto` / `plan`) |
| `:AgyEffort` | Switch thinking effort level (`thought_level`) |
| `:AgyUsage` | Open the 5h / 7w account quota floating modal |
| `:AgyDiff` | Open native side-by-side diff review for tool file changes |
| `:AgyExport [path]` | Export current chat session as Markdown |
| `:AgyRestart` | Restart the `agy acp` background process and start a fresh session |
| `:AgyCancel` | Cancel the active turn and any pending permission dialogs |
| `:AgyLog` | Open a scratch split showing `agy acp` `stderr` logs |

### Panel Keymaps

| Key | Mode | Action |
| :--- | :--- | :--- |
| `<CR>` | Normal (Input) | Send prompt |
| `<C-s>` | Insert (Input) | Send prompt |
| `<C-p>` / `<C-n>` | Normal / Insert (Input) | Cycle persistent prompt history (or navigate completion popup) |
| `<C-j>` / `<C-k>` / `<Tab>` / `<C-e>` | Insert (`@`/`/` Popup) | Navigate items / apply selection (`<Tab>`/`<CR>`) / dismiss popup |
| `i` | Normal (Chat) | Jump to prompt input and enter Insert mode |
| `<Tab>` | Normal | Switch focus between chat and input panes |
| `q` | Normal | Close panel and return to previous window |
| `gl` | Normal | Toggle split / floating layout |
| `zt` | Normal | Fold / unfold thinking blocks |
| `gy` | Normal (Chat) | Copy fenced code block under cursor (or nearest block) |
| `gp` | Normal (Chat) | Apply fenced code block to previous editable buffer |
| `K` | Normal (Chat) | Inspect tool call input/output/diff details |
| `gd` | Normal (Chat) | Jump to file path or tool location under cursor |
| `gD` | Normal (Chat) | Open native side-by-side diff tab for tool edits (`q` closes) |
| `gr` | Normal (Chat) | Load last user prompt into input window to edit & resend |
| `gu` | Normal | Open 5h / 7w quota usage modal (`r` to force refresh) |
| `ga` | Normal | Reopen pending `ask_question` modal |
| `<C-g>` | Normal / Insert | Attach a workspace file or open buffer as context |
| `gx` | Normal | Clear staged context attachments |
| `<C-c>` | Normal / Insert | Cancel active turn |
| `gm` / `gM` / `gt` | Normal | Switch model / execution mode / thinking effort |
| `gs` / `gf` / `gn` | Normal | Load session / fork session / new session |
| `1-9` / `y` / `n` / `<Esc>` | Permission Dialog | Select option / allow once / reject once / cancel |
| `1-9` / `<Space>` / `o` / `<BS>` / `<Esc>` | Question Dialog | Select / toggle multi-select / custom input / previous question / hide (`ga` reopen) |

### `@` Context Mentions & `/` Slash Commands

Type `@` or `/` in the prompt window to trigger live fuzzy completion:

- **Context Mentions (`@`)**:
  - `@buffer` — Embed the previously active source buffer (including unsaved changes)
  - `@diagnostics` — Embed LSP diagnostics from the previously active buffer
  - `@git` / `@diff` / `@staged` — Embed workspace git status & recent commits, unstaged diff, or staged diff
  - `@quickfix` — Embed current Neovim quickfix list items
  - `@path/to/file` / `@path/to/file#L10-L20` — Embed a file or specific line range (uses in-memory buffer if open)
  - `@dir/` — Reference a workspace directory
  - `@rules:<name>` — Embed project or global rules (`AGENTS.md`, `.agents/rules/*.md`, `~/.gemini/config/rules/*.md`)
- **Slash Commands (`/`)**:
  - **Local shortcuts**: `/new`, `/clear`, `/fork`, `/sessions`, `/model`, `/mode`, `/effort`, `/usage`, `/export`, `/restart`, `/cancel`, `/log`
  - **Custom Prompt Templates (`prompts`)**: Built-in `/review`, `/tests`, `/explain` (auto-attaches `@buffer` if no `@` mention is given) + customizable entries in `setup({ prompts = ... })`
  - **Server commands & skills**: Dynamically populated from `agy acp` (`available_commands_update`)

### Preferences, Quota & Diagnostics

- **Preference Persistence** (`stdpath("state")/agy/prefs.json`): Switching model (`gm`), thinking effort (`gt`), execution mode (`gM`), or layout (`gl`) is saved automatically when `preferences.persist = true`. New sessions restore `model` first (to refresh model-specific `thought_level` options) before applying `thought_level` and `mode`; loaded historical sessions keep their own saved settings.
- **5h / 7w Quota (`:AgyUsage` / `/usage` / `gu`)**: Fetched asynchronously via `agy usage --json` with single-flight deduplication and a 120s cooldown (`usage.ttl_sec`). The chat winbar/float title tracks the active model group (`5h XX% · 7w YY%`) and escalates color at `≤ 20%` (warning) and `≤ 5%` (critical).
- **Environment Diagnostics (`:checkhealth agy`)**: Verifies Neovim version, `agy` & `agy acp` availability, `rg`, state directory permissions, saved preferences, and optional integrations.

---

## 🗺️ Roadmap

- [x] **v0.1 MVP**:
  - Pure Lua NDJSON async transport & bidirectional JSON-RPC 2.0 router
  - Full session FSM (`new` / `list` / `load` / `resume` / `fork` / `close` / `cancel` / `set_config_option`)
  - Dirty-buffer-aware `fs/read_text_file`, guarded `fs/write_text_file`, and floating `session/request_permission` dialogs
  - Dual-pane Split & Floating UI, async `@` / `/` completion popup, interactive `ask_question` modal, 5h/7w quota display, persistent preferences & history, async loading indicators, `:checkhealth agy`, and `lualine.nvim` status component
- [ ] **v0.2 Enhancements**:
  - Inline Diff hunk review (`Accept` / `Reject` per hunk inside Neovim buffers)
  - Lightweight built-in HTTP MCP server integration via `agy acp --ide-mcp-port`

---

## 🧪 Development & Testing

```bash
# Run the full headless test suite (unit + ACP integration tests)
nvim --headless -u scripts/minimal_init.lua -l tests/run_all.lua

# Check Lua code formatting (requires stylua)
stylua --check lua/ plugin/ tests/
```

For architecture design, ACP protocol contracts, and engineering guidelines, see [`project_wiki/README.md`](project_wiki/README.md).

---

## 📄 License

[MIT](LICENSE)
