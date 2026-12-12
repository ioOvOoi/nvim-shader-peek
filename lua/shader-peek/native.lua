local M = {}
local initialized = false

-- 只列出可直接执行的命令，带必填参数的命令留在命令行使用。
local function panel()
  local win = vim.api.nvim_get_current_win()
  local buf = vim.api.nvim_get_current_buf()
  local choices = {}
  for name, spec in pairs(vim.api.nvim_get_commands({ builtin = false })) do
    if vim.startswith(name, 'ShaderPeek') and name ~= 'ShaderPeekPanel'
      and spec.nargs ~= '1' and spec.nargs ~= '+' then
      table.insert(choices, name)
    end
  end
  table.sort(choices)
  vim.ui.select(choices, { prompt = 'Shader Peek' }, function(choice)
    if choice and vim.api.nvim_win_is_valid(win) and vim.api.nvim_win_get_buf(win) == buf then
      vim.api.nvim_set_current_win(win)
      vim.cmd({ cmd = choice })
    end
  end)
end

function M.setup()
  require('shader-peek.viewport').setup()
  if initialized then return end
  for _, name in ipairs({ 'params', 'tune', 'diagnostics', 'lab', 'snapshot', 'project', 'formula' }) do
    require('shader-peek.' .. name).register()
  end
  vim.api.nvim_create_user_command('ShaderPeekPanel', panel, { desc = '选择 Shader Peek 工具' })
  initialized = true
end

return M
