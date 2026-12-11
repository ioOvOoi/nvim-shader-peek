local eq = assert.are.same

local function clear_preloaded()
  for _, name in ipairs({
    "shader-peek",
    "shader-peek.decor",
    "shader-peek.adjust",
    "shader-peek.float",
    "shader-peek.health",
    "shader-peek.refactor",
    "shader-peek.config",
    "shader-peek.parse",
    "shader-peek.eval",
    "shader-peek.color",
    "shader-peek.step",
  }) do
    package.loaded[name] = nil
    package.preload[name] = nil
  end
end

local function install_mock_core()
  package.preload["shader-peek.config"] = function()
    local defaults = {
      features = { swatch = true, bar = true, eval = true, adjust = true, float = true, refactor = false },
      filetypes = { "hlsl", "glsl", "shaderlab", "gdshader" },
      color_space = "auto",
      bar_scope = "parameters",
      color_scope = "constructors",
      precision = 4,
      debounce_ms = 120,
      swatch_width = 2,
      bar_width = 8,
      keymaps = { enable = true, adjust_next = "<C-a>", adjust_prev = "<C-x>", float_open = "<leader>ss" },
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
      analyze = function(rgb)
        return { hex_srgb = "#ffffff", hex_linear = "#ffffff", luminance = 1 }
      end,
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
        local v = math.abs(tonumber((text:gsub("[fFhH]$", ""))) or 0)
        if v == 0 then
          return 0.01
        end
        if v < 1 then
          return 0.01
        end
        return 0.1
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
      eval_node = function()
        return { ok = false }
      end,
      eval_text = function()
        return { ok = false }
      end,
    }
  end

  package.preload["shader-peek.parse"] = function()
    return {
      health = function()
        return true
      end,
      scan = function(bufnr, first_row, last_row)
        local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
        local items = {}
        local r0 = first_row or 1
        local r1 = last_row or #lines
        for row1 = r0, math.min(r1, #lines) do
          local line = lines[row1] or ""
          -- 匹配 float3(r, g, b)
          local s, e, r, g, b = line:find("float3%(([%d%.]+),%s*([%d%.]+),%s*([%d%.]+)%)")
          if s then
            local cs1 = line:find(r, s, true) - 1
            local cs2 = line:find(g, cs1 + #r + 1, true) - 1
            local cs3 = line:find(b, cs2 + #g + 1, true) - 1
            items[#items + 1] = {
              kind = "color",
              row = row1 - 1,
              col_start = s - 1,
              col_end = e,
              value = { tonumber(r), tonumber(g), tonumber(b) },
              meta = {
                width = 3,
                text = line:sub(s, e),
                components = {
                  { text = r, row = row1 - 1, col_start = cs1, col_end = cs1 + #r },
                  { text = g, row = row1 - 1, col_start = cs2, col_end = cs2 + #g },
                  { text = b, row = row1 - 1, col_start = cs3, col_end = cs3 + #b },
                },
              },
            }
          else
            local ns, ne, num = line:find("(%d+%.%d+[fFhH]?)")
            if ns then
              items[#items + 1] = {
                kind = "scalar",
                row = row1 - 1,
                col_start = ns - 1,
                col_end = ne,
                value = tonumber((num:gsub("[fFhH]$", ""))),
                meta = { text = num, is_int = false },
              }
            end
          end
        end
        return items
      end,
    }
  end
end

describe("shader-peek UI", function()
  local tmp_files = {}

  local function new_buf(lines, ft)
    local buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    vim.api.nvim_set_current_buf(buf)
    if ft then
      vim.bo[buf].filetype = ft
    end
    return buf
  end

  before_each(function()
    clear_preloaded()
    install_mock_core()
    require("shader-peek").setup({})
  end)

  after_each(function()
    for _, f in ipairs(tmp_files) do
      pcall(vim.fn.delete, f)
    end
    tmp_files = {}
  end)

  it("registers <C-a> in shader filetype buffer after setup{}", function()
    local buf = new_buf({ "float x = 0.05;" }, "hlsl")
    local map = vim.fn.maparg("<C-a>", "n", false, true)
    assert.is_table(map)
    assert.is_truthy(map.callback or (map.rhs and map.rhs ~= ""))
    eq(buf, vim.api.nvim_get_current_buf())
  end)

  it("does not register <C-a> in non-shader filetype buffer", function()
    new_buf({ "local x = 1" }, "lua")
    local map = vim.fn.maparg("<C-a>", "n", false, true)
    eq({}, map)
  end)

  it("toggles config.features.swatch via :ShaderPeekToggle swatch", function()
    local sp = require("shader-peek")
    eq(true, sp.config.features.swatch)
    vim.cmd("ShaderPeekToggle swatch")
    eq(false, sp.config.features.swatch)
    vim.cmd("ShaderPeekToggle swatch")
    eq(true, sp.config.features.swatch)
  end)

  it("detects .hlsl filetype via ftdetect", function()
    local path = vim.fn.tempname() .. ".hlsl"
    tmp_files[#tmp_files + 1] = path
    vim.fn.writefile({ "float4 col = float4(1, 0, 0, 1);" }, path)
    vim.cmd("edit " .. vim.fn.fnameescape(path))
    eq("hlsl", vim.bo.filetype)
  end)

  it("renders inline swatch and scalar bar extmarks without overlay", function()
    local sp = require("shader-peek")
    local buf = new_buf({ "float3 c = float3(1.0, 0.5, 0.2);" }, "hlsl")
    local n = sp.render_now(buf, "full")
    assert.is_true(n >= 1)
    local marks = vim.api.nvim_buf_get_extmarks(buf, sp.ns(), 0, -1, { details = true })
    assert.is_true(#marks >= 1)
    for _, m in ipairs(marks) do
      assert.are_not.equal("overlay", m[4].virt_text_pos)
    end
  end)

  it("steps float with <C-a>, repeats with '.', and leaves integers to native", function()
    local tr = function(s)
      return vim.api.nvim_replace_termcodes(s, true, false, true)
    end
    local buf = new_buf({ "float x = 0.05;", "int k = 120;" }, "hlsl")
    vim.api.nvim_win_set_cursor(0, { 1, 10 })
    vim.api.nvim_feedkeys(tr("<C-a>"), "mx", false)
    vim.wait(50)
    eq("float x = 0.06;", vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1])

    vim.api.nvim_feedkeys(tr("."), "mx", false)
    vim.wait(50)
    eq("float x = 0.07;", vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1])

    -- 整数交给原生 <C-a>：120 -> 121
    vim.api.nvim_win_set_cursor(0, { 2, 8 })
    vim.api.nvim_feedkeys(tr("<C-a>"), "mx", false)
    vim.wait(50)
    eq("int k = 121;", vim.api.nvim_buf_get_lines(buf, 1, 2, false)[1])
  end)

  it("opens component float with <leader>ss, adjusts with l, and closes with <CR>", function()
    local tr = function(s)
      return vim.api.nvim_replace_termcodes(s, true, false, true)
    end
    local buf = new_buf({ "float3 c = float3(0.50, 0.20, 0.10);" }, "hlsl")
    vim.api.nvim_win_set_cursor(0, { 1, 19 })
    require("shader-peek.float").open()
    assert.is_not_nil(require("shader-peek.float")._state)
    vim.api.nvim_feedkeys(tr("l"), "mx", false)
    vim.wait(50)
    eq("float3 c = float3(0.51, 0.20, 0.10);", vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1])
    vim.api.nvim_feedkeys(tr("<CR>"), "mx", false)
    vim.wait(50)
    assert.is_nil(require("shader-peek.float")._state)
  end)

  it("reports missing core modules clearly when core is absent", function()
    clear_preloaded()
    local sp = require("shader-peek")
    local core_set = {
      ["shader-peek.config"] = true,
      ["shader-peek.parse"] = true,
      ["shader-peek.eval"] = true,
      ["shader-peek.color"] = true,
      ["shader-peek.step"] = true,
    }
    local orig_loaders = package.loaders
    package.loaders = {
      function(name)
        if core_set[name] then
          return "\n\tno module '" .. name .. "' (mocked absent)"
        end
        for _, loader in ipairs(orig_loaders) do
          local res = loader(name)
          if type(res) == "function" then
            return res
          end
        end
      end,
    }
    local messages = {}
    local orig_notify = vim.notify
    vim.notify = function(msg, level)
      messages[#messages + 1] = { msg = msg, level = level }
    end
    local ok, err = pcall(sp.setup, {})
    package.loaders = orig_loaders
    vim.wait(50)
    vim.notify = orig_notify
    assert.is_true(ok, tostring(err))
    eq(5, #sp._missing)
    assert.is_true(#messages >= 1)
    assert.is_truthy(messages[1].msg:find("core 模块缺失", 1, true))
  end)

  it("skips bars for bare scalar literals under default bar_scope='parameters'", function()
    local sp = require("shader-peek")
    package.loaded["shader-peek.parse"] = {
      health = function()
        return true
      end,
      scan = function()
        return {
          {
            kind = "scalar",
            row = 0,
            col_start = 10,
            col_end = 13,
            value = 0.5,
            meta = { text = "0.5", is_int = false },
          },
          {
            kind = "property",
            row = 1,
            col_start = 42,
            col_end = 46,
            value = 0.03,
            meta = { property_type = "Range", range = { min = 0, max = 1 } },
          },
          {
            kind = "macro",
            row = 2,
            col_start = 15,
            col_end = 19,
            value = 0.25,
            meta = { origin = "#define GAIN" },
          },
        }
      end,
    }

    local buf = new_buf({
      "float u = 0.5;",
      '_Outline ("Outline", Range(0, 1)) = 0.03',
      "#define GAIN 0.25",
    }, "shaderlab")
    sp.render_now(buf, "full")
    local marks = vim.api.nvim_buf_get_extmarks(buf, sp.ns(), 0, -1, { details = true })

    local row_counts = { [0] = 0, [1] = 0, [2] = 0 }
    local row2_eol = nil
    for _, m in ipairs(marks) do
      local r = m[2]
      row_counts[r] = (row_counts[r] or 0) + 1
      if r == 2 and m[4].virt_text_pos == "eol" then
        row2_eol = m[4].virt_text[1][1]
      end
    end

    eq(0, row_counts[0])
    eq(2, row_counts[1]) -- property: inline bar + eol range
    eq(2, row_counts[2]) -- macro: inline bar + single eol (eval wins over range)
    assert.is_truthy(row2_eol:find("#define GAIN", 1, true))
  end)

  it("renders the folded result of a range call under the default bar_scope", function()
    local sp = require("shader-peek")
    package.loaded["shader-peek.parse"] = {
      health = function()
        return true
      end,
      scan = function()
        return {
          {
            kind = "range",
            row = 0,
            col_start = 20,
            col_end = 44,
            value = 0.5,
            meta = { text = "smoothstep(0.2, 0.8, 0.5)" },
          },
        }
      end,
    }

    local buf = new_buf({ "float r = smoothstep(0.2, 0.8, 0.5);" }, "hlsl")
    sp.render_now(buf, "full")
    local marks = vim.api.nvim_buf_get_extmarks(buf, sp.ns(), 0, -1, { details = true })

    eq(1, #marks)
    eq("eol", marks[1][4].virt_text_pos)
    assert.is_truthy(marks[1][4].virt_text[1][1]:find("0.5", 1, true))
  end)

  it("renders bars for bare scalar literals when bar_scope='all'", function()
    local sp = require("shader-peek")
    sp.setup({ bar_scope = "all" })
    local buf = new_buf({ "float u = 0.5;" }, "hlsl")
    local n = sp.render_now(buf, "full")
    eq(2, n)
    local marks = vim.api.nvim_buf_get_extmarks(buf, sp.ns(), 0, -1, { details = true })
    eq(2, #marks)
    eq("inline", marks[1][4].virt_text_pos)
    eq("eol", marks[2][4].virt_text_pos)
    assert.is_truthy(marks[2][4].virt_text[1][1]:find("50%", 1, true))
  end)

  it("allows at most one eol extmark per line by priority (eval > range > color)", function()
    local sp = require("shader-peek")
    sp.setup({ bar_scope = "all" })
    package.loaded["shader-peek.parse"] = {
      health = function()
        return true
      end,
      scan = function()
        return {
          -- Row 0: color + range -> inline swatch & bar preserved, range wins eol
          {
            kind = "color",
            row = 0,
            col_start = 0,
            col_end = 15,
            value = { 1, 0, 0, 1 },
            meta = { width = 4 },
          },
          {
            kind = "scalar",
            row = 0,
            col_start = 20,
            col_end = 23,
            value = 0.5,
            meta = { is_int = false },
          },
          -- Row 1: color + range + eval (eval comes last) -> eval wins eol
          {
            kind = "color",
            row = 1,
            col_start = 0,
            col_end = 15,
            value = { 0, 1, 0, 1 },
            meta = { width = 4 },
          },
          {
            kind = "scalar",
            row = 1,
            col_start = 20,
            col_end = 23,
            value = 0.5,
            meta = { is_int = false },
          },
          {
            kind = "expr",
            row = 1,
            col_start = 30,
            col_end = 39,
            value = 0.25,
            meta = { is_int = false },
          },
          -- Row 2: two same-priority range candidates -> first one wins eol
          {
            kind = "scalar",
            row = 2,
            col_start = 10,
            col_end = 13,
            value = 1.0,
            meta = { is_int = false },
          },
          {
            kind = "scalar",
            row = 2,
            col_start = 20,
            col_end = 23,
            value = 0.5,
            meta = { is_int = false },
          },
        }
      end,
    }

    local buf = new_buf({
      "float4(1,0,0,1); 0.5;",
      "float4(0,1,0,1); 0.5; 0.5 * 0.5;",
      "float r = 1.0 + 0.5;",
    }, "hlsl")
    sp.render_now(buf, "full")
    local marks = vim.api.nvim_buf_get_extmarks(buf, sp.ns(), 0, -1, { details = true })

    local inlines_by_row = { [0] = 0, [1] = 0, [2] = 0 }
    local eols_by_row = { [0] = {}, [1] = {}, [2] = {} }
    for _, m in ipairs(marks) do
      local r = m[2]
      if m[4].virt_text_pos == "inline" then
        inlines_by_row[r] = inlines_by_row[r] + 1
      elseif m[4].virt_text_pos == "eol" then
        table.insert(eols_by_row[r], m[4].virt_text[1][1])
      end
    end

    eq(2, inlines_by_row[0])
    eq(1, #eols_by_row[0])
    assert.is_truthy(eols_by_row[0][1]:find("[0, 1] 50%", 1, true))

    eq(2, inlines_by_row[1])
    eq(1, #eols_by_row[1])
    assert.is_truthy(eols_by_row[1][1]:find("≈0.25", 1, true))

    eq(2, inlines_by_row[2])
    eq(1, #eols_by_row[2])
    assert.is_truthy(eols_by_row[2][1]:find("100%", 1, true))
  end)

  -- 缺陷 2：`#define TINT float3(...)` 的 value 是表格，旧的兜底会 tostring 出 `table: 0x...`。
  it("renders macro color arrays as swatch + hex, never as tostring(table)", function()
    local sp = require("shader-peek")
    package.loaded["shader-peek.parse"] = {
      health = function()
        return true
      end,
      scan = function()
        return {
          {
            kind = "macro",
            row = 0,
            col_start = 14,
            col_end = 35,
            value = { 1, 0.5, 0.2, 1.0 },
            -- 故意不设 meta.is_color：长度 ≥3 的全数值数组本身就应当按颜色处理。
            meta = { origin = "#define TINT", width = 4 },
          },
        }
      end,
    }

    local buf = new_buf({ "#define TINT float3(1, 0.5, 0.2)" }, "hlsl")
    sp.render_now(buf, "full")
    local marks = vim.api.nvim_buf_get_extmarks(buf, sp.ns(), 0, -1, { details = true })

    local has_swatch = false
    local eol_text = nil
    for _, m in ipairs(marks) do
      local d = m[4]
      if d.virt_text_pos == "inline" then
        local chunk = d.virt_text[1]
        assert.is_truthy(chunk[2], "inline chunk 必须有高亮组")
        assert.is_truthy(chunk[2]:match("^ShaderPeek"), "inline 色块必须用 ShaderPeek* 高亮组")
        has_swatch = true
      elseif d.virt_text_pos == "eol" then
        eol_text = d.virt_text[1][1]
      end
    end

    assert.is_true(has_swatch, "宏里的颜色必须渲染出色块")
    assert.is_truthy(eol_text, "宏颜色必须在行尾给出注解")
    assert.is_nil(eol_text:find("table:", 1, true), "行尾绝不能出现 table: 0x... 地址")
    assert.is_truthy(eol_text:find("#define TINT", 1, true) or eol_text:find("L#", 1, true))
    assert.is_truthy(eol_text:find("L#", 1, true), "行尾必须给出 hex")
  end)

  -- 缺陷 1：三次 `l` 后 `q` 取消，源 buffer 必须与打开前逐字节一致。
  it("cancels a float session back to the exact pre-open buffer after 3 nudges", function()
    local tr = function(s)
      return vim.api.nvim_replace_termcodes(s, true, false, true)
    end
    local buf = new_buf({ "float3 c = float3(0.50, 0.20, 0.10);" }, "hlsl")
    local before = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    vim.api.nvim_win_set_cursor(0, { 1, 19 })

    local float = require("shader-peek.float")
    float.open()
    assert.is_not_nil(float._state)
    for _ = 1, 3 do
      vim.api.nvim_feedkeys(tr("l"), "mx", false)
      vim.wait(50)
    end
    eq({ "float3 c = float3(0.53, 0.20, 0.10);" }, vim.api.nvim_buf_get_lines(buf, 0, -1, false))

    vim.api.nvim_feedkeys(tr("q"), "mx", false)
    vim.wait(50)
    assert.is_nil(float._state)
    eq(before, vim.api.nvim_buf_get_lines(buf, 0, -1, false))
  end)

  -- 缺陷 1：三次 `l` 后 `<CR>` 提交，一次 `u` 必须回到打开前的值。
  it("undoes a committed float session with a single u after <CR>", function()
    local tr = function(s)
      return vim.api.nvim_replace_termcodes(s, true, false, true)
    end
    local buf = new_buf({ "float3 c = float3(0.50, 0.20, 0.10);" }, "hlsl")
    local before = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    vim.api.nvim_win_set_cursor(0, { 1, 19 })

    local float = require("shader-peek.float")
    float.open()
    for _ = 1, 3 do
      vim.api.nvim_feedkeys(tr("l"), "mx", false)
      vim.wait(50)
    end
    eq({ "float3 c = float3(0.53, 0.20, 0.10);" }, vim.api.nvim_buf_get_lines(buf, 0, -1, false))

    vim.api.nvim_feedkeys(tr("<CR>"), "mx", false)
    vim.wait(50)
    assert.is_nil(float._state)
    eq(buf, vim.api.nvim_get_current_buf())

    vim.api.nvim_feedkeys(tr("u"), "mx", false)
    vim.wait(50)
    eq(before, vim.api.nvim_buf_get_lines(buf, 0, -1, false))
  end)

  -- 缺陷 3：`:colorscheme` / `hi clear` 后 ShaderPeek* 高亮组必须重建。
  it("rebuilds ShaderPeek highlight groups after :colorscheme", function()
    vim.cmd("hi clear")
    eq({}, vim.api.nvim_get_hl(0, { name = "ShaderPeekResult", link = false }))

    vim.cmd("doautocmd ColorScheme")
    vim.wait(50)

    local hl = vim.api.nvim_get_hl(0, { name = "ShaderPeekResult", link = false })
    assert.is_truthy(hl.fg or hl.bg, "ShaderPeekResult 必须重新有 fg 或 bg")
  end)

  it("applies Reinhard tonemapping and linear_to_srgb to swatch_chunks", function()
    local sp = require("shader-peek")
    package.loaded["shader-peek.parse"] = {
      health = function()
        return true
      end,
      scan = function()
        return {
          {
            kind = "color",
            row = 0,
            col_start = 11,
            col_end = 31,
            value = { 4.0, 2.0, 0.0, 1.0 },
            meta = { width = 4 },
          },
          {
            kind = "color",
            row = 1,
            col_start = 11,
            col_end = 31,
            value = { 1.0, 0.5, 0.2, 1.0 },
            meta = { width = 4 },
          },
        }
      end,
    }

    local buf = new_buf({
      "float4 h = float4(4.0, 2.0, 0.0, 1.0);",
      "float4 c = float4(1.0, 0.5, 0.2, 1.0);",
    }, "hlsl")

    -- auto/linear 模式：HDR 走 Reinhard + linear_to_srgb；普通色走 linear_to_srgb
    sp.setup({ color_space = "auto" })
    sp.render_now(buf, "full")
    local marks = vim.api.nvim_buf_get_extmarks(buf, sp.ns(), 0, -1, { details = true })
    local inline_groups = {}
    for _, m in ipairs(marks) do
      if m[4].virt_text_pos == "inline" then
        inline_groups[m[2]] = m[4].virt_text[1][2]
      end
    end
    assert.are_not.equal("ShaderPeekMock_ffff00", inline_groups[0])
    eq("ShaderPeekMock_ffbc7c", inline_groups[1])

    -- srgb 模式：跳过 linear_to_srgb，保留原样 sRGB 通道
    sp.setup({ color_space = "srgb" })
    sp.render_now(buf, "full")
    local marks_srgb = vim.api.nvim_buf_get_extmarks(buf, sp.ns(), 0, -1, { details = true })
    local inline_srgb = {}
    for _, m in ipairs(marks_srgb) do
      if m[4].virt_text_pos == "inline" then
        inline_srgb[m[2]] = m[4].virt_text[1][2]
      end
    end
    eq("ShaderPeekMock_ccaa00", inline_srgb[0])
    eq("ShaderPeekMock_ff8033", inline_srgb[1])
  end)
end)
