-- 仅接管明确的 HLSL / Unreal shader 后缀；.shader 留给用户既有配置（Unity/Godot 共用后缀）。
vim.filetype.add({
  extension = {
    hlsl = "hlsl",
    hlslinc = "hlsl",
    hlsli = "hlsl",
    cginc = "hlsl",
    compute = "hlsl",
    usf = "hlsl",
    ush = "hlsl",
  },
})
