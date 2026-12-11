local config = require("shader-peek.config")
local color = require("shader-peek.color")
local step = require("shader-peek.step")
local eval = require("shader-peek.eval")
local parse = require("shader-peek.parse")

local here = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h")
-- 仓库内 fixture：断言依赖它的行号结构，改动 fixture 必须同步改行号断言
local FIXTURE_RAMP = here .. "/fixtures/ramp_tex_outline.shader"
local FIXTURE_UNLIT = here .. "/fixtures/unlit_color.shader"
-- 可选的真实工程冒烟用例：本机没有该工程就跳过，不算失败
local REAL_RAMP = "A:/Workspace/L01_Builtin/Assets/Art/L01_RampTexOutLine.shader"

local function load_buf(lines, ft)
  local bufnr = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)
  vim.bo[bufnr].filetype = ft
  return bufnr
end

local function load_file_buf(path, ft)
  local lines = vim.fn.readfile(path)
  return load_buf(lines, ft)
end

describe("shader-peek.config", function()
  it("provides defaults and warns once on unknown keys", function()
    local notifications = {}
    local orig_notify = vim.notify
    vim.notify = function(msg, level)
      table.insert(notifications, { msg = msg, level = level })
    end

    local ok, res = pcall(function()
      return config.setup({
        precision = 5,
        bogus_key = true,
        features = { unknown_feat = true },
      })
    end)

    vim.notify = orig_notify
    assert.is_true(ok)
    assert.equals(5, res.precision)
    assert.equals(true, res.features.swatch)
    assert.equals(1, #notifications)
    assert.equals(vim.log.levels.WARN, notifications[1].level)
  end)
end)

describe("shader-peek.color", function()
  before_each(function()
    color.clear_cache()
  end)

  it("analyzes linear vs sRGB hex and luminance", function()
    local res = color.analyze({ 1, 0.5, 0.2 })
    assert.is_string(res.hex_srgb)
    assert.is_string(res.hex_linear)
    assert.is_not_nil(res.hex_srgb:match("^#%x%x%x%x%x%x$"))
    assert.is_not_nil(res.hex_linear:match("^#%x%x%x%x%x%x$"))
    assert.are_not.equals(res.hex_srgb, res.hex_linear)
    assert.equals("#ffbc7c", res.hex_srgb)
    assert.equals("#ff8033", res.hex_linear)
    assert.is_true(res.luminance > 0.5 and res.luminance < 0.7)
  end)

  it("caches highlight groups for identical hex colors", function()
    local g1 = color.hl_for("#ff8033")
    local g2 = color.hl_for("#FF8033")
    assert.equals(g1, g2)
    local hl = vim.api.nvim_get_hl(0, { name = g1 })
    assert.equals(0xff8033, hl.bg)
  end)
end)

describe("shader-peek.step", function()
  it("derives step from decimal places", function()
    assert.equals(0.01, step.step_for("0.05"))
    assert.equals(0.1, step.step_for("12.3"))
    assert.equals(0.1, step.step_for("0.5"))
    assert.equals(0.01, step.step_for("0.50f"))
    assert.equals(0.01, step.step_for("0"))
  end)

  it("preserves precision and float suffixes in format_like", function()
    assert.equals("0.51f", step.format_like("0.50f", 0.51))
    assert.equals("0.06", step.format_like("0.05", 0.06))
    assert.equals("12.4h", step.format_like("12.3h", 12.4))
    assert.equals(".6", step.format_like(".5", 0.6))
    assert.equals("0.00f", step.format_like("0.01f", -0.0001))
  end)
end)

describe("shader-peek.eval", function()
  it("evaluates float division with f32 rounding", function()
    local res = eval.eval_text("1.0/3.0")
    assert.is_true(res.ok)
    assert.is_false(res.is_int)
    assert.is_true(math.abs(res.value - 0.33333334) < 1e-7)
  end)

  it("evaluates integer division and marks is_int", function()
    local res = eval.eval_text("1/3")
    assert.is_true(res.ok)
    assert.is_true(res.is_int)
    assert.equals(0, res.value)
  end)

  it("evaluates smoothstep(0.2, 0.8, 0.5) to 0.5", function()
    local res = eval.eval_text("smoothstep(0.2, 0.8, 0.5)")
    assert.is_true(res.ok)
    assert.is_false(res.is_int)
    assert.equals(0.5, res.value)
  end)

  it("refuses to guess when non-constant identifiers appear", function()
    local res = eval.eval_text("smoothstep(0.2, 0.8, uv.x)")
    assert.is_false(res.ok)
    assert.is_nil(res.value)
  end)
end)

---每个 Item 的行列契约：row/col_start 是首行起点，end_row/col_end 是末行终点（均 0 索引）。
---合法性：col_start < col_end，或者跨行（end_row > row）。不允许同一行内 col_start > col_end。
local function assert_no_inverted_span(items)
  for _, it in ipairs(items) do
    local end_row = it.end_row or it.row
    local ok_span = it.col_start < it.col_end or end_row > it.row
    assert.is_true(
      ok_span,
      string.format(
        "%s 站点行列倒挂：row=%d col_start=%d end_row=%s col_end=%d",
        tostring(it.kind),
        it.row,
        it.col_start,
        tostring(it.end_row),
        it.col_end
      )
    )
  end
end

describe("shader-peek.parse", function()
  it("scans fixture ramp_tex_outline.shader properties and injected HLSL color", function()
    local bufnr = load_file_buf(FIXTURE_RAMP, "shaderlab")
    local ok, reason = parse.health(bufnr)
    assert.is_true(ok, reason)

    local items = parse.scan(bufnr)

    -- 行号一律 0 索引（文件第 N 行 == row N-1）：
    --   fixtures/ramp_tex_outline.shader:5  _BaseColor Color 属性     -> row 4
    --   fixtures/ramp_tex_outline.shader:8  _OutlineWidth Range(0,1)  -> row 7
    --   fixtures/ramp_tex_outline.shader:25 return float4(1, 0, 0, 1) -> row 24
    local found_color_prop = nil
    local found_range_prop_7 = nil
    local found_hlsl_color = nil

    for _, it in ipairs(items) do
      if it.kind == "property" and it.row == 4 and it.meta.property_type == "Color" then
        found_color_prop = it
      elseif it.kind == "property" and it.row == 7 and it.meta.property_type == "Range" then
        found_range_prop_7 = it
      elseif it.kind == "color" and it.row == 24 then
        found_hlsl_color = it
      end
    end

    assert.is_not_nil(found_color_prop)
    assert.same({ 1, 1, 1, 1 }, found_color_prop.value)
    assert.equals(4, found_color_prop.meta.width)
    -- 单行属性的 end_row 必须等于 row
    assert.equals(4, found_color_prop.end_row)

    assert.is_not_nil(found_range_prop_7)
    assert.equals("Range", found_range_prop_7.meta.property_type)
    assert.same({ min = 0, max = 1 }, found_range_prop_7.meta.range)
    assert.is_true(math.abs(found_range_prop_7.value - 0.03) < 1e-6)
    assert.equals(7, found_range_prop_7.end_row)

    assert.is_not_nil(found_hlsl_color)
    assert.same({ 1, 0, 0, 1 }, found_hlsl_color.value)
    assert.equals(4, found_hlsl_color.meta.width)
    assert.equals(4, #found_hlsl_color.meta.components)
    assert.equals(24, found_hlsl_color.end_row)

    assert_no_inverted_span(items)
    vim.api.nvim_buf_delete(bufnr, { force = true })
  end)

  it("scans fixture unlit_color.shader Color property", function()
    local bufnr = load_file_buf(FIXTURE_UNLIT, "shaderlab")
    local items = parse.scan(bufnr)
    local found = nil
    for _, it in ipairs(items) do
      if it.kind == "property" and it.meta.property_type == "Color" then
        found = it
      end
    end
    assert.is_not_nil(found)
    -- 0 索引：fixtures/unlit_color.shader:7 -> row 6
    assert.equals(6, found.row)
    assert.same({ 1, 1, 1, 1 }, found.value)
    assert_no_inverted_span(items)
    vim.api.nvim_buf_delete(bufnr, { force = true })
  end)

  it("smoke-tests the real Unity shader only when the project exists", function()
    if vim.fn.filereadable(REAL_RAMP) ~= 1 then
      print("[core_spec] 跳过真实工程冒烟用例：文件不存在 -> " .. REAL_RAMP)
      return
    end
    local bufnr = load_file_buf(REAL_RAMP, "shaderlab")
    local ok, reason = parse.health(bufnr)
    assert.is_true(ok, reason)
    local items = parse.scan(bufnr)
    assert.is_true(#items > 0, "真实 shader 至少应扫出属性站点")
    local has_color = false
    for _, it in ipairs(items) do
      if it.kind == "color" or it.kind == "property" then
        has_color = true
      end
    end
    assert.is_true(has_color)
    assert_no_inverted_span(items)
    vim.api.nvim_buf_delete(bufnr, { force = true })
  end)

  it("parses #define macro colors, range calls, and standalone scalars in HLSL", function()
    local bufnr = load_buf({
      "#define TINT float3(1, 0.5, 0.2)",
      "float f(float x) {",
      "  float a = 1.0 / 3.0;",
      "  return smoothstep(0.2, 0.8, x) + a;",
      "}",
    }, "hlsl")

    local items = parse.scan(bufnr)
    local macro_item, expr_item, range_item
    for _, it in ipairs(items) do
      if it.kind == "macro" then
        macro_item = it
      elseif it.kind == "expr" then
        expr_item = it
      elseif it.kind == "range" then
        range_item = it
      end
    end

    assert.is_not_nil(macro_item)
    assert.equals("#define TINT", macro_item.meta.origin)
    assert.equals(3, macro_item.meta.width)
    assert.same({ 1, 0.5, 0.2, 1.0 }, macro_item.value)

    assert.is_not_nil(expr_item)
    assert.is_false(expr_item.meta.is_int)
    assert.is_true(math.abs(expr_item.value - 0.33333334) < 1e-7)

    assert.is_not_nil(range_item)
    assert.same({ min = 0.2, max = 0.8 }, range_item.meta.range)
    assert.is_nil(range_item.value)

    vim.api.nvim_buf_delete(bufnr, { force = true })
  end)

  it("respects line range in scan without scanning unrelated lines", function()
    local bufnr = load_file_buf(FIXTURE_RAMP, "shaderlab")
    -- 1-indexed 入参第 25 行 == 0 索引 row 24（return float4(1, 0, 0, 1)）
    local items = parse.scan(bufnr, 25, 25)
    assert.equals(1, #items)
    assert.equals("color", items[1].kind)
    assert.equals(24, items[1].row)
    vim.api.nvim_buf_delete(bufnr, { force = true })
  end)

  it("records end_row and finds a multiline constructor by its middle row", function()
    local bufnr = load_buf({
      "float f() {",         -- row 0
      "  return float3(",     -- row 1：站点首行
      "    1.0,",            -- row 2
      "    0.5,",            -- row 3：中间行
      "    0.2",             -- row 4
      "  );",                -- row 5：站点末行（右括号）
      "}",                   -- row 6
    }, "hlsl")

    local items = parse.scan(bufnr)
    local item = items[1]
    assert.equals(1, #items)
    assert.equals("color", item.kind)

    -- 全部 0 索引：站点 row=1（文件第 2 行），end_row=5（文件第 6 行）
    assert.equals(1, item.row)
    assert.equals(9, item.col_start)
    assert.equals(5, item.end_row)
    assert.equals(3, item.col_end)
    assert.is_true(item.end_row > item.row)
    assert.same({ 1, 0.5, 0.2, 1.0 }, item.value)

    -- 每个分量仍然只占自己的一行，且自身范围不倒挂
    local comps = item.meta.components
    assert.equals(3, #comps)
    for i, c in ipairs(comps) do
      assert.equals(i + 1, c.row)
      assert.is_true(c.col_start < c.col_end)
      assert.equals(c.row, c.end_row)
    end

    -- 旧实现只比 item.row，中间行单行扫描会返回 0 项
    local mid = parse.scan(bufnr, 3, 3)
    assert.equals(1, #mid)
    assert.equals("color", mid[1].kind)
    assert.equals(1, mid[1].row)

    vim.api.nvim_buf_delete(bufnr, { force = true })
  end)

  it("does not skip a multiline #define preproc_arg", function()
    local bufnr = load_buf({
      "#define TINT float3(1.0, \\",
      "  0.5, 0.2)",
    }, "hlsl")

    local items = parse.scan(bufnr)
    local macro_item = nil
    for _, it in ipairs(items) do
      if it.kind == "macro" then
        macro_item = it
      end
    end

    assert.is_not_nil(macro_item)
    -- 0 索引：宏体占 row 0..1（文件第 1..2 行）
    assert.equals(0, macro_item.row)
    assert.equals(1, macro_item.end_row)
    assert.is_true(macro_item.end_row > macro_item.row)
    assert.same({ 1, 0.5, 0.2, 1.0 }, macro_item.value)
    -- 续行后的分量各自落在自己的行上（0 索引）
    local comps = macro_item.meta.components
    assert.equals(3, #comps)
    assert.equals(0, comps[1].row)
    assert.equals(1, comps[2].row)
    assert.equals(1, comps[3].row)
    assert.is_true(comps[2].col_start < comps[2].col_end)
    assert_no_inverted_span(items)
    vim.api.nvim_buf_delete(bufnr, { force = true })
  end)

  it("adapts glsl assertions to whether the parser is installed", function()
    local has_glsl = pcall(vim.treesitter.language.inspect, "glsl")
    local bufnr = load_buf({ "vec3 c = vec3(1.0, 0.5, 0.2);" }, "glsl")
    local ok, reason = parse.health(bufnr)

    if has_glsl then
      assert.is_true(ok, reason)
      local scan_ok, items = pcall(parse.scan, bufnr)
      assert.is_true(scan_ok, "装好 glsl parser 后 scan 不应抛错")
      assert.is_true(#items >= 1, "应扫出 vec3 构造器站点")
      assert_no_inverted_span(items)
    else
      print("[core_spec] glsl parser 未安装，走降级断言分支")
      assert.is_false(ok)
      assert.is_string(reason)
      local scan_ok, items = pcall(parse.scan, bufnr)
      assert.is_true(scan_ok, "缺 parser 时 scan 不应抛错")
      assert.same({}, items)
    end

    vim.api.nvim_buf_delete(bufnr, { force = true })
  end)
end)
