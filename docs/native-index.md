# 原生项目索引

索引按文件系统项目边界扫描 HLSL、GLSL、ShaderLab、Unreal `.usf` / `.ush` 与 WGSL。调用方需在插件 setup 中注册一次：

```lua
require("shader-peek.project").register()
```

`:ShaderPeekIndex` 将发现的声明列入 quickfix；`:ShaderPeekReferences` 查找光标下标识符，也可传入名称，例如 `:ShaderPeekReferences MyParameter`。`:ShaderPeekImpact` 列出直接或间接 include 当前文件的项目内文件。quickfix 中用回车跳到结果，`:cnext` / `:cprev` 切换。引用结果包含声明本身；它是完整标识符文本匹配，不做作用域、条件编译或重载解析。

配置可在注册之前设置全局变量，或者直接传给 `register`。显式参数优先：

```lua
vim.g.shader_peek_index = {
  root = "D:/MyGame",
  max_files = 5000,
  include_mappings = {
    ["/Project"] = "Shaders",
    ["/Plugin/MyPlugin"] = "Plugins/MyPlugin/Shaders",
  },
}
require("shader-peek.project").register()
```

映射的目标相对项目根目录，绝对路径也只能指向项目根目录内部。默认从当前文件向上寻找 `.git` 或 `.uproject`，找不到时使用当前文件所在目录。索引每次命令重新建立，并读取已加载 buffer 中未保存的内容。文件数超限时 Index 标题标记 `truncated`；此时引用和影响结果可能不完整，应调高 `max_files`。扫描跳过符号链接目录及常见构建目录。

Lua 接口：`project.config(opts)`、`project.project_root(path)`、`project.build(opts)`、`project.references(index, name)` 和 `project.impact(index, path)`。`build` 返回 `files`、`decls`、`by_name`、`includes`、`dependents`、`truncated`；声明的 `row`、`col` 从零开始，references 的 `lnum`、`col` 是 quickfix 使用的一基坐标。

识别采用轻量文本扫描，不展开宏或运行预处理器。可识别单行宏、常量、全局参数、cbuffer 成员、WGSL module 变量、const、override 与结构字段；复杂多行声明、WGSL 属性换行、条件编译、同名符号绑定和未配置的虚拟 include 不保证识别。Engine 位于项目外时，映射不会越界读取：要分析 Engine shader，请另行以 Engine 目录为根建立索引。
