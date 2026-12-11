local config = require("shader-peek.config")
local color = require("shader-peek.color")
local step = require("shader-peek.step")
local eval = require("shader-peek.eval")
local parse = require("shader-peek.parse")

local RAMP_SHADER = "A:/Workspace/L01_Builtin/Assets/Art/L01_RampTexOutLine.shader"
local UNLIT_SHADER = "A:/Workspace/L01_Builtin/Assets/Art/UnlitColor.shader"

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

describe("shader-peek.parse", function()
  it("scans L01_RampTexOutLine.shader properties and injected HLSL color", function()
    local bufnr = load_file_buf(RAMP_SHADER, "shaderlab")
    local ok, reason = parse.health(bufnr)
    assert.is_true(ok, reason)

    local items = parse.scan(bufnr)

    -- 行号按 0 索引（文件 1-indexed 第 5 行对应 row=4，第 7/8 行对应 row=6/7，第 94 行对应 row=93）
    local found_color_prop = nil
    local found_range_prop_7 = nil
    local found_hlsl_color = nil

    for _, it in ipairs(items) do
      if it.kind == "property" and it.row == 4 and it.meta.property_type == "Color" then
        found_color_prop = it
      elseif it.kind == "property" and it.row == 7 and it.meta.property_type == "Range" then
        found_range_prop_7 = it
      elseif it.kind == "color" and it.row == 93 then
        found_hlsl_color = it
      end
    end

    assert.is_not_nil(found_color_prop)
    assert.same({ 1, 1, 1, 1 }, found_color_prop.value)
    assert.equals(4, found_color_prop.meta.width)

    assert.is_not_nil(found_range_prop_7)
    assert.same({ min = 0, max = 1 }, found_range_prop_7.meta.range)
    assert.is_true(math.abs(found_range_prop_7.value - 0.03) < 1e-6)

    assert.is_not_nil(found_hlsl_color)
    assert.same({ 1, 0, 0, 1 }, found_hlsl_color.value)
    assert.equals(4, found_hlsl_color.meta.width)
    assert.equals(4, #found_hlsl_color.meta.components)

    vim.api.nvim_buf_delete(bufnr, { force = true })
  end)

  it("scans UnlitColor.shader Color property", function()
    local bufnr = load_file_buf(UNLIT_SHADER, "shaderlab")
    local items = parse.scan(bufnr)
    local found = nil
    for _, it in ipairs(items) do
      if it.kind == "property" and it.meta.property_type == "Color" then
        found = it
      end
    end
    assert.is_not_nil(found)
    assert.equals(6, found.row)
    assert.same({ 1, 1, 1, 1 }, found.value)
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
    local bufnr = load_file_buf(RAMP_SHADER, "shaderlab")
    local items = parse.scan(bufnr, 94, 94)
    assert.equals(1, #items)
    assert.equals("color", items[1].kind)
    assert.equals(93, items[1].row)
    vim.api.nvim_buf_delete(bufnr, { force = true })
  end)

  it("degrades gracefully when glsl parser is missing", function()
    local bufnr = load_buf({ "vec3 c = vec3(1.0, 0.5, 0.2);" }, "glsl")
    local ok, reason = parse.health(bufnr)
    assert.is_false(ok)
    assert.is_string(reason)
    local items = parse.scan(bufnr)
    assert.same({}, items)
    vim.api.nvim_buf_delete(bufnr, { force = true })
  end)
end)
