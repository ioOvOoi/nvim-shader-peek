local config = require('shader-peek.config')
local curve = require('shader-peek.curve')
local eval = require('shader-peek.eval')
local parse = require('shader-peek.parse')
local semantics = require('shader-peek.semantics')

local function scan(lines, first, last)
  local buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].filetype = 'hlsl'
  return parse.scan(buf, first, last), buf
end

local function find(items, kind, row)
  for _, item in ipairs(items) do
    if item.kind == kind and (row == nil or item.row == row) then
      return item
    end
  end
  error('缺少站点 ' .. kind .. '，行号 ' .. tostring(row))
end

describe('shader-peek M2/M3', function()
  after_each(function()
    config.setup()
  end)

  it('reads the closest project unit file and merges its entries with setup', function()
    local cfg = config.setup({
      unit_file = 'core_m2_m3_spec.lua',
      units = { _OutlineWidth = { unit = 'world', scale = 'linear' }, Angle = { unit = 'deg' } },
    })
    assert.is_true(cfg.features.curve and cfg.features.refactor)
    assert.equals('<leader>s<CR>', cfg.keymaps.expand_line)
    assert.equals('<leader>sd', cfg.keymaps.goto_def)
    local buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_name(buf, vim.fn.getcwd() .. '/tests/fixtures/semantic-units.hlsl')
    local units = config.load_project_units(buf)
    vim.api.nvim_buf_delete(buf, { force = true })
    assert.same({ unit = 'uv', range = { 0, 0.2 }, scale = 'linear' }, units._OutlineWidth)
    assert.same({ unit = 'deg' }, units.Angle)
    assert.same({ unit = 'step', range = { 0, 256 } }, units.MaxSteps)
  end)

  it('identifies known constants and evaluates AST nodes with env', function()
    assert.equals('伽马', semantics.identify_constant(2.2))
    assert.equals('Rec.601 luma', semantics.identify_constant(0.299))
    assert.equals('Rec.601 luma', semantics.identify_constant(0.587))
    assert.equals('Rec.601 luma', semantics.identify_constant(0.114))
    assert.equals('Rec.709 luma', semantics.identify_constant(0.2126))
    assert.equals('Rec.709 luma', semantics.identify_constant(0.7152))
    assert.equals('Rec.709 luma', semantics.identify_constant(0.0722))
    assert.equals('sRGB 线性阈值', semantics.identify_constant(0.0031308))
    assert.equals('8-bit 步长', semantics.identify_constant(0.0039215))
    assert.equals('黄金比例', semantics.identify_constant(1.61803))
    assert.equals('deg→rad', semantics.identify_constant(0.017453))

    local tmp_dir = vim.fn.tempname()
    local sub_dir = tmp_dir .. '/shaders/sub'
    vim.fn.mkdir(sub_dir, 'p')
    vim.fn.writefile({ '[units.Exposure]', 'unit = "hz"', 'min = 0', 'max = 10', 'scale = "log"' }, tmp_dir .. '/.shader-peek.toml')
    local buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_name(buf, sub_dir .. '/test.hlsl')
    local units = config.load_project_units(buf)
    vim.api.nvim_buf_delete(buf, { force = true })
    vim.fn.delete(tmp_dir, 'rf')
    assert.same({ unit = 'hz', range = { 0, 10 }, scale = 'log' }, units.Exposure)

    local expr_buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_lines(expr_buf, 0, -1, false, { 'float y = a * 2.0 + 1.0;' })
    vim.bo[expr_buf].filetype = 'hlsl'
    local parser = vim.treesitter.get_parser(expr_buf, 'hlsl')
    local root = parser:parse()[1]:root()
    local bin_node
    local function find_bin(n)
      if n:type() == 'binary_expression' then
        bin_node = n
        return
      end
      for c in n:iter_children() do
        find_bin(c)
        if bin_node then return end
      end
    end
    find_bin(root)
    local res = eval.eval_node_with_env(bin_node, expr_buf, { a = { value = 3.5, is_int = false } })
    vim.api.nvim_buf_delete(expr_buf, { force = true })
    assert.is_true(res.ok)
    assert.equals(8, res.value)
  end)

  it('formats unit, vector, range and frequency metadata', function()
    assert.equals('uv: 屏高 5%', semantics.format_unit(0.05, 'uv'))
    assert.equals('world: 5.0cm', semantics.format_unit(0.05, 'world'))
    assert.equals('deg: 45°', semantics.format_unit(45, 'deg'))
    assert.equals('step: 120/256', semantics.format_unit(120, 'step'))
    assert.equals('hz: 2.0 Hz', semantics.format_unit(2, 'hz'))
    assert.equals('len 1.000 ✓', semantics.vector_info({ 0, -1, 0 }).text)
    assert.equals('└0.2──线性 0.6──0.8┘ 中点 0.5', semantics.range_endpoints(0.2, 0.8))
    assert.equals('1e3', semantics.log_bar(1000).text)
    assert.equals('每 uv 8 周期 · 特征尺寸 0.125', semantics.freq_info('uv * 8', 8, false).text)
    assert.is_true(math.abs(semantics.freq_info('_Time.y * 2', 2, true).hz - 1 / math.pi) < 1e-8)
  end)

  it('marks 1/255 as an 8-bit step and keeps the integer division result 0', function()
    local item = find(scan({ 'float step8 = 1/255;' }), 'expr', 0)
    assert.equals('8-bit 步长', item.meta.known_const)
    assert.is_true(item.meta.is_int)
    assert.equals(0, item.value)
  end)

  it('enriches unit, known constant and directional vector sites', function()
    config.setup({ units = { _OutlineWidth = { unit = 'uv', range = { 0, 0.2 } } } })
    local items = scan({
      'float _OutlineWidth = 0.05;',
      'float gamma = 2.2;',
      'float3 normal = float3(0, 1, 0);',
      'float3 basis = float3(-1, 0, 0);',
      'float3 tint = float3(0, 1, 0);',
    })
    local meta = find(items, 'scalar', 0).meta
    assert.equals('uv: 屏高 5%', meta.unit_desc)
    assert.same({ min = 0, max = 0.2 }, meta.range)
    assert.equals('伽马', find(items, 'scalar', 1).meta.known_const)
    assert.is_true(find(items, 'vector', 2).meta.normalized)
    assert.equals(1, find(items, 'vector', 3).meta.vector_len)
    assert.equals('color', find(items, 'color', 4).kind)
  end)

  it('looks up definitions earlier in the file during range scans and folds their values', function()
    local items = scan({ '#define DENOM 3', 'static const int BASE = DENOM;', 'int k = BASE;', 'int j = BASE / 2;' }, 3, 4)
    local ref = find(items, 'scalar', 2)
    assert.same({ name = 'BASE', def_row = 1, def_col = 17 }, ref.meta.const_ref)
    assert.equals(3, ref.value)
    local div = find(items, 'expr', 3)
    assert.equals(1, div.value)
    assert.is_true(div.meta.is_int)
  end)

  it('marks structural literals, quantization and frequency expressions', function()
    local items = scan({
      'float sample(float x, float2 uv) {',
      '  float flip = 1.0 - x;',
      '  float neg = -1.0 * x;',
      '  float q = round(x * 16) / 16;',
      '  float2 p = 8 * uv;',
      '  return _Time.y * 2;',
      '}',
    })
    assert.equals('one_minus', find(items, 'expr', 1).meta.polarity_kind)
    assert.equals('neg_mul', find(items, 'expr', 2).meta.polarity_kind)
    assert.equals(16, find(items, 'quantize', 3).meta.quant_levels)
    assert.equals(0.125, find(items, 'freq', 4).meta.freq_info.feature_size)
    assert.equals('time', find(items, 'freq', 5).meta.freq_info.mode)
  end)

  it('samples scalar text and preserves smoothstep range items with curves', function()
    assert.same({ 0, 0.25, 1 }, eval.sample_1d('pow(uv.x, 2)', 0, 'uv.x', 0, 1, 3))
    local items, buf = scan({
      'float f(float2 uv, float t) {',
      '  float s = smoothstep(0.2, 0.8, uv.x);',
      '  float p = pow(uv.x, 2.2);',
      '  return sin(t * 6.28318);',
      '}',
    })
    local range = find(items, 'range', 1)
    assert.same({ min = 0, max = 1 }, range.meta.curve_domain)
    assert.equals(0.5, range.meta.curve_fn(0.5))
    assert.equals(1, find(items, 'curve', 2).meta.curve_fn(1))
    assert.is_true(math.abs(find(items, 'curve', 3).meta.curve_fn(0.25) - 1) < 1e-6)
    vim.api.nvim_buf_delete(buf, { force = true })
  end)

  it('draws Braille, sparklines and quantization bands', function()
    local line = curve.braille_plot(function(x) return x end, 0, 1, 1, 1)[1]
    assert.equals(vim.fn.nr2char(0x2878), vim.fn.strcharpart(line, 0, 1))
    local plot = curve.braille_plot(function(x) return x end)
    assert.equals(4, #plot)
    assert.is_truthy(table.concat(plot):find('y=0.5', 1, true))
    assert.equals('▁▅█', curve.sparkline({ -1, 0, 1 }, 3))
    assert.equals('▐▌▐▌ 16 级 · 硬边', curve.quantize_band(16, 4))
  end)

  it('collects static palette arrays and evaluates cosine palettes', function()
    local items = scan({
      'static const float3 palette[2] = {float3(1, 0, 0), float3(0, 1, 0)};',
      'float3 color(float t) {',
      '  return 0.5 + 0.5 * cos((2.0 * PI) * (float3(1, 1, 1) * t + float3(0, 0.5, 0.25)));',
      '}',
    })
    local array = find(items, 'array', 0)
    assert.equals(2, #array.meta.palette_colors)
    local palette = find(items, 'palette', 2)
    assert.equals(60, #palette.meta.palette_colors)
    assert.same({ 0, 0.5, 0.25 }, palette.meta.palette_params.d)
    local first = palette.meta.palette_colors[1]
    assert.equals(1, first[1])
    assert.equals(0, first[2])
    assert.is_true(math.abs(first[3] - 0.5) < 1e-8)
  end)
end)

--[[
[units._OutlineWidth]
unit = 'uv'
min = 0
max = 0.2

[units.MaxSteps]
unit = 'step'
range = [0, 256]
]]
