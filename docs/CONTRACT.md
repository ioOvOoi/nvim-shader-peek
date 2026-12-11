# 模块契约（M1）

两个 worker 并行实现，各自只碰自己的文件。任何一方不得修改本文件之外的对方文件。
如需改契约，先改本文件并在回报里写明。

## 文件归属

**Worker 1（core）**

```
lua/shader-peek/config.lua
lua/shader-peek/parse.lua
lua/shader-peek/eval.lua
lua/shader-peek/color.lua
lua/shader-peek/step.lua
queries/hlsl/shader_peek.scm
queries/glsl/shader_peek.scm
queries/shaderlab/shader_peek.scm
tests/core_spec.lua
```

**Worker 2（ui）**

```
lua/shader-peek/init.lua
lua/shader-peek/decor.lua
lua/shader-peek/adjust.lua
lua/shader-peek/float.lua
lua/shader-peek/refactor.lua
lua/shader-peek/health.lua
ftdetect/shader-peek.lua
plugin/shader-peek.lua
doc/shader-peek.txt
README.md
tests/ui_spec.lua
```

## 命名

模块前缀 `require("shader-peek.<name>")`。全局命名空间 `shader_peek`（extmark ns、augroup、hl 前缀 `ShaderPeek`）。

## 数据类型

```lua
-- 一个可装饰的常量站点
---@class ShaderPeek.Item
---@field kind "color"|"scalar"|"range"|"expr"|"macro"|"array"|"property"
---@field row integer         -- 0-indexed
---@field col_start integer   -- 0-indexed byte，含
---@field col_end integer     -- 0-indexed byte，不含
---@field value any           -- color: {r,g,b,a} 0..1 | scalar: number | expr: number
---@field meta table          -- 见下
```

`meta` 常用键：

| 键 | 类型 | 含义 |
|---|---|---|
| `width` | integer | 分量数（3/4）。`kind=="color"` 时存在 |
| `is_int` | boolean | 整型字面量 |
| `components` | `{ [1..n] = {text=string, row=, col_start=, col_end=} }` | 每个分量的精确范围，供调节用 |
| `unit` | string? | `"uv"` `"world"` `"deg"` `"step"` `"hz"` |
| `range` | `{min=number, max=number}`? | 已知量程 |
| `origin` | string? | 宏/常量来源，如 `"#define TINT"` |
| `text` | string | 该站点原始源码文本 |

## parse.lua

```lua
---@param bufnr integer
---@param first_row integer|nil  -- 1-indexed 视觉行；nil = 全文件
---@param last_row integer|nil
---@return ShaderPeek.Item[]
M.scan(bufnr, first_row, last_row)

---@param bufnr integer
---@return boolean ok, string? reason
M.health(bufnr)   -- 检查 parser 与必需节点
```

规则：

- `scanner` 按 `vim.bo[bufnr].filetype` 分派：`shaderlab` 走两趟（shaderlab 树 + 注入的 hlsl 树），`hlsl`/`glsl`/`gdshader` 走一趟。
- 构造器识别：`call_expression` 的 `function` 文本匹配 `^float[234]$|^half[234]$|^vec[234]$|^ivec[234]$|^uvec[234]$|^bvec[234]$`。**不看节点类型**（实测是 `identifier`）。
- 颜色判定：3 或 4 个 `number_literal` 参数，全部在 `[0,1]`（4 分量时 alpha 也在 `[0,1]`）。
- `kind=="range"`：`smoothstep(a,b,x)` / `clamp(x,0,1)`，`meta.range` 取前两个字面量。
- `kind=="macro"`：`preproc_def` 的 `preproc_arg` 里若含构造器或纯数字表达式，产出站点，`meta.origin = "#define NAME"`。
- `kind=="property"`：shaderlab 的 `property_declaration`，`meta.property_type` 为 `Color`/`Range`/`Float`/`Int`，`meta.range` 取自 `Range(min,max)`。

## eval.lua

```lua
---@return { ok: boolean, value: number|number[], is_int: boolean, reason: string? }
M.eval_node(node, bufnr)
M.eval_text(str)   -- 单个表达式字符串，用于光标下的子表达式
```

规则：

- 每次算术后按 f32 舍入：`tonumber(ffi.cast("float", x))`。`ffi` 不可用时退回 `tonumber(string.format("%.9g", x))`。
- 整型字面量与整型字面量的 `/` 结果标 `is_int = true`，值按整型除法。
- 任一叶子不可求值 → `ok=false`，**绝不猜**。

## color.lua

```lua
---@param rgb number[] 0..1 线性
---@return { hex_srgb: string, hex_linear: string, luminance: number }
M.analyze(rgb)

---@param hex string "#rrggbb"
---@return string hl_group   -- 复用缓存，同色同组
M.hl_for(hex)

M.clear_cache()
```

- `hex_srgb`：把输入当线性，做 linear→sRGB 编码后的 hex。
- `hex_linear`：把输入当 sRGB，解码后回 hex（即原样 hex）。
- 优先级：**默认两个都返回**，`config.color_space` 只影响 UI 展示哪一个在前。
- `hl_for` 必须做量化缓存（每通道取 5 bit 或按 hex 直接缓存），禁止每次 `nvim_set_hl` 新名字。

## step.lua

```lua
---@param text string
---@return number step
M.step_for(text)

---@param original string 原文本（保留宽度与后缀）
---@param value number
---@return string
M.format_like(original, value)
```

规则：

- 步长按**字面量文本的小数位**推导，不按数量级：`0.05` → `0.01`，`0.5` → `0.1`，`12.3` → `0.1`，`120` 走原生（整数不进本模块）。科学计数法按 `10^(指数 - 小数位)` 推导。
- 早期草稿里的 `10^(floor(log10|v|) - 2)` 是错的（对 `0.05` 会给 `1e-4`，和自己给的样例自相矛盾），已废弃。
- `format_like` 保留小数位数与 `f`/`h` 后缀：`"0.50f"` + 0.51 → `"0.51f"`。

## UI 侧约定（Worker 2 用）

- 装饰：`virutal text` 只在 `inline`（色块/条）与 `eol`（结果）两个位置，禁止 `overlay`。
- 色块字符：空格 + `guibg`。宽度 = `config.swatch_width`（默认 2）。
- 标量条：`▁▂▃▄▅▆▇█`，宽度 = `config.bar_width`（默认 8）。
- 刷新：`InsertEnter` 清空，`InsertLeave` 重建，`TextChanged`/`TextChangedI` 只重建改动行 ±1，`config.debounce_ms`（默认 120）。
- `<C-a>`/`<C-x>`：**不用 `expr=true`**。实测 expr 映射在 `textlock` 下执行，无法 `nvim_buf_set_text`，返回 `<Cmd>…<CR>` 会被静默忽略。改用普通回调：整数与 hex 用 `normal!` 回退原生；浮点走 `step` 并用 `nvim_buf_set_text` 写回；重放用 `operatorfunc` + `g@l`；`undojoin` 只在**单次 operator 调用内部**合并，跨按键绝不合并。
- 只调「参数型」站点：`kind` 为 `property` / `macro` / 初始化式里的字面量。裸字面量（`(nDotL + 1.0)` 里的 `1.0`）默认不调、不挂条，避免把结构常量改坏。
- 只在自己的 feature 开启且 `filetype` 在 `config.filetypes` 内时注册。

## config.lua 默认值

```lua
{
  features = { swatch = true, bar = true, eval = true, adjust = true, float = true, refactor = false },
  filetypes = { "hlsl", "glsl", "shaderlab", "gdshader" },
  color_space = "auto",      -- "auto" | "linear" | "srgb"
  precision = 4,
  debounce_ms = 120,
  swatch_width = 2,
  bar_width = 8,
  keymaps = { enable = true, adjust_next = "<C-a>", adjust_prev = "<C-x>", float_open = "<leader>ss" },
  limits = { max_lines = 20000, max_marks = 2000 },
}
```

未知键 `vim.notify` 一次 warn，不报错。

## 验收口径

行号一律写成 **1 索引**，`Item.row` 是 **0 索引**，两者差 1，别再混用。

- `nvim --headless -u tests/minimal_init.lua -c "PlenaryBustedDirectory tests/ {minimal_init='tests/minimal_init.lua'}"` 全绿。
- 仓库内 `tests/fixtures/` 是验收基准，必须随仓库存在。真实工程样本只做可选冒烟，缺目录时跳过不失败：
  - `A:\Workspace\L01_Builtin\Assets\Art\L01_RampTexOutLine.shader` 第 5 行（row 4）`_BaseColor ("Base Color", Color) = (1, 1, 1, 1)` 产生一个 `kind=="property"` 站点
  - 同文件第 8 行（row 7）`Range(0, 1)) = 0.03` 产生 `meta.range = {min=0, max=1}`
  - 同文件第 94 行（row 93）`float4(1, 0, 0, 1)` 产生一个 `kind=="color"` 站点
  - `A:\Workspace\L01_Builtin\Assets\Art\UnlitColor.shader` 第 7 行（row 6）`_Color ("Base Color", Color) = (1, 1, 1, 1)` 同上
- `glsl` parser 装与不装都不能改变测试结果：装了就断言可用，没装就断言优雅降级。
- 5000 行 / 1000 个 extmark 的 `decor.render` 实测约 228 ms（全量首绘），`redraw` 0.47 ms；交互期只重绘改动行 ±1。
