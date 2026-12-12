local M = {}
local bound = {}

function M.open()
  local line = vim.api.nvim_get_current_line()
  local path = line:match('^%s*#%s*include%s*[<"]([^>"]+)[>"]')
  if path then
    local file = require('shader-peek.project').include_target(path)
    if file then vim.cmd.edit({ args = { file } })
    else vim.notify('未找到项目内的包含文件 ' .. path, vim.log.levels.WARN) end
    return
  end
  local word = vim.fn.expand('<cword>')
  local cfg = require('shader-peek').config
  if cfg.probe and cfg.probe.values and cfg.probe.values[word] ~= nil then
    return vim.cmd.ShaderPeekProbe()
  end
  local expr = line:match('=%s*([^;]+)') or line:match('^%s*return%s+([^;]+)')
  local fn = expr and expr:match('^([%w_]+)%s*%(')
  if fn and not fn:match('%d$') and expr:find('%f[%w_]x%f[^%w_]') and not expr:find('%.x') then
    return require('shader-peek.lab').open_plot({ curves = { { label = expr, expr = expr } } })
  end
  if fn and not fn:match('%d$') and not fn:match('^vec%d') then return vim.cmd.ShaderPeekInspect() end
  local kind = require('shader-peek.tune').cursor_kind()
  if kind == 'color' then return vim.cmd.ShaderPeekColor() end
  if kind == 'scalar' then return vim.cmd.ShaderPeekTune() end
  if expr or kind then return vim.cmd.ShaderPeekInspect() end
  vim.cmd.ShaderPeekPanel()
end

function M.bind(buf, lhs)
  if not lhs and not bound[buf] then return end
  vim.api.nvim_buf_call(buf, function()
    local old = bound[buf]
    if old and vim.fn.maparg(old, 'n', false, true).callback == M.open then
      vim.keymap.del('n', old, { buffer = buf })
    end
    bound[buf] = nil
    if type(lhs) ~= 'string' or lhs == '' then return end
    -- 同时检查前缀，避免挡住已有的多键操作。
    if vim.fn.mapcheck(lhs, 'n') ~= '' or vim.fn.maparg(lhs, 'n', false, true).lhs then return end
    vim.keymap.set('n', lhs, M.open, { buffer = buf, desc = 'Shader Peek 上下文操作' })
    bound[buf] = lhs
  end)
end

function M.forget(buf) bound[buf] = nil end
return M
