-- 延迟加载入口：只在用户执行命令时才 require 主模块。
if vim.g.loaded_shader_peek then
  return
end
vim.g.loaded_shader_peek = true

if vim.fn.exists(":ShaderPeekPanel") == 0 then
  vim.api.nvim_create_user_command("ShaderPeekPanel", function()
    require("shader-peek").setup()
    vim.cmd("ShaderPeekPanel")
  end, { desc = "选择 Shader Peek 工具" })
end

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
    local items = { "swatch", "bar", "eval", "adjust", "float", "curve", "refactor" }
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

local function run_opt(mod_name, fn_name, label)
  local sp = require("shader-peek")
  if not sp._setup_done then
    sp.setup()
  end
  local mod = sp.require_opt(mod_name)
  if not mod or type(mod[fn_name]) ~= "function" then
    vim.notify("shader-peek: " .. label .. " 不可用（缺少 " .. mod_name .. "）", vim.log.levels.WARN)
    return
  end
  mod[fn_name](vim.api.nvim_get_current_buf())
end

vim.api.nvim_create_user_command("ShaderPeekDiff", function()
  run_opt("shader-peek.refactor", "pre_save_diff", "保存前 diff")
end, {
  desc = "对比当前 buffer 常量改动并输出到 quickfix",
})

vim.api.nvim_create_user_command("ShaderPeekLedger", function()
  run_opt("shader-peek.ledger", "open_panel", "改动台账")
end, {
  desc = "打开会话内常量改动台账",
})

vim.api.nvim_create_user_command("ShaderPeekInclude", function()
  run_opt("shader-peek.include", "open_panel", "include 影响分析")
end, {
  desc = "分析当前文件宏/常量的 #include 影响范围",
})

vim.api.nvim_create_user_command("ShaderPeekExtract", function()
  run_opt("shader-peek.refactor", "extract_const", "提取为常量")
end, {
  desc = "将光标处字面量提取为 const / static const",
})
