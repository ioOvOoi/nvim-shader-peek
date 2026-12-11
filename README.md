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
| 双色彩空间 hex | 行尾同时给线性与 sRGB 两种解：`L#ff8033 · s#ffbc7c`。终端色块只做相对比较，hex 才是数据 |
| 标量条 | `▁▂▃▄▅▆▇█` 八级条，Unity `Range(min,max)` 附带百分比 |
| 常量折叠 | `1.0/3.0` → `≈0.3333`，`PI*2` → `≈6.2832`，`smoothstep(0.2,0.8,0.5)` → `= 0.5` |
| 整型陷阱 | `1/3` → `= 0 (int)`，这类改错在 shader 里最难查 |
| 键盘步进 | `<C-a>` / `<C-x>` 按小数位推步长：`0.05→0.04`、`12.3→12.4`。整数与 hex 交回原生 |
| 可重放 | `.` 重复上一次调节，`3<C-a>` 走三步，Visual 多行一次改完且只算一步 undo |
| 分量浮窗 | `<leader>ss` 打开，`h`/`l` 调、`H`/`L` 十倍、`j`/`k` 换分量、`<CR>` 提交、`q` 撤销 |

## 安装

[lazy.nvim](https://github.com/folke/lazy.nvim)：

```lua
{
  "ioOvOoi/nvim-shader-peek",
  ft = { "hlsl", "glsl", "shaderlab", "gdshader" },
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
  features = { swatch = true, bar = true, eval = true, adjust = true, float = true, refactor = false },
  filetypes = { "hlsl", "glsl", "shaderlab", "gdshader" },
  color_space = "auto",   -- "auto" | "linear" | "srgb"：只影响行尾先显示哪个
  precision = 4,          -- 常量折叠显示几位有效数字
  debounce_ms = 120,
  swatch_width = 2,
  bar_width = 8,
  bar_scope = "parameters", -- "parameters"：只给属性与宏挂条；"all"：任何标量都挂
  color_scope = "constructors", -- "constructors" | "all"
  keymaps = {
    enable = true,
    adjust_next = "<C-a>",
    adjust_prev = "<C-x>",
    float_open = "<leader>ss",
  },
  limits = { max_lines = 20000, max_marks = 2000 },
})
```

`bar_scope = "parameters"` 是刻意的默认值：`(nDotL + 1.0) * 0.5` 里的 `1.0` 和 `0.5` 是结构常量，给它们挂条会把代码挤满，也会诱导你改错东西。

## 命令与键位

| 命令 / 键位 | 作用 |
|---|---|
| `:ShaderPeekToggle [feature]` | 开关全部或单个 feature（`swatch` `bar` `eval` `adjust` `float` `refactor`） |
| `:ShaderPeekHealth` | 列出模块、解析器、当前 buffer 站点数 |
| `<C-a>` / `<C-x>` | 浮点按小数位步进；整数、hex 走原生；支持 `[count]`、`.`、Visual |
| `<leader>ss` | 分量浮窗 |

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
