# Probe、Plot 与 Functions

这是纯 Lua 的临时探测工具，不修改 shader 源码。先正常调用 `require('shader-peek').setup(...)`，再注册命令：

```lua
require('shader-peek').setup({})
require('shader-peek.lab').register()
```

## 临时输入与预设

`:ShaderPeekProbe` 打开输入面板。光标移到变量行按回车编辑；`a` 新增变量；`[` / `]` 切换预设；`r` 刷新；`R` 恢复；`q` 关闭。值可填数字、常量表达式、`(0.5,0.5,0,0)` 或 `float3(1,0,0)`。例如 `1.0/3.0`；整数表达式按 shader 整数规则求值。

`:ShaderPeekProbePreset edge` 应用预设（支持命令补全）；`:ShaderPeekProbeRefresh` 刷新；`:ShaderPeekProbeRestore` 清除所有临时输入并恢复基础值。关闭面板不会清除临时输入。临时输入是整个 Neovim 会话共享的，不写配置文件；优先于配置值和 ShaderLab Properties 默认值。实际渲染需要正常启用插件的 probe 功能。刷新通过 `require('shader-peek').refresh(bufnr)` 调用公共接口。

内置预设为 `center`、`edge`、`lit`、`unlit`；应用预设会替换整张临时输入表。手动编辑后当前预设名称保留，表示编辑基于哪个预设。

## 曲线、游标、扫描

`:ShaderPeekLab x x*x` 绘制两条表达式；命令参数用空格分隔，表达式内部不要写空格。窗口显示同一坐标范围的叠加图和逐条曲线图；`h` / `l` 移动游标，显示每条曲线的 y 和数值斜率（有限差分），`q` 关闭。无法求值的采样被跳过，游标处错误显示 `?` 和原因。曲线使用现有表达式求值器，输入变量默认为 `x`，其他变量使用当前 Probe 输入。

`:ShaderPeekSweep pow(x,k) k 1 3 3` 在 `x=0.5` 时扫描 k 从 1 到 3 的三个点，列出结果、趋势和 sparkline。扫描遇到无法求值或非标量结果会报错；步数范围 2..200。`:ShaderPeekFuncs` 打开函数速查，选中一行按回车绘制示例。

## 配置与 Lua 接口

配置放在 `vim.g.shader_peek_probe`，也可以直接给 Lua 函数传参数，显式参数覆盖全局对应项：

```lua
vim.g.shader_peek_probe = {
  presets = { sunset = { time = 2, uv = { 0.2, 0.8, 0, 0 } } },
  plot = {
    curves = { { label = '幂', expr = 'pow(x,2)' }, { label = '线性', expr = 'x' } },
    x_min = 0, x_max = 1, x = 0.5, cols = 40, rows = 4,
  },
  sweep = { expr = 'pow(x,k)', var = 'k', from = 1, to = 3, steps = 5, x = 0.5 },
}
local lab = require('shader-peek.lab')
lab.open_probe()
lab.open_plot({ curves = { { label = '平方', expr = 'x*x' } } })
lab.open_sweep({ expr = 'x+k', var = 'k', from = 0, to = 1, steps = 5 })
lab.open_functions()
```

`lab.plot(opts)`、`lab.slope(expr, x, opts)`、`lab.sweep(opts)` 返回带 `ok` 和错误原因的结果表，可用于脚本。`lab.set_input(name, value)`、`lab.apply_preset(name)`、`lab.restore()` 管理临时值。`lab.functions()` 返回速查条目。`probe.inputs(bufnr)` 获取合并后的值；`probe.get_overrides()` 返回临时输入的副本。

绘图只支持现有求值器接受的表达式，斜率是数值近似，在不连续点附近不代表解析导数。绘图区域采样数为每列两个点，不能保证发现所有窄峰或不连续点。
