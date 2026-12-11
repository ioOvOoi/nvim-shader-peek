# shader-peek 实施计划

> 一个插件，一个需求：**在 Neovim 里编辑 shader 时，把代码里的数字变成能直接看懂的东西。**
> 不做渲染器，不做预览器，只做「常量可视化 + 就地调节」。

版本：v1 计划稿（2026-12-11）
本机基线：Neovim 0.12.3 / Ghostty / AstroNvim / Windows

---

## 1. 硬约束（不是选项）

| 约束 | 原因 |
|---|---|
| 只用字符：空格配背景色、`▀▄`、`▁▂▃▄▅▆▇█`、braille `⣿` | 不要图片，不要图形协议，任何终端都能跑 |
| 只用键盘 | `<C-a>` / `<C-x>` / `g@` / 浮窗按键。全部可 `.` 重放、可进宏 |
| 注解不写 buffer | 只走 extmark，不进 undo 树，不改一个字节源码 |
| 热路径零弹窗 | 一旦 `input()`，`q` 宏录制就废 |
| 只做静态常量 | 没有 GPU，没有运行时值。运行时数据一律不做 |
| 色块只做相对比较 | 终端主题、gamma、未开 `termguicolors` 都会骗人，hex 数值才是可验收数据 |

**明确不做**：成品渲染、2D 场/噪声图、3D gizmo、动画、鼠标拖拽、材质缩略图、GPU 耗时统计。

---

## 2. 形象化形式清单

这是本计划的主体。每种形式 = 一个「看什么」→「长什么样」的映射。

### 2.1 数值类

| # | 形式 | 看什么 | 长什么样 | 阶段 |
|---|---|---|---|---|
| F1 | **行内色块** | `float3(1.0,0.5,0.2)` 到底什么色 | 字面量前插 2 格背景色（空格配 `guibg`，抗 `ambiwidth=double`） | M1 |
| F2 | **RGBA 双色块** | 第 4 分量 alpha 影响多大 | `▀▄` 上色下灰，alpha 用文字标 `α0.5` | M2 |
| F3 | **色彩空间双解** | 0.5 是线性还是 sRGB | 行尾 `L#FFBC7C · s#FF8033`，亮度差 | M1 |
| F4 | **HDR 标注** | 4.0 的色块为什么和 1.0 一样 | `HDR 4.0 → 显示 0.80 (Reinhard)`，永不假装原色 | M1 |
| F5 | **8 级标量条** | `0.05` 是小还是刚好 | `▁▁▁▁▁▁▁▁` + `[0,1]` 量程 + 端点 | M1 |
| F6 | **8×N 级长条** | `MAX_STEPS 120` 在 256 里占多少 | 10 格 `▏▎▍▌▋▊▉█`，80 级精度 | M1 |
| F7 | **分量并排 + 轴标签** | `vec3` 的 x/y/z 各是多少 | 三条独立条 + `x ████ y ██ z █` | M1 |
| F8 | **向量模与归一化** | 这个法线归一了吗 | `len 1.000 ✓` 或 `len 0.87 ⚠ 未归一化` | M2 |
| F9 | **对数条** | 光照强度跨 4 个数量级 | 十进制刻度条 + `1e2 · 1e3` 标记 | M2 |

### 2.2 表达式类

| # | 形式 | 看什么 | 长什么样 | 阶段 |
|---|---|---|---|---|
| F10 | **常量折叠** | `1.0/3.0`、`PI*2`、`smoothstep(.2,.8,.5)` 等于多少 | 行尾 `≈0.3333` / `≈6.283` / `= 0.5` | M1 |
| F11 | **整型陷阱** | `1/3` 在 int 里是 0 | `= 0 (int 除法)`，红标 | M1 |
| F12 | **f32 精度** | 为什么不是 1/3 | 默认 4 位加 `≈`，浮窗给 f32 精确值 `0.33333334` | M1 |
| F13 | **单位声明** | 0.05 是 UV 还是世界单位 | `uv: 屏高 5%` / `world: 5cm` / `⚠ 单位未声明` | M2 |
| F14 | **已知常量身份** | `2.2`、`0.299/0.587/0.114` 是什么 | `⟵ 伽马` / `⟵ Rec.601 luma` | M2 |
| F15 | **宏间接引用** | `tint` 在哪定义、值多少 | 注解继承 `#define` 的值 + `gd` 跳定义 | M2 |
| F16 | **方向常量保护** | `1.0 - x` 里的 1 不是「一」 | 标为结构常量，`<C-a>` 只警告不改，另给极性翻转 | M2 |

### 2.3 区间与形状类

| # | 形式 | 看什么 | 长什么样 | 阶段 |
|---|---|---|---|---|
| F17 | **区间端点标注** | `smoothstep(0.2,0.8,x)` 的软硬 | `└0.2──线性 0.6──0.8┘ 中点 0.5` | M2 |
| F18 | **传递曲线** | `pow(x,2.2)` 是不是伽马方向 | 4 行 braille，96×16 点，标拐点与 `y=0.5` | M3 |
| F19 | **单行 sparkline** | 低频波形整体形状 | `▅▆▇█████▇▆▅▄▃▂▁▁`，不撑行高 | M3 |
| F20 | **量化阶梯带** | `floor(x*16)/16` 之后长什么样 | `▐▌▐▌▐▌▐▌ 16 级 · 硬边` | M3 |
| F21 | **cosine palette 色带** | `a+b*cos(TAU*(c*t+d))` 出什么色 | 60 格连续色带，改 c/d 实时重画 | M3 |
| F22 | **调色板数组** | `float3 palette[5]` 五个色 | `█ █ █ █ █  0 1 2 3 4` | M2 |
| F23 | **频率换算** | `uv*8.0` / `_Time*2.0` 是什么频率 | `每 uv 8 周期 · 特征尺寸 0.125` / `0.318 Hz` | M3 |
| F24 | **ShaderLab range** | `_Range("R", range(0,5)) = 3` 在哪 | `[0───●──5] 60%`，Unity Properties 块专用 | M1 |

### 2.4 结构与一致性类

| # | 形式 | 看什么 | 长什么样 | 阶段 |
|---|---|---|---|---|
| F25 | **同值出现次数** | 这个魔数散在几处 | `0.05 ×6` + `]s`/`[s` 逐个跳 | M2 |
| F26 | **提取为常量** | 想把魔数变成 `static const` | 预览每个站点、可勾选子集、插入声明 | M2 |
| F27 | **保存前 diff** | 这次 `:w` 到底改了啥 | quickfix 列出「旧值 → 新值 + 条」 | M2 |
| F28 | **改动台账** | 十分钟前那个更好的值 | 会话内 `L42 wall 0.050→0.035`，可逐条回退 | M3 |
| F29 | **include 影响** | 改这个 `#define` 会炸几个 shader | `被 20 个文件引用` + 清单 | M3 |

---

## 3. 交互清单

| 动作 | 键 | 说明 |
|---|---|---|
| 调数值 | `<C-a>` / `<C-x>` | 浮点走自定义步长（按小数位），**整数/hex 交回原生**（实测原生浮点行为是错的：`0.5→1.5`） |
| 大步 / 精细 | `3<C-a>` / 浮窗 `H` `L` | count 语义保留 |
| 重放 | `.` | `operatorfunc` + `g@l`，本机无 vim-repeat，不用它 |
| 锁分量 | `<leader>s1/2/3/4` | 只改 vec 的第 N 分量，保留 `1.0` / `0.5f` 原格式 |
| 分量浮窗 | `<leader>ss` | `h`/`l` 调节，`q` 关；一次调节 = 一步 undo（`undojoin`） |
| 展开/收起 | `<leader>s<CR>` | 切换本行详细注解 |
| 全局开关 | `:ShaderPeekToggle [feature]` | `swatch` / `curve` / `eval` / `adjust` / `float` 独立开关 |

---

## 4. 分期与验收标准

### M1 — 第一眼价值（3 个文件 ~600 行）

范围：F1 F3 F4 F5 F6 F7 F10 F11 F12 F24 + `<C-a>/<C-x>` 浮点步进 + 分量浮窗 + `ftdetect`

| 验收项 | 判定方式 |
|---|---|
| `.hlsl` / `.ush` / `.shader` 打开后 `filetype` 非空 | `nvim --headless` 断言 `&ft` |
| 一个 `float3(1.0,0.5,0.2)` 后出现 2 格背景色 | `screenchar()` / `nvim_buf_get_extmarks` 断言位置与 `hl_group` |
| `1.0/3.0` 行尾显示 `≈0.3333` | 固定 fixture 断言虚拟文本内容 |
| `<C-a>` 在 `0.05` 上得 `0.06`，在 `0.5` 上得 `0.6` | child nvim `feedkeys` 后断言 buffer 文本 |
| `<C-a>` 后按 `.` 得到同样增量 | 同上，连按两次 |
| `5<C-a>` 走 5 步 | 同上 |
| 两次 `<C-a>` 后 `u` 一次复原两步 | 同上（`undojoin` 语义） |
| 整数 `120` 上 `<C-a>` 行为与原生一致 | 回归测试 |
| 5000 行文件 500 个 extmark 重绘 < 5 ms | 计时脚本（不进 CI 断言） |
| `feature` 关掉后不再注册 autocmd / mapping | `nvim_get_autocmds` / `maparg` 为空 |
| `plenary` 测试全绿 | `nvim --headless -c 'PlenaryBustedDirectory tests/'` |

### M2 — 让它成为工作流（+800 行）

F2 F8 F13 F14 F15 F16 F17 F22 F25 F26 F27 + 单位配置 + 分组面板

验收：配置里声明 `uv` 量程后条的位置正确；提取常量后 6 处替换全部命中且可勾选排除；保存前 diff 列出的行号与内容与实际 diff 一致。

### M3 — 形状与回看（+600 行）

F18 F19 F20 F21 F23 F28 F29

验收：`smoothstep` fixture 画出的点阵与参考文本逐 char 相等；palette 色带 60 格颜色可复算；台账逐条回退后 buffer 与原始快照相等。

---

## 5. 架构定案

### 5.1 目录

```
lua/shader-peek/
  init.lua            setup、feature 门、健康检查
  config.lua          8 个配置键 + 未知键 warn
  parse.lua           Treesitter：范围 query、捕获分类、单位/量程推断
  eval.lua            AST 递归求值器（含 f32 舍入）
  color.lua           linear/sRGB、hex、HDR tonemap、亮度
  step.lua            步长推导、分量解析、格式保留
  decor.lua           extmark 装饰（色块 / 条 / 结果）
  adjust.lua          operatorfunc + `<C-a>` / 视觉模式
  float.lua           分量浮窗
  refactor.lua        计数、跳转、提取常量、保存前 diff
  health.lua
queries/hlsl/shader_peek.scm         真身
queries/glsl/shader_peek.scm        ; inherits: hlsl
ftdetect/shader-peek.lua            .hlsl .hlsli .fx .fxh .usf .ush
plugin/shader-peek.lua              只挂命令与 FileType autocmd（require 延迟）
tests/                              plenary
```

### 5.2 四个技术定案

**解析层**

- 一份 query，只用 HLSL/GLSL 两套 grammar 的**交集节点**：`number_literal` `call_expression` `binary_expression` `field_expression` `preproc_def` `preproc_arg` `primitive_type` `type_identifier`。
- 构造器按 `call_expression` 的 `function` **文本**匹配（`floatN/halfN/vecN/ivecN/uvecN/bvecN`），不看节点类型 —— 实测它是 `identifier` 不是 `type_identifier`。
- `#define TINT float3(1,0.5,0.2)` 的宏体是单个 `preproc_arg` 纯文本，必须单独走一条窄通道。
- 不做正则兜底。parser 缺失就整层关闭，`:checkhealth` 指路 `:TSInstall hlsl glsl`。
- 只对「改动行 ±1」跑 `query:iter_captures`（实测 0.21 ms），不缓存 AST。

**装饰层**

- 持久 `extmark`，不用 `decoration_provider`（500 个 extmark 重绘 0.37 ms，`on_line` 没有收益且错误难查）。
- 刷新：`InsertEnter` 冻结清空 → `InsertLeave` 全量重建 → `TextChanged` 只重建改动行 ±1，120 ms 防抖。
- 位置：色块 `virt_text_pos='inline'`，结果 `'eol'`。**绝不用 `overlay`**，会遮数字。
- `undo_restore=false` + 每次重建先 `nvim_buf_clear_namespace`，防幽灵标记。
- `hl_group` 必须量化缓存：4096 次 `nvim_set_hl` 耗时 842 ms。
- 宽度：`ambiwidth=double` 下 `█▀▄▏▎▍` 变 2 格，**空格配背景色最稳**。

**调节层**

- 只在 shader buffer 里定义，`expr=true`，回调返回原键做 fallback（不递归）。
- 整数与 hex 交回原生，保留 `nrformats` 与视觉计数语义。
- 全走 `nvim_buf_set_text` 精确到分量范围；`normal! g@l` 只在注册重放时用一次。
- `operatorfunc` + `g@l` 做重放；约束：重放时只读光标位置和模块内 `last_delta`，不引用捕获的行列。
- 浮窗 `undojoin` 必须包裹，首次不 join（`E790`）。

**求值层**

- 对 AST 递归求值，值模型 `{ scalar | vec, width, is_int }`。
- 每个运算后按 f32 舍入：`tonumber(ffi.cast('float', x))`（`1/3 → 0.3333333432674408`）。
- 整型除法显式标注，这是 TA 最容易踩的坑。
- 任何叶子不可求值就放弃装饰，**不猜**。

### 5.3 与已有插件

| 插件 | 关系 |
|---|---|
| `nvim-highlight-colors`（已装） | 并行。它只认 hex/颜色名，我们只认数值构造器，触发域不重叠 |
| `dial.nvim`（未装） | 可能被占。setup 时 `maparg` 探测，有则存 fallback，只在本 buffer 抢 |
| `vim-repeat`（未装） | 不依赖 |
| `plenary`（已装） | 测试用。`mini.test` 未装，不考虑 |
| Unity `shaderlab` 注入 `hlsl` | [[Unverified]] 注入树坐标可直接复用，未实跑。M1 第一个 fixture 用你自己的 `A:\Projects\HLSL\Test1.hlsl` 验证 |

---

## 6. 已实测事实（不要再讨论）

| 事实 | 值 |
|---|---|
| Neovim | 0.12.3，LuaJIT |
| `.hlsl` filetype | **空**，必须自带 ftdetect |
| `.hlsli` filetype | `conf`（错） |
| `.frag/.comp/.glsl` | `glsl` |
| 已装 treesitter parser | `hlsl` `gdshader` `markdown` `markdown_inline` `c_sharp`；**`glsl` 未装** |
| 往返 `#ff0000` 型高亮 | `nvim-highlight-colors` 用 `virt_text_pos='inline'`，本机 TUI 已验证（`utils.lua:146-154`） |
| 全量 query（5000 行） | 96 ms 首解析 / 50 ms 全量 / **0.21 ms 20 行** |
| extmark 开销 | 500 个插入 2.1 ms，重绘 0.37 ms |
| `nvim_set_hl` 开销 | 4096 次 842.71 ms |
| 曲线分辨率 | 1 行 braille = 4 个垂直点，`smoothstep` 与 `pow(2.2)` 不可分；4 行 = 16 点 |
| 原生 `<C-a>` 对浮点 | `0.5→1.5`，`3.14→4.14`，`1e-3→2e-3` —— 不可用 |

---

## 7. 开工前只剩两个待定项

1. **色彩空间默认**：零配置时同时给线性/sRGB 双解，配置声明后才单解 —— 是否照此办？
2. **MVP 边界**：M1 我按「色块 + 条 + 求值 + `<C-a>` + 分量浮窗」切，曲线与 palette 放 M3。是否要提前？

以上两项不阻塞：按推荐值先写代码，改配置即可，不动架构。
