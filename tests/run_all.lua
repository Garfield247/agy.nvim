-- 全量无头测试聚合运行器
local suites = {
	"tests/transport_spec.lua",
	"tests/rpc_spec.lua",
	"tests/broker_spec.lua",
	"tests/session_e2e_spec.lua",
	"tests/context_spec.lua",
	"tests/mentions_spec.lua",
	"tests/usage_spec.lua",
	"tests/ask_question_spec.lua",
	"tests/history_spec.lua",
	"tests/prefs_spec.lua",
	"tests/loading_spec.lua",
	"tests/health_spec.lua",
	"tests/ui_spec.lua",
	"tests/i18n_spec.lua",
	"tests/init_spec.lua",
}

for _, path in ipairs(suites) do
	dofile(path)
end
io.write(string.format("\nALL %d SUITES PASSED\n", #suites))
