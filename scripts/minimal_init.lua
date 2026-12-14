-- 无头测试最小化初始化脚本：仅挂载当前仓库目录，隔离用户个人配置
local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")
vim.opt.rtp:prepend(root)
vim.opt.swapfile = false
vim.opt.shadafile = "NONE"

package.path = table.concat({
	root .. "/lua/?.lua",
	root .. "/lua/?/init.lua",
	root .. "/tests/?.lua",
	package.path,
}, ";")
