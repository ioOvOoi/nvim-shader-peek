-- 延迟加载入口：只在用户执行命令时才 require 主模块。
if vim.g.loaded_shader_peek then
  return
end
vim.g.loaded_shader_peek = true

vim.api.nvim_create_user_command("ShaderPeekToggle", function(opts)
  local sp = require("shader-peek")
  if not sp._setup_done then
    sp.setup()
  end
  local arg = opts.args ~= "" and opts.args or nil
  sp.toggle(arg)
end, {
  nargs = "?",
  desc = "开关 shader-peek 的全部或单个 feature",
  complete = function(lead)
    local items = { "swatch", "bar", "eval", "adjust", "float", "refactor" }
    return vim.tbl_filter(function(item)
      return vim.startswith(item, lead)
    end, items)
  end,
})

vim.api.nvim_create_user_command("ShaderPeekHealth", function()
  require("shader-peek.health").run_command()
end, {
  desc = "显示 shader-peek 运行状态与 parser 检查结果",
})
