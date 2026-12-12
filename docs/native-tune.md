# 原生调参

把光标放到目标字面量或其同一行的左侧，然后执行命令。颜色命令只处理三或四分量颜色；`ShaderPeekTune` 也可处理普通数值。

## 命令

- `ShaderPeekColor`：打开调色浮窗。
- `ShaderPeekTune`：打开调色或普通数值浮窗。
- `ShaderPeekCopy`：把当前线性颜色复制为 `float3(...)` 或 `float4(...)`。
- `ShaderPeekPaste`：把剪贴板中的同宽度线性颜色写入当前站点。

所有命令都带 `ShaderPeek` 前缀。`setup()` 会调用一次 `require('shader-peek.tune').register()`。

## 浮窗按键

`j`/`k` 选择分量，`h`/`l` 使用普通步长，`H`/`L` 使用精细步长。`m` 在 RGB 与 HSV 间切换，`x` 输入 `#RRGGBB`，`e` 直接输入当前分量数值。`p` 开关等比联动，`b` 开关亮度锁。

`Enter` 把全部暂存修改一次写入源文件，因此一次 `u` 即可撤销。`q` 或 `Esc` 直接关闭，不修改源文件。源文件在浮窗打开后发生变化时，确认会被拒绝。

## 配置

在 `vim.g.shader_peek_tune` 中设置 `step`、`fine_step` 和 `range`，也可以把同名字段作为表传给 `register()`、`open()`、`copy()` 或 `paste()`。显式参数优先。

颜色值限制在 0 到 1。普通数值使用显式 `range` 或 ShaderLab 的 `Range(min, max)`；两者都没有时不加范围。等比联动按比例调整 RGB 三个分量，亮度锁把结果缩放回原亮度。范围限制优先于这两种联动。
