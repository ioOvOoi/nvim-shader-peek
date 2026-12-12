# nvim-shader-peek

在 Neovim 里把 shader 里的数字变成能看懂的东西：看到 `float3` 到底是什么颜色，看到 `0.03` 在 `[0,1]` 里有多小，看到 `1.0/3.0` 等于多少，然后用 `<C-a>` 直接调。

不用图片、不用鼠标、不用 overlay、不改源码一个字节。

```text
_BaseColor ("Base Color", Color) = (1, 1, 1, 1)░░  L#ffffff · s#ffffff
_OutlineWidth ("Outline Width", Range(0, 1)) = 0.03▁▁▁▁▁▁▁▁  [0, 1] 3%
        return float4(1, 0, 0, 1);░░  L#ff0000 · s#ff0000
```

（`░` 处是背景色块，实际渲染时是一个占两格的纯色方框。）

## 它做什么

| 能力 | 说明 |
|---|---|
| 行内色块 | `float3` / `float4` / `half3` / `vec3` / Unity `Color` 属性 / `#define` 里的颜色，前面插入两格背景色 |
| RGBA 双色块 | `alpha < 1` 时用 `▀`（上色下 `#808080` 灰底，`ambiwidth=double` 时回退空格），行尾附 `α<val>` |
| 双色彩空间 hex | 行尾同时给线性与 sRGB 两种解：`L#ff8033 · s#ffbc7c`。终端色块只做相对比较，hex 才是数据 |
| 标量条与对数条 | `▁▂▃▄▅▆▇█` 八级条，Unity `Range(min,max)` 附带百分比；跨数量级标量支持十进制对数条 + `1eN` |
| 向量模检查 | 自动计算向量长度：`len 1.000 ✓` 或 `len 0.870 ⚠ 未归一化` |
| 常量折叠与身份 | `1.0/3.0` → `≈0.3333`，识别 `2.2`（伽马）、`0.299/0.587/0.114`（Rec.601 luma）等已知常量 |
| 单位声明 | 支持按变量名配置或 `.shader-peek.toml` 声明 `uv`/`world`/`deg`/`step`/`hz`/`log` 语义单位 |
| 整型陷阱 | `1/3` → `= 0 (int)`，这类改错在 shader 里最难查 |
| 结构常量保护 | `1.0 - x`、`* -1` 等方向常量禁止 `<C-a>`/`<C-x>` 误改，提供 `<leader>sf` 极性翻转 |
| 曲线与调色板 | 展开行（`<leader>s<CR>`）显示 4 行 braille 传递曲线、sparkline、量化阶梯带、60 格 cosine palette 色带、调色板数组索引 |
| 频率与区间端点 | `uv*8.0` / `_Time*2.0` 换算空间/时间频率；`smoothstep` 展开显示端点范围 |
| 一致性与重构 | 同值出现次数 `×N` + `]s`/`[s` 跳转、`<leader>sd` 跳宏/常量定义、提取常量、保存前 diff、会话台账与 `#include` 影响 |
| 键盘步进与锁分量 | `<C-a>` / `<C-x>` 按小数位推步长；`<leader>s1..4` 锁定向量第 N 分量；整数与 hex 交回原生 |
| 可重放 | `.` 重复上一次调节，`3<C-a>` 走三步，Visual 多行一次改完且只算一步 undo |
| 分量浮窗 | `<leader>ss` 打开，`h`/`l` 调、`H`/`L` 十倍、`j`/`k` 换分量、`<CR>` 提交、`q` 撤销 |

## 安装

[lazy.nvim](https://github.com/folke/lazy.nvim)：

```lua
{
  "ioOvOoi/nvim-shader-peek",
  ft = { "hlsl", "glsl", "shaderlab", "gdshader", "wgsl" },
  opts = {},
}
```

需要 [nvim-treesitter](https://github.com/nvim-treesitter/nvim-treesitter) 提供 `hlsl` 解析器。Unity 的 `.shader` 还需要 `shaderlab` 解析器，并且该文件类型的名字必须真的是 `shaderlab`（见下面「已知边界」）。

```vim
:TSInstall hlsl shaderlab
:checkhealth shader-peek
```

## 配置

```lua
require("shader-peek").setup({
  features = {
    swatch = true,
    bar = true,
    eval = true,
    adjust = true,
    float = true,
    curve = true,
    refactor = true,
    probe = true,     -- 代入声明的虚拟输入后给近似值
    interval = true,  -- 推导表达式值域区间
  },
  filetypes = { "hlsl", "glsl", "shaderlab", "gdshader", "wgsl" },
  color_space = "auto",   -- "auto" | "linear" | "srgb"：只影响行尾先显示哪个
  precision = 4,          -- 常量折叠显示几位有效数字
  debounce_ms = 120,
  swatch_width = 2,
  bar_width = 2,          -- 默认与色块同宽，避免长条干扰阅读
  bar_scope = "parameters", -- "parameters"：只给属性与宏挂条；"all"：任何标量都挂
  color_scope = "constructors", -- "constructors" | "all"
  units = {},             -- 按变量名配置单位与量程，如 { _OutlineWidth = { unit = "uv", range = { 0, 0.2 } } }
  unit_file = ".shader-peek.toml", -- 项目级单位配置文件名
  probe = {               -- 虚拟输入探测：只代入显式声明的名字
    values = {
      uv = { 0.5, 0.5, 0, 0 },
      time = 0,
    },
    max_assumptions = 3,  -- 假设条数超过此值则放弃探测
  },
  keymaps = {
    enable = true,
    adjust_next = "<C-a>",
    adjust_prev = "<C-x>",
    action = "<C-CR>",
    float_open = "<leader>ss",
    expand_line = "<leader>s<CR>",
    flip_polarity = "<leader>sf",
    next_same = "]s",
    prev_same = "[s",
    goto_def = "<leader>sd",
    lock_comp_prefix = "<leader>s", -- <leader>s1..4 锁定第 N 分量
  },
  limits = { max_lines = 20000, max_marks = 2000 },
})
```

### 项目级单位配置（`.shader-peek.toml`）

在项目根目录放置 `.shader-peek.toml` 可声明参数单位、量程与对数刻度：

```toml
[units._OutlineWidth]
unit = "uv"
min = 0.0
max = 0.2

[units._LightIntensity]
unit = "log"
scale = "log"
```

`bar_scope = "parameters"` 是刻意的默认值：`(nDotL + 1.0) * 0.5` 里的 `1.0` 和 `0.5` 是结构常量，给它们挂条会把代码挤满，也会诱导你改错东西。

## 含变量的表达式怎么显示

常量折叠只对纯常量生效。遇到 `uv`、`nDotL`、Unity `Properties` 里的材质参数这类运行期变量时，插件的处理顺序是：

| 情况 | 行尾显示 |
|---|---|
| 全部变量都能在 `probe.values` 或 `Properties` 默认值里找到 | `[uv=0.5, _RampBlend=1] ≈0.5` |
| 变量没有值，但能按名字推出值域（`uv`→`[0,1]`、`nDotL`→`[-1,1]`、`*Mask`→`[0,1]`） | `[uv∈0..1] ∈ [0.10, 0.90]` |
| 既没有值也推不出值域 | 不显示任何注解（绝不编造数字） |

`probe.max_assumptions` 限制一条表达式最多代入几个假设，超过就整体放弃。`<leader>s<CR>` 展开后可以看到完整的「假设:」与「值域:」两行。

## 原生工具

普通模式下把光标放在颜色或数值声明上按 `Ctrl+Enter` 调节，`Enter` 应用，`Esc` 取消。函数表达式可分步查看，含独立变量 `x` 的函数可绘图。其他位置可打开面板。只绑定 shader 缓冲区，遇到已有映射会跳过。若终端把组合键当作回车，可将 `keymaps.action` 改为 `"<localleader>s"`，设为 `false` 可禁用。

调用 `setup()` 后运行 `:ShaderPeekPanel` 选择无需必填参数的命令。下表每条命令都要加 `:ShaderPeek` 前缀，例如 `:ShaderPeekPlot x x*x`。全部使用字符和文本，无需图片协议。

| 命令后缀 | 用途 |
|---|---|
| `Params [关键词] / Watch` | [搜索参数、跳转与收藏](docs/native-params.md) |
| `Color / Tune / Copy / Paste` | [调整颜色和数值，回车应用，Esc 取消](docs/native-tune.md) |
| `Diagnose` | [检查除零、函数定义域和精度](docs/native-math.md) |
| `Probe / ProbePreset / ProbeRefresh / ProbeRestore` | [编辑输入、切换预设、刷新和恢复](docs/native-probe.md) |
| `Plot x x*x / Sweep pow(x,k) k 1 3 3 / Functions` | [对比字符曲线、扫描参数和查询函数](docs/native-probe.md) |
| `Snapshot A / Compare A current / Restore A` | [保存、比较和恢复会话快照](docs/native-snap.md) |
| `Index / References / Impact` | [查找项目声明、文本引用及 include 影响](docs/native-index.md) |
| `Inspect / Formula / FormulaCopy / FormulaExtract` | [逐步求值、预览或复制 LaTeX 文本、提取注释公式](docs/native-formula.md) |

[大文件视口模式](docs/native-view.md) 自动限制装饰范围。WGSL 行内显示需要 `:TSInstall wgsl`，支持单行数值和向量声明。项目索引可独立使用。

可在 Neovim 配置中注册扩展，例如 `local remove = require('shader-peek.api').register('functions', 'twice', function(x) return 2*x end)`。调用 `remove()` 注销。还支持 units、constants、colors 和 parameters。参数回调接收缓冲区编号，返回由 `{ name = 'gain', row = 0 }` 组成的列表。颜色回调结果保存在 `color.analyze` 的 annotations 字段中。

## 命令与键位

| 命令 / 键位 | 作用 |
|---|---|
| `:ShaderPeekToggle [feature]` | 开关全部或单个 feature（`swatch` `bar` `eval` `adjust` `float` `curve` `refactor` `probe` `interval`） |
| `:ShaderPeekHealth` | 列出模块、解析器、当前 buffer 站点数 |
| `:ShaderPeekDiff` | 对比当前 buffer 常量改动并填充 quickfix |
| `:ShaderPeekLedger` | 打开会话内常量改动台账（支持 `d`/`u` 逐条回退） |
| `:ShaderPeekInclude` | 扫描当前文件宏/常量的 `#include` 影响范围 |
| `:ShaderPeekExtract` | 将光标处字面量提取为 `const` / `static const` |
| `<C-a>` / `<C-x>` | 浮点按小数位步进；结构常量只警告不改；整数、hex 走原生；支持 `[count]`、`.`、Visual |
| `<leader>ss` | 分量浮窗 |
| `<leader>s<CR>` | 展开/收起当前行详情与 `virt_lines`（braille 曲线、palette 色带等） |
| `<leader>s1`..`4` | 锁定当前行向量第 1..4 分量供 `<C-a>`/`<C-x>` 调节 |
| `<leader>sf` | 翻转结构常量极性（`1.0 - x` ↔ `x`、`* -1` ↔ `* 1`） |
| `]s` / `[s` | 跳到下一个/上一个同值站点 |
| `<leader>sd` | 跳转到引用的 `#define` / `static const` 定义 |

`<C-a>` 只对「参数型」站点生效：属性默认值、`#define` 的值、初始化式里的字面量。裸的表达式常量不调。

## 已知边界

- **色块不能当颜色验收依据。** 终端主题、gamma、`termguicolors` 关闭都会让它失真。对比用色块，定稿用 hex。
- **HDR 值会先压回可见范围**，行尾会标 `HDR`，不会假装它是原色。
- **不做渲染预览。** 没有 GPU 采样，没有实时画面，没有材质缩略图，这些不是这个插件的目标。
- **`.shader` 的 filetype 由你的配置决定。** 原版 Neovim 把 `*.shader` 认成 `gdshader`；Unity 项目需要自己映射到 `shaderlab`（AstroNvim 用户可写在 `filetypes.extension` 里）。插件自己不抢 `.shader`，避免破坏 Godot。
- **`glsl` 解析器不装也能用**，`hlsl` 与 `shaderlab` 就够了；装了之后 `glsl` 文件也会生效。

## 性能

5000 行 / 1000 个装饰点的实测（Neovim 0.12.3）：

| 动作 | 耗时 |
|---|---|
| 全量首绘 `decor.render` | 224 ms |
| `redraw!` | 0.45 ms |
| 交互期重绘 | 只重绘改动行 ±1，120 ms 防抖 |

## 测试

```powershell
nvim --headless -u tests/minimal_init.lua -c "PlenaryBustedDirectory tests/ {minimal_init='tests/minimal_init.lua'}"
```

当前 39 个 spec：`core_spec` 17 个（解析、求值、步长、颜色、跨行站点）、`adjust_spec` 7 个（步进、右侧查找、undo 粒度、Visual 回退）、`ui_spec` 15 个（装饰、浮窗、宏颜色、高亮重建、feature 门）。

## 许可

MIT
