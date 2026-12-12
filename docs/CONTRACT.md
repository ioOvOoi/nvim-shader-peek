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

---

## 6. M4：虚拟输入探测与值域推导（probe / interval）

目标：含运行期变量的表达式不再一律放弃，而是分两级给出可核对的近似结果。**任何猜出来的数字都必须显式标注假设**，绝不静默替代常量折叠。

### 6.1 config 键（已写入 `config.lua`）

```lua
features = { probe = true, interval = true }
probe = {
  values = {                     -- 名称 → 数字或数字数组（向量按分量取用）
    uv = { 0.5, 0.5, 0, 0 }, uv0 = { 0.5, 0.5, 0, 0 },
    texcoord = { 0.5, 0.5, 0, 0 }, time = 0, _Time = { 0, 1, 2, 3 },
  },
  max_assumptions = 3,           -- 假设条数超过此值则整体放弃探测
}
bar_width = 2                    -- 与 swatch_width 同宽
```

### 6.2 `probe.lua`（新模块，Worker A 所有）

- `M.inputs(bufnr) -> table<string, number|number[]>`：探测输入。合并顺序 `config.probe.values` → 同文件 `#define` / `static const` 常量（走 eval 环境，不在此表）→ Unity `Properties` 默认值（仅当 `vim.bo[bufnr].filetype == "shaderlab"` 且 `shaderlab` 解析器可用）。名称匹配区分大小写，只做精确匹配；不做前缀猜测。
- `M.properties_defaults(bufnr) -> table<string, number|number[]>`：解析 `properties_block` 的 `property_declaration`：`Color` → `{r,g,b,a}`（4 个 `number_literal`），`Range/Float/Int/Vector` → number 或数组；解析失败跳过该条，不抛错。
- `M.assumptions(names, inputs) -> string[]|nil`：生成形如 `"uv=(0.5,0.5,0,0)"` 的列表；条数 > `max_assumptions` 时返回 nil（放弃探测）。
- `M.describe(names, inputs) -> string|nil`：`"uv=0.5, nDotL=0.5"`，供 eol 前缀使用。
- 约束：`M.*` 全部纯函数、无副作用、可 headless 测试；不 `nvim_set_hl`、不写 buffer。

### 6.3 `eval.lua` 扩展（Worker A 所有）

- `M.eval_node_with_env(node, bufnr, env)` 保持签名。`env` 的值允许 `number` 或 `number[]`；数组遇到 swizzle（`.xy` / `.rgb`）按分量取用，遇到整体使用（如 `length(uv)`）则要求全部为 number，否则返回 `err`。
- 新增 `M.eval_interval(node, bufnr, env) -> { ok, lo, hi, exact, reason }`：标量区间推导。`exact == true` 表示 `lo == hi` 且每一步都来自确定值。
- 新增 `M.eval_text_interval(str, env) -> 同上`。
- 规则：区间推导失败返回 `ok = false` + `reason`；**不允许**用 `0` 或 `0.5` 填充未知项。
- 现有 `M.eval_node`、`M.eval_text`、`M.sample_1d` 行为不变（向后兼容），M1–M3 测试必须继续通过。

### 6.4 `semantics.lua` 扩展（Worker A 所有）

- `M.interval_for(name) -> {lo, hi}|nil`：标识符值域。
  - `uv` / `uv0` / `uv1` / `texcoord*` → `{0, 1}`
  - `nDotL` / `NdotL` / `ndotl` / `*NDotL*` → `{-1, 1}`
  - `*Mask` / `*mask` → `{0, 1}`
  - 其余 → nil（不猜）
- `M.interval_unary(fn_name, iv) -> {lo,hi}|nil`：
  - `saturate` / `clamp(x,0,1)` → 与 `[0,1]` 求交
  - `step` → `{0, 1}`；`frac` → `{0, 1}`；`abs` → `{0, max(|lo|,|hi|)}`
  - `sin` / `cos` → `{-1, 1}`；`smoothstep` → `{0, 1}`
  - `exp` / `log` / `pow`：单调可判时按端点推导，否则 nil
- `M.interval_binary(op, a, b) -> {lo,hi}|nil`：四则运算区间算术；除数为含 0 区间时返回 nil。
- `M.format_interval(lo, hi, precision, trim) -> string`：`"∈ [0.20, 0.80]"`；`lo == hi` 时返回 `"= 0.50"`；`trim == true` 时去掉小数尾零。

### 6.5 `decor.lua` 渲染约定（Worker B 所有）

- eol 优先级（每行最多 1 个，沿用既有机制）：`eval`（纯常量折叠）> `probe` > `interval` > `range` > `color`。
- `probe` 文本：`"[uv=0.5, nDotL=0.5] ≈0.3542"`（若同时可推导出非退化值域且 `feats.interval` 为真，同一条 eol 末尾附 `" ∈ [-1, 1]"`），hl 组 `ShaderPeekProbe`。
  - 仅当 `feats.probe` 为真、表达式含变量、且 `probe.describe` 返回非 nil 时渲染。
  - 代入后的求值必须用 `eval_node_with_env`，`env = probe.inputs(bufnr)`。
- `interval` 文本：`"[uv∈0..1] ∈ [0.10, 0.90]"`，hl 组 `ShaderPeekInterval`。
  - 仅当 `feats.interval` 为真、probe 未给出确定值时渲染。
- `M.setup_hl(force)` 必须注册 `ShaderPeekProbe` / `ShaderPeekInterval`，并在 `force` 时随 `quant_cache` 一起重建。
- 展开态（`<leader>s<CR>`）追加两行 `virt_lines`：`假设: uv=(0.5,0.5,0,0)` 与 `值域: ∈ [0.10, 0.90]`（无对应内容则跳过该行）。
- `features.probe = false` 且 `features.interval = false` 时，渲染结果必须与 M3 完全一致（回归基线）。

### 6.6 测试与验收

- Worker A：`tests/probe_spec.lua`。覆盖：区间算术（含除零）、`saturate`/`step`/`frac`/`abs`/`sin`、`interval_for` 名称规则、Unity `Properties` 默认值解析、`max_assumptions` 截断、未声明变量 → `ok=false`。
- Worker B：`tests/ui_probe_spec.lua`。覆盖：probe eol 文本与 hl 组、interval eol 文本、优先级（常量 > probe > interval）、两开关全关时与 M3 一致、展开态两行。
- 合并后必须跑 `nvim --headless -u tests/minimal_init.lua -c "PlenaryBustedDirectory tests/ {minimal_init='tests/minimal_init.lua'}"`，全部通过（当前基线 81/81）。
- 真实验收：`A:/Workspace/L01_Builtin/Assets/Art/L01_RampTexOutLine.shader` 的 `lerp(lambertRGB, rampRGB, _RampBlend)` 一行应出现 probe 或 interval 注解（`_RampBlend` 默认值 1 来自 `Properties`），且每行仍最多 1 个 eol。

### 6.7 禁止事项

- 不得为未知标识符编造数值（`assume = 0.5` 一类全局猜测禁止）。
- 不得改动 `lua/shader-peek/{refactor,ledger,include,curve}.lua`、`ftdetect/`、`queries/`。
- 不得 `git add` / `commit` / `push`，由主 Agent 统一合并。

---

## 7. M4 接线：让含变量的表达式真正进入渲染管线

M4 引擎与渲染层已合并（98/98 通过），但 §6.6 的真实验收仍未成立：`parse.lua` 只在 `eval` 成功时建 item，因此含未解析变量的表达式**根本不会产出 item**，M4 注解在真实文件上永远不出现。本节定义两侧接线。

### 7.1 `parse.lua`：产出「未解析表达式」item（Worker D 所有）

- 触发条件（全部满足才产出）：
  1. `config.features.probe` 或 `config.features.interval` 为真；
  2. 该表达式 `eval` 失败（含未解析标识符），且不是已经产出的 `structural` / `macro` / `range` / `curve` item；
  3. 表达式节点类型属于值表达式：`call_expression` / `binary_expression` / `parenthesized_expression` / `unary_expression` / `conditional_expression` / `cast_expression`；
  4. 文本长度 ≤ 200 字节，自由标识符个数在 `1..6` 之间。
- item 形状：

```lua
{
  kind = "expr",
  row = <0-idx>, col_start = <0-idx>, col_end = <0-idx>, end_row = <0-idx>,
  value = nil,
  meta = {
    unresolved = true,
    text = "<表达式源码文本>",
    vars = { "<自由标识符>", ... },   -- 已排序、去重
    node_type = "<treesitter 节点类型>",
  },
}
```

- 自由标识符判定：跳过函数名（`call_expression` 的 `function` 子树）、swizzle/字段名（`field_expression` 的 `field`）、类型名、内建常量（`PI`/`TAU`/`E`）、以及 `preproc_arg` 内的宏名。
- **嵌套去重**：同一行内若一个未解析表达式完全包含另一个，只产出最外层那个；已被其它 item 覆盖的行区间不再产出。
- **数量上限**：单次 `scan` 最多产出 `MAX_UNRESOLVED = 200` 个此类 item，超出后停止产出（只降级，不报错）。
- 现有所有 item 的字段与行为不变；`tests/core_spec.lua`、`tests/core_m2_m3_spec.lua`、`tests/e2e_m2_m3_spec.lua` 必须继续全绿。

### 7.2 `init.lua`：功能开关白名单（Worker D 所有）

- `M.features`（`:ShaderPeekToggle` 的白名单）必须包含 `probe` 与 `interval`，使 `:ShaderPeekToggle probe` / `:ShaderPeekToggle interval` 生效，并触发一次重建。
- 关闭时不清除已有常量折叠注解（`eval` 独立）。

### 7.3 `decor.lua`：兼容 `meta.text` 路径（Worker E 所有）

- `collect_m4(item, cfg, bufnr)` 在缺少 `meta.node` 时：probe 走 `eval.eval_text(meta.text, env)`，interval 走 `eval.eval_text_interval(meta.text, env)`；两条路径都必须 `pcall` 包裹。
- 假设名单优先取 `meta.vars`，其次才从 `meta.node` 自行提取；只保留在 `probe.inputs(bufnr)` 中存在同名键的变量，不参与求值的变量不写进前缀。
- 若 `meta.vars` 里没有任何变量可解析（既无 probe 值也无可推导值域），**整个 item 不产出任何 mark**（保持安静，不制造噪音）。
- 渲染输出形状不变：probe `"[uv=0.5] ≈0.5"`、interval `"[uv∈0..1] ∈ [0.10, 0.90]"`，每行最多 1 个 eol。

### 7.4 验收（合并后由主 Agent 执行，Worker E 须自测）

- 新增 fixture `tests/fixtures/probe_vars.shader`：包含 `Properties` 里的 `_RampBlend ("Ramp Blend", Range(0, 1)) = 1`，以及一行 CGPROGRAM 内的 `float t = _RampBlend * uv.x;`。
- 期望：该行出现 probe 注解，前缀含 `_RampBlend=1` 与 `uv`，结果 `≈0.5`；`git status` 每行最多 1 个 eol。
- 回归：`features.probe = false` 且 `features.interval = false` 时与 M3 输出一致（无新增 mark）。
- `tests/ui_probe_real_spec.lua`（Worker E 新建）至少 3 个用例：真实 parse + 真实 probe 的 probe 注解、无解析变量时不产出 mark、两开关全关时与基线一致。
