local eq = assert.are.same
local tune = require('shader-peek.tune')
local clip = ''
local function key(s)
  vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(s, true, false, true), 'mx', false)
end
local function buffer(lines, ft, row)
  local b = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(b, 0, -1, false, lines)
  vim.api.nvim_set_current_buf(b)
  vim.bo[b].filetype = ft or 'hlsl'
  vim.api.nvim_win_set_cursor(0, { row or 1, 0 })
  return b
end
local function line(b, n) return vim.api.nvim_buf_get_lines(b, (n or 1) - 1, n or 1, false)[1] end

describe('native tune', function()
  before_each(function()
    vim.g.clipboard = { name = 'test', copy = { ['+'] = function(lines) clip = table.concat(lines, '\n') end, ['*'] = function(lines) clip = table.concat(lines, '\n') end }, paste = { ['+'] = function() return { vim.split(clip, '\n'), 'v' } end, ['*'] = function() return { vim.split(clip, '\n'), 'v' } end }, cache_enabled = 0 }
  end)
  it('registers the four commands', function()
    tune.register()
    for _, name in ipairs({ 'ShaderPeekColor', 'ShaderPeekCopy', 'ShaderPeekPaste', 'ShaderPeekTune' }) do
      assert.equals(2, vim.fn.exists(':' .. name))
    end
  end)
  it('stages edits until confirmation, then undoes them together', function()
    local original = 'float3 c = float3(0.1, 0.2, 0.3);'
    local b = buffer({ original })
    tune.open()
    key('lljL')
    eq(original, line(b))
    key('<CR>')
    eq('float3 c = float3(0.12, 0.201, 0.3);', line(b))
    vim.cmd('undo')
    eq(original, line(b))
  end)
  it('cancels without editing the source', function()
    local original = 'float3 c = float3(0.1, 0.2, 0.3);'
    local b = buffer({ original })
    tune.open()
    key('llq')
    eq(original, line(b))
  end)
  it('copies and pastes linear float4 and rejects mismatched width', function()
    buffer({ 'float4 c = float4(0.5, 0.25, 0.125, 1.0);' })
    eq('float4(0.5, 0.25, 0.125, 1.0)', tune.copy())
    local b = buffer({ 'float4 c = float4(0.0, 0.0, 0.0, 0.0);' })
    tune.paste()
    eq('float4 c = float4(0.5, 0.25, 0.125, 1.0);', line(b))
    clip = 'float3(1, 0, 0)'
    assert.has_error(function() tune.paste() end)
  end)
  it('honours ShaderLab Range during tuning', function()
    local b = buffer({ 'Shader "X" {', 'Properties {', ' _Power ("Power", Range(0, 1)) = 0.99', '}', '}' }, 'shaderlab', 3)
    tune.open({ step = 0.1 })
    key('l<CR>')
    eq(' _Power ("Power", Range(0, 1)) = 1.0', line(b, 3))
  end)
  it('accepts sRGB hex and converts to linear values', function()
    local b = buffer({ 'float3 c = float3(0.0, 0.0, 0.0);' })
    local prev = vim.ui.input
    vim.ui.input = function(_, cb) cb('#808080') end
    tune.open()
    key('x<CR>')
    vim.ui.input = prev
    eq('float3 c = float3(0.2158605, 0.2158605, 0.2158605);', line(b))
  end)
  it('rejects source changes while the window is open', function()
    local b = buffer({ 'float3 c = float3(0.1, 0.2, 0.3);' })
    tune.open()
    vim.api.nvim_buf_set_lines(b, 0, -1, false, { 'float3 c = float3(0.4, 0.5, 0.6);' })
    key('l<CR>')
    eq('float3 c = float3(0.4, 0.5, 0.6);', line(b))
    key('q')
  end)
end)
