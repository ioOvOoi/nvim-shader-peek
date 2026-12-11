# nvim-shader-peek

在 Neovim 里直接查看并调节 shader 常量的字符级插件——不用图片、不用鼠标、不写源码注解。

## 特性

- **行内色块 & 双解**：`float3`/`float4`/`Color` 前插入空格背景色块，行尾展示线性与 sRGB hex（及 HDR tonemap 提示）。
- **标量条 & 求值**：`▁▂▃▄▅▆▇█` 标量条、ShaderLab `Range(min, max)` 进度、常量折叠与整型除法提示。
- **纯键盘步进**：`<C-a>` / `<C-x>` 智能浮点步进（整数与 hex 退回原生），支持 `[count]`、`.` 重放与 Visual 多行调节。
- **分量浮窗**：`<leader>ss` 展开向量/颜色分量，用 `h`/`l`/`H`/`L` 调节，`<CR>` 提交、`q` 撤销关闭（`undojoin` 合成一步）。

## 快速配置（lazy.nvim）

```lua
{
  "ioOvOoi/nvim-shader-peek",
  ft = { "hlsl", "glsl", "shaderlab", "gdshader" },
  opts = {},
}
```

完整配置项与默认参数见 [docs/CONTRACT.md](docs/CONTRACT.md) 与 `:h shader-peek`。

## 命令与默认键位

| 命令 / 键位 | 作用 |
|---|---|
| `:ShaderPeekToggle [feature]` | 开关全部或单个 feature（`swatch\|bar\|eval\|adjust\|float\|refactor`） |
| `:ShaderPeekHealth` | 汇总 core 模块、Treesitter parser 与当前 buffer 站点数 |
| `<C-a>` / `<C-x>` | 浮点步进（整数/hex 保留原生；支持 `.` 重放与 Visual 多行） |
| `<leader>ss` | 打开分量浮窗（`h`/`l` 调、`H`/`L` ×10、`j`/`k` 切分量、`<CR>` 提交、`q` 撤销） |

## 测试

```powershell
nvim --headless -u tests/minimal_init.lua -c "PlenaryBustedDirectory tests/ {minimal_init='tests/minimal_init.lua'}"
```
