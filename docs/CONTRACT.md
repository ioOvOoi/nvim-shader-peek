# 模块契约（M1 + M2 + M3）

多 worker 并行实现，各自只碰归属列表内的文件，不得修改他人文件。

## 文件归属

**Worker A（core-analysis）**
```
lua/shader-peek/config.lua
lua/shader-peek/eval.lua
lua/shader-peek/parse.lua
lua/shader-peek/semantics.lua
lua/shader-peek/curve.lua
queries/hlsl/shader_peek.scm
tests/core_m2_m3_spec.lua
```

**Worker B（refactor-ledger-include）**
```
lua/shader-peek/refactor.lua
lua/shader-peek/ledger.lua
lua/shader-peek/include.lua
tests/refactor_spec.lua
```

**Worker C（ui-decor-adjust-docs）**
```
lua/shader-peek/decor.lua
lua/shader-peek/adjust.lua
lua/shader-peek/float.lua
lua/shader-peek/init.lua
lua/shader-peek/health.lua
plugin/shader-peek.lua
doc/shader-peek.txt
README.md
tests/ui_m2_m3_spec.lua
```

（`color.lua`, `step.lua`, `ftdetect/shader-peek.lua`, `queries/glsl/shader_peek.scm`, `queries/shaderlab/shader_peek.scm` 保持 M1 原样不动。）

---

## 1. 数据类型（`ShaderPeek.Item`）

```lua
---@class ShaderPeek.Item
---@field kind "color"|"scalar"|"range"|"expr"|"macro"|"array"|"property"|"vector"|"palette"|"quantize"|"freq"|"curve"
---@field row integer         -- 0-indexed 起始行
---@field end_row integer     -- 0-indexed 结束行
---@field col_start integer   -- 0-indexed byte，含
---@field col_end integer     -- 0-indexed byte，不含
---@field value any           -- color/vector: number[] | scalar/expr: number | palette: number[][] (60×RGB) | curve: table
---@field meta table
```

`meta` 扩展键（保留 M1 全部已有键，新增以下键）：

| 键 | 类型 | 含义 |
|---|---|---|
| `structural` | `boolean?` | F16：`true` 表示结构/方向常量（如 `1.0 - x`、`* -1`），`<C-a>`/`<C-x>` 只警告不改 |
| `polarity_kind` | `"one_minus"|"neg_mul"?` | F16：极性翻转类型 |
| `known_const` | `string?` | F14：已知常量身份，如 `"伽马"`, `"Rec.601 luma"`, `"Rec.709 luma"` |
| `unit` | `string?` | F13：`"uv"|"world"|"deg"|"step"|"hz"|"log"` |
| `unit_desc` | `string?` | F13：语义化单位文本，如 `"uv: 屏高 5%"`, `"world: 5cm"` |
| `scale` | `"linear"|"log"?` | F9：对数刻度标志（跨数量级或 `> 10` 时可设为 `"log"`） |
| `vector_len` | `number?` | F8：向量模长 |
| `normalized` | `boolean?` | F8：是否归一化（`math.abs(len - 1) < 1e-3`） |
| `const_ref` | `{ name=string, def_row=integer, def_col=integer }?` | F15：引用的同文件 `#define` 或 `static const` |
| `palette_colors` | `number[][]?` | F22/F21：颜色数组或 cosine palette 采样得到的 RGB 列表 |
| `palette_params` | `{ a=number[], b=number[], c=number[], d=number[] }?` | F21：cosine palette 系数 |
| `quant_levels` | `integer?` | F20：量化阶梯数 |
| `freq_info` | `{ mode="spatial"|"time", cycles=number?, feature_size=number?, hz=number?, period=number? }?` | F23：频率换算结果 |
| `curve_fn` | `fun(x: number): number?` | F18/F19：供 `curve.lua` 采样的一维传递函数 |
| `curve_domain` | `{ min: number, max: number }?` | F18：采样定义域（默认 `{min=0, max=1}`） |

---

## 2. config.lua 扩展

在 M1 默认值基础上新增（不破坏任何已有键）：

```lua
features = {
  swatch = true, bar = true, eval = true, adjust = true, float = true,
  curve = true,     -- M3：传递曲线/sparkline/palette/量化带
  refactor = true,  -- M2：同值计数、跳转、提取常量、保存前 diff、台账
},
units = {},         -- F13：按变量名/正则/精确名配置单位与量程，如 { _OutlineWidth = { unit="uv", range={0, 0.2} } }
unit_file = ".shader-peek.toml", -- 项目级单位配置文件名
keymaps = {
  enable = true,
  adjust_next = "<C-a>",
  adjust_prev = "<C-x>",
  float_open = "<leader>ss",
  expand_line = "<leader>s<CR>",  -- 展开/收起当前行详细注解与 virt_lines 曲线
  flip_polarity = "<leader>sf",   -- F16 极性翻转
  next_same = "]s",               -- F25 跳到下一个同值站点
  prev_same = "[s",               -- F25 跳到上一个同值站点
  goto_def = "<leader>sd",         -- F15 跳到宏/常量定义
  lock_comp_prefix = "<leader>s", -- <leader>s1..4 锁分量
},
```

`config.load_project_units(bufnr)`：向上查找 `.shader-peek.toml`（简易 TOML 解析 `[units.<name>]` 的 `unit` / `min` / `max` / `scale`）并与 `config.units` 合并。

---

## 3. Worker A 新/扩展接口

### `eval.lua`
- 保留 `M.eval_node(node, bufnr)`、`M.eval_text(str)`、`M.inspect_text(str)`、`M.parse_number_literal(text)`。
- 新增 `M.eval_node_with_env(node, bufnr, env)`：`env` 为 `{ [ident] = { value=..., is_int=... } }`，支持同文件 `static const` / `#define` 符号代入与传递函数采样。
- 新增 `M.sample_1d(expr_node_or_str, bufnr, var_name, min_x, max_x, steps)`：返回 `number[]`（将 `var_name` 替换为采样点求值，用于 F18/F19）。

### `semantics.lua`（新模块）
- `M.identify_constant(val, text)` -> `string|nil`：F14 已知常量字典（`2.2`, `0.299/0.587/0.114`, `0.2126/0.7152/0.0722`, `0.0031308`, `1/255`, `1.618`, `0.017453` 等）。
- `M.format_unit(val, unit, range)` -> `string`：F13 单位格式化（如 `"uv: 屏高 5%"` / `"world: 5.0cm"`）。
- `M.vector_info(vec)` -> `{ len=number, normalized=boolean, text=string }`：F8。
- `M.log_bar(val, width)` -> `{ bar=string, text=string, level=integer }`：F9 对数条（十进制刻度 + `1eN`）。
- `M.range_endpoints(min, max, mid)` -> `string`：F17（`"└0.2──线性 0.6──0.8┘ 中点 0.5"`）。
- `M.freq_info(expr_text, factor, is_time)` -> `{ text=string, ... }`：F23 空间频率与时间频率换算。

### `curve.lua`（新模块）
- `M.braille_plot(fn, min_x, max_x, cols, rows)` -> `string[]`（默认 `cols=48, rows=4`，48×2=96 宽、4×4=16 高点阵，`U+2800..U+28FF`，含起止拐点与 `y=0.5` 标记；F18）。
- `M.sparkline(values, width)` -> `string`（单行 `▁▂▃▄▅▆▇█`；F19）。
- `M.quantize_band(levels, width)` -> `string`（`▐▌▐▌▐▌▐▌ N 级 · 硬边`；F20）。
- `M.cosine_palette(a, b, c, d, count)` -> `number[][]`（`count` 个 RGB 0..1，默认 60；公式 `a + b * cos(2*pi*(c*t + d))`；F21）。

---

## 4. Worker B 接口

### `refactor.lua`
- `M.find_same(bufnr, text)` -> `ShaderPeek.Item[]`（已有，保留并兼容新 Item）。
- `M.jump_same(bufnr, dir)` -> `boolean`：F25 `]s`/`[s` 跳到下一个/上一个同值站点（带循环）。
- `M.goto_definition(bufnr)` -> `boolean`：F15 光标在 `const_ref` 上时跳转到定义行列。
- `M.flip_polarity(bufnr)` -> `boolean`：F16 翻转 `1.0 - x` ↔ `x` 或 `* -1` ↔ `* 1`。
- `M.extract_const(bufnr, opts?)`：F26 收集光标处字面量在当前 buffer 的所有同值站点，弹出浮窗预览每个站点并允许 `<Space>` 勾选/取消，`<CR>` 插入 `static const`（HLSL/ShaderLab）或 `const`（GLSL）并替换勾选站点（单步 undo）。
- `M.pre_save_diff(bufnr)` -> `table[]`：F27 对比 buffer 打开时快照与当前内容中已修改的常量站点，填充 quickfix 列表（含行号、`旧值 → 新值`、标量条），返回条目列表。

### `ledger.lua`（新模块，F28）
- `M.record(bufnr, entry)`：记录 `{ row, name, old_text, new_text, col_start, col_end, time }`；保存初次打开时的 `snapshot`（用于回退校验）。
- `M.list(bufnr)` -> `entry[]`。
- `M.rollback(bufnr, index)` -> `boolean`：按台账索引精准回退该行对应改动并记录/清除。
- `M.open_panel(bufnr)`：打开浮动台账窗口，`d` 或 `u` 回退当前条目，`q` 关闭。
- `M.clear(bufnr)`。

### `include.lua`（新模块，F29）
- `M.scan_includes(bufnr, root_dir?)` -> `{ files=string[], symbols={ [name]=string[] } }`：扫描 `root_dir` 下所有 `.hlsl/.hlsli/.cginc/.usf/.ush/.shader/.glsl` 的 `#include`，统计本文件 `#define`/`static const` 被多少个文件引用。
- `M.impact_for_line(bufnr, row)` -> `{ symbol=string, files=string[] }|nil`。
- `M.open_panel(bufnr)`：展示 `:ShaderPeekInclude` 影响清单浮窗。

---

## 5. Worker C 职责与 UI 约定

- `decor.lua`：
  - F2：当 `alpha < 1` 时，如果 `vim.o.ambiwidth ~= "double"`，使用 `▀`（fg=rgb, bg=#808080）并后接 `α0.5`；若 `ambiwidth == "double"`，使用两格空格色块 + 行尾 `α0.5`。
  - F8 / F9 / F13 / F14 / F17 / F22 / F23 / F25：按优先级整合到 `eol` 或展开态 `virt_lines`，保持**默认折叠态每行最多 1 个 eol**（不制造视觉噪音）。
  - 展开态（`<leader>s<CR>` 切换某行展开）：利用 `virt_lines` 渲染 F18 4 行 braille 曲线、F21 60 格 cosine palette 色带（空格+背景色 chunks）、F19 sparkline、F20 量化阶梯带、F22 调色板索引、F13/F14 完整语义详情。
- `adjust.lua`：
  - F16：遇到 `meta.structural == true` 时提示 `"⚠ 结构常量，调整几乎总是错的（可用 <leader>sf 翻转极性）"` 并拒绝步进。
  - `<leader>s1..4`：锁定向量第 N 分量并在 3 秒内或立即对 `<C-a>`/`<C-x>` 生效（或直接步进第 N 分量）。
  - 每次成功写回源码时调用 `ledger.record(...)`（`pcall` 可选依赖）。
- `init.lua` & `plugin/shader-peek.lua`：
  - 注册命令：`:ShaderPeekToggle`, `:ShaderPeekHealth`, `:ShaderPeekDiff`, `:ShaderPeekLedger`, `:ShaderPeekInclude`, `:ShaderPeekExtract`。
  - 按 `config.features` 和 `config.keymaps` 在 `rebind(bufnr)` 中正确 bind/unbind 新增键位（`<leader>s<CR>`, `<leader>sf`, `]s`/`[s`, `<leader>sd`, `<leader>s1..4`），不污染非 shader buffer。
