-- M5 lab（临时 probe 输入 / 预设 / 刷新恢复 / 绘图 / 扫描 / 函数速查）测试。
-- 全部走真实模块，不 mock 求值器；只有 refresh 用 stub 证明调用的是公共入口。
local config = require("shader-peek.config")
local probe = require("shader-peek.probe")
local curve = require("shader-peek.curve")
local lab = require("shader-peek.lab")

local function near(a, b, tol)
  tol = tol or 1e-4
  assert.is_true(type(a) == "number", "expected number, got " .. tostring(a))
  assert.is_true(math.abs(a - b) <= tol, string.format("expected %.6f, got %.6f", b, a))
end

local function find_entry(list, name)
  for _, item in ipairs(list) do
    if item.name == name then
      return item
    end
  end
  return nil
end

describe("shader-peek lab", function()
  local buf

  before_each(function()
    config.setup()
    probe.clear_overrides()
    vim.g.shader_peek_probe = nil
    lab.reset()
    buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_set_current_buf(buf)
  end)

  after_each(function()
    lab.reset()
    probe.clear_overrides()
    vim.g.shader_peek_probe = nil
    config.setup()
    if vim.api.nvim_buf_is_valid(buf) then
      vim.api.nvim_buf_delete(buf, { force = true })
    end
  end)

  describe("temporary probe inputs", function()
    it("overrides win over config values, and clear restores the config value", function()
      config.setup({ probe = { values = { uv = { 0.5, 0.5, 0, 0 }, gain = 1 } } })
      assert.same({ 0.5, 0.5, 0, 0 }, probe.inputs(buf).uv)
      assert.equals(1, probe.inputs(buf).gain)

      probe.set_override("uv", { 1, 1, 0, 0 })
      probe.set_override("gain", 2.5)
      assert.same({ 1, 1, 0, 0 }, probe.inputs(buf).uv)
      assert.equals(2.5, probe.inputs(buf).gain)
      assert.same({ uv = { 1, 1, 0, 0 }, gain = 2.5 }, probe.get_overrides())

      probe.clear_overrides()
      assert.same({ 0.5, 0.5, 0, 0 }, probe.inputs(buf).uv)
      assert.equals(1, probe.inputs(buf).gain)
      assert.same({}, probe.get_overrides())
    end)

    it("accepts a whole override table and drops nil entries", function()
      probe.set_overrides({ nDotL = 0.25, uv = { 0.1, 0.9, 0, 0 } })
      assert.equals(0.25, probe.inputs(buf).nDotL)
      probe.set_override("nDotL", nil)
      assert.is_nil(probe.get_overrides().nDotL)
      assert.same({ 0.1, 0.9, 0, 0 }, probe.get_overrides().uv)
    end)

    it("rejects invalid inputs and preserves overrides when a preset is invalid", function()
      assert.is_true(probe.set_override('gain', 2))
      assert.is_false(probe.set_override('bad name', 1))
      assert.is_false(probe.set_override('gain', math.huge))
      assert.is_false(probe.set_overrides({ gain = 4, bad = { 1, 'x' } }))
      assert.same({ gain = 2 }, probe.get_overrides())
    end)

    it("parses numbers, arithmetic and vectors from panel text", function()
      assert.equals(0.25, lab.parse_value("0.25").value)
      near(lab.parse_value("1.0/3.0").value, 1 / 3)
      assert.same({ 0.5, 0.5, 0, 0 }, lab.parse_value("(0.5, 0.5, 0, 0)").value)
      assert.same({ 1, 0.5, 0 }, lab.parse_value("float3(1, 0.5, 0)").value)
      local bad = lab.parse_value("pow(2,)")
      assert.is_false(bad.ok)
      assert.is_truthy(bad.reason)
      assert.is_false(lab.parse_value("").ok)
    end)

    it("formats values for the panel", function()
      assert.equals("0.5", lab.format_value(0.5))
      assert.equals("(1,1,0,0)", lab.format_value({ 1, 1, 0, 0 }))
      assert.equals("0.3333", lab.format_value(1 / 3))
    end)
  end)

  describe("presets", function()
    it("ships usable built-in presets and lets vim.g override them", function()
      local names = lab.preset_names()
      assert.same({ "center", "edge", "lit", "unlit" }, names)
      vim.g.shader_peek_probe = { presets = { night = { time = 3, nDotL = -1 } } }
      names = lab.preset_names()
      assert.is_true(vim.tbl_contains(names, "night"))
      assert.equals(-1, lab.presets().night.nDotL)
    end)

    it("applies a preset as the complete temporary input set", function()
      local r = lab.apply_preset("edge")
      assert.is_true(r.ok)
      assert.equals("edge", lab.state().preset)
      assert.same({ 1, 1, 0, 0 }, probe.get_overrides().uv)
      assert.equals(1, probe.get_overrides().nDotL)
      assert.equals(0, probe.get_overrides().time)
    end)

    it("cycles presets deterministically and rejects unknown names", function()
      assert.is_true(lab.apply_preset("center").ok)
      local n = lab.next_preset(1)
      assert.is_true(n.ok)
      assert.equals("edge", n.name)
      assert.equals("edge", lab.state().preset)
      local back = lab.next_preset(-1)
      assert.equals("center", back.name)

      local bad = lab.apply_preset("does-not-exist")
      assert.is_false(bad.ok)
      assert.is_truthy(bad.reason)
    end)

    it("restore clears overrides and the active preset", function()
      lab.apply_preset("lit")
      assert.is_true(lab.restore().ok)
      assert.is_nil(lab.state().preset)
      assert.same({}, probe.get_overrides())
    end)

    it("manual edits mark the input as temporary and keep the preset name", function()
      lab.apply_preset("center")
      assert.is_true(lab.set_input("nDotL", 0.25).ok)
      assert.equals(0.25, probe.get_overrides().nDotL)
      assert.equals("center", lab.state().preset)
    end)
  end)

  describe("refresh", function()
    it("calls the public require('shader-peek').refresh() entry", function()
      local saved = package.loaded["shader-peek"]
      local seen
      package.loaded["shader-peek"] = {
        refresh = function(b)
          seen = b
        end,
      }
      local ok = lab.refresh(77)
      package.loaded["shader-peek"] = saved
      assert.is_true(ok)
      assert.equals(77, seen)
    end)

    it("returns false instead of throwing when the public entry is unavailable", function()
      local saved = package.loaded["shader-peek"]
      package.loaded["shader-peek"] = {}
      local ok, err = lab.refresh(buf)
      package.loaded["shader-peek"] = saved
      assert.is_false(ok)
      assert.is_truthy(err)
    end)
  end)

  describe("plot: multi-curve, cursor and slope", function()
    it("braille_multi keeps each series in its own dot column", function()
      local lines, owners = curve.braille_multi({
        { ys = { 0, 0, 0 } },
        { ys = { 1, 1, 1 } },
      }, 0, 1, 3, 1)
      assert.equals(1, #lines)
      assert.equals(3, vim.fn.strchars(lines[1]))
      assert.is_true(lines[1] ~= string.rep("⠀", 3))
      assert.is_truthy(next(owners[0]))
    end)

    it("plots several curves with a fixed size, legend and finite values", function()
      local p = lab.plot({
        curves = {
          { label = "x", expr = "x" },
          { label = "square", expr = "x*x" },
        },
        cols = 20,
        rows = 4,
        x = 0.5,
      })
      assert.is_true(p.ok)
      assert.equals(4, #p.lines)
      assert.equals(20, vim.fn.strchars(p.lines[1]))
      assert.equals(20, vim.fn.strchars(p.lines[4]))
      assert.equals(2, #p.legend)
      assert.equals(2, #p.cursor.rows)
      near(p.cursor.rows[1].y, 0.5)
      near(p.cursor.rows[1].slope, 1.0)
      near(p.cursor.rows[2].y, 0.25)
      near(p.cursor.rows[2].slope, 1.0)
      assert.equals(0.5, p.cursor.x)
      assert.is_true(p.cursor.col >= 0 and p.cursor.col < 20)
    end)

    it("computes slope numerically for smoothstep", function()
      local r = lab.slope("smoothstep(0,1,x)", 0.5, { x_min = 0, x_max = 1 })
      assert.is_true(r.ok)
      near(r.y, 0.5)
      near(r.slope, 1.5, 5e-3)
    end)

    it("reports evaluation errors per curve instead of inventing values", function()
      local p = lab.plot({
        curves = { { label = "bad", expr = "log(x)" }, { label = "ok", expr = "x" } },
        cols = 8,
        rows = 2,
        x = 0,
      })
      assert.is_true(p.ok)
      assert.is_nil(p.cursor.rows[1].y)
      assert.is_truthy(p.cursor.rows[1].reason)
      near(p.cursor.rows[2].y, 0)
    end)

    it("lets explicit curves replace the configured list", function()
      vim.g.shader_peek_probe = { plot = { curves = { { expr = 'x' }, { expr = 'x*x' } } } }
      local p = lab.plot({ curves = { { expr = 'x+1' } } })
      assert.is_true(p.ok)
      assert.equals(1, #p.legend)
    end)

    it("honours vim.g.shader_peek_probe.plot as the default", function()
      vim.g.shader_peek_probe = { plot = { cols = 12, rows = 2, x = 0.25, curves = { { label = "only", expr = "x" } } } }
      local p = lab.plot()
      assert.equals(2, #p.lines)
      assert.equals(12, vim.fn.strchars(p.lines[1]))
      assert.equals(1, #p.cursor.rows)
      near(p.cursor.rows[1].y, 0.25)
    end)
  end)

  describe("parameter sweep", function()
    it("sweeps a parameter and reports results, trend and sparkline", function()
      local r = lab.sweep({ expr = "pow(x,k)", var = "k", from = 1, to = 3, steps = 3, x = 0.5 })
      assert.is_true(r.ok)
      assert.equals(3, #r.rows)
      assert.equals("k", r.var)
      near(r.rows[1].value, 1)
      near(r.rows[1].result, 0.5)
      near(r.rows[2].result, 0.25)
      near(r.rows[3].result, 0.125)
      assert.equals("↓", r.trend)
      assert.is_true(#r.spark > 0)
      local lines = lab.sweep_lines(r)
      local text = table.concat(lines, "\n")
      assert.is_truthy(text:find("0.25", 1, true))
      assert.is_truthy(text:find("↓", 1, true))
    end)

    it("returns ok=false for a non-scalar or broken expression", function()
      local r = lab.sweep({ expr = "float3(x, x, x)", var = "k", from = 1, to = 2, steps = 2 })
      assert.is_false(r.ok)
      assert.is_truthy(r.reason)
      local broken = lab.sweep({ expr = "pow(x,", var = "k", from = 1, to = 2, steps = 2 })
      assert.is_false(broken.ok)
    end)

    it("falls back to vim.g.shader_peek_probe.sweep", function()
      vim.g.shader_peek_probe = { sweep = { expr = "x + k", var = "k", from = 0, to = 2, steps = 3, x = 1 } }
      local r = lab.sweep()
      assert.is_true(r.ok)
      assert.equals(3, #r.rows)
      near(r.rows[2].result, 2)
    end)
  end)

  describe("function reference", function()
    it("lists grouped shader functions with signature, range and notes", function()
      local list = lab.functions()
      assert.is_true(#list >= 12)
      local smooth = find_entry(list, "smoothstep")
      assert.is_truthy(smooth)
      assert.is_truthy(smooth.signature:find("edge0", 1, true))
      assert.is_truthy(smooth.note)
      assert.is_truthy(smooth.expr)
      local sat = find_entry(list, "saturate")
      assert.is_truthy(sat)
      assert.equals("插值", sat.group)
    end)

    it("renders a readable reference buffer and plots a function entry", function()
      local text = table.concat(lab.func_lines(), "\n")
      assert.is_truthy(text:find("smoothstep", 1, true))
      local smooth = find_entry(lab.functions(), "smoothstep")
      local p = lab.plot({
        curves = { { label = smooth.name, expr = smooth.expr } },
        x_min = smooth.x_min or 0,
        x_max = smooth.x_max or 1,
        cols = 8,
        rows = 2,
      })
      assert.is_true(p.ok)
      assert.equals(2, #p.lines)
    end)
  end)

  describe("panel and commands", function()
    it("opens a probe panel that lists base inputs and presets", function()
      local panel = lab.open_probe()
      assert.is_true(vim.api.nvim_buf_is_valid(panel.buf))
      local text = table.concat(vim.api.nvim_buf_get_lines(panel.buf, 0, -1, false), "\n")
      assert.is_truthy(text:find("preset:", 1, true))
      assert.is_truthy(text:find("uv = ", 1, true))

      lab.apply_preset("edge")
      text = table.concat(vim.api.nvim_buf_get_lines(panel.buf, 0, -1, false), "\n")
      assert.is_truthy(text:find("preset: edge", 1, true))
      assert.is_truthy(text:find("uv = (1,1,0,0)", 1, true))
    end)

    it("registers every lab command with the ShaderPeek prefix", function()
      lab.register()
      for _, name in ipairs({
        "ShaderPeekProbe",
        "ShaderPeekProbePreset",
        "ShaderPeekProbeRefresh",
        "ShaderPeekProbeRestore",
        "ShaderPeekPlot",
        "ShaderPeekSweep",
        "ShaderPeekFunctions",
      }) do
        assert.equals(2, vim.fn.exists(":" .. name), name .. " 未注册")
      end
    end)

    it("drives presets and restore through commands", function()
      lab.register()
      vim.cmd("ShaderPeekProbePreset edge")
      assert.equals("edge", lab.state().preset)
      assert.same({ 1, 1, 0, 0 }, probe.get_overrides().uv)
      vim.cmd("ShaderPeekProbeRestore")
      assert.is_nil(lab.state().preset)
      assert.same({}, probe.get_overrides())
    end)

    it("opens the lab and sweep through commands", function()
      lab.register()
      vim.cmd("ShaderPeekPlot x x*x")
      local text = table.concat(vim.api.nvim_buf_get_lines(vim.api.nvim_get_current_buf(), 0, -1, false), "\n")
      assert.is_truthy(text:find("x*x", 1, true))
      assert.is_truthy(text:find("dy/dx", 1, true))

      vim.cmd("ShaderPeekSweep pow(x,k) k 1 3 3")
      text = table.concat(vim.api.nvim_buf_get_lines(vim.api.nvim_get_current_buf(), 0, -1, false), "\n")
      assert.is_truthy(text:find("0.25", 1, true))
      assert.is_truthy(text:find("sweep", 1, true))
    end)

    it("registers idempotently", function()
      lab.register()
      lab.register()
      assert.equals(2, vim.fn.exists(":ShaderPeekProbe"))
    end)
  end)
end)
