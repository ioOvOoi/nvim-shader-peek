describe('无图片工具入口', function()
  local sp = require('shader-peek')
  it('重复初始化后仍可使用所有入口，视口监听不累加', function()
    sp.setup({})
    local function listeners()
      return #vim.api.nvim_get_autocmds({ group = 'shader_peek_viewport' })
    end
    local n = listeners()
    assert.is_true(n > 0)
    sp.setup({})
    assert.equals(n, listeners())
    for _, name in ipairs({
      'Params', 'Watch', 'Color', 'Copy', 'Paste', 'Tune', 'Diagnose', 'Probe',
      'Plot', 'Functions', 'Snapshot', 'Compare', 'Restore', 'References', 'Index',
      'Impact', 'Formula', 'Inspect', 'Panel', 'Toggle', 'Diff', 'Ledger',
    }) do
      assert.equals(2, vim.fn.exists(':ShaderPeek' .. name), name)
    end
  end)

  it('浏览扩展参数', function()
    local remove = require('shader-peek.api').register('parameters', 'test', function()
      return { { name = 'customGain', row = 0 } }
    end)
    local items = require('shader-peek.params').list(0, { query = 'customgain' })
    remove()
    assert.equals('customGain', items[1].name)
  end)

  it('面板关闭时保留源文件和光标', function()
    local select = vim.ui.select
    local buf = vim.api.nvim_get_current_buf()
    local pos = vim.api.nvim_win_get_cursor(0)
    local tick = vim.api.nvim_buf_get_changedtick(buf)
    local seen
    vim.ui.select = function(items, _, choose)
      seen = #items
      choose(nil)
    end
    local ok, err = pcall(vim.cmd, 'ShaderPeekPanel')
    vim.ui.select = select
    assert.is_true(ok, err)
    assert.is_true(seen > 5)
    assert.same(pos, vim.api.nvim_win_get_cursor(0))
    assert.equals(tick, vim.api.nvim_buf_get_changedtick(buf))
  end)
end)
