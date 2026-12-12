-- M4 真实集成测试：不 mock probe / eval / semantics，仅在 parse 未合并时 stub parse.scan。
local eq = assert.are.same

local MODULES = {
  "shader-peek",
  "shader-peek.decor",
  "shader-peek.probe",
  "shader-peek.parse",
  "shader-peek.eval",
  "shader-peek.semantics",
  "shader-peek.curve",
  "shader-peek.refactor",
  "shader-peek.config",
  "shader-peek.color",
  "shader-peek.step",
  "shader-peek.float",
  "shader-peek.adjust",
  "shader-peek.health",
  "shader-peek.ledger",
  "shader-peek.include",
}

local function reset_modules()
  for _, name in ipairs(MODULES) do
    package.loaded[name] = nil
    package.preload[name] = nil
  end
end

local function fixture_lines(name)
  local this_file = debug.getinfo(1, "S").source:sub(2)
  local root = vim.fn.fnamemodify(this_file, ":p:h:h")
  return vim.fn.readfile(root .. "/tests/fixtures/" .. name)
end

local function find_row(lines, pattern)
  for i, line in ipairs(lines) do
    if line:find(pattern, 1, true) then
      return i - 1
    end
  end
  return nil
end

local function eols_by_row(buf)
  local sp = require("shader-peek")
  local marks = vim.api.nvim_buf_get_extmarks(buf, sp.ns(), 0, -1, { details = true })
  local by_row = {}
  local count_by_row = {}
  for _, m in ipairs(marks) do
    local row, d = m[2], m[4]
    if d.virt_text_pos == "eol" then
      count_by_row[row] = (count_by_row[row] or 0) + 1
      by_row[row] = { text = d.virt_text[1][1], group = d.virt_text[1][2] }
    end
  end
  return by_row, count_by_row, marks
end

describe("shader-peek M4 真实集成（decor + probe + eval + semantics）", function()
  local bufs = {}

  local function open_fixture(name, ft, setup_opts)
    local sp = require("shader-peek")
    sp.setup(setup_opts or {})
    local lines = fixture_lines(name)
    local buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    vim.api.nvim_set_current_buf(buf)
    vim.bo[buf].filetype = ft or "shaderlab"
    bufs[#bufs + 1] = buf
    return buf, lines, sp
  end

  before_each(function()
    reset_modules()
  end)

  after_each(function()
    for _, buf in ipairs(bufs) do
      if vim.api.nvim_buf_is_valid(buf) then
        vim.api.nvim_buf_delete(buf, { force = true })
      end
    end
    bufs = {}
    reset_modules()
  end)

  it("meta.text/meta.vars 经真实 probe+eval 渲染 ≈0.5 且前缀含 _RampBlend=1", function()
    local buf, lines, sp = open_fixture("probe_vars.shader", "shaderlab")
    local target_row = find_row(lines, "_RampBlend * uv.x")
    assert.is_truthy(target_row, "fixture 必须包含 _RampBlend * uv.x")

    local ok_p, parse = pcall(require, "shader-peek.parse")
    assert.is_true(ok_p)

    -- 仅 stub parse.scan 产出契约 7.1 形状的 unresolved item（无 node）。
    local orig_scan = parse.scan
    parse.scan = function()
      return {
        {
          kind = "expr",
          row = target_row,
          col_start = 26,
          col_end = 43,
          end_row = target_row,
          value = nil,
          meta = {
            unresolved = true,
            text = "_RampBlend * uv.x",
            vars = { "_RampBlend", "uv" },
            node_type = "binary_expression",
          },
        },
      }
    end

    sp.render_now(buf, "full")
    parse.scan = orig_scan

    local eols, counts = eols_by_row(buf)
    local entry = eols[target_row]
    assert.is_truthy(entry, "目标行必须产出 probe eol 注解")
    eq(1, counts[target_row])
    eq("ShaderPeekProbe", entry.group)
    assert.is_truthy(entry.text:find("_RampBlend=1", 1, true), "前缀应含 _RampBlend=1，实际: " .. entry.text)
    assert.is_truthy(entry.text:find("uv=0.5", 1, true), "前缀应含 uv=0.5，实际: " .. entry.text)
    assert.is_truthy(entry.text:find("≈0.5", 1, true), "结果应含 ≈0.5，实际: " .. entry.text)
  end)

  it("未参与 probe.inputs 的变量不写进前缀；无任何可解析变量时不产 mark", function()
    local buf, lines, sp = open_fixture("probe_vars.shader", "shaderlab")
    local target_row = find_row(lines, "_RampBlend * uv.x")
    assert.is_truthy(target_row)

    local parse = require("shader-peek.parse")
    local orig_scan = parse.scan

    -- 1) 无任何可解析变量（既无 probe 值也无 interval）→ 不产 mark。
    parse.scan = function()
      return {
        {
          kind = "expr",
          row = target_row,
          col_start = 0,
          col_end = 10,
          end_row = target_row,
          value = nil,
          meta = {
            unresolved = true,
            text = "foo * bar",
            vars = { "foo", "bar" },
            node_type = "binary_expression",
          },
        },
      }
    end
    sp.render_now(buf, "full")
    local _, _, marks_none = eols_by_row(buf)
    eq(0, #marks_none)

    -- 2) 混合已知与未知变量名：未知变量不写进前缀。
    parse.scan = function()
      return {
        {
          kind = "expr",
          row = target_row,
          col_start = 26,
          col_end = 43,
          end_row = target_row,
          value = nil,
          meta = {
            unresolved = true,
            text = "_RampBlend * uv.x",
            vars = { "_RampBlend", "unlistedVar", "uv" },
            node_type = "binary_expression",
          },
        },
      }
    end
    sp.render_now(buf, "full")
    parse.scan = orig_scan

    local eols, counts = eols_by_row(buf)
    local entry = eols[target_row]
    assert.is_truthy(entry)
    eq(1, counts[target_row])
    assert.is_nil(entry.text:find("unlistedVar", 1, true), "未在 probe.inputs 的变量不得写进前缀")
  end)

  it("meta.text 走真实 interval 路径（features.probe=false, interval=true）", function()
    local buf, lines, sp = open_fixture("probe_vars.shader", "shaderlab", {
      features = { probe = false, interval = true },
    })
    local target_row = find_row(lines, "_RampBlend * uv.x")
    assert.is_truthy(target_row)

    local parse = require("shader-peek.parse")
    local orig_scan = parse.scan
    parse.scan = function()
      return {
        {
          kind = "expr",
          row = target_row,
          col_start = 0,
          col_end = 25,
          end_row = target_row,
          value = nil,
          meta = {
            unresolved = true,
            text = "saturate(uv.x) * 0.5 + 0.1",
            vars = { "uv" },
            node_type = "binary_expression",
          },
        },
      }
    end

    sp.render_now(buf, "full")
    parse.scan = orig_scan

    local eols, counts = eols_by_row(buf)
    local entry = eols[target_row]
    assert.is_truthy(entry)
    eq(1, counts[target_row])
    eq("ShaderPeekInterval", entry.group)
    eq("  [uv∈0..1] ∈ [0.1000, 0.6000]", entry.text)
  end)

  it("两开关全关时与基线一致（0 个 M4 mark）", function()
    local buf, lines, sp = open_fixture("probe_vars.shader", "shaderlab", {
      features = { probe = false, interval = false },
    })
    local target_row = find_row(lines, "_RampBlend * uv.x")
    assert.is_truthy(target_row)

    local parse = require("shader-peek.parse")
    local orig_scan = parse.scan
    parse.scan = function()
      return {
        {
          kind = "expr",
          row = target_row,
          col_start = 26,
          col_end = 43,
          end_row = target_row,
          value = nil,
          meta = {
            unresolved = true,
            text = "_RampBlend * uv.x",
            vars = { "_RampBlend", "uv" },
            node_type = "binary_expression",
          },
        },
      }
    end

    sp.render_now(buf, "full")
    parse.scan = orig_scan

    local eols, _, marks = eols_by_row(buf)
    assert.is_nil(eols[target_row])
    eq(0, #marks)
  end)

  it("真实 parse.scan 端到端验收（parse 未合并时 skip 并打印理由）", function()
    local buf, lines = open_fixture("probe_vars.shader", "shaderlab")
    local target_row = find_row(lines, "_RampBlend * uv.x")
    assert.is_truthy(target_row)

    local sp = require("shader-peek")
    local ok_p, parse = pcall(require, "shader-peek.parse")
    assert.is_true(ok_p)

    local items = parse.scan(buf)
    local has_unresolved = false
    for _, it in ipairs(items or {}) do
      if type(it.meta) == "table" and it.meta.unresolved == true then
        has_unresolved = true
        break
      end
    end

    if not has_unresolved then
      print("SKIP: parse.lua 尚未合并 unresolved expr 产出，跳过真实 parse 端到端校验")
      return
    end

    sp.render_now(buf, "full")
    local eols, counts = eols_by_row(buf)
    local entry = eols[target_row]
    assert.is_truthy(entry, "真实 parse 产出 unresolved item 后目标行必须有 eol 注解")
    assert.is_truthy(entry.text:find("_RampBlend=1", 1, true), "前缀应含 _RampBlend=1，实际: " .. entry.text)
    assert.is_truthy(entry.text:find("≈0.5", 1, true), "结果应含 ≈0.5，实际: " .. entry.text)
    for row, cnt in pairs(counts) do
      assert.is_true(cnt <= 1, ("第 %d 行 eol 数量超过 1: %d"):format(row, cnt))
    end
  end)
end)
