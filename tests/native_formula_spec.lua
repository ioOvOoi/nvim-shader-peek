local formula = require("shader-peek.formula")

local function load_buf(lines, ft)
  local bufnr = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)
  vim.bo[bufnr].filetype = ft or "hlsl"
  return bufnr
end

local function with_buf(lines, fn)
  local bufnr = load_buf(lines)
  vim.api.nvim_set_current_buf(bufnr)
  vim.api.nvim_win_set_cursor(0, { 1, 0 })
  local ok, err = pcall(fn, bufnr)
  if vim.api.nvim_buf_is_valid(bufnr) then
    pcall(vim.api.nvim_buf_delete, bufnr, { force = true })
  end
  if not ok then
    error(err, 2)
  end
end

local function lines_of(bufnr)
  return vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
end

describe("shader-peek.formula config", function()
  before_each(function()
    formula.close()
    vim.g.shader_peek_formula = nil
  end)

  it("reads vim.g.shader_peek_formula and lets an explicit argument win", function()
    vim.g.shader_peek_formula = { precision = 6, angle_unit = "deg" }
    local from_global = formula.config()
    assert.equals(6, from_global.precision)
    assert.equals("deg", from_global.angle_unit)

    local explicit = formula.config({ precision = 2, angle_unit = "rad" })
    assert.equals(2, explicit.precision)
    assert.equals("rad", explicit.angle_unit)
    assert.equals(6, formula.config().precision)
  end)

  it("rejects an unknown angle unit instead of guessing", function()
    local ok = pcall(formula.config, { angle_unit = "turns" })
    assert.is_false(ok)
  end)
end)

describe("shader-peek.formula inspect", function()
  before_each(function()
    formula.close()
    formula.config({ precision = 4, angle_unit = "deg", preview = false })
  end)

  it("explains a formula one step at a time and substitutes the known value", function()
    local report = formula.inspect_text("smoothstep(0.2, 0.8, 0.5)")
    assert.is_true(report.ok)
    assert.equals("smoothstep(0.2, 0.8, 0.5)", report.source)
    assert.is_true(#report.steps >= 2)
    local joined = table.concat(report.lines, "\n")
    assert.is_not_nil(joined:find("smoothstep", 1, true))
    assert.is_not_nil(joined:find("0.5", 1, true))
    assert.is_nil(report.reason)
  end)

  it("stops at an unknown identifier and says which name blocked it", function()
    local report = formula.inspect_text("1.0 / uv.x")
    assert.is_false(report.ok)
    assert.is_not_nil(report.reason:find("uv", 1, true))
    assert.is_true(#report.steps >= 1)
  end)

  it("reports length, dot, angle, projection and whether a vector is normalized", function()
    local report = formula.analyze_text("float3(0, 3, 4)", "float3(1, 0, 0)")
    assert.is_true(report.ok)
    assert.equals(5, report.left.length)
    assert.equals(1, report.right.length)
    assert.equals(0, report.dot)
    assert.equals(90, report.angle)
    assert.equals("deg", report.angle_unit)
    assert.is_false(report.left.normalized)
    assert.is_true(report.right.normalized)
    assert.are.same({ 0, 0, 0 }, report.projection)
    local text = table.concat(report.lines, "\n")
    assert.is_not_nil(text:find("未归一化", 1, true))
    assert.is_not_nil(text:find("已归一化", 1, true))
  end)

  it("refuses a zero vector instead of inventing a direction", function()
    local report = formula.analyze_text("float3(0, 0, 0)", "float3(1, 0, 0)")
    assert.is_false(report.ok)
    assert.is_not_nil(report.reason:find("零向量", 1, true))
  end)

  it("refuses vectors of different widths", function()
    local report = formula.analyze_text("float2(1, 0)", "float3(1, 0, 0)")
    assert.is_false(report.ok)
    assert.is_not_nil(report.reason:find("宽度", 1, true))
  end)
end)

describe("shader-peek.formula latex", function()
  before_each(function()
    formula.close()
    formula.config({ precision = 4, angle_unit = "deg", preview = false })
  end)

  it("turns a shader expression into copyable LaTeX text", function()
    local latex = formula.to_latex("dot(n, l) / (length(n) * length(l))")
    assert.equals(
      "\\frac{\\operatorname{dot}\\left(n, l\\right)}{\\operatorname{length}\\left(n\\right) \\cdot \\operatorname{length}\\left(l\\right)}",
      latex
    )
  end)

  it("keeps swizzle and vector constructors as text, not as pictures", function()
    local latex = formula.to_latex("normalize(float3(0, 3, 4).xyz)")
    assert.is_not_nil(latex:find("\\operatorname{normalize}", 1, true))
    assert.is_not_nil(latex:find("\\mathrm{float3}", 1, true))
    assert.is_not_nil(latex:find(".xyz", 1, true))
    assert.is_nil(latex:find("!%[image", 1, true))
  end)

  it("extracts only LaTeX written inside shader comments", function()
    local found = formula.extract_latex_from_lines({
      "float x = 1.0; // $a^2 + b^2$",
      "/* $$\\frac{1}{2}$$ plain note */",
      "float y = 2.0; // not latex",
    })
    assert.equals(2, #found)
    assert.equals("a^2 + b^2", found[1].latex)
    assert.equals(1, found[1].row)
    assert.equals("\\frac{1}{2}", found[2].latex)
    assert.equals(2, found[2].row)
  end)
end)

describe("shader-peek.formula commands", function()
  before_each(function()
    formula.close()
    formula.config({ precision = 4, angle_unit = "deg", preview = false })
  end)

  after_each(function()
    formula.close()
  end)

  it("register() creates the ShaderPeek-prefixed commands and can be called twice", function()
    formula.register()
    formula.register()
    for _, name in ipairs({
      "ShaderPeekInspect",
      "ShaderPeekFormula",
      "ShaderPeekFormulaCopy",
      "ShaderPeekFormulaExtract",
    }) do
      local cmd = vim.api.nvim_get_commands({})[name]
      assert.is_not_nil(cmd, name)
    end
  end)

  it("ShaderPeekInspect shows the steps of the expression under the cursor", function()
    with_buf({ "float t = smoothstep(0.2, 0.8, 0.5);" }, function()
      vim.api.nvim_win_set_cursor(0, { 1, 12 })
      vim.cmd("ShaderPeekInspect")
      local win = formula.preview_win()
      assert.is_true(win ~= nil and vim.api.nvim_win_is_valid(win))
      local body = table.concat(lines_of(vim.api.nvim_win_get_buf(win)), "\n")
      assert.is_not_nil(body:find("smoothstep", 1, true))
      assert.is_not_nil(body:find("0.5", 1, true))
    end)
  end)

  it("ShaderPeekFormula shows LaTeX and ShaderPeekFormulaCopy puts it on the clipboard", function()
    with_buf({ "float c = dot(n, l) / length(n);" }, function()
      vim.api.nvim_win_set_cursor(0, { 1, 12 })
      vim.cmd("ShaderPeekFormula")
      local win = formula.preview_win()
      local body = table.concat(lines_of(vim.api.nvim_win_get_buf(win)), "\n")
      assert.is_not_nil(body:find("\\frac{", 1, true))
      vim.cmd("ShaderPeekFormulaCopy")
      assert.equals("\\frac{\\operatorname{dot}\\left(n, l\\right)}{\\operatorname{length}\\left(n\\right)}", vim.fn.getreg("+"))
    end)
  end)

  it("ShaderPeekFormulaExtract writes the comment LaTeX into a scratch buffer", function()
    with_buf({ "float x = 1.0; // $a + b$" }, function()
      vim.cmd("ShaderPeekFormulaExtract")
      local win = formula.preview_win()
      local body = table.concat(lines_of(vim.api.nvim_win_get_buf(win)), "\n")
      assert.is_not_nil(body:find("a + b", 1, true))
    end)
  end)

  it("does not follow the cursor until preview is switched on", function()
    with_buf({ "float a = 1.0 + 2.0;", "float b = 3.0 + 4.0;" }, function(bufnr)
      local before = #vim.api.nvim_get_autocmds({ group = "shader_peek_formula", buffer = bufnr })
      vim.cmd("ShaderPeekFormula")
      assert.equals(before, #vim.api.nvim_get_autocmds({ group = "shader_peek_formula", buffer = bufnr }))
      formula.set_preview(true)
      assert.is_true(#vim.api.nvim_get_autocmds({ group = "shader_peek_formula", buffer = bufnr }) >= 1)
      vim.api.nvim_win_set_cursor(0, { 2, 12 })
      vim.api.nvim_exec_autocmds("CursorMoved", { buffer = bufnr })
      local body = table.concat(lines_of(vim.api.nvim_win_get_buf(formula.preview_win())), "\n")
      assert.is_not_nil(body:find("3.0", 1, true))
      assert.is_not_nil(body:find("4.0", 1, true))
    end)
  end)
end)
