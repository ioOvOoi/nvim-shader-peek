describe('WGSL 声明', function()
  local parse = require('shader-peek.parse')
  local buf
  before_each(function()
    buf = vim.api.nvim_create_buf(false, true)
    vim.bo[buf].filetype = 'wgsl'
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, {
      '// const invalid = 7.0;',
      'const gain: f32 = 0.25;',
      'override strength = 0.5;',
      'const tint = vec3<f32>(1.0, 0.2, 0.3);',
    })
  end)
  after_each(function() vim.api.nvim_buf_delete(buf, { force = true }) end)
  it('识别常量、覆盖值与向量，缺解析器时不装饰', function()
    if not vim.treesitter.language.add('wgsl') then
      assert.is_false(parse.health(buf))
      assert.same({}, parse.scan(buf))
      return
    end
    local items = parse.scan(buf)
    assert.equals(3, #items)
    assert.equals(0.25, items[1].value)
    assert.equals('strength', items[2].meta.name)
    local tint = parse.scan(buf, 4, 4)[1]
    assert.equals('color', tint.kind)
    local c = tint.meta.components[2]
    assert.same({'0.2'}, vim.api.nvim_buf_get_text(buf, 3, c.col_start, 3, c.col_end, {}))
    vim.api.nvim_buf_set_lines(buf, 1, 2, false, { 'const gain = 0.75;' })
    assert.equals(0.75, parse.scan(buf)[1].value)
  end)
end)
