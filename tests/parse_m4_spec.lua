local config = require("shader-peek.config")
local parse = require("shader-peek.parse")

local function load_buf(lines, ft)
  local bufnr = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)
  vim.bo[bufnr].filetype = ft
  return bufnr
end

local function unresolved_items(items)
  local out = {}
  for _, it in ipairs(items) do
    if it.meta and it.meta.unresolved then
      table.insert(out, it)
    end
  end
  return out
end

describe("M4 未解析表达式接线", function()
  local saved_features

  before_each(function()
    saved_features = {
      probe = config.values.features.probe,
      interval = config.values.features.interval,
    }
    config.values.features.probe = true
    config.values.features.interval = true
  end)

  after_each(function()
    config.values.features.probe = saved_features.probe
    config.values.features.interval = saved_features.interval
  end)

  it("含运行期变量的表达式产出 1 个 unresolved item", function()
    local bufnr = load_buf({
      "float4 frag() {",
      "  float t = _RampBlend * uv.x;",
      "  return t;",
      "}",
    }, "hlsl")

    local items = parse.scan(bufnr)
    local found = unresolved_items(items)
    assert.equals(1, #found)

    local item = found[1]
    assert.equals("expr", item.kind)
    assert.equals(1, item.row)
    assert.is_true(item.meta.unresolved)
    assert.equals("_RampBlend * uv.x", item.meta.text)
    assert.equals("binary_expression", item.meta.node_type)
    assert.same({ "_RampBlend", "uv" }, item.meta.vars)
    assert.is_nil(item.value)

    vim.api.nvim_buf_delete(bufnr, { force = true })
  end)

  it("常量折叠表达式不产出 unresolved item", function()
    local bufnr = load_buf({
      "float k = 1.0 / 3.0;",
    }, "hlsl")

    local items = parse.scan(bufnr)
    assert.equals(0, #unresolved_items(items))
    local folded = false
    for _, it in ipairs(items) do
      if it.kind == "expr" and type(it.value) == "number" then
        folded = true
      end
    end
    assert.is_true(folded, "1.0 / 3.0 应继续走常量折叠")

    vim.api.nvim_buf_delete(bufnr, { force = true })
  end)

  it("嵌套未解析表达式只产出最外层", function()
    local bufnr = load_buf({
      "float v = a * (b + c);",
    }, "hlsl")

    local items = parse.scan(bufnr)
    local found = unresolved_items(items)
    assert.equals(1, #found)
    assert.equals("a * (b + c)", found[1].meta.text)
    assert.same({ "a", "b", "c" }, found[1].meta.vars)

    vim.api.nvim_buf_delete(bufnr, { force = true })
  end)

  it("probe 与 interval 同时关闭时不产出", function()
    config.values.features.probe = false
    config.values.features.interval = false

    local bufnr = load_buf({
      "float t = _RampBlend * uv.x;",
    }, "hlsl")

    local items = parse.scan(bufnr)
    assert.equals(0, #unresolved_items(items))

    vim.api.nvim_buf_delete(bufnr, { force = true })
  end)

  it("两个开关只要一个为真就产出", function()
    config.values.features.probe = false
    config.values.features.interval = true

    local bufnr = load_buf({
      "float t = _RampBlend * uv.x;",
    }, "hlsl")

    assert.equals(1, #unresolved_items(parse.scan(bufnr)))

    vim.api.nvim_buf_delete(bufnr, { force = true })
  end)

  it("单次 scan 最多产出 200 个 unresolved item", function()
    local lines = {}
    for i = 1, 210 do
      lines[i] = string.format("float v%d = _A + _B;", i)
    end
    local bufnr = load_buf(lines, "hlsl")

    local items = parse.scan(bufnr)
    assert.equals(200, #unresolved_items(items))

    vim.api.nvim_buf_delete(bufnr, { force = true })
  end)

  it("同行已有常量 item 时仍产出未解析表达式", function()
    local bufnr = load_buf({
      "float t = _RampBlend * 0.5 + uv.x;",
    }, "hlsl")

    local found = unresolved_items(parse.scan(bufnr))
    assert.equals(1, #found)
    assert.same({ "_RampBlend", "uv" }, found[1].meta.vars)

    vim.api.nvim_buf_delete(bufnr, { force = true })
  end)

  it("包住 range item 的外层表达式不重复产出", function()
    local bufnr = load_buf({
      "float v = smoothstep(0.2, 0.8, x) + a;",
    }, "hlsl")

    assert.equals(0, #unresolved_items(parse.scan(bufnr)))

    vim.api.nvim_buf_delete(bufnr, { force = true })
  end)

  it("三元表达式也能产出（含字面量时）", function()
    local bufnr = load_buf({
      "float v = a > 0.0 ? b : c;",
    }, "hlsl")

    local found = unresolved_items(parse.scan(bufnr))
    assert.equals(1, #found)
    assert.equals("conditional_expression", found[1].meta.node_type)
    assert.same({ "a", "b", "c" }, found[1].meta.vars)

    vim.api.nvim_buf_delete(bufnr, { force = true })
  end)

  it("自由标识符跳过函数名、swizzle 与内建常量", function()
    local bufnr = load_buf({
      "float w = foo(col.r) + PI;",
    }, "hlsl")

    local items = parse.scan(bufnr)
    local found = unresolved_items(items)
    assert.equals(1, #found)
    assert.equals("foo(col.r) + PI", found[1].meta.text)
    assert.same({ "col" }, found[1].meta.vars)

    vim.api.nvim_buf_delete(bufnr, { force = true })
  end)
end)

describe("M4 feature 白名单", function()
  it("Toggle 白名单包含 probe 与 interval", function()
    local init = require("shader-peek.init")
    assert.is_true(vim.tbl_contains(init.features, "probe"))
    assert.is_true(vim.tbl_contains(init.features, "interval"))
  end)

  it("toggle probe 翻转开关并触发重建", function()
    local init = require("shader-peek.init")
    local saved_setup = init._setup_done
    local saved_cfg = init.config
    local saved_after = init.after_toggle
    local rebuilds = 0

    init._setup_done = true
    init.config = { features = config.values.features }
    init.after_toggle = function()
      rebuilds = rebuilds + 1
    end

    local before = init.config.features.probe
    local now = init.toggle("probe")

    assert.equals(not before, now)
    assert.equals(not before, init.config.features.probe)
    assert.equals(1, rebuilds)

    -- 复原，避免污染后续 spec
    init.toggle("probe")
    init.after_toggle = saved_after
    init.config = saved_cfg
    init._setup_done = saved_setup
  end)
end)
