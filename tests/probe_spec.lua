local config = require("shader-peek.config")
local eval = require("shader-peek.eval")
local probe = require("shader-peek.probe")
local semantics = require("shader-peek.semantics")

local function parse_hlsl_expr(expr)
  local buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, {
    "float f() { return " .. expr .. "; }",
  })
  vim.bo[buf].filetype = "hlsl"
  local parser = vim.treesitter.get_parser(buf, "hlsl")
  local tree = parser:parse()[1]
  local root = tree:root()
  local ret_node
  local function walk(n)
    if n:type() == "return_statement" then
      for c in n:iter_children() do
        if c:named() then
          ret_node = c
          return
        end
      end
    end
    for c in n:iter_children() do
      walk(c)
      if ret_node then
        return
      end
    end
  end
  walk(root)
  return ret_node, buf
end

describe("shader-peek M4 probe & interval", function()
  after_each(function()
    config.setup()
  end)

  describe("semantics interval helpers", function()
    it("resolves interval_for by exact/pattern rules and returns nil for unknown", function()
      assert.same({ lo = 0, hi = 1 }, semantics.interval_for("uv"))
      assert.same({ lo = 0, hi = 1 }, semantics.interval_for("uv0"))
      assert.same({ lo = 0, hi = 1 }, semantics.interval_for("uv1"))
      assert.same({ lo = 0, hi = 1 }, semantics.interval_for("texcoord0"))
      assert.same({ lo = -1, hi = 1 }, semantics.interval_for("nDotL"))
      assert.same({ lo = -1, hi = 1 }, semantics.interval_for("NdotL"))
      assert.same({ lo = -1, hi = 1 }, semantics.interval_for("ndotl"))
      assert.same({ lo = -1, hi = 1 }, semantics.interval_for("halfNDotL"))
      assert.same({ lo = 0, hi = 1 }, semantics.interval_for("rimMask"))
      assert.same({ lo = 0, hi = 1 }, semantics.interval_for("shadowmask"))

      assert.is_nil(semantics.interval_for("unknownVar"))
      assert.is_nil(semantics.interval_for("_SomeColor"))
      assert.is_nil(semantics.interval_for("uvec2"))
    end)

    it("computes interval_binary four arithmetic ops and rejects division by zero-containing interval", function()
      assert.same({ lo = 1, hi = 5 }, semantics.interval_binary("+", { lo = 0, hi = 2 }, { lo = 1, hi = 3 }))
      assert.same({ lo = -3, hi = 1 }, semantics.interval_binary("-", { lo = 0, hi = 2 }, { lo = 1, hi = 3 }))
      assert.same({ lo = -6, hi = 3 }, semantics.interval_binary("*", { lo = -2, hi = 1 }, { lo = -1, hi = 3 }))
      assert.same({ lo = 0.5, hi = 2 }, semantics.interval_binary("/", { lo = 1, hi = 2 }, { lo = 1, hi = 2 }))

      assert.is_nil(semantics.interval_binary("/", { lo = 1, hi = 2 }, { lo = -1, hi = 1 }))
      assert.is_nil(semantics.interval_binary("/", { lo = 1, hi = 2 }, { lo = 0, hi = 2 }))
      assert.is_nil(semantics.interval_binary("/", { lo = 1, hi = 2 }, { lo = 0, hi = 0 }))
    end)

    it("computes interval_unary for saturate/step/frac/abs/sin/smoothstep/exp/log/pow", function()
      assert.same({ lo = 0, hi = 0.5 }, semantics.interval_unary("saturate", { lo = -1, hi = 0.5 }))
      assert.same({ lo = 0.2, hi = 0.8 }, semantics.interval_unary("saturate", { lo = 0.2, hi = 0.8 }))
      assert.same({ lo = 0, hi = 1 }, semantics.interval_unary("step", { lo = -5, hi = 5 }))
      assert.same({ lo = 0, hi = 1 }, semantics.interval_unary("frac", { lo = 0.2, hi = 2.8 }))
      assert.same({ lo = 0, hi = 3 }, semantics.interval_unary("abs", { lo = -3, hi = 2 }))
      assert.same({ lo = 1, hi = 3 }, semantics.interval_unary("abs", { lo = 1, hi = 3 }))
      assert.same({ lo = -1, hi = 1 }, semantics.interval_unary("sin", { lo = 0, hi = 10 }))
      assert.same({ lo = 0, hi = 1 }, semantics.interval_unary("smoothstep", { lo = -1, hi = 2 }))

      local exp_iv = semantics.interval_unary("exp", { lo = 0, hi = 1 })
      assert.is_true(math.abs(exp_iv.lo - 1) < 1e-6)
      assert.is_true(math.abs(exp_iv.hi - math.exp(1)) < 1e-6)

      assert.is_nil(semantics.interval_unary("log", { lo = 0, hi = 1 }))
      assert.is_nil(semantics.interval_unary("log", { lo = -1, hi = 2 }))
      local log_iv = semantics.interval_unary("log", { lo = 1, hi = math.exp(2) })
      assert.is_true(math.abs(log_iv.lo - 0) < 1e-6)
      assert.is_true(math.abs(log_iv.hi - 2) < 1e-6)

      assert.same({ lo = 0, hi = 4 }, semantics.interval_binary("pow", { lo = -2, hi = 1 }, { lo = 2, hi = 2 }))
      assert.is_nil(semantics.interval_binary("pow", { lo = -1, hi = 1 }, { lo = 0.5, hi = 1.5 }))
    end)

    it("formats intervals with format_interval", function()
      assert.equals("∈ [0.20, 0.80]", semantics.format_interval(0.2, 0.8, 2))
      assert.equals("= 0.50", semantics.format_interval(0.5, 0.5, 2))
      assert.equals("= 0.000", semantics.format_interval(-1e-12, -1e-12, 3))
    end)
  end)

  describe("eval interval & env vector handling", function()
    it("evaluates text and AST intervals accurately and rejects unknown identifiers", function()
      local r1 = eval.eval_text_interval("saturate(nDotL * 0.5 + 0.5)")
      assert.is_true(r1.ok)
      assert.is_false(r1.exact)
      assert.equals(0, r1.lo)
      assert.equals(1, r1.hi)

      local r2 = eval.eval_text_interval("0.25 + 0.25")
      assert.is_true(r2.ok)
      assert.is_true(r2.exact)
      assert.equals(0.5, r2.lo)
      assert.equals(0.5, r2.hi)

      local r3 = eval.eval_text_interval("uv.x * 2.0")
      assert.is_true(r3.ok)
      assert.is_false(r3.exact)
      assert.equals(0, r3.lo)
      assert.equals(2, r3.hi)

      local r_smooth = eval.eval_text_interval("smoothstep(0.0, 1.0, uv.x)")
      assert.is_true(r_smooth.ok)
      assert.equals(0, r_smooth.lo)
      assert.equals(1, r_smooth.hi)

      local r_div0 = eval.eval_text_interval("1.0 / nDotL")
      assert.is_false(r_div0.ok)

      local r_unknown = eval.eval_text_interval("mysteryVar + 1.0")
      assert.is_false(r_unknown.ok)
      assert.is_nil(r_unknown.lo)
      assert.is_nil(r_unknown.hi)

      local node, buf = parse_hlsl_expr("saturate(nDotL * 0.5 + 0.5)")
      local ast_res = eval.eval_interval(node, buf)
      vim.api.nvim_buf_delete(buf, { force = true })
      assert.is_true(ast_res.ok)
      assert.is_false(ast_res.exact)
      assert.equals(0, ast_res.lo)
      assert.equals(1, ast_res.hi)
    end)

    it("supports number and number[] in eval_node_with_env with swizzle vs whole-vector checks", function()
      local n1, b1 = parse_hlsl_expr("uv.xy")
      local res1 = eval.eval_node_with_env(n1, b1, { uv = { 0.5, 0.25, 0, 0 } })
      vim.api.nvim_buf_delete(b1, { force = true })
      assert.is_true(res1.ok)
      assert.same({ 0.5, 0.25 }, res1.value)

      local n2, b2 = parse_hlsl_expr("length(uv)")
      local res2 = eval.eval_node_with_env(n2, b2, { uv = { 3, 4 } })
      assert.is_true(res2.ok)
      assert.equals(5, res2.value)

      local res_bad = eval.eval_node_with_env(n2, b2, { uv = { 3, "bad" } })
      vim.api.nvim_buf_delete(b2, { force = true })
      assert.is_false(res_bad.ok)
    end)
  end)

  describe("probe inputs, properties_defaults, assumptions, describe", function()
    it("parses Unity Properties defaults from shaderlab fixture and ignores non-shaderlab", function()
      local fixture = vim.fn.getcwd() .. "/tests/fixtures/ramp_tex_outline.shader"
      local lines = vim.fn.readfile(fixture)
      local buf = vim.api.nvim_create_buf(false, true)
      vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
      vim.bo[buf].filetype = "shaderlab"

      local defs = probe.properties_defaults(buf)
      assert.same({ 1, 1, 1, 1 }, defs._BaseColor)
      assert.equals(1, defs._RampBlend)
      assert.equals(0.03, defs._OutlineWidth)
      assert.is_nil(defs._RampTex)

      local inputs = probe.inputs(buf)
      assert.same({ 0.5, 0.5, 0, 0 }, inputs.uv)
      assert.equals(1, inputs._RampBlend)

      vim.bo[buf].filetype = "hlsl"
      assert.same({}, probe.properties_defaults(buf))
      vim.api.nvim_buf_delete(buf, { force = true })
    end)

    it("formats assumptions and describe and enforces max_assumptions cutoff", function()
      config.setup({
        probe = {
          max_assumptions = 2,
        },
      })
      local inputs = {
        uv = { 0.5, 0.5, 0, 0 },
        nDotL = 0.5,
        time = 0,
      }
      assert.same({ "uv=(0.5,0.5,0,0)", "nDotL=0.5" }, probe.assumptions({ "uv", "nDotL" }, inputs))
      assert.equals("uv=0.5, nDotL=0.5", probe.describe({ "uv", "nDotL" }, inputs))

      assert.is_nil(probe.assumptions({ "uv", "nDotL", "time" }, inputs))
      assert.is_nil(probe.describe({ "uv", "nDotL", "time" }, inputs))
      assert.is_nil(probe.describe({ "unknownName" }, inputs))
    end)
  end)
end)
