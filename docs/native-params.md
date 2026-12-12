# 参数浏览器与收藏

在插件的 `setup()` 调用中注册命令（本模块不会修改公共入口）：

```lua
require("shader-peek.params").register()
```

在已有 Tree-sitter 解析器的 shader buffer 中：

- `:ShaderPeekParams` 按类型列出当前 buffer 的解析站点；`:ShaderPeekParams width` 按名称、值或类型做不区分大小写的子串搜索。
- 选中条目后，原生选择器提供「跳转」或「切换收藏」；取消选择不会操作 buffer。Telescope 和 Snacks 按确认键跳转，按 `<C-w>` 切换收藏。
- 原生选择器默认使用 `vim.ui.select`；搜索词放在命令后。Telescope 和 Snacks 选择器还提供各自的交互搜索。

可在调用 `register()` 前设置全局选项，或显式传入选项；显式选项优先：

```lua
vim.g.shader_peek_params = { picker = "native" } -- native、telescope 或 snacks
require("shader-peek.params").register({ picker = "telescope" })
```

选择 `telescope` 或 `snacks` 时需自行安装对应插件。若指定的插件不可用，Neovim 会报出缺失模块；默认不依赖它们。

程序接口：`list(bufnr, {query = "..."})` 返回按类型、行列排序的条目；`jump(entry)` 跳转；`toggle_watch(entry)` 返回收藏后的状态；`watched(bufnr)` 返回当前收藏；`open(bufnr, opts)`、`open_watch(bufnr, opts)` 打开选择器；`register(opts)` 注册两个命令。`bufnr` 可为 `nil` 或 `0`，表示当前 buffer。

收藏只存在当前 Neovim 会话与对应 buffer 内，buffer 被 wipe 或 Neovim 退出后清除；插入行时会随位置移动。参数源于现有 `shader-peek.parse.scan`，所以范围和解析器支持的站点一致，包括属性、宏和其他可调常量；无法识别的语法不会列出。删除或改名后的收藏不会显示。
