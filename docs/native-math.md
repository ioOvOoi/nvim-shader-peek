# 静态数值诊断

在插件的 `setup()` 中调用一次：

```lua
require("shader-peek.diagnostics").register()
```

在支持的 shader 文件中执行 `:ShaderPeekDiagnose`，结果写入 Neovim 的 `vim.diagnostic`；可用 `:lua vim.diagnostic.open_float()` 查看。再次执行会替换当前缓冲区的上次结果。需要安装对应文件类型的 Tree-sitter parser；无 parser 时 Neovim 会报告错误。

也可在 Lua 中调用：

```lua
local math_diag = require("shader-peek.diagnostics")
local results = math_diag.run(0) -- 0 表示当前缓冲区
vim.diagnostic.reset(math_diag.namespace, 0) -- 清除本模块结果
```

默认检查可静态求得的零除数或取模除数、负数开方、非正数对数和倒数平方根、零向量归一化、非递增的 smoothstep 边界、half 初始化时超出 binary16 有限范围或小于最小非零值，以及右操作数为 1 的乘除和为 0 的加减。恒等运算是提示，其他为警告。未知表达式不会被当成确定的错误。

配置可通过 `vim.g.shader_peek_math` 或显式参数传入；显式参数优先。各项设为 `false` 可关闭：

```lua
vim.g.shader_peek_math = { redundant = false, half_precision = false }
-- 或注册时固定配置：
require("shader-peek.diagnostics").register({ redundant = false })
-- 单次调用也可指定：
require("shader-peek.diagnostics").run(0, { division_zero = false })
```

可用键为 `division_zero`、`negative_sqrt`、`invalid_domain`、`zero_vector`、`smoothstep_bounds`、`half_precision` 和 `redundant`。

`require("shader-peek.eval").eval_text_interval(expr, env)` 和 `eval_interval(node, bufnr, env)` 可推导标量结果，包括部分 `pow`、`lerp`/`mix`、向量 `dot` 和 `clamp`；不支持或无法确定时返回 `ok = false`。区间仅是保守估计，不能替代着色器编译器的类型和控制流分析。

当前诊断只计算表达式内可求值的常量，不追踪变量赋值、预处理条件或运行期值；half 检查仅覆盖明确的 half 声明初始化，不模拟所有 GPU 的 half 舍入。诊断按需执行，不随编辑自动刷新。
