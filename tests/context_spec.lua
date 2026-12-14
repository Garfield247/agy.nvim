local h = require("helpers")
local context = require("agy.context")

h.run_suite("context_spec", {
	{
		"collect_buffer_range_with_utf8_and_mime",
		function()
			local tmp = vim.fn.tempname() .. ".lua"
			local f = assert(io.open(tmp, "wb"))
			f:write("-- 第一行注释\nlocal a = 1\nlocal b = '中文内容'\nreturn a\n")
			f:close()

			vim.cmd("edit " .. vim.fn.fnameescape(tmp))
			local buf = vim.api.nvim_get_current_buf()
			vim.bo[buf].filetype = "lua"

			local block, tag = context.collect_buffer(buf, 2, 3)
			h.assert_eq("resource", block.type)
			h.assert_eq("text/x-lua", block.resource.mimeType)
			h.assert_eq("local a = 1\nlocal b = '中文内容'", block.resource.text)
			h.assert_contains("#L2-L3", block.resource.uri)
			h.assert_contains("#L2-L3", tag)

			-- 越界行号应被安全钳位
			local clamped = context.collect_buffer(buf, -5, 999)
			h.assert_contains("-- 第一行注释", clamped.resource.text)
			h.assert_contains("return a", clamped.resource.text)

			vim.cmd("bwipeout! " .. buf)
			os.remove(tmp)
		end,
	},
	{
		"collect_diagnostics_formats_lsp_errors_and_handles_empty",
		function()
			local buf = vim.api.nvim_create_buf(false, true)
			vim.bo[buf].filetype = "go"
			vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "package main", "func main() { x := 1 }" })

			-- 无诊断时返回明确提示，不伪造空块
			local empty_blocks, empty_msg = context.collect_diagnostics(buf, false)
			h.assert_eq(nil, empty_blocks)
			h.assert_contains("No diagnostics", empty_msg)

			local ns = vim.api.nvim_create_namespace("agy_test_diag")
			vim.diagnostic.set(ns, buf, {
				{
					lnum = 1,
					col = 14,
					severity = vim.diagnostic.severity.ERROR,
					source = "gopls",
					message = "x declared and not used",
				},
			})

			local blocks, summary = context.collect_diagnostics(buf, false)
			h.assert_eq(2, #blocks)
			h.assert_contains("ERROR L2:15 [gopls] x declared and not used", blocks[1].text)
			h.assert_eq("text/x-go", blocks[2].resource.mimeType)
			h.assert_contains("1 diagnostics", summary)

			vim.diagnostic.reset(ns, buf)
			vim.api.nvim_buf_delete(buf, { force = true })
		end,
	},
})
