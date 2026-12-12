local diagnostics = require("shader-peek.diagnostics")

describe("shader numeric diagnostics", function()
  it("reports division by a known zero and ignores unknown denominators", function()
    local buf = vim.api.nvim_create_buf(false, true)
    vim.bo[buf].filetype = "hlsl"
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, {
      "float a = x / 0.0;",
      "float b = x / unknown;",
      "void f() { float t = 0.0; float c = x / t; }",
      "float d = 1.0 / 1.0;",
    })
    local results = diagnostics.run(buf)
    assert.equals(2, #results)
    assert.equals("division_zero", results[1].code)
    assert.equals("division_zero", results[2].code)
    vim.api.nvim_buf_delete(buf, { force = true })
  end)

  it("reports known invalid domains and identity operations", function()
    local buf = vim.api.nvim_create_buf(false, true)
    vim.bo[buf].filetype = "hlsl"
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, {
      "float a = sqrt(-1.0);", "float b = log(0.0);", "float3 c = normalize(float3(0.0, 0.0, 0.0));",
      "float d = smoothstep(1.0, 0.0, x);", "half e = 70000.0;", "float f = x * 1.0;",
      "float g = sqrt(unknown);",
    })
    local results = diagnostics.run(buf)
    local codes = {}
    for _, item in ipairs(results) do codes[item.code] = true end
    for _, code in ipairs({ "negative_sqrt", "invalid_domain", "zero_vector", "smoothstep_bounds", "half_precision", "redundant" }) do
      assert.is_true(codes[code], code)
    end
    assert.equals(6, #results)
    vim.api.nvim_buf_delete(buf, { force = true })
  end)

  it("registers the command and publishes diagnostics", function()
    local buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_set_current_buf(buf)
    vim.bo[buf].filetype = "hlsl"
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "float a = 1.0 / 0.0;" })
    diagnostics.register()
    vim.cmd("ShaderPeekDiagnose")
    assert.equals(1, #vim.diagnostic.get(buf, { namespace = diagnostics.namespace }))
    local setup = require("shader-peek").setup
    assert.is_not_nil(debug.getinfo(setup).source:match("init.lua$"))
    vim.api.nvim_buf_delete(buf, { force = true })
  end)

  it("derives pow, dot, lerp and clamp intervals conservatively", function()
    local eval = require("shader-peek.eval")
    local env = { a = { lo = 2, hi = 3 }, b = { lo = 2, hi = 3 } }
    local pow = eval.eval_text_interval("pow(a, b)", env)
    assert.is_true(pow.ok)
    assert.equals(4, pow.lo)
    assert.equals(27, pow.hi)
    local dot = eval.eval_text_interval("dot(float2(a, 1), float2(2, 3))", env)
    assert.is_true(dot.ok)
    assert.equals(7, dot.lo)
    assert.equals(9, dot.hi)
    local lerp = eval.eval_text_interval("lerp(a, b, 0.5)", env)
    assert.is_true(lerp.ok)
    assert.equals(2, lerp.lo)
    assert.equals(3, lerp.hi)
    local clamp = eval.eval_text_interval("clamp(a, 0, 2.5)", env)
    assert.is_true(clamp.ok)
    assert.equals(2, clamp.lo)
    assert.equals(2.5, clamp.hi)
    assert.is_false(eval.eval_text_interval("pow(unknown, 2)").ok)
  end)
end)
