local eq = assert.are.same

describe("large file viewport", function()
  local sp, buf

  before_each(function()
    sp = require("shader-peek")
    sp.setup({ limits = { max_lines = 10, max_marks = 2000 }, features = { refactor = false } })
    buf = vim.api.nvim_create_buf(false, true)
    local lines = {}
    for i = 1, 100 do
      lines[i] = ("float3 value%d = float3(1.0, 0.5, 0.2);"):format(i)
    end
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    vim.api.nvim_set_current_buf(buf)
    vim.bo[buf].filetype = "hlsl"
  end)

  after_each(function()
    if vim.api.nvim_buf_is_valid(buf) then
      vim.api.nvim_buf_delete(buf, { force = true })
    end
  end)

  it("updates visible constant references after an edit", function()
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "#define GAIN 0.5", "float x = GAIN;" })
    local parse = require("shader-peek.parse")
    local function value()
      for _, item in ipairs(parse.scan(buf, 2, 2)) do
        if item.meta and item.meta.const_ref then return item.value end
      end
    end
    eq(0.5, value())
    eq(0.5, value())
    vim.api.nvim_buf_set_lines(buf, 0, 1, false, { "#define GAIN 0.75" })
    eq(0.75, value())
  end)

  it("renders the visible region and replaces marks after scrolling", function()
    local viewport = require("shader-peek.viewport")
    viewport.setup({ debounce_ms = 0 })
    sp.render_now(buf, "full")
    local marks = vim.api.nvim_buf_get_extmarks(buf, sp.ns(), 0, -1, {})
    assert.is_true(#marks > 0)
    eq(0, marks[1][2])
    vim.api.nvim_win_set_cursor(0, { 90, 0 })
    vim.cmd("normal! zt")
    vim.api.nvim_exec_autocmds("WinScrolled", { pattern = tostring(vim.api.nvim_get_current_win()) })
    assert.is_true(vim.wait(1000, function()
      local next_marks = vim.api.nvim_buf_get_extmarks(buf, sp.ns(), 0, -1, {})
      return #next_marks > 0 and next_marks[1][2] > 50
    end, 10))
  end)

  it("keeps marks in every visible window and removes marks outside them", function()
    local viewport = require("shader-peek.viewport")
    viewport.setup({ debounce_ms = 0 })
    sp.render_now(buf, "full")
    local second = vim.api.nvim_open_win(buf, false, { split = "right" })
    vim.api.nvim_win_set_cursor(second, { 90, 0 })
    vim.api.nvim_win_call(second, function() vim.cmd("normal! zt") end)
    vim.api.nvim_exec_autocmds("WinScrolled", { pattern = tostring(second) })
    assert.is_true(vim.wait(1000, function()
      local marks = vim.api.nvim_buf_get_extmarks(buf, sp.ns(), 0, -1, {})
      local has_first, has_second = false, false
      for _, mark in ipairs(marks) do
        has_first = has_first or mark[2] == 0
        has_second = has_second or mark[2] > 50
      end
      return has_first and has_second
    end, 10))
    vim.api.nvim_win_close(second, true)
    vim.api.nvim_exec_autocmds("WinClosed", { pattern = tostring(second) })
    assert.is_true(vim.wait(1000, function()
      local marks = vim.api.nvim_buf_get_extmarks(buf, sp.ns(), 0, -1, {})
      return #marks > 0 and marks[#marks][2] <= 30
    end, 10))
  end)
end)
