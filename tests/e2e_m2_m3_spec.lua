-- 无 mock 的 M2 + M3 端到端集成测试：真实串联 parse / eval / semantics / curve / decor / adjust / refactor / ledger。
local eq = assert.are.same

local function tr(s)
  return vim.api.nvim_replace_termcodes(s, true, false, true)
end

local function reset_all_modules()
  for _, name in ipairs({
    "shader-peek",
    "shader-peek.config",
    "shader-peek.parse",
    "shader-peek.eval",
    "shader-peek.color",
    "shader-peek.step",
    "shader-peek.semantics",
    "shader-peek.curve",
    "shader-peek.decor",
    "shader-peek.adjust",
    "shader-peek.float",
    "shader-peek.refactor",
    "shader-peek.ledger",
    "shader-peek.include",
    "shader-peek.health",
  }) do
    package.loaded[name] = nil
    package.preload[name] = nil
  end
end

local function new_buf(lines, ft)
  local buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.api.nvim_set_current_buf(buf)
  vim.bo[buf].filetype = ft
  vim.cmd("doautocmd FileType " .. ft)
  return buf
end

local function marks_by_row(buf, ns)
  local raw = vim.api.nvim_buf_get_extmarks(buf, ns, 0, -1, { details = true })
  local out = {}
  for _, m in ipairs(raw) do
    local r = m[2]
    out[r] = out[r] or { inlines = {}, eols = {}, virt_lines = {} }
    local d = m[4]
    if d.virt_text_pos == "inline" and d.virt_text then
      table.insert(out[r].inlines, d.virt_text)
    elseif d.virt_text_pos == "eol" and d.virt_text then
      local parts = {}
      for _, ch in ipairs(d.virt_text) do
        table.insert(parts, ch[1])
      end
      table.insert(out[r].eols, table.concat(parts))
    end
    if d.virt_lines then
      for _, vl in ipairs(d.virt_lines) do
        table.insert(out[r].virt_lines, vl)
      end
    end
  end
  return out
end

describe("shader-peek M2/M3 end-to-end (no mocks)", function()
  local sp

  before_each(function()
    reset_all_modules()
    sp = require("shader-peek")
    sp.setup({})
  end)

  it("skips folded eval on structural constants, blocks <C-a>, and flips polarity", function()
    local buf = new_buf({
      "float f(float x) {",
      "  float inv = 1.0 - x;",
      "  return inv;",
      "}",
    }, "hlsl")
    sp.render_now(buf, "full")
    local rows = marks_by_row(buf, sp.ns())
    local row1 = rows[1]
    if row1 then
      for _, eol in ipairs(row1.eols) do
        assert.is_nil(eol:find("≈1", 1, true), "结构常量 1.0 - x 不应渲染为 ≈1: " .. eol)
      end
    end

    -- <C-a> 不改结构常量
    local notifications = {}
    local orig_notify = vim.notify
    vim.notify = function(msg, level)
      table.insert(notifications, { msg = msg, level = level })
    end
    vim.api.nvim_win_set_cursor(0, { 2, 14 })
    vim.api.nvim_feedkeys(tr("<C-a>"), "mx", false)
    vim.wait(40)
    vim.notify = orig_notify
    eq("  float inv = 1.0 - x;", vim.api.nvim_buf_get_lines(buf, 1, 2, false)[1])
    assert.is_true(#notifications >= 1)

    -- 极性翻转 1.0 - x -> x
    local refactor = require("shader-peek.refactor")
    assert.is_true(refactor.flip_polarity(buf))
    eq("  float inv = x;", vim.api.nvim_buf_get_lines(buf, 1, 2, false)[1])
    vim.api.nvim_buf_delete(buf, { force = true })
  end)

  it("populates real same_count (×N) across decor + refactor without mocks", function()
    local buf = new_buf({
      "float a = 0.05;",
      "float b = 0.05;",
    }, "hlsl")
    sp.render_now(buf, "full")
    local rows = marks_by_row(buf, sp.ns())
    assert.is_not_nil(rows[0])
    assert.is_not_nil(rows[1])
    assert.is_truthy(rows[0].eols[1]:find("×2", 1, true), "第 0 行应出现 ×2: " .. tostring(rows[0].eols[1]))
    assert.is_truthy(rows[1].eols[1]:find("×2", 1, true), "第 1 行应出现 ×2: " .. tostring(rows[1].eols[1]))
    vim.api.nvim_buf_delete(buf, { force = true })
  end)

  it("defaults goto_def to <leader>sd without hijacking gd, and preserves user Lua callbacks on unbind", function()
    local buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "#define GAIN 0.5", "float x = GAIN;" })
    vim.api.nvim_set_current_buf(buf)

    local called = 0
    vim.keymap.set("n", "]s", function()
      called = called + 1
    end, { buffer = buf, desc = "user spell next" })

    vim.bo[buf].filetype = "hlsl"
    vim.cmd("doautocmd FileType hlsl")

    -- gd 不应被 shader-peek 占用；<leader>sd 应当绑定
    local gd_map = vim.fn.maparg("gd", "n", false, true)
    assert.is_true(gd_map == nil or next(gd_map) == nil or not (gd_map.desc or ""):find("shader-peek", 1, true))
    local sd_map = vim.fn.maparg("<leader>sd", "n", false, true)
    assert.is_truthy(sd_map and sd_map.callback)

    -- 卸载后用户原 Lua callback 必须完整保留并可触发
    require("shader-peek.adjust").unbind(buf)
    local restored = vim.fn.maparg("]s", "n", false, true)
    assert.is_truthy(restored and restored.callback)
    restored.callback()
    eq(1, called)
    vim.api.nvim_buf_delete(buf, { force = true })
  end)

  it("renders real M2/M3 forms and expands braille curve & 60-cell cosine palette", function()
    local buf = new_buf({
      "#define TINT float4(1.0, 0.5, 0.2, 0.5)",
      "static const float GAMMA = 2.2;",
      "float3 norm = float3(0.0, 3.0, 4.0);",
      "float f(float x, float2 uv) {",
      "  float s = smoothstep(0.2, 0.8, x);",
      "  float q = floor(x * 16.0) / 16.0;",
      "  float fr = uv.x * 8.0;",
      "  float3 cp = float3(0.5,0.5,0.5) + float3(0.5,0.5,0.5) * cos(6.28318 * (float3(1,1,1) * x + float3(0.0, 0.33, 0.67)));",
      "  return s + q + fr + cp.x;",
      "}",
    }, "hlsl")

    sp.render_now(buf, "full")
    local rows = marks_by_row(buf, sp.ns())
    assert.is_truthy(rows[0].eols[1]:find("α0.5", 1, true))
    assert.is_truthy(rows[1].eols[1]:find("伽马", 1, true))
    assert.is_truthy(rows[2].eols[1]:find("len 5.000", 1, true))
    assert.is_truthy(rows[5].eols[1]:find("16 级", 1, true))
    assert.is_truthy(rows[6].eols[1]:find("8 周期", 1, true))
    assert.is_truthy(rows[7].eols[1]:find("cosine palette", 1, true))

    -- 展开 smoothstep（row 4）出现 braille 曲线 virt_lines；展开 cosine palette（row 7）出现 60 格色带
    sp.toggle_expand(buf, 4)
    sp.toggle_expand(buf, 7)
    local exp = marks_by_row(buf, sp.ns())
    assert.is_true(#exp[4].virt_lines >= 4, "展开 smoothstep 应包含至少 4 行 braille 曲线")
    assert.is_true(#exp[7].virt_lines >= 1, "展开 cosine palette 应包含色带 virt_lines")
    local max_chunks = 0
    for _, vl in ipairs(exp[7].virt_lines) do
      if #vl > max_chunks then
        max_chunks = #vl
      end
    end
    assert.is_true(max_chunks >= 60, "cosine palette 应渲染 60 个色块 chunk，实测: " .. tostring(max_chunks))
    vim.api.nvim_buf_delete(buf, { force = true })
  end)

  it("records <C-a> edits into ledger and rolls back cleanly to the original snapshot", function()
    local buf = new_buf({
      "#define WIDTH 0.05",
    }, "hlsl")
    local before = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    vim.api.nvim_win_set_cursor(0, { 1, 14 })
    vim.api.nvim_feedkeys(tr("<C-a>"), "mx", false)
    vim.wait(40)
    eq({ "#define WIDTH 0.06" }, vim.api.nvim_buf_get_lines(buf, 0, -1, false))

    local ledger = require("shader-peek.ledger")
    local list = ledger.list(buf)
    assert.is_true(#list >= 1)
    assert.is_true(ledger.rollback(buf, #list))
    eq(before, vim.api.nvim_buf_get_lines(buf, 0, -1, false))
    vim.api.nvim_buf_delete(buf, { force = true })
  end)

  it("keeps Unity ShaderLab fixture clean with 8 marks and zero noise", function()
    local here = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h")
    local lines = vim.fn.readfile(here .. "/fixtures/ramp_tex_outline.shader")
    local buf = new_buf(lines, "shaderlab")
    local n = sp.render_now(buf, "full")
    eq(8, n)
    vim.api.nvim_buf_delete(buf, { force = true })
  end)
end)
