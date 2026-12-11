-- <C-a>/<C-x> 在光标位于数字左侧（行首 / 等号前）时的行为。
local eq = assert.are.same

local function tr(s)
  return vim.api.nvim_replace_termcodes(s, true, false, true)
end

local function new_buf(lines, ft)
  local buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.api.nvim_set_current_buf(buf)
  vim.bo[buf].filetype = ft
  require("shader-peek.adjust").bind(buf)
  return buf
end

local function get_line(buf, i)
  return vim.api.nvim_buf_get_lines(buf, i, i + 1, false)[1]
end

local SHADERLAB_LINES = {
  'Shader "X" {',
  "Properties {",
  '        _OutlineWidth ("Outline Width", Range(0, 1)) = 0.03',
  "}",
  "}",
}
-- property 默认值所在行（0-indexed）。
local PROP_ROW = 2

describe("shader-peek.adjust 右侧查找", function()
  before_each(function()
    require("shader-peek").setup({
      features = { adjust = true, swatch = false, bar = false, eval = false, float = false, refactor = false },
    })
    require("shader-peek.adjust")._last = nil
  end)

  it("光标在等号前（浮点左侧）按 <C-a> 步进浮点而不是整数", function()
    local buf = new_buf(SHADERLAB_LINES, "shaderlab")
    -- 光标停在 "=" 前一个空格（0-indexed col 52），位于 0.03 左侧。
    vim.api.nvim_win_set_cursor(0, { PROP_ROW + 1, 52 })
    vim.api.nvim_feedkeys(tr("<C-a>"), "mx", false)
    vim.wait(50)
    eq('        _OutlineWidth ("Outline Width", Range(0, 1)) = 0.04', get_line(buf, PROP_ROW))

    -- 紧接着 `.` 重放，得到 0.05。
    vim.api.nvim_feedkeys(tr("."), "mx", false)
    vim.wait(50)
    eq('        _OutlineWidth ("Outline Width", Range(0, 1)) = 0.05', get_line(buf, PROP_ROW))
  end)

  it("光标在行首按 <C-a> 也命中同一行的浮点", function()
    local buf = new_buf(SHADERLAB_LINES, "shaderlab")
    vim.api.nvim_win_set_cursor(0, { PROP_ROW + 1, 0 })
    vim.api.nvim_feedkeys(tr("<C-a>"), "mx", false)
    vim.wait(50)
    eq('        _OutlineWidth ("Outline Width", Range(0, 1)) = 0.04', get_line(buf, PROP_ROW))
  end)

  it("光标在 0.05 左侧按 3<C-x> 得到 0.02", function()
    local lines = vim.deepcopy(SHADERLAB_LINES)
    lines[PROP_ROW + 1] = '        _OutlineWidth ("Outline Width", Range(0, 1)) = 0.05'
    local buf = new_buf(lines, "shaderlab")
    vim.api.nvim_win_set_cursor(0, { PROP_ROW + 1, 52 })
    vim.api.nvim_feedkeys(tr("3<C-x>"), "mx", false)
    vim.wait(50)
    eq('        _OutlineWidth ("Outline Width", Range(0, 1)) = 0.02', get_line(buf, PROP_ROW))
  end)

  it("光标在整数左侧时不越过整数去改后面的浮点，交回原生", function()
    local buf = new_buf({ "int x = 10; float y = 0.5;" }, "hlsl")
    vim.api.nvim_win_set_cursor(0, { 1, 0 })
    vim.api.nvim_feedkeys(tr("<C-a>"), "mx", false)
    vim.wait(50)
    eq("int x = 11; float y = 0.5;", get_line(buf, 0))
  end)

  it("resolve_at 精确命中优先于右侧候选", function()
    local adjust = require("shader-peek.adjust")
    local lines = vim.deepcopy(SHADERLAB_LINES)
    local buf = new_buf(lines, "shaderlab")
    local hit = adjust.resolve_at(buf, PROP_ROW, 56) -- 0.03 内部
    assert.is_not_nil(hit)
    eq(55, hit.col_start)
    eq("0.03", hit.text)
    local left = adjust.resolve_at(buf, PROP_ROW, 52)
    assert.is_not_nil(left)
    eq(55, left.col_start)
    eq("0.03", left.text)
  end)

  it("连续 3 次 <C-a> 是 3 个 undo 步，一次 u 只回退最后一次", function()
    local lines = vim.deepcopy(SHADERLAB_LINES)
    lines[PROP_ROW + 1] = '        _OutlineWidth ("Outline Width", Range(0, 1)) = 0.05'
    local buf = new_buf(lines, "shaderlab")
    vim.api.nvim_win_set_cursor(0, { PROP_ROW + 1, 52 })
    for _ = 1, 3 do
      -- 强制结束上一个 undo 块，确保每次按键都是独立的 undo 步。
      vim.o.undolevels = vim.o.undolevels
      vim.api.nvim_feedkeys(tr("<C-a>"), "mx", false)
      vim.wait(20)
    end
    eq('        _OutlineWidth ("Outline Width", Range(0, 1)) = 0.08', get_line(buf, PROP_ROW))

    vim.o.undolevels = vim.o.undolevels
    vim.cmd("undo")
    eq('        _OutlineWidth ("Outline Width", Range(0, 1)) = 0.07', get_line(buf, PROP_ROW))
  end)

  it("Visual 选中两行纯整数后 <C-a> 走原生，两个整数都 +1", function()
    local buf = new_buf({ "int k = 10;", "int m = 20;" }, "hlsl")
    vim.api.nvim_win_set_cursor(0, { 1, 0 })
    vim.api.nvim_feedkeys(tr("Vj<C-a>"), "mx", false)
    vim.wait(50)
    eq("int k = 11;", get_line(buf, 0))
    eq("int m = 21;", get_line(buf, 1))
  end)
end)
