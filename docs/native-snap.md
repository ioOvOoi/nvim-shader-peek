# 参数快照、比较与恢复

在自己的 `setup` 中接线一次（不需要改插件公共入口）：

```lua
require("shader-peek.snapshot").register()
-- 可选：require("shader-peek.snapshot").register({ open_quickfix = false })
-- 或在 register 前设置 vim.g.shader_peek_snap = { open_quickfix = false }
```

在 shader buffer 中：

```vim
:ShaderPeekSnapshot A
" 修改参数后
:ShaderPeekSnapshot B
:ShaderPeekCompare A B
:ShaderPeekCompare A
:ShaderPeekCompare initial current
:ShaderPeekCompare disk current
:ShaderPeekCompare switch A B
:ShaderPeekRestore A
```

比较结果按参数名排列并写入 quickfix，默认打开 quickfix；`open_quickfix = false` 只写入不打开。`current` 是当前 buffer；`disk` 每次读取当前文件磁盘内容；`initial` 是注册时已加载且未修改的 buffer，或注册后 `BufReadPost` 读取的内容。注册前已修改且未捕获初始值的 buffer 无法回溯，比较时会报错。命名快照属于各 buffer 的当前 Neovim 会话，退出或删除 buffer 后不保留；保存同名快照会覆盖。

支持单行、静态可求值的 `float a = 1.0;`、`float3 a = float3(...)`、`#define` 和 ShaderLab 属性默认值。无法静态求值的表达式、多行声明、混有块注释的行不采集；同名声明会报冲突。恢复只修改快照所含参数的值，保留其他文本；目标缺失、重名或声明变化时整个操作拒绝，不做部分写入。成功恢复的多处改动可用一次 `u` 撤销。A/B 切换要求当前所有识别出的参数恰好等于 A 或 B，存在其他参数改动时拒绝切换；可先保存为另一个快照或显式恢复。

Lua 接口：`save(bufnr, name)`、`restore(bufnr, name)`（返回 `true` 或 `false, reason`）、`compare(bufnr, left, right)`（返回 `{name, old, new, row}` 数组，行号从 0 开始）、`switch(bufnr, a, b)`、`capture_initial(bufnr)`（首次调用生效）和 `register(opts)`。`bufnr` 为 `nil` 或 `0` 时使用当前 buffer。名称 `current`、`initial`、`disk` 保留用于比较；其他名称为该 buffer 的命名快照。比较无法读取的数据或快照不存在时抛出错误；命令会显示错误通知。
