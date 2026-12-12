# 公式解释

在 shader 里就地看懂一条公式：逐步代入、向量关系、可复制的 LaTeX 文本。全程只有文字，不生成图片。

配置放在 `vim.g.shader_peek_formula`。调用 `formula.config(opts)` 时，传入的表只影响这一次，不改全局。

```lua
vim.g.shader_peek_formula = {
  precision = 4,      -- 显示小数位，0 到 12
  angle_unit = "deg", -- "deg" 角度，或 "rad" 弧度
  preview = false,    -- true 时，预览浮窗跟随光标
}
```

`angle_unit` 只接受 `deg` 和 `rad`。其它值会直接报错，不会偷偷换算。

## 命令

在 `init.lua` 的 `setup` 里调用一次 `require("shader-peek.formula").register()`。重复调用只会替换同名命令。

| 命令 | 做什么 |
|---|---|
| `:ShaderPeekInspect` | 逐步解释光标所在的表达式，并代入能算出来的值 |
| `:ShaderPeekFormula` | 把该表达式转成 LaTeX 文本，在浮窗里显示 |
| `:ShaderPeekFormulaCopy` | 把同一份 LaTeX 复制到 `+` 和 `"` 寄存器 |
| `:ShaderPeekFormulaExtract` | 把当前 buffer 注释里的 `$...$`、`$$...$$` 列出来 |

浮窗用 `q` 或 `Esc` 关闭。

## 逐步解释

`:ShaderPeekInspect` 对光标处的表达式自底向上计算。数字、已知常量和每一次运算各占一行，函数后面附一句它在做什么。

```hlsl
float t = smoothstep(0.2, 0.8, 0.5);
```

```text
公式  smoothstep(0.2, 0.8, 0.5)
1. 0.2 = 0.2
2. 0.8 = 0.8
3. 0.5 = 0.5
4. smoothstep(0.2, 0.8, 0.5) = 0.5    （0.2 = 0.2，0.8 = 0.8，0.5 = 0.5）  — 两端之间的平滑插值，中点为 0.5
结果  0.5
```

遇到没有取值的标识符就停，并写出这个名字。`1.0 / uv.x` 会停在 `uv`，不会猜一个结果。

光标定位用 treesitter，取声明右侧最外层的表达式。没有 parser 时退回本行 `=` 右边的文本。

## 向量

对两个向量调用 `formula.analyze_text(left, right)`。报告各自长度、是否归一化（与 1 的差不超过 `1e-3`）、点积、夹角，以及左向量在右向量上的投影。

```lua
local formula = require("shader-peek.formula")
local report = formula.analyze_text("float3(0, 3, 4)", "float3(1, 0, 0)")
-- report.left.length == 5
-- report.dot == 0
-- report.angle == 90，单位随 angle_unit
-- report.projection == { 0, 0, 0 }
```

零向量没有方向，函数返回 `ok = false`，原因里写明「零向量」。宽度不同也直接拒绝，不截断、不补零。

## LaTeX

`:ShaderPeekFormula` 和 `:ShaderPeekFormulaCopy` 输出文本。除法写成 `\frac`，乘法写成 `\cdot`，函数用 `\operatorname`，`float2`、`float3`、`float4` 用 `\mathrm`。swizzle 原样保留，例如 `.xyz`。

```lua
formula.to_latex("dot(n, l) / (length(n) * length(l))")
-- \frac{\operatorname{dot}\left(n, l\right)}{\operatorname{length}\left(n\right) \cdot \operatorname{length}\left(l\right)}
```

解析不了的表达式返回空字符串，命令会提示，不给半截公式。

`:ShaderPeekFormulaExtract` 只读注释。行注释和块注释里的 `$a^2 + b^2$`、`$$\frac{1}{2}$$` 会列出，并带上 1 起始的行号。注释以外的 `$` 忽略。

## 实时预览

默认不跟踪光标，所以打开浮窗不会在热路径上挂 `CursorMoved`。

```lua
require("shader-peek.formula").set_preview(true)
```

打开之后，只有浮窗还在时才监听当前 buffer 的 `CursorMoved`：解释窗口重算步骤，LaTeX 窗口重算公式。关闭浮窗即移除监听。`preview = false` 再调一次 `set_preview` 会立刻摘掉监听。

## 接口

| 函数 | 返回 |
|---|---|
| `config(opts?)` | 当前配置副本。无参数时读 `vim.g.shader_peek_formula` |
| `register()` | 无。注册上表四条命令 |
| `inspect_text(text)` | `{ ok, source, value?, steps, lines, reason? }` |
| `analyze_text(left, right)` | `{ ok, left?, right?, dot?, angle?, angle_unit?, projection?, lines, reason? }` |
| `to_latex(text)` | LaTeX 字符串；无法转换时为 `""` |
| `extract_latex_from_lines(lines)` | `{ row, latex }[]`，`row` 从 1 开始 |
| `set_preview(enabled)` | 无。开关光标跟踪 |
| `preview_win()` | 浮窗 window id；没有打开的浮窗时为 `nil` |
| `close()` | 无。关闭浮窗并移除监听 |

`steps` 是不含序号的说明，`lines` 是浮窗直接显示的整段文本。
