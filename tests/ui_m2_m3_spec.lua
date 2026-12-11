local eq = assert.are.same

local function tr(s)
  return vim.api.nvim_replace_termcodes(s, true, false, true)
end

local MODULES = {
  "shader-peek",
  "shader-peek.decor",
  "shader-peek.adjust",
  "shader-peek.float",
  "shader-peek.health",
  "shader-peek.semantics",
  "shader-peek.curve",
  "shader-peek.refactor",
  "shader-peek.ledger",
  "shader-peek.include",
  "shader-peek.config",
  "shader-peek.parse",
  "shader-peek.eval",
  "shader-peek.color",
  "shader-peek.step",
}

local function clear_preloaded()
  for _, name in ipairs(MODULES) do
    package.loaded[name] = nil
    package.preload[name] = nil
  end
end

describe("shader-peek M2+M3 UI", function()
  local mock_items
  local mock_same_map
  local ledger_records
  local ledger_cleared
  local refactor_calls
  local include_calls
  local saved_ambiwidth

  local function new_buf(lines, ft)
    local buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    vim.api.nvim_set_current_buf(buf)
    if ft then
      vim.bo[buf].filetype = ft
    end
    return buf
  end

  local function install_mocks()
    package.preload["shader-peek.config"] = function()
      local defaults = {
        features = {
          swatch = true,
          bar = true,
          eval = true,
          adjust = true,
          float = true,
          curve = true,
          refactor = true,
        },
        filetypes = { "hlsl", "glsl", "shaderlab", "gdshader" },
        color_space = "auto",
        bar_scope = "parameters",
        color_scope = "constructors",
        precision = 4,
        debounce_ms = 120,
        swatch_width = 2,
        bar_width = 8,
        units = {},
        unit_file = ".shader-peek.toml",
        keymaps = {
          enable = true,
          adjust_next = "<C-a>",
          adjust_prev = "<C-x>",
          float_open = "<leader>ss",
          expand_line = "<leader>s<CR>",
          flip_polarity = "<leader>sf",
          next_same = "]s",
          prev_same = "[s",
          goto_def = "<leader>sd",
          lock_comp_prefix = "<leader>s",
        },
        limits = { max_lines = 20000, max_marks = 2000 },
      }
      return {
        defaults = defaults,
        setup = function(opts)
          return vim.tbl_deep_extend("force", vim.deepcopy(defaults), opts or {})
        end,
      }
    end

    package.preload["shader-peek.color"] = function()
      return {
        hl_for = function(hex)
          local name = "ShaderPeekMock_" .. hex:sub(2)
          vim.api.nvim_set_hl(0, name, { bg = hex })
          return name
        end,
        clear_cache = function() end,
      }
    end

    package.preload["shader-peek.step"] = function()
      return {
        step_for = function(text)
          local decimals = text:match("%.(%d+)")
          if decimals and #decimals > 0 then
            return 10 ^ (-#decimals)
          end
          return 1
        end,
        format_like = function(original, value)
          local suffix = original:match("[fFhH]$") or ""
          local decimals = original:match("%.(%d+)")
          local n = decimals and #decimals or 2
          return string.format("%." .. n .. "f", value) .. suffix
        end,
      }
    end

    package.preload["shader-peek.eval"] = function()
      return {
        eval_node = function() return { ok = false } end,
        eval_text = function() return { ok = false } end,
      }
    end

    package.preload["shader-peek.parse"] = function()
      return {
        health = function() return true end,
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

    package.preload["shader-peek.semantics"] = function()
      return {
        vector_info = function(vec)
          local sum = 0
          for _, v in ipairs(vec) do
            sum = sum + v * v
          end
          local len = math.sqrt(sum)
          local norm = math.abs(len - 1) < 1e-3
          return {
            len = len,
            normalized = norm,
            text = norm and ("len %.3f ✓"):format(len) or ("len %.3f ⚠ 未归一化"):format(len),
          }
        end,
        log_bar = function(val, width)
          local abs_v = math.abs(val)
          local lv = abs_v > 0 and math.floor(math.log10(abs_v) + 1e-12) or 0
          return { bar = ("▄"):rep(width), text = ("1e%d"):format(lv), level = lv }
        end,
        range_endpoints = function(min_v, max_v, mid)
          return ("└%s──线性 %s──%s┘"):format(tostring(min_v), tostring(mid), tostring(max_v))
        end,
      }
    end

    package.preload["shader-peek.curve"] = function()
      return {
        braille_plot = function()
          return { "line1_braille", "line2_braille", "line3_braille", "line4_braille" }
        end,
        sparkline = function()
          return "▁▂▃▄▅▆▇█"
        end,
        quantize_band = function(levels)
          return ("▐▌▐▌ %d 级 · 硬边"):format(levels)
        end,
        cosine_palette = function(_, _, _, _, count)
          local res = {}
          for i = 1, count or 60 do
            local t = (i - 1) / ((count or 60) - 1)
            res[i] = { t, 1 - t, 0.5 }
          end
          return res
        end,
      }
    end

    package.preload["shader-peek.ledger"] = function()
      return {
        record = function(bufnr, entry)
          ledger_records[#ledger_records + 1] = { bufnr = bufnr, entry = entry }
        end,
        clear = function(bufnr)
          ledger_cleared[#ledger_cleared + 1] = bufnr
        end,
        open_panel = function(bufnr)
          refactor_calls[#refactor_calls + 1] = { fn = "ledger.open_panel", bufnr = bufnr }
        end,
      }
    end

    package.preload["shader-peek.refactor"] = function()
      return {
        flip_polarity = function(bufnr)
          refactor_calls[#refactor_calls + 1] = { fn = "flip_polarity", bufnr = bufnr }
          return true
        end,
        jump_same = function(bufnr, dir)
          refactor_calls[#refactor_calls + 1] = { fn = "jump_same", bufnr = bufnr, dir = dir }
          return true
        end,
        goto_definition = function(bufnr)
          refactor_calls[#refactor_calls + 1] = { fn = "goto_definition", bufnr = bufnr }
          return true
        end,
        pre_save_diff = function(bufnr)
          refactor_calls[#refactor_calls + 1] = { fn = "pre_save_diff", bufnr = bufnr }
          return {}
        end,
        extract_const = function(bufnr)
          refactor_calls[#refactor_calls + 1] = { fn = "extract_const", bufnr = bufnr }
        end,
        count_same_map = function()
          return mock_same_map or {}
        end,
      }
    end

    package.preload["shader-peek.include"] = function()
      return {
        open_panel = function(bufnr)
          include_calls[#include_calls + 1] = { fn = "include.open_panel", bufnr = bufnr }
        end,
      }
    end
  end

  before_each(function()
    saved_ambiwidth = vim.o.ambiwidth
    mock_items = {}
    ledger_records = {}
    ledger_cleared = {}
    refactor_calls = {}
    include_calls = {}
    clear_preloaded()
    install_mocks()
    require("shader-peek").setup({})
  end)

  after_each(function()
    vim.o.ambiwidth = saved_ambiwidth
    require("shader-peek.float").close()
    clear_preloaded()
  end)

  it("F2: alpha < 1 renders ▀ half-block with #808080 bg and α in eol, falling back under ambiwidth=double", function()
    local buf = new_buf({ "float4 c = float4(1.0, 0.0, 0.0, 0.5);" }, "hlsl")
    mock_items = {
      {
        kind = "color",
        row = 0,
        end_row = 0,
        col_start = 11,
        col_end = 35,
        value = { 1.0, 0.0, 0.0, 0.5 },
        meta = {},
      },
    }
    local sp = require("shader-peek")
    vim.o.ambiwidth = "single"
    sp.render_now(buf, "full")

    local marks = vim.api.nvim_buf_get_extmarks(buf, sp.ns(), 0, -1, { details = true })
    local inline_text, inline_hl, eol_text
    for _, m in ipairs(marks) do
      if m[4].virt_text_pos == "inline" then
        inline_text = m[4].virt_text[1][1]
        inline_hl = m[4].virt_text[1][2]
      elseif m[4].virt_text_pos == "eol" then
        eol_text = m[4].virt_text[1][1]
      end
    end
    eq("▀▀", inline_text)
    assert.is_truthy(inline_hl and inline_hl:match("^ShaderPeekFgBg_"))
    local hl_def = vim.api.nvim_get_hl(0, { name = inline_hl })
    eq(0x808080, hl_def.bg)
    assert.is_truthy(eol_text and eol_text:find("α0.5", 1, true))

    -- ambiwidth = double 回退为空格色块，保留 α0.5
    vim.o.ambiwidth = "double"
    sp.render_now(buf, "full")
    marks = vim.api.nvim_buf_get_extmarks(buf, sp.ns(), 0, -1, { details = true })
    inline_text, eol_text = nil, nil
    for _, m in ipairs(marks) do
      if m[4].virt_text_pos == "inline" then
        inline_text = m[4].virt_text[1][1]
      elseif m[4].virt_text_pos == "eol" then
        eol_text = m[4].virt_text[1][1]
      end
    end
    eq("  ", inline_text)
    assert.is_truthy(eol_text and eol_text:find("α0.5", 1, true))
  end)

  it("F8/F9/F13/F14/F25: keeps at most 1 eol per row in collapsed mode", function()
    local buf = new_buf({
      "float3 n = float3(1.0, 0.0, 0.0);",
      "float3 n2 = float3(0.5, 0.5, 0.5);",
      "float intensity = 100.0;",
    }, "hlsl")
    mock_items = {
      {
        kind = "vector",
        row = 0,
        col_start = 11,
        col_end = 32,
        value = { 1, 0, 0 },
        meta = { vector_len = 1.0, normalized = true, same_count = 3 },
      },
      {
        kind = "vector",
        row = 1,
        col_start = 12,
        col_end = 33,
        value = { 0.5, 0.5, 0.5 },
        meta = { vector_len = 0.866, normalized = false },
      },
      {
        kind = "scalar",
        row = 2,
        col_start = 18,
        col_end = 23,
        value = 100.0,
        meta = { scale = "log", unit_desc = "world: 100m", known_const = "基准光强" },
      },
    }
    local sp = require("shader-peek")
    sp.render_now(buf, "full")
    local marks = vim.api.nvim_buf_get_extmarks(buf, sp.ns(), 0, -1, { details = true })
    local eols_by_row = {}
    for _, m in ipairs(marks) do
      if m[4].virt_text_pos == "eol" then
        eols_by_row[m[2]] = (eols_by_row[m[2]] or 0) + 1
        if m[2] == 0 then
          assert.is_truthy(m[4].virt_text[1][1]:find("len 1.000 ✓", 1, true))
          assert.is_truthy(m[4].virt_text[1][1]:find("×3", 1, true))
        elseif m[2] == 1 then
          local txt = m[4].virt_text[1][1]
          eq("  len 0.866 ⚠ 未归一化", txt)
        elseif m[2] == 2 then
          assert.is_truthy(m[4].virt_text[1][1]:find("1e2", 1, true))
          assert.is_truthy(m[4].virt_text[1][1]:find("world: 100m", 1, true))
          assert.is_truthy(m[4].virt_text[1][1]:find("⟵ 基准光强", 1, true))
        end
      end
    end
    eq(1, eols_by_row[0])
    eq(1, eols_by_row[1])
    eq(1, eols_by_row[2])
  end)

  it("F17/F18/F19/F20/F21/F22: toggle_expand renders virt_lines for curve, cosine palette, and array", function()
    local buf = new_buf({
      "float y = pow(x, 2.2);",
      "float3 pal = cosine_palette(t);",
      "float3 arr[2] = { float3(1,0,0), float3(0,1,0) };",
      "float q = floor(x * 16.0) / 16.0;",
    }, "hlsl")
    mock_items = {
      {
        kind = "curve",
        row = 0,
        col_start = 10,
        col_end = 21,
        value = {},
        meta = { curve_fn = function(x) return x ^ 2.2 end, curve_domain = { min = 0, max = 1 } },
      },
      {
        kind = "palette",
        row = 1,
        col_start = 13,
        col_end = 30,
        value = {},
        meta = { palette_params = { a = { 0.5, 0.5, 0.5 }, b = { 0.5, 0.5, 0.5 }, c = { 1, 1, 1 }, d = { 0, 0.33, 0.67 } } },
      },
      {
        kind = "array",
        row = 2,
        col_start = 16,
        col_end = 48,
        value = {},
        meta = { palette_colors = { { 1, 0, 0 }, { 0, 1, 0 } } },
      },
      {
        kind = "quantize",
        row = 3,
        col_start = 10,
        col_end = 32,
        value = 16,
        meta = { quant_levels = 16 },
      },
    }
    local sp = require("shader-peek")
    assert.is_true(sp.toggle_expand(buf, 0))
    assert.is_true(sp.toggle_expand(buf, 1))
    assert.is_true(sp.toggle_expand(buf, 2))
    assert.is_true(sp.toggle_expand(buf, 3))

    local marks = vim.api.nvim_buf_get_extmarks(buf, sp.ns(), 0, -1, { details = true })
    local vlines_by_row = {}
    for _, m in ipairs(marks) do
      if m[4].virt_lines then
        vlines_by_row[m[2]] = m[4].virt_lines
      end
    end
    -- row 0: 4 braille + 1 sparkline
    eq(5, #vlines_by_row[0])
    eq("  line1_braille", vlines_by_row[0][1][1][1])
    -- row 1: 1 line with leading space + 60 color chunks
    eq(1, #vlines_by_row[1])
    eq(61, #vlines_by_row[1][1])
    -- row 2: color blocks + index line
    eq(2, #vlines_by_row[2])
    assert.is_truthy(vlines_by_row[2][2][1][1]:find("0", 1, true))
    -- row 3: quantize band
    eq(1, #vlines_by_row[3])
    assert.is_truthy(vlines_by_row[3][1][1][1]:find("16 级", 1, true))

    -- 收起第 0 行后不再有 virt_lines
    assert.is_false(sp.toggle_expand(buf, 0))
    marks = vim.api.nvim_buf_get_extmarks(buf, sp.ns(), { 0, 0 }, { 0, -1 }, { details = true })
    for _, m in ipairs(marks) do
      assert.is_nil(m[4].virt_lines)
    end
  end)

  it("F16: structural constant blocks <C-a> and keeps source unchanged", function()
    local buf = new_buf({ "float inv = 1.0 - x;" }, "hlsl")
    mock_items = {
      {
        kind = "scalar",
        row = 0,
        col_start = 12,
        col_end = 15,
        value = 1.0,
        meta = { structural = true, polarity_kind = "one_minus", text = "1.0" },
      },
    }
    require("shader-peek.adjust").bind(buf)
    vim.api.nvim_win_set_cursor(0, { 1, 12 })
    vim.api.nvim_feedkeys(tr("<C-a>"), "mx", false)
    vim.wait(30)
    eq("float inv = 1.0 - x;", vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1])
    eq(0, #ledger_records)
  end)

  it("locks component via <leader>s2, records to ledger, and supports dot repeat", function()
    local buf = new_buf({ "float3 c = float3(1.0, 0.5, 0.2);" }, "hlsl")
    mock_items = {
      {
        kind = "color",
        row = 0,
        col_start = 11,
        col_end = 32,
        value = { 1.0, 0.5, 0.2 },
        meta = {
          text = "float3(1.0, 0.5, 0.2)",
          components = {
            { text = "1.0", row = 0, col_start = 18, col_end = 21 },
            { text = "0.5", row = 0, col_start = 23, col_end = 26 },
            { text = "0.2", row = 0, col_start = 28, col_end = 31 },
          },
        },
      },
    }
    local adjust = require("shader-peek.adjust")
    adjust.bind(buf)
    vim.api.nvim_win_set_cursor(0, { 1, 0 })
    assert.is_true(adjust.lock_component(buf, 2))
    vim.api.nvim_feedkeys(tr("<C-a>"), "mx", false)
    vim.wait(30)
    eq("float3 c = float3(1.0, 0.6, 0.2);", vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1])
    eq(1, #ledger_records)
    eq("0.5", ledger_records[1].entry.old_text)
    eq("0.6", ledger_records[1].entry.new_text)

    -- 更新 mock 文本后重放 `.`
    mock_items[1].meta.components[2].text = "0.6"
    vim.api.nvim_feedkeys(tr("."), "mx", false)
    vim.wait(30)
    eq("float3 c = float3(1.0, 0.7, 0.2);", vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1])
    eq(2, #ledger_records)
  end)

  it("float shows M2/M3 metadata and records nudge to ledger", function()
    local buf = new_buf({ "float3 n = float3(1.0, 0.5, 0.2);" }, "hlsl")
    mock_items = {
      {
        kind = "vector",
        row = 0,
        col_start = 11,
        col_end = 32,
        value = { 1.0, 0.5, 0.2 },
        meta = {
          origin = "n",
          known_const = "测试法线",
          unit_desc = "world: 1m",
          vector_len = 1.136,
          components = {
            { text = "1.0", row = 0, col_start = 18, col_end = 21 },
            { text = "0.5", row = 0, col_start = 23, col_end = 26 },
            { text = "0.2", row = 0, col_start = 28, col_end = 31 },
          },
        },
      },
    }
    vim.api.nvim_win_set_cursor(0, { 1, 18 })
    local float = require("shader-peek.float")
    float.open()
    local flines = vim.api.nvim_buf_get_lines(float._state.buf, 0, -1, false)
    assert.is_truthy(flines[1]:find("⟵ 测试法线", 1, true))
    assert.is_truthy(flines[2]:find("world: 1m", 1, true))
    assert.is_truthy(flines[2]:find("⚠ 未归一化", 1, true))

    vim.api.nvim_feedkeys(tr("l"), "mx", false)
    vim.wait(30)
    eq(1, #ledger_records)
    eq("1.0", ledger_records[1].entry.old_text)
    eq("1.1", ledger_records[1].entry.new_text)
    float.close()
  end)

  it("registers M2/M3 commands, refactor keymaps, health extras, and cleans up on wipeout", function()
    local buf = new_buf({ "float x = 0.5;" }, "hlsl")
    local sp = require("shader-peek")
    sp.attach(buf, true)

    vim.cmd("ShaderPeekDiff")
    vim.cmd("ShaderPeekLedger")
    vim.cmd("ShaderPeekInclude")
    vim.cmd("ShaderPeekExtract")

    eq("pre_save_diff", refactor_calls[1].fn)
    eq("ledger.open_panel", refactor_calls[2].fn)
    eq("extract_const", refactor_calls[3].fn)
    eq("include.open_panel", include_calls[1].fn)

    local map_sf = vim.fn.maparg("<leader>sf", "n", false, true)
    assert.is_truthy(map_sf.callback)
    local map_next = vim.fn.maparg("]s", "n", false, true)
    assert.is_truthy(map_next.callback)

    local summary = table.concat(require("shader-peek.health").summary(buf), "\n")
    assert.is_truthy(summary:find("extras(M2/M3): all loaded", 1, true))

    sp.toggle_expand(buf, 0)
    assert.is_not_nil(sp._expanded[buf])
    vim.api.nvim_buf_delete(buf, { force = true })
    assert.is_nil(sp._expanded[buf])
    eq(buf, ledger_cleared[1])
  end)

  it("P1-1: structural expr skips folded value in eol and shows polarity hint on expand", function()
    local buf = new_buf({ "float inv = 1.0 - x;" }, "hlsl")
    mock_items = {
      {
        kind = "expr",
        row = 0,
        col_start = 12,
        col_end = 15,
        value = 1.0,
        meta = { structural = true, polarity_kind = "one_minus", text = "1.0" },
      },
    }
    local sp = require("shader-peek")
    sp.render_now(buf, "full")
    local marks = vim.api.nvim_buf_get_extmarks(buf, sp.ns(), 0, -1, { details = true })
    for _, m in ipairs(marks) do
      if m[4].virt_text_pos == "eol" then
        assert.is_nil(m[4].virt_text[1][1]:find("≈1", 1, true))
      end
    end

    sp.toggle_expand(buf, 0)
    local exp_marks = vim.api.nvim_buf_get_extmarks(buf, sp.ns(), 0, -1, { details = true })
    local has_hint = false
    for _, m in ipairs(exp_marks) do
      if m[4].virt_lines then
        for _, vl in ipairs(m[4].virt_lines) do
          if vl[1] and vl[1][1]:find("翻转极性", 1, true) then
            has_hint = true
          end
        end
      end
    end
    assert.is_true(has_hint)
  end)

  it("P1-2: decor.render populates meta.same_count from count_same_map for scalar items", function()
    local buf = new_buf({
      "float a = 0.25;",
      "float b = 0.25;",
    }, "hlsl")
    mock_same_map = {
      ["0.25"] = {
        { kind = "scalar", row = 0, col_start = 10, col_end = 14, value = 0.25 },
        { kind = "scalar", row = 1, col_start = 10, col_end = 14, value = 0.25 },
      },
    }
    mock_items = {
      { kind = "scalar", row = 0, col_start = 10, col_end = 14, value = 0.25, meta = { text = "0.25" } },
      { kind = "scalar", row = 1, col_start = 10, col_end = 14, value = 0.25, meta = { text = "0.25" } },
    }
    local sp = require("shader-peek")
    sp.render_now(buf, "full")
    local marks = vim.api.nvim_buf_get_extmarks(buf, sp.ns(), 0, -1, { details = true })
    local eol_count = 0
    for _, m in ipairs(marks) do
      if m[4].virt_text_pos == "eol" then
        eol_count = eol_count + 1
        assert.is_truthy(m[4].virt_text[1][1]:find("×2", 1, true))
      end
    end
    eq(2, eol_count)
    mock_same_map = nil
  end)

  it("P3: disabling feats.curve via ShaderPeekToggle suppresses curve, palette, and quantize", function()
    local buf = new_buf({
      "float y = pow(x, 2.2);",
      "float3 pal = cosine_palette(t);",
      "float q = floor(x * 16.0) / 16.0;",
    }, "hlsl")
    mock_items = {
      {
        kind = "curve",
        row = 0,
        col_start = 10,
        col_end = 21,
        value = {},
        meta = { curve_fn = function(x) return x ^ 2.2 end, curve_domain = { min = 0, max = 1 } },
      },
      {
        kind = "palette",
        row = 1,
        col_start = 13,
        col_end = 30,
        value = {},
        meta = { palette_params = { a = { 0.5, 0.5, 0.5 }, b = { 0.5, 0.5, 0.5 }, c = { 1, 1, 1 }, d = { 0, 0.33, 0.67 } } },
      },
      {
        kind = "quantize",
        row = 2,
        col_start = 10,
        col_end = 32,
        value = 16,
        meta = { quant_levels = 16 },
      },
    }
    local sp = require("shader-peek")
    sp.attach(buf, true)
    sp.toggle_expand(buf, 0)
    sp.toggle_expand(buf, 1)
    sp.toggle_expand(buf, 2)
    vim.cmd("ShaderPeekToggle curve")
    assert.is_false(sp.config.features.curve)
    local marks = vim.api.nvim_buf_get_extmarks(buf, sp.ns(), 0, -1, { details = true })
    eq(0, #marks)
  end)

  it("P1-4: goto_def defaults to <leader>sd and does not bind gd", function()
    local buf = new_buf({ "float x = CONST_A;" }, "hlsl")
    local sp = require("shader-peek")
    eq("<leader>sd", sp.config.keymaps.goto_def)
    sp.attach(buf, true)
    local map_sd = vim.fn.maparg("<leader>sd", "n", false, true)
    assert.is_truthy(map_sd.callback)
    local map_gd = vim.fn.maparg("gd", "n", false, true)
    eq({}, map_gd)
  end)
end)
