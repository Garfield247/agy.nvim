#!/usr/bin/env python3
"""Real TUI PTY integration test for agy.nvim.

Spawns Neovim inside a 100x36 pseudo-terminal so `#vim.api.nvim_list_uis() == 1`,
exercising the real floating windows in select.lua, permission.lua, ask_question.lua,
loading.lua, ac_popup.lua, and chat.lua, plus user config compatibility.
"""

from __future__ import annotations

import fcntl
import json
import os
import pty
import select
import shutil
import struct
import subprocess
import sys
import tempfile
import termios
import time

REPO_ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def set_winsize(fd: int, rows: int, cols: int) -> None:
    fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack("HHHH", rows, cols, 0, 0))


def run_nvim_pty(args: list[str], script_lua: str, result_path: str, timeout: float = 15.0) -> dict:
    with tempfile.NamedTemporaryFile("w", suffix=".lua", delete=False) as tf:
        tf.write(script_lua)
        driver_path = tf.name

    master_fd, slave_fd = pty.openpty()
    set_winsize(slave_fd, 36, 100)

    env = os.environ.copy()
    env["TERM"] = "xterm-256color"
    env["AGY_PTY_RESULT"] = result_path

    proc = subprocess.Popen(
        ["nvim", *args, "-S", driver_path],
        stdin=slave_fd,
        stdout=slave_fd,
        stderr=slave_fd,
        cwd=REPO_ROOT,
        env=env,
        close_fds=True,
    )
    os.close(slave_fd)

    output_chunks = []
    deadline = time.monotonic() + timeout
    try:
        while proc.poll() is None:
            if time.monotonic() > deadline:
                proc.kill()
                raise TimeoutError(f"nvim PTY timed out after {timeout}s; raw={b''.join(output_chunks)[-800:]!r}")
            r, _, _ = select.select([master_fd], [], [], 0.05)
            if master_fd in r:
                try:
                    data = os.read(master_fd, 4096)
                    if data:
                        output_chunks.append(data)
                except OSError:
                    break
        # Drain remaining bytes
        while True:
            r, _, _ = select.select([master_fd], [], [], 0.05)
            if master_fd not in r:
                break
            try:
                data = os.read(master_fd, 4096)
                if not data:
                    break
                output_chunks.append(data)
            except OSError:
                break
    finally:
        os.close(master_fd)
        if os.path.exists(driver_path):
            os.remove(driver_path)

    if proc.returncode != 0:
        raise RuntimeError(f"nvim exited with {proc.returncode}; raw={b''.join(output_chunks)[-800:]!r}")

    with open(result_path, "r", encoding="utf-8") as rf:
        return json.load(rf)


def test_real_floating_modals_and_keymaps() -> None:
    res_fd, res_path = tempfile.mkstemp(suffix=".json")
    os.close(res_fd)
    try:
        lua_driver = r"""
local config = require("agy.config")
config.setup({
	ui = { layout = "float", auto_warmup = false },
	usage = { auto_refresh = false },
	history = { persist = false },
	preferences = { persist = false },
})

local results = { ui_count = #vim.api.nvim_list_uis() }
local function feed(keys)
	local termcodes = vim.api.nvim_replace_termcodes(keys, true, false, true)
	vim.api.nvim_feedkeys(termcodes, "mx", false)
end

-- 1. Test real select.lua floating window (j + <CR>, and 2 shortcut)
local select_ui = require("agy.ui.select")
local sel_1 = nil
select_ui.open({ "Alpha", "Beta", "Gamma" }, { prompt = "Pick Letter" }, function(item)
	sel_1 = item
end)
results.select_win_open = vim.api.nvim_win_get_config(0).relative == "editor"
feed("j<CR>")
results.select_jk_cr = sel_1

local sel_2 = nil
select_ui.open({ "First", "Second", "Third" }, { prompt = "Quick Num" }, function(item)
	sel_2 = item
end)
feed("3")
results.select_num_key = sel_2

-- 2. Test real permission.lua floating window (y -> allow_once, n -> reject_once)
local perm_ui = require("agy.ui.permission")
local perm_choice = nil
perm_ui.prompt({
	toolCall = { title = "Write foo.lua", kind = "edit" },
	options = {
		{ optionId = "allow-once", name = "Allow once", kind = "allow_once" },
		{ optionId = "reject-once", name = "Deny", kind = "reject_once" },
	},
}, function(c)
	perm_choice = c and c.optionId or nil
end)
results.perm_win_open = vim.api.nvim_win_get_config(0).relative == "editor"
feed("y")
results.perm_y_choice = perm_choice

local perm_deny = "unset"
perm_ui.prompt({
	toolCall = { title = "Run rm", kind = "execute" },
	options = {
		{ optionId = "allow-once", name = "Allow once", kind = "allow_once" },
		{ optionId = "reject-once", name = "Deny", kind = "reject_once" },
	},
}, function(c)
	perm_deny = c and c.optionId or "nil"
end)
feed("n")
results.perm_n_choice = perm_deny

-- 3. Test real ask_question.lua floating wizard (2 questions: multi-select <Space> + j + <Space> + <CR>, then 2)
local ask_ui = require("agy.ui.ask_question")
local ask_prompt, ask_display = nil, nil
ask_ui.prompt({
	id = "pty-ask-1",
	questions = {
		{ question = "Pick modules", is_multi_select = true, options = { "Core", "UI", "Docs" } },
		{ question = "Pick target", is_multi_select = false, options = { "Fast", "Safe" } },
	},
}, function(p, d)
	ask_prompt, ask_display = p, d
end)
results.ask_win_open = vim.api.nvim_win_get_config(0).relative == "editor"
feed("<Space>jj<Space><CR>2")
results.ask_prompt = ask_prompt
results.ask_display = ask_display

-- 4. Test real loading.lua toast visibility after delay
local loading = require("agy.ui.loading")
local loader = loading.start("Syncing...", { delay_ms = 0 })
results.loading_visible = loader:is_visible()
loader:update("Almost done...")
loader:stop()
results.loading_stopped = not loader:is_visible()

-- 5. Test real float ChatUI + ac_popup + gl layout switch + q focus restore
local session_mod = require("agy.session")
local chat_mod = require("agy.ui.chat")
local sess = session_mod.new({ cwd = vim.uv.cwd() })
local ui = chat_mod.new(sess, { switch_model = function() results.slash_model_ran = true end })
local origin_win = vim.api.nvim_get_current_win()
ui:open(true, "float")
results.chat_float_open = ui:is_open() and vim.api.nvim_win_get_config(ui.chat_win).relative == "editor"

-- Pre-warm workspace cache, then drive real Insert-mode typing through the main event loop
require("agy.mentions").scan_workspace_async(vim.uv.cwd(), function()
	vim.api.nvim_set_current_win(ui.input_win)
	vim.api.nvim_input("i@ui/ch")
	vim.defer_fn(function()
		results.ac_popup_opened_on_typing = ui.ac_popup:is_open()
		results.ac_popup_item_count = #ui.ac_popup.items
		vim.api.nvim_input("<CR><Esc>")
		vim.defer_fn(function()
			results.input_after_accept = vim.api.nvim_buf_get_lines(ui.input_buf, 0, 1, false)[1]
			feed("gl")
			vim.defer_fn(function()
				results.layout_after_gl = ui.layout
				results.open_after_gl = ui:is_open()
				feed("gl")
				vim.defer_fn(function()
					results.layout_after_gl2 = ui.layout
					results.open_after_gl2 = ui:is_open()

					-- Press ? in Normal mode to open shortcut palette, type "split" to filter, press <CR> to toggle layout
					vim.api.nvim_input("?")
					vim.defer_fn(function()
						results.palette_opened = vim.api.nvim_win_get_config(0).relative == "editor"
							and vim.fn.mode() == "i"
						vim.api.nvim_input("layout")
						vim.defer_fn(function()
							vim.api.nvim_input("<CR>")
							vim.defer_fn(function()
								results.layout_after_palette = ui.layout
								results.open_after_palette = ui:is_open()

								-- Press ? again, filter by key "gm", press <CR> to trigger switch_model
								vim.api.nvim_input("?")
								vim.defer_fn(function()
									vim.api.nvim_input("gm")
									vim.defer_fn(function()
										vim.api.nvim_input("<CR>")
										vim.defer_fn(function()
											-- 当前处于 split 布局：先测 split bottom statusline，再切回 float 验证 footer 与中文渲染
											ui:toggle_status_position("bottom")
											results.split_bottom_ok = (vim.wo[ui.chat_win].winbar == "" and vim.wo[ui.chat_win].statusline:find("AgyWinbar", 1, true) ~= nil)
											ui:toggle_layout("float")
											local ccfg_bot = vim.api.nvim_win_get_config(ui.chat_win)
											results.bottom_footer_ok = (ccfg_bot.footer ~= nil and ccfg_bot.title == nil)
											ui:toggle_lang("zh")
											local ccfg_zh = vim.api.nvim_win_get_config(ui.chat_win)
											local zh_footer_txt = ccfg_zh.footer and ccfg_zh.footer[1] and ccfg_zh.footer[1][1] or ""
											local zh_chat_txt = table.concat(vim.api.nvim_buf_get_lines(ui.chat_buf, 0, -1, false), "\n")
											results.zh_footer_ok = (zh_footer_txt:find("空闲", 1, true) ~= nil)
											results.zh_chat_ok = (zh_chat_txt:find("已就绪", 1, true) ~= nil)

											feed("q")
											results.closed_cleanly = not ui:is_open()
											results.focus_restored = (vim.api.nvim_get_current_win() == origin_win)

											local out_f = assert(io.open(vim.env.AGY_PTY_RESULT, "wb"))
											out_f:write(vim.json.encode(results))
											out_f:close()
											vim.cmd("qa!")
										end, 80)
									end, 80)
								end, 80)
							end, 80)
						end, 80)
					end, 80)
				end, 60)
			end, 60)
		end, 150)
	end, 200)
end)
"""
        res = run_nvim_pty(["-u", "scripts/minimal_init.lua"], lua_driver, res_path)
        assert res["ui_count"] == 1, f"expected active UI, got {res}"
        assert res["select_win_open"] is True
        assert res["select_jk_cr"] == "Beta", res
        assert res["select_num_key"] == "Third", res
        assert res["perm_win_open"] is True
        assert res["perm_y_choice"] == "allow-once", res
        assert res["perm_n_choice"] == "reject-once", res
        assert res["ask_win_open"] is True
        assert "Q1 (Pick modules): 1. Core; 3. Docs" in res["ask_prompt"], res
        assert "Q2 (Pick target): 2. Safe" in res["ask_prompt"], res
        assert res["loading_visible"] is True
        assert res["loading_stopped"] is True
        assert res["chat_float_open"] is True
        assert res["ac_popup_opened_on_typing"] is True, res
        assert "lua/agy/ui/chat.lua" in res["input_after_accept"], res
        assert res["layout_after_gl"] == "split", res
        assert res["open_after_gl"] is True, res
        assert res["layout_after_gl2"] == "float", res
        assert res["open_after_gl2"] is True, res
        assert res["palette_opened"] is True, res
        assert res["layout_after_palette"] == "split", res
        assert res["open_after_palette"] is True, res
        assert res["slash_model_ran"] is True, res
        assert res["split_bottom_ok"] is True, res
        assert res["bottom_footer_ok"] is True, res
        assert res["zh_footer_ok"] is True, res
        assert res["zh_chat_ok"] is True, res
        assert res["closed_cleanly"] is True
        assert res["focus_restored"] is True
        print("[PASS] pty_ui_test :: real_floating_modals_and_keymaps")
    finally:
        if os.path.exists(res_path):
            os.remove(res_path)


def test_user_real_config_pty() -> None:
    res_fd, res_path = tempfile.mkstemp(suffix=".json")
    os.close(res_fd)
    try:
        lua_driver = r"""
local agy = require("agy")
agy.setup({
	lang = "zh",
	ui = { layout = "float", status_position = "bottom", startup_session = "new", auto_warmup = false },
	usage = { auto_refresh = false },
	history = { persist = false },
	preferences = { persist = false },
})
local origin = vim.api.nvim_get_current_win()
vim.cmd("AgyToggle")
local cur_buf = vim.api.nvim_get_current_buf()
local cur_win = vim.api.nvim_get_current_win()
local results = {
	ui_count = #vim.api.nvim_list_uis(),
	prompt_ft = vim.bo[cur_buf].filetype,
	blink_disabled = vim.b[cur_buf].completion == false,
	is_float = vim.api.nvim_win_get_config(cur_win).relative == "editor",
	input_has_footer = vim.api.nvim_win_get_config(cur_win).footer ~= nil,
	has_errmsg = vim.v.errmsg ~= "",
	errmsg = vim.v.errmsg,
}
vim.cmd("AgyClose")
results.focus_restored = (vim.api.nvim_get_current_win() == origin)
local out_f = assert(io.open(vim.env.AGY_PTY_RESULT, "wb"))
out_f:write(vim.json.encode(results))
out_f:close()
vim.cmd("qa!")
"""
        res = run_nvim_pty([], lua_driver, res_path, timeout=20.0)
        assert res["ui_count"] == 1, res
        assert res["prompt_ft"] == "agy_prompt", res
        assert res["blink_disabled"] is True, res
        assert res["is_float"] is True, res
        assert res["input_has_footer"] is True, res
        assert res["has_errmsg"] is False, f"unexpected errmsg: {res['errmsg']}"
        assert res["focus_restored"] is True, res
        print("[PASS] pty_ui_test :: user_real_config_pty")
    finally:
        if os.path.exists(res_path):
            os.remove(res_path)


if __name__ == "__main__":
    if not shutil.which("nvim"):
        print("nvim executable not found", file=sys.stderr)
        sys.exit(1)
    test_real_floating_modals_and_keymaps()
    test_user_real_config_pty()

    # Verify close_if_last_window = "quit" exits real Neovim automatically when last non-AGY window closes
    res_fd, res_path = tempfile.mkstemp(suffix=".json")
    os.close(res_fd)
    try:
        auto_quit_lua = r"""
local config = require("agy.config")
config.setup({
	ui = { layout = "split", close_if_last_window = "quit", auto_warmup = false },
	usage = { auto_refresh = false },
	history = { persist = false },
	preferences = { persist = false },
})
local code_win = vim.api.nvim_get_current_win()
local sess = require("agy.session").new({ cwd = vim.uv.cwd() })
local ui = require("agy.ui.chat").new(sess)
ui:open(false, "split")
vim.defer_fn(function()
	local out_f = assert(io.open(vim.env.AGY_PTY_RESULT, "wb"))
	out_f:write(vim.json.encode({ opened = ui:is_open(), layout = ui.layout }))
	out_f:close()
	-- Close the only normal window without calling :qa!; Neovim must auto-exit on its own
	vim.api.nvim_win_close(code_win, false)
end, 80)
"""
        res = run_nvim_pty(["-u", "scripts/minimal_init.lua"], auto_quit_lua, res_path, timeout=8.0)
        assert res["opened"] is True and res["layout"] == "split", res
        print("[PASS] pty_ui_test :: close_if_last_window_quit_exits_cleanly")
    finally:
        if os.path.exists(res_path):
            os.remove(res_path)

    # Verify startup_session = "pick" opens selector above panel; <Esc> preserves panel, selecting 1 starts new session
    res_fd2, res_path2 = tempfile.mkstemp(suffix=".json")
    os.close(res_fd2)
    try:
        startup_pick_lua = r"""
local config = require("agy.config")
config.setup({
	lang = "zh",
	ui = { layout = "float", startup_session = "pick", auto_warmup = false },
	usage = { auto_refresh = false },
	history = { persist = false },
	preferences = { persist = false },
})
local picker = require("agy.ui.picker")
local sess = require("agy.session").new({ cwd = vim.uv.cwd() })
local picked_new = false
sess.list_sessions = function(_, cb)
	vim.defer_fn(function()
		cb(nil, {
			{ sessionId = "hist_1", cwd = vim.uv.cwd(), title = "History Thread", updatedAt = "2026-12-31T09:00:00Z" },
		})
	end, 20)
end
sess.new_session = function(_, _, cb)
	picked_new = true
	cb(nil, "new_123")
end
local ui
ui = require("agy.ui.chat").new(sess, {
	startup_session = function(mode, on_settled)
		picker.startup_session(sess, mode, {
			is_still_active = function() return ui:is_open() end,
			on_done = function()
				on_settled(true)
				if ui:is_open() then ui:focus_input(false) end
			end,
			on_cancel = function()
				on_settled(false)
				if ui:is_open() then ui:focus_input(false) end
			end,
		})
	end,
})
ui:open(true, "float")
vim.defer_fn(function()
	local sel_win = vim.api.nvim_get_current_win()
	local sel_cfg = vim.api.nvim_win_get_config(sel_win)
	local sel_lines = table.concat(vim.api.nvim_buf_get_lines(vim.api.nvim_get_current_buf(), 0, -1, false), "\n")
	-- Cancel first with <Esc>: panel remains open and input_win focused
	vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<Esc>", true, false, true), "mx", false)
	local cancel_open = ui:is_open()
	local cancel_win_ok = (vim.api.nvim_get_current_win() == ui.input_win)
	ui:close()

	-- Reopen and pick 1 (+ 新建会话)
	ui:open(true, "float")
	vim.defer_fn(function()
		vim.api.nvim_input("1")
		vim.defer_fn(function()
			local out_f = assert(io.open(vim.env.AGY_PTY_RESULT, "wb"))
			out_f:write(vim.json.encode({
				modal_open = sel_cfg.relative == "editor",
				has_new_opt = sel_lines:find("新建会话", 1, true) ~= nil,
				has_hist_opt = sel_lines:find("History Thread", 1, true) ~= nil,
				cancel_open = cancel_open,
				cancel_win_ok = cancel_win_ok,
				picked_new = picked_new,
			}))
			out_f:close()
			vim.cmd("qa!")
		end, 60)
	end, 80)
end, 80)
"""
        res2 = run_nvim_pty(["-u", "scripts/minimal_init.lua"], startup_pick_lua, res_path2, timeout=8.0)
        assert res2["modal_open"] is True, res2
        assert res2["has_new_opt"] is True and res2["has_hist_opt"] is True, res2
        assert res2["cancel_open"] is True and res2["cancel_win_ok"] is True, res2
        assert res2["picked_new"] is True, res2
        print("[PASS] pty_ui_test :: startup_session_pick_modal_real_pty")
    finally:
        if os.path.exists(res_path2):
            os.remove(res_path2)
    print("===> pty_ui_test: 2/2 passed")
