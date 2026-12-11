local refactor = require("shader-peek.refactor")
local ledger = require("shader-peek.ledger")
local include = require("shader-peek.include")

local eq = assert.are.same

local function new_buf(lines, ft)
  local buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.api.nvim_set_current_buf(buf)
  vim.bo[buf].filetype = ft or "hlsl"
  -- 切分初始建 buffer 与后续操作的 undo 块
  vim.o.undolevels = vim.o.undolevels
  return buf
end

describe("shader-peek.refactor", function()
  describe("F25 find_same / count_same_map / jump_same", function()
    it("counts identical scalar sites and cycles forward/backward with jump_same", function()
      local buf = new_buf({
        "float a = 0.05;",
        "float b = 0.25;",
        "float c = 0.05;",
        "float3 d = float3(0.05, 0.5, 0.05);",
      }, "hlsl")

      local counts = refactor.count_same_map(buf)
      assert.is_not_nil(counts["0.05"])
      eq(4, #counts["0.05"])

      -- 光标停在第一处 0.05（第 1 行 col 10）
      vim.api.nvim_win_set_cursor(0, { 1, 10 })
      assert.is_true(refactor.jump_same(buf, 1))
      eq({ 3, 10 }, vim.api.nvim_win_get_cursor(0))

      assert.is_true(refactor.jump_same(buf, 1))
      eq({ 4, 18 }, vim.api.nvim_win_get_cursor(0))

      assert.is_true(refactor.jump_same(buf, 1))
      eq({ 4, 29 }, vim.api.nvim_win_get_cursor(0))

      -- 循环回到第一处
      assert.is_true(refactor.jump_same(buf, 1))
      eq({ 1, 10 }, vim.api.nvim_win_get_cursor(0))

      -- 反向循环回到最后一处
      assert.is_true(refactor.jump_same(buf, -1))
      eq({ 4, 29 }, vim.api.nvim_win_get_cursor(0))
    end)
  end)

  describe("F15 goto_definition", function()
    it("jumps to #define and static const definitions and pushes jumplist", function()
      local buf = new_buf({
        "#define RIM_POWER 2.2",
        "static const float BASE_BIAS = 0.05;",
        "float f() {",
        "  float x = RIM_POWER;",
        "  return x + BASE_BIAS;",
        "}",
      }, "hlsl")

      vim.api.nvim_win_set_cursor(0, { 4, 13 }) -- RIM_POWER
      assert.is_true(refactor.goto_definition(buf))
      local pos1 = vim.api.nvim_win_get_cursor(0)
      eq({ 1, 8 }, pos1)
      vim.cmd("normal! ``")
      eq({ 4, 13 }, vim.api.nvim_win_get_cursor(0))

      vim.api.nvim_win_set_cursor(0, { 5, 14 }) -- BASE_BIAS
      assert.is_true(refactor.goto_definition(buf))
      local pos2 = vim.api.nvim_win_get_cursor(0)
      eq({ 2, 19 }, pos2)
    end)
  end)

  describe("F16 flip_polarity", function()
    it("flips 1.0 - x to x and * -1 to * 1 with single-step undo", function()
      local buf = new_buf({
        "float inv = 1.0 - roughness;",
        "float dir = normal.y * -1.0;",
        "float fade = 1 - (x + y);",
      }, "hlsl")

      vim.api.nvim_win_set_cursor(0, { 1, 12 })
      assert.is_true(refactor.flip_polarity(buf))
      eq("float inv = roughness;", vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1])

      vim.cmd("undo")
      eq("float inv = 1.0 - roughness;", vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1])

      vim.o.undolevels = vim.o.undolevels
      vim.api.nvim_win_set_cursor(0, { 2, 22 })
      assert.is_true(refactor.flip_polarity(buf))
      eq("float dir = normal.y * 1.0;", vim.api.nvim_buf_get_lines(buf, 1, 2, false)[1])

      vim.o.undolevels = vim.o.undolevels
      assert.is_true(refactor.flip_polarity(buf))
      eq("float dir = normal.y * -1.0;", vim.api.nvim_buf_get_lines(buf, 1, 2, false)[1])

      vim.api.nvim_win_set_cursor(0, { 3, 13 })
      assert.is_true(refactor.flip_polarity(buf))
      eq("float fade = x + y;", vim.api.nvim_buf_get_lines(buf, 2, 3, false)[1])
      assert.is_true(refactor.flip_polarity(buf))
      eq("float fade = 1.0 - (x + y);", vim.api.nvim_buf_get_lines(buf, 2, 3, false)[1])
    end)

    it("skips comparison ==/!=/<=/>= and flips assignment rhs", function()
      local buf = new_buf({ "if (a == 1.0) x = 1.0 - t;" }, "hlsl")
      vim.api.nvim_win_set_cursor(0, { 1, 0 })
      assert.is_true(refactor.flip_polarity(buf))
      eq("if (a == 1.0) x = t;", vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1])
    end)

    it("returns false without error or modification when modifiable is false", function()
      local buf = new_buf({ "float inv = 1.0 - roughness;" }, "hlsl")
      vim.bo[buf].modifiable = false
      vim.api.nvim_win_set_cursor(0, { 1, 12 })
      assert.is_false(refactor.flip_polarity(buf))
      eq("float inv = 1.0 - roughness;", vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1])
    end)
  end)

  describe("F26 extract_const", function()
    it("replaces 6 selected sites, excludes 1 site, inserts static const, and undoes in 1 step", function()
      local initial = {
        "float eval_rim(float n) {",
        "  float a = 0.05;",
        "  float b = 0.05;",
        "  float c = 0.05;",
        "  float d = 0.05;",
        "  float e = 0.05;",
        "  float f = 0.05;",
        "  float keep = 0.05;",
        "  return a + b + c + d + e + f + keep;",
        "}",
      }
      local buf = new_buf(initial, "hlsl")
      vim.api.nvim_win_set_cursor(0, { 2, 12 })

      local ok = refactor.extract_const(buf, {
        sites = { 1, 2, 3, 4, 5, 6 },
        name = "RIM_BIAS",
      })
      assert.is_true(ok)

      local after = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
      eq("static const float RIM_BIAS = 0.05;", after[1])
      eq("  float a = RIM_BIAS;", after[3])
      eq("  float f = RIM_BIAS;", after[8])
      eq("  float keep = 0.05;", after[9])

      -- 单步 undo 必须完全还原所有替换和插入的声明行
      vim.cmd("undo")
      eq(initial, vim.api.nvim_buf_get_lines(buf, 0, -1, false))
    end)

    it("uses const instead of static const for glsl", function()
      local buf = new_buf({
        "#version 450",
        "/* 0.25 */",
        "void main() {",
        "  float a = 0.25;",
        "  float b = 0.25;",
        "}",
      }, "glsl")
      vim.api.nvim_win_set_cursor(0, { 4, 12 })
      local ok = refactor.extract_const(buf, { name = "STEP_SIZE" })
      assert.is_true(ok)
      local after = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
      eq("#version 450", after[1])
      eq("const float STEP_SIZE = 0.25;", after[2])
      eq("/* 0.25 */", after[3])
    end)
  end)

  describe("F27 pre_save_diff", function()
    it("populates quickfix with modified scalar sites matching actual diff", function()
      local baseline = {
        "float width = 0.05;",
        "float bias = 0.10;",
        "float unchanged = 0.50;",
      }
      local buf = new_buf({
        "// 新行不会改变后续常量的站点配对",
        "float width = 0.08;",
        "float bias = 0.20;",
        "float unchanged = 0.50;",
      }, "hlsl")

      local items = refactor.pre_save_diff(buf, { baseline_lines = baseline })
      eq(2, #items)
      eq(2, items[1].lnum)
      assert.truthy(items[1].text:find("0.05 → 0.08", 1, true))
      eq(3, items[2].lnum)
      assert.truthy(items[2].text:find("0.10", 1, true))
      assert.truthy(items[2].text:find("0.20", 1, true))

      local qf = vim.fn.getqflist()
      eq(2, #qf)
      eq(2, qf[1].lnum)
      eq(3, qf[2].lnum)
      eq(items[1].text, qf[1].text)
    end)
  end)
end)

describe("shader-peek.ledger (F28)", function()
  it("records multiple edits and rolls back to exact initial snapshot", function()
    local initial = {
      "float a = 0.05; float b = 0.20;",
      "float c = 0.50;",
    }
    local buf = new_buf(initial, "hlsl")
    ledger.clear(buf)
    ledger.set_snapshot(buf, initial)

    -- 第 1 次改动：0.05 -> 0.125（长度 +1，影响同行后面的 b）
    vim.api.nvim_buf_set_text(buf, 0, 10, 0, 14, { "0.125" })
    ledger.record(buf, {
      row = 0,
      name = "a",
      old_text = "0.05",
      new_text = "0.125",
      col_start = 10,
      col_end = 14,
    })

    -- 第 2 次改动：同行后面的 0.20（此时已右移到 col 27）-> 0.30
    vim.api.nvim_buf_set_text(buf, 0, 27, 0, 31, { "0.30" })
    ledger.record(buf, {
      row = 0,
      name = "b",
      old_text = "0.20",
      new_text = "0.30",
      col_start = 27,
      col_end = 31,
    })

    -- 第 3 次改动：第 2 行 0.50 -> 0.75
    vim.api.nvim_buf_set_text(buf, 1, 10, 1, 14, { "0.75" })
    ledger.record(buf, {
      row = 1,
      name = "c",
      old_text = "0.50",
      new_text = "0.75",
      col_start = 10,
      col_end = 14,
    })

    eq(3, #ledger.list(buf))

    -- 即使先回退第 1 条（导致同行长度变化），第 2 条也能精确偏移修正并回退
    assert.is_true(ledger.rollback(buf, 1))
    assert.is_true(ledger.rollback(buf, 1))
    assert.is_true(ledger.rollback(buf, 1))
    eq(0, #ledger.list(buf))
    eq(initial, vim.api.nvim_buf_get_lines(buf, 0, -1, false))

    ledger.clear(buf)
  end)

  it("tracks a moved site and removes an earlier edit to that same site", function()
    local initial = { "float a = 0.05; float b = 0.20;" }
    local buf = new_buf(initial, "hlsl")
    for _, change in ipairs({ { "0.05", "0.25" }, { "0.25", "0.125" } }) do
      vim.api.nvim_buf_set_text(buf, 0, 10, 0, 14, { change[2] })
      ledger.record(buf, { row = 0, col_start = 10, old_text = change[1], new_text = change[2] })
    end
    vim.api.nvim_buf_set_lines(buf, 0, 0, false, { "// 移动后的常量" })
    assert.is_true(ledger.rollback(buf, 1))
    assert.is_true(ledger.rollback(buf, 1))
    eq(initial, vim.api.nvim_buf_get_lines(buf, 1, -1, false))
    eq(initial, ledger.get_snapshot(buf))
    vim.api.nvim_buf_delete(buf, { force = true })
    eq(nil, ledger.get_snapshot(buf))
  end)
end)

describe("shader-peek.include (F29)", function()
  local tmp
  after_each(function()
    if tmp then
      vim.fn.delete(tmp, "rf")
    end
  end)
  it("scans direct and transitive #include dependents and exported symbol references", function()
    tmp = vim.fs.joinpath(vim.uv.cwd(), "tests", ".include-" .. vim.fs.basename(vim.fn.tempname()))
    vim.fn.mkdir(tmp .. "/sub", "p")

    local common_hlsli = tmp .. "/common.hlsli"
    local mid_hlsli = tmp .. "/sub/mid.hlsli"
    local mat_hlsl = tmp .. "/mat.hlsl"
    local unrelated_hlsl = tmp .. "/unrelated.hlsl"

    vim.fn.writefile({
      "#define SHARED_GAMMA 2.2",
      "static const float RIM_INTENSITY = 0.35;",
      "static const float UNUSED_VAL = 1.0;",
    }, common_hlsli)

    vim.fn.writefile({
      '#include "../common.hlsli"',
      "float apply_gamma(float x) { return pow(x, SHARED_GAMMA); }",
    }, mid_hlsli)

    vim.fn.writefile({
      '#include "sub/mid.hlsli"',
      "float4 frag() { return RIM_INTENSITY; }",
    }, mat_hlsl)

    vim.fn.writefile({
      '/*',
      '#include "common.hlsli"',
      '*/',
      "float4 other() { return float4(1, 0, 0, 1); }",
    }, unrelated_hlsl)

    local buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_name(buf, common_hlsli)
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, vim.fn.readfile(common_hlsli))
    vim.bo[buf].filetype = "hlsl"

    local res = include.scan_includes(buf, tmp)
    eq(2, #res.files)
    eq(1, #res.symbols.SHARED_GAMMA)
    eq(1, #res.symbols.RIM_INTENSITY)
    eq(0, #res.symbols.UNUSED_VAL)

    local imp = include.impact_for_line(buf, 0, tmp)
    assert.is_not_nil(imp)
    eq("SHARED_GAMMA", imp.symbol)
    eq(1, #imp.files)
  end)
end)
