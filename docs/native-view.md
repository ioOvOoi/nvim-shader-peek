# 大文件视口模式

超过 `limits.max_lines` 的文件不再关闭装饰，而是只处理当前可见区域。

## 用法

插件的 `setup()` 已自动注册此模块。

滚动、窗口尺寸变化、进入窗口和关闭窗口都会在 60 毫秒后刷新。`vim.g.shader_peek_view` 与 `setup` 参数都可以覆盖默认值：

```lua
vim.g.shader_peek_view = { debounce_ms = 120 }
require("shader-peek.viewport").setup({ debounce_ms = 0 })
```

## 行为

- 可见区间取自显示该缓冲区的全部窗口，重叠区间会合并。
- 多窗口同时显示时，每个窗口保留自己的装饰；窗口关闭后清除不可见区域。
- 普通大小文件和局部刷新仍走原有路径。
- 大文件视口刷新不执行全文件同值计数。
- 同一 `changedtick` 和 Tree-sitter 树会复用符号环境；编辑后自动重建。
- ShaderLab 仍使用完整解析，以保持其注入树行为。

## init.lua 接线建议

重复调用 `viewport.setup()` 会重建 `shader_peek_viewport` 自动命令组。
