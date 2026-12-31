local h = require("helpers")
local broker = require("agy.broker")

h.run_suite("broker_spec", {
	{
		"read_text_file_prefers_unsaved_buffer_and_slices_lines",
		function()
			local tmp = vim.fn.tempname() .. ".lua"
			local f = assert(io.open(tmp, "wb"))
			f:write("disk_1\ndisk_2\ndisk_3\n")
			f:close()

			-- 打开到缓冲区并做未保存修改
			vim.cmd("edit " .. vim.fn.fnameescape(tmp))
			local buf = vim.api.nvim_get_current_buf()
			vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "mem_1", "mem_2", "mem_3", "mem_4" })
			h.assert_true(vim.bo[buf].modified, "buffer must be marked modified")

			local b = broker.new()
			local res1, err1
			b:handle_read_text_file({ path = tmp, line = 2, limit = 2 }, function(r, e)
				res1, err1 = r, e
			end)
			h.assert_eq(nil, err1)
			h.assert_eq("mem_2\nmem_3", res1.content)

			-- 故障证伪用例：无确认直接拒绝覆盖脏 Buffer，磁盘与内存内容均不可被破坏
			local denied_b = broker.new({
				confirm_overwrite = function(_, decide)
					decide(false)
				end,
			})
			local w_res, w_err
			denied_b:handle_write_text_file({ path = tmp, content = "corrupted" }, function(r, e)
				w_res, w_err = r, e
			end)
			h.assert_eq(nil, w_res)
			h.assert_eq(-32003, w_err.code)

			local rf = assert(io.open(tmp, "rb"))
			local on_disk = rf:read("*a")
			rf:close()
			h.assert_eq("disk_1\ndisk_2\ndisk_3\n", on_disk)

			vim.cmd("bwipeout! " .. buf)
			os.remove(tmp)
		end,
	},
	{
		"write_text_file_creates_parent_and_updates_clean_buffer",
		function()
			local dir = vim.fn.tempname()
			local target = dir .. "/nested/hello.txt"

			local b = broker.new()
			local w_res, w_err
			b:handle_write_text_file({ path = target, content = "alpha\nbeta\n" }, function(r, e)
				w_res, w_err = r, e
			end)
			h.assert_eq(nil, w_err)
			h.assert_true(w_res ~= nil, "expected empty dict result")

			local r_res, r_err
			b:handle_read_text_file({ path = target }, function(r, e)
				r_res, r_err = r, e
			end)
			h.assert_eq(nil, r_err)
			h.assert_eq("alpha\nbeta\n", r_res.content)

			vim.fn.delete(dir, "rf")
		end,
	},
	{
		"permission_request_selected_and_bulk_cancel_outcomes",
		function()
			local captured_pending_counts = {}
			local b = broker.new({
				on_permission_state_change = function(cnt)
					table.insert(captured_pending_counts, cnt)
				end,
				prompt_permission = function(params, decide)
					if params.toolCall.title == "auto_select" then
						decide(params.options[1])
					end
					-- 第二条故意保持挂起，测试 cancel_all_permissions 批量释放
				end,
			})

			local reply1, reply2
			b:handle_request_permission({
				toolCall = { title = "auto_select", kind = "edit" },
				options = { { optionId = "allow-once", name = "Allow once", kind = "allow_once" } },
			}, function(r)
				reply1 = r
			end)

			h.assert_eq({
				outcome = {
					outcome = "selected",
					optionId = "allow-once",
				},
			}, reply1)

			b:handle_request_permission({
				toolCall = { title = "hang_then_cancel", kind = "execute" },
				options = { { optionId = "allow-once", name = "Allow once", kind = "allow_once" } },
			}, function(r)
				reply2 = r
			end)

			h.assert_eq(1, b:pending_permission_count())
			b:cancel_all_permissions()
			h.assert_eq(0, b:pending_permission_count())
			h.assert_eq({
				outcome = {
					outcome = "cancelled",
				},
			}, reply2)

			-- 空选项时也必须立即回传 cancelled，防止挂死
			local reply3
			b:handle_request_permission({
				toolCall = { title = "empty_opts", kind = "execute" },
				options = {},
			}, function(r)
				reply3 = r
			end)
			h.assert_eq({ outcome = { outcome = "cancelled" } }, reply3)
		end,
	},
	{
		"write_text_file_accept_overwrite_and_error_codes",
		function()
			local tmp = vim.fn.tempname() .. ".lua"
			local f = assert(io.open(tmp, "wb"))
			f:write("old_disk\n")
			f:close()

			vim.cmd("edit " .. vim.fn.fnameescape(tmp))
			local buf = vim.api.nvim_get_current_buf()
			vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "unsaved_edit" })
			h.assert_true(vim.bo[buf].modified)

			local b = broker.new({
				confirm_overwrite = function(_, decide)
					decide(true)
				end,
			})
			local w_res, w_err
			b:handle_write_text_file({ path = tmp, content = "accepted_new\n" }, function(r, e)
				w_res, w_err = r, e
			end)
			h.assert_eq(nil, w_err)
			h.assert_true(w_res ~= nil)
			h.assert_eq(false, vim.bo[buf].modified, "modified flag must reset after confirmed overwrite")

			-- 缺失参数返回 -32602，不存在文件返回 -32001
			local bad_res, bad_err
			b:handle_read_text_file({}, function(r, e)
				bad_res, bad_err = r, e
			end)
			h.assert_eq(nil, bad_res)
			h.assert_eq(-32602, bad_err.code)

			local nf_res, nf_err
			b:handle_read_text_file({ path = "/tmp/definitely_missing_agy_test_file_12345.txt" }, function(r, e)
				nf_res, nf_err = r, e
			end)
			h.assert_eq(nil, nf_res)
			h.assert_eq(-32001, nf_err.code)

			vim.cmd("bwipeout! " .. buf)
			os.remove(tmp)
		end,
	},
})
