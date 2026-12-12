-- M4 渲染层（probe / interval）单文件测试。
-- 只 mock 并行实现的探测与求值模块（shader-peek.probe / shader-peek.eval /
-- shader-peek.semantics 的区间函数）与 parse，config 用真实默认值。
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

local function clear_preloaded()
  for _, name in ipairs(MODULES) do
    package.loaded[name] = nil
    package.preload[name] = nil
  end
end

describe("shader-peek M4 probe/interval 渲染", function()
  local mock_items
  local eval_impl
  local probe_impl
  local semantics_impl
  local eval_env_calls

  local function new_buf(lines, ft)
    local buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    vim.api.nvim_set_current_buf(buf)
    if ft then
      vim.bo[buf].filetype = ft
    end
    return buf
  end

  ---替换 mock 实现后必须丢掉已缓存的模块实例：init.setup 会预加载可选模块。
  local function refresh_modules()
    package.loaded["shader-peek.probe"] = nil
    package.loaded["shader-peek.eval"] = nil
    package.loaded["shader-peek.semantics"] = nil
    package.loaded["shader-peek.decor"] = nil
  end

  local function strch(s)
    return vim.fn.strchars(s)
  end

  ---按行收集 eol 文本/高亮组与 virt_lines。
  local function decorations(buf)
    local sp = require("shader-peek")
    local marks = vim.api.nvim_buf_get_extmarks(buf, sp.ns(), 0, -1, { details = true })
    local eol, vlines = {}, {}
    for _, m in ipairs(marks) do
      local row, d = m[2], m[4]
      if d.virt_text_pos == "eol" then
        eol[row] = { text = d.virt_text[1][1], group = d.virt_text[1][2] }
      end
      if d.virt_lines then
        vlines[row] = d.virt_lines
      end
    end
    return eol, vlines
  end

  local function inline_marks(buf)
    local sp = require("shader-peek")
    local marks = vim.api.nvim_buf_get_extmarks(buf, sp.ns(), 0, -1, { details = true })
    local out = {}
    for _, m in ipairs(marks) do
      if m[4].virt_text_pos == "inline" then
        out[#out + 1] = { row = m[2], text = m[4].virt_text[1][1], group = m[4].virt_text[1][2] }
      end
    end
    return out
  end

  local function install_mocks(opts)
    opts = opts or {}
    package.preload["shader-peek.parse"] = function()
      return {
        health = function()
          return true
        end,
        scan = function(_, first_row, last_row)
          local out = {}
          for _, it in ipairs(mock_items) do
            local r1 = it.row + 1
            if (not first_row or r1 >= first_row) and (not last_row or r1 <= last_row) then
              out[#out + 1] = it
            end
          end
          return out
        end,
      }
    end
    package.preload["shader-peek.eval"] = function()
      -- 快照也会在 FileType 时求值，未模拟的声明按未知值处理。
      eval_impl.eval_text = eval_impl.eval_text or function() return { ok = false } end
      return eval_impl
    end
    package.preload["shader-peek.semantics"] = function()
      return semantics_impl
    end
    package.preload["shader-peek.refactor"] = function()
      return {
        count_same_map = function()
          return {}
        end,
      }
    end
    if opts.probe_absent then
      -- 真实环境里 probe.lua 由别的 worker 提供；这里模拟它完全缺席。
      package.preload["shader-peek.probe"] = nil
      package.loaded["shader-peek.probe"] = nil
    else
      package.preload["shader-peek.probe"] = function()
        return probe_impl
      end
    end
  end

  local function default_semantics()
    return {
      interval_for = function(name)
        if name == "uv" or name == "uv0" or name == "texcoord" then
          return { lo = 0, hi = 1 }
        elseif name == "nDotL" then
          return { lo = -1, hi = 1 }
        end
        return nil
      end,
      format_interval = function(lo, hi)
        return ("∈ [%.2f, %.2f]"):format(lo, hi)
      end,
    }
  end

  ---一个含变量的表达式站点：eval 折不出值，meta.node 交给探测使用。
  local function var_item(row, text, vars)
    return {
      kind = "expr",
      row = row,
      col_start = 0,
      col_end = #text,
      value = nil,
      meta = { text = text, node = { fake_node = true }, vars = vars },
    }
  end

  before_each(function()
    mock_items = {}
    eval_env_calls = 0
    eval_impl = {
      eval_node_with_env = function()
        eval_env_calls = eval_env_calls + 1
        return { ok = false }
      end,
    }
    probe_impl = {
      inputs = function()
        return { uv = { 0.5, 0.5, 0, 0 }, nDotL = 0.5 }
      end,
      describe = function()
        return nil
      end,
      assumptions = function()
        return nil
      end,
    }
    semantics_impl = default_semantics()
    clear_preloaded()
    install_mocks()
    require("shader-peek").setup({})
  end)

  after_each(function()
    clear_preloaded()
  end)

  it("probe: eol 文本带假设前缀与 hl 组 ShaderPeekProbe", function()
    local buf = new_buf({ "float3 c = lerp(lambertRGB, rampRGB, saturate(uv) * nDotL);" }, "hlsl")
    mock_items = { var_item(0, "saturate(uv) * nDotL", { "uv", "nDotL" }) }
    probe_impl = {
      inputs = function()
        return { uv = { 0.5, 0.5, 0, 0 }, nDotL = 0.5 }
      end,
      describe = function(names, inputs)
        local parts = {}
        for _, name in ipairs(names) do
          local v = inputs[name]
          if type(v) == "number" then
            parts[#parts + 1] = ("%s=%s"):format(name, tostring(v))
          elseif type(v) == "table" then
            parts[#parts + 1] = ("%s=%s"):format(name, tostring(v[1]))
          end
        end
        if #parts == 0 then
          return nil
        end
        return table.concat(parts, ", ")
      end,
      assumptions = function()
        return { "uv=(0.5,0.5,0,0)", "nDotL=0.5" }
      end,
    }
    eval_impl = {
      eval_node_with_env = function(_, _, env)
        eval_env_calls = eval_env_calls + 1
        assert.is_truthy(env and env.uv and env.nDotL, "probe 输入必须传进 eval_node_with_env")
        return { ok = true, value = 0.3542, is_int = false }
      end,
      eval_interval = function()
        error("probe 成功时不应再走 interval")
      end,
    }
    refresh_modules()

    local sp = require("shader-peek")
    sp.render_now(buf, "full")

    local eol = decorations(buf)
    eq("  [uv=0.5, nDotL=0.5] ≈0.3542", eol[0].text)
    eq("ShaderPeekProbe", eol[0].group)
    eq(1, eval_env_calls)

    -- hl 组在 setup_hl 里注册过，force 重建后仍然有效。
    local hl = vim.api.nvim_get_hl(0, { name = "ShaderPeekProbe" })
    assert.is_truthy(hl.fg ~= nil or hl.bold ~= nil)
    require("shader-peek.decor").setup_hl(true)
    assert.is_truthy(vim.api.nvim_get_hl(0, { name = "ShaderPeekProbe" }).fg ~= nil)
    assert.is_truthy(vim.api.nvim_get_hl(0, { name = "ShaderPeekInterval" }).fg ~= nil)
  end)

  it("interval: probe 无确定值时渲染值域前缀与 ShaderPeekInterval", function()
    local buf = new_buf({ "float3 c = lerp(a, b, saturate(uv.x) * 0.5 + 0.1);" }, "hlsl")
    mock_items = { var_item(0, "saturate(uv.x) * 0.5 + 0.1", { "uv" }) }
    eval_impl = {
      eval_node_with_env = function()
        eval_env_calls = eval_env_calls + 1
        return { ok = false, reason = "unknown identifier" }
      end,
      eval_interval = function()
        return { ok = true, lo = 0.1, hi = 0.6, exact = false }
      end,
    }
    refresh_modules()

    local sp = require("shader-peek")
    sp.render_now(buf, "full")

    local eol = decorations(buf)
    eq("  [uv∈0..1] ∈ [0.10, 0.60]", eol[0].text)
    eq("ShaderPeekInterval", eol[0].group)
  end)

  it("优先级：常量折叠（eval）> probe > interval", function()
    local buf = new_buf({ "float x = 1.0 + 1.0;" }, "hlsl")
    mock_items = {
      -- 同一行既有折叠好的常量，又能被 probe/interval 命中：eval 必须胜出。
      {
        kind = "expr",
        row = 0,
        col_start = 0,
        col_end = 9,
        value = 2.0,
        meta = { text = "1.0 + 1.0", node = { fake_node = true }, vars = { "uv" } },
      },
    }
    probe_impl = {
      inputs = function()
        return { uv = 0.5 }
      end,
      describe = function()
        return "uv=0.5"
      end,
      assumptions = function()
        return { "uv=0.5" }
      end,
    }
    eval_impl = {
      eval_node_with_env = function()
        return { ok = true, value = 0.1234, is_int = false }
      end,
      eval_interval = function()
        return { ok = true, lo = 0.1, hi = 0.9, exact = false }
      end,
    }
    refresh_modules()

    local sp = require("shader-peek")
    sp.render_now(buf, "full")

    local eol = decorations(buf)
    eq("  ≈2", eol[0].text)
    eq("ShaderPeekResult", eol[0].group)
    assert.is_nil(eol[0].text:find("uv=", 1, true))
  end)

  it("优先级：probe 胜过 interval", function()
    local buf = new_buf({ "float v = saturate(uv) * nDotL;" }, "hlsl")
    mock_items = { var_item(0, "saturate(uv) * nDotL", { "uv", "nDotL" }) }
    probe_impl = {
      inputs = function()
        return { uv = { 0.5, 0.5, 0, 0 }, nDotL = 0.5 }
      end,
      describe = function()
        return "uv=0.5, nDotL=0.5"
      end,
      assumptions = function()
        return { "uv=(0.5,0.5,0,0)", "nDotL=0.5" }
      end,
    }
    eval_impl = {
      eval_node_with_env = function()
        return { ok = true, value = 0.3542, is_int = false }
      end,
      eval_interval = function()
        return { ok = true, lo = 0.1, hi = 0.9, exact = false }
      end,
    }
    refresh_modules()

    local sp = require("shader-peek")
    sp.render_now(buf, "full")

    local eol = decorations(buf)
    eq("ShaderPeekProbe", eol[0].group)
    eq("  [uv=0.5, nDotL=0.5] ≈0.3542 ∈ [0.10, 0.90]", eol[0].text)
  end)

  it("两开关全关时与 M3 完全一致，且不再调用探测", function()
    local buf = new_buf({ "float v = saturate(uv) * nDotL;", "float r = 0.5;" }, "hlsl")
    mock_items = {
      var_item(0, "saturate(uv) * nDotL", { "uv", "nDotL" }),
      {
        kind = "property",
        row = 1,
        col_start = 0,
        col_end = 13,
        value = 0.5,
        meta = { property_type = "Float", text = "float r = 0.5" },
      },
    }
    probe_impl = {
      inputs = function()
        error("features.probe=false 时不应调用 probe.inputs")
      end,
      describe = function()
        error("features.probe=false 时不应调用 probe.describe")
      end,
      assumptions = function()
        error("features.probe=false 时不应调用 probe.assumptions")
      end,
    }
    eval_impl = {
      eval_node_with_env = function()
        error("features.probe=false 时不应代入求值")
      end,
      eval_interval = function()
        error("features.interval=false 时不应推导区间")
      end,
    }

    local sp = require("shader-peek")
    sp.setup({ features = { probe = false, interval = false } })
    refresh_modules()
    sp.render_now(buf, "full")

    local eol = decorations(buf)
    -- 含变量的行在 M3 下没有任何 eol；常量行保持原文本。
    assert.is_nil(eol[0])
    eq("  [0, 1] 50%", eol[1].text)
    eq("ShaderPeekHint", eol[1].group)
  end)

  it("展开态追加「假设:」与「值域:」两行", function()
    local buf = new_buf({ "float a = saturate(uv) * nDotL;", "float b = saturate(uv.x) * 0.5 + 0.1;" }, "hlsl")
    mock_items = {
      var_item(0, "saturate(uv) * nDotL", { "uv", "nDotL" }),
      var_item(1, "saturate(uv.x) * 0.5 + 0.1", { "uv" }),
    }
    probe_impl = {
      inputs = function()
        return { uv = { 0.5, 0.5, 0, 0 }, nDotL = 0.5 }
      end,
      describe = function(names)
        for _, name in ipairs(names) do
          if name == "nDotL" then
            return "uv=0.5, nDotL=0.5"
          end
        end
        return nil
      end,
      assumptions = function()
        return { "uv=(0.5,0.5,0,0)", "nDotL=0.5" }
      end,
    }
    eval_impl = {
      eval_node_with_env = function(_, _, env)
        if env and env.nDotL then
          return { ok = true, value = 0.3542, is_int = false }
        end
        return { ok = false }
      end,
      eval_interval = function()
        return { ok = true, lo = 0.1, hi = 0.6, exact = false }
      end,
    }
    refresh_modules()

    local sp = require("shader-peek")
    sp.toggle_expand(buf, 0)
    sp.toggle_expand(buf, 1)

    local _, vlines = decorations(buf)
    local function lines_at(row)
      local out = {}
      for _, vl in ipairs(vlines[row] or {}) do
        local parts = {}
        for _, chunk in ipairs(vl) do
          parts[#parts + 1] = chunk[1]
        end
        out[#out + 1] = table.concat(parts)
      end
      return out
    end

    eq({
      "  假设: uv=(0.5,0.5,0,0), nDotL=0.5",
      "  值域: ∈ [0.10, 0.60]",
    }, lines_at(0))
    eq({ "  值域: ∈ [0.10, 0.60]" }, lines_at(1))
  end)

  it("probe 模块抛错时静默退化，不影响其它装饰", function()
    local buf = new_buf(
      { "float v = saturate(uv) * nDotL;", "float p = 0.5;" },
      "hlsl"
    )
    mock_items = {
      var_item(0, "saturate(uv) * nDotL", { "uv", "nDotL" }),
      {
        kind = "property",
        row = 1,
        col_start = 0,
        col_end = 13,
        value = 0.5,
        meta = { property_type = "Float", text = "float p = 0.5" },
      },
    }
    probe_impl = {
      inputs = function()
        error("boom: inputs")
      end,
      describe = function()
        error("boom: describe")
      end,
      assumptions = function()
        error("boom: assumptions")
      end,
    }
    refresh_modules()

    local sp = require("shader-peek")
    local ok, marks = pcall(sp.render_now, buf, "full")
    assert.is_true(ok, "探测模块抛错不得冒出渲染错误")
    assert.is_true(marks > 0)

    local eol = decorations(buf)
    assert.is_nil(eol[0])
    local inlines = inline_marks(buf)
    eq(1, #inlines)
    eq(2, strch(inlines[1].text))
  end)

  it("probe 模块缺席时也不报错（退化为 M3）", function()
    clear_preloaded()
    install_mocks({ probe_absent = true })
    local sp = require("shader-peek")
    sp.setup({})

    local buf = new_buf({ "float v = saturate(uv) * nDotL;" }, "hlsl")
    mock_items = { var_item(0, "saturate(uv) * nDotL", { "uv", "nDotL" }) }
    local ok = pcall(sp.render_now, buf, "full")
    assert.is_true(ok)
    local eol = decorations(buf)
    assert.is_nil(eol[0])
  end)

  it("bar_width 默认 2：标量条与色块同宽", function()
    local buf = new_buf({ "float p = 0.5;", "float4 c = float4(1.0, 0.0, 0.0, 1.0);" }, "hlsl")
    mock_items = {
      {
        kind = "property",
        row = 0,
        col_start = 0,
        col_end = 13,
        value = 0.5,
        meta = { property_type = "Float", text = "float p = 0.5" },
      },
      {
        kind = "color",
        row = 1,
        col_start = 11,
        col_end = 35,
        value = { 1.0, 0.0, 0.0, 1.0 },
        meta = {},
      },
    }

    local sp = require("shader-peek")
    eq(2, sp.config.bar_width)
    eq(2, sp.config.swatch_width)
    sp.render_now(buf, "full")

    local inlines = inline_marks(buf)
    local by_row = {}
    for _, im in ipairs(inlines) do
      by_row[im.row] = im
    end
    eq(2, strch(by_row[0].text)) -- 标量条
    eq(2, strch(by_row[1].text)) -- 色块
  end)
end)
