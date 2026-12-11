-- 装饰层：把 parse 出来的站点变成 extmark 虚拟文本。
-- 位置只用 inline（色块/条）与 eol（结果）：绝不用 overlay，会遮住数字。
-- 色块一律「空格 + guibg」：ambiwidth=double 下 █▀▄ 会变 2 格宽，空格最稳。
local M = {}

local BAR_CHARS = { "▁", "▂", "▃", "▄", "▅", "▆", "▇", "█" }

-- 8 档标量条前景色（深浅主题都能看清）。
local BAR_COLORS = {
  "#5c6bc0",
  "#42a5f5",
  "#26c6da",
  "#66bb6a",
  "#d4e157",
  "#ffca28",
  "#ff7043",
  "#ef5350",
}

local hl_ready = false
local quant_cache = {}

---建/重建全部 ShaderPeek 高亮组。
---@param force boolean|nil true 时忽略已建状态，重建组并清空量化缓存（ColorScheme 后必须走这里）。
function M.setup_hl(force)
  if hl_ready and not force then
    return
  end
  hl_ready = true
  if force then
    -- `:hi clear` 会抹掉所有动态生成的量化组；缓存里的名字指向空组，必须一起清。
    quant_cache = {}
  end
  local set = function(name, val)
    vim.api.nvim_set_hl(0, name, val)
  end
  set("ShaderPeekResult", { fg = "#8fa1b3", italic = true })
  set("ShaderPeekResultInt", { fg = "#e06c75", bold = true })
  set("ShaderPeekHint", { fg = "#5c6370", italic = true })
  set("ShaderPeekRangeMid", { fg = "#c678dd" })
  set("ShaderPeekHdr", { fg = "#e5c07b" })
  for i, color in ipairs(BAR_COLORS) do
    set("ShaderPeekBar" .. i, { fg = color })
  end
  set("ShaderPeekFloatActive", { bold = true, underline = true })
end

---把 hex 量化成 5 bit/通道后缓存一个高亮组名（color.lua 缺席时的兜底）。
---@param hex string "#rrggbb"
---@return string
local function quant_hl(hex)
  local r = tonumber(hex:sub(2, 3), 16) or 0
  local g = tonumber(hex:sub(4, 5), 16) or 0
  local b = tonumber(hex:sub(6, 7), 16) or 0
  local qr, qg, qb = math.floor(r / 8), math.floor(g / 8), math.floor(b / 8)
  local key = ("%d_%d_%d"):format(qr, qg, qb)
  local name = quant_cache[key]
  if not name then
    name = "ShaderPeekQ" .. key
    vim.api.nvim_set_hl(0, name, { bg = ("#%02x%02x%02x"):format(qr * 8, qg * 8, qb * 8) })
    quant_cache[key] = name
  end
  return name
end

---取一个背景色高亮组名；优先用 core 的 color.hl_for（它自带缓存）。
---@param hex string
---@return string
local function bg_group(hex)
  local sp = require("shader-peek")
  local color = sp.require_opt("shader-peek.color")
  if color and type(color.hl_for) == "function" then
    local ok, group = pcall(color.hl_for, hex)
    if ok and type(group) == "string" then
      return group
    end
  end
  return quant_hl(hex)
end

---@param v number
---@param precision integer
---@return string
local function fmt_num(v, precision)
  if v == math.floor(v) and math.abs(v) < 1e15 then
    local s = ("%.0f"):format(v)
    -- 整数值也保留一个小数位，和浮点常量观感一致。
    return s
  end
  local s = ("%." .. precision .. "f"):format(v)
  s = s:gsub("0+$", "")
  s = s:gsub("%.$", "")
  return s
end

---linear → sRGB 编码，用于「同一个数当线性看是什么色」的展示。
local function linear_to_srgb(c)
  c = math.max(0, c)
  if c <= 0.0031308 then
    return 12.92 * c
  end
  return 1.055 * (c ^ (1 / 2.4)) - 0.055
end

---@param rgb number[]
---@return string
local function rgb_hex(rgb)
  return ("#%02x%02x%02x"):format(
    math.floor(math.min(1, math.max(0, rgb[1])) * 255 + 0.5),
    math.floor(math.min(1, math.max(0, rgb[2])) * 255 + 0.5),
    math.floor(math.min(1, math.max(0, rgb[3])) * 255 + 0.5)
  )
end

---按颜色数组取 rgb：只接受长度 ≥3 的全数值数组，其余返回 nil。
---@param value any
---@return number[]|nil
local function color_rgb(value)
  if type(value) ~= "table" then
    return nil
  end
  local n = #value
  if n < 3 then
    return nil
  end
  local rgb = {}
  for i = 1, n do
    if type(value[i]) ~= "number" then
      return nil
    end
    rgb[i] = value[i]
  end
  return rgb
end

---色块：space * width + 背景色。
---对超 1 的 HDR 值先做 Reinhard 压缩，并在非 srgb 模式下应用 linear_to_srgb，
---使终端画出的色块与真实颜色一致，而不是直接截断亮度或跳过色彩空间转换。
---@param rgb number[] 0..1 或 HDR
---@param width integer
---@param color_space string|nil "auto" | "linear" | "srgb"
---@return table chunks
local function swatch_chunks(rgb, width, color_space)
  local r = math.max(0, rgb[1] or 0)
  local g = math.max(0, rgb[2] or 0)
  local b = math.max(0, rgb[3] or 0)
  if math.max(r, g, b) > 1 then
    r = r / (1 + r)
    g = g / (1 + g)
    b = b / (1 + b)
  end
  if color_space ~= "srgb" then
    r = linear_to_srgb(r)
    g = linear_to_srgb(g)
    b = linear_to_srgb(b)
  end
  local hex = rgb_hex({ r, g, b })
  return { { (" "):rep(width), bg_group(hex) } }
end

---@param v number
---@param min number
---@param max number
---@return integer level 1..8
---@return number t 0..1
local function bar_level(v, min, max)
  if max == min then
    return 4, 0.5
  end
  local t = (v - min) / (max - min)
  t = math.max(0, math.min(1, t))
  return math.floor(t * 7 + 0.5) + 1, t
end

---@param item ShaderPeek.Item
---@return number|nil min
---@return number|nil max
local function item_range(item)
  local meta = item.meta or {}
  if type(meta.range) == "table" and type(meta.range.min) == "number" and type(meta.range.max) == "number" then
    return meta.range.min, meta.range.max
  end
  local v = item.value
  if type(v) ~= "number" then
    return nil, nil
  end
  if v >= 0 and v <= 1 then
    return 0, 1
  end
  local hi = 10 ^ math.ceil(math.log(v <= 0 and 1 or v, 10))
  if not hi or hi <= 0 then
    hi = 1
  end
  return 0, hi
end

---@param bufnr integer
---@param row integer
---@param col integer
---@param chunks table
---@param pos "inline"|"eol"
---@param priority integer|nil
local function mark(bufnr, row, col, chunks, pos, priority)
  local sp = require("shader-peek")
  vim.api.nvim_buf_set_extmark(bufnr, sp.ns(), row, col, {
    virt_text = chunks,
    virt_text_pos = pos,
    hl_mode = "replace",
    priority = priority or 10,
    undo_restore = false,
    strict = false,
  })
end

local EOL_PRIORITY = {
  eval = 1,
  range = 2,
  color = 3,
}

---集中裁决单行 eol 候选：数值越小优先级越高，同优先级保留首个候选。
---@param candidates { kind: "eval"|"range"|"color", text: string, group: string }[]
---@return { kind: string, text: string, group: string }|nil
local function select_eol(candidates)
  local best = nil
  local best_rank = math.huge
  for _, cand in ipairs(candidates) do
    local rank = EOL_PRIORITY[cand.kind] or math.huge
    if rank < best_rank then
      best = cand
      best_rank = rank
    end
  end
  return best
end

---@param item ShaderPeek.Item
---@param cfg table
---@return boolean
local function is_color_target(item, cfg)
  local kind = item.kind
  local meta = item.meta or {}
  -- 保留 Unity Color 属性，避免默认模式丢失材质面板色块。
  -- 宏里的颜色数组始终算颜色：否则 default 的 constructors 范围会把它漏给 eval 兜底。
  local is_macro_color = kind == "macro" and color_rgb(item.value) ~= nil
  local is_default = kind == "color"
    or (kind == "property" and meta.property_type == "Color")
    or is_macro_color
  if (cfg.color_scope or "constructors") ~= "all" then
    return is_default
  end
  return is_default
    or (kind == "property" and meta.property_type == "Vector")
    or color_rgb(item.value) ~= nil
end

---@param item ShaderPeek.Item
---@param cfg table
---@return boolean
local function is_bar_target(item, cfg)
  local kind = item.kind
  if (cfg.bar_scope or "parameters") == "all" then
    return kind == "scalar" or kind == "range" or kind == "property" or kind == "array" or kind == "macro"
  end
  return kind == "property" or kind == "macro"
end

---收集单个站点的 inline 装饰与 eol 候选。
---@param item ShaderPeek.Item
---@param cfg table
---@return { col: integer, chunks: table }[] inlines
---@return { kind: "eval"|"range"|"color", text: string, group: string }[] eols
local function collect_item_decor(item, cfg)
  local feats = cfg.features
  local meta = item.meta or {}
  local precision = cfg.precision or 4
  local kind = item.kind
  local inlines = {}
  local eols = {}

  local rgb = color_rgb(item.value)
  if feats.swatch and rgb and is_color_target(item, cfg) then
    local width = math.max(1, cfg.swatch_width or 2)
    inlines[#inlines + 1] = { col = item.col_start, chunks = swatch_chunks(rgb, width, cfg.color_space) }

    -- 行尾：色彩空间双解（F3）+ HDR 标注（F4）
    local hex_lin = rgb_hex(rgb)
    local srgb_rgb = { linear_to_srgb(rgb[1]), linear_to_srgb(rgb[2]), linear_to_srgb(rgb[3]) }
    local hex_srgb = rgb_hex(srgb_rgb)
    local maxc = math.max(rgb[1] or 0, rgb[2] or 0, rgb[3] or 0)
    local text
    if cfg.color_space == "linear" then
      text = "L" .. hex_lin
    elseif cfg.color_space == "srgb" then
      text = "s" .. hex_srgb
    else
      text = "L" .. hex_lin .. " · s" .. hex_srgb
    end
    if maxc > 1 then
      local tm = { rgb[1] / (1 + rgb[1]), rgb[2] / (1 + rgb[2]), rgb[3] / (1 + rgb[3]) }
      text = text .. "  HDR " .. fmt_num(maxc, 2) .. " → " .. rgb_hex(tm)
    end
    eols[#eols + 1] = {
      kind = "color",
      text = text,
      group = maxc > 1 and "ShaderPeekHdr" or "ShaderPeekResult",
    }
  end

  if feats.bar and type(item.value) == "number" and is_bar_target(item, cfg) then
    local min, max = item_range(item)
    if min and max then
      local level, t = bar_level(item.value, min, max)
      local width = math.max(1, cfg.bar_width or 8)
      inlines[#inlines + 1] = {
        col = item.col_start,
        chunks = { { (BAR_CHARS[level]):rep(width), "ShaderPeekBar" .. level } },
      }
      eols[#eols + 1] = {
        kind = "range",
        text = ("[%s, %s] %d%%"):format(fmt_num(min, 2), fmt_num(max, 2), math.floor(t * 100 + 0.5)),
        group = "ShaderPeekHint",
      }
    end
  end

  if feats.eval then
    -- `expr` 是纯表达式，`range` 是 smoothstep/clamp 这类区间调用：
    -- 两者都能折成一个数值。默认 bar_scope 不给 range 挂条，但结果仍要显示，
    -- 否则 smoothstep(0.2, 0.8, 0.5) 在默认配置下什么都看不到。
    if kind == "expr" or kind == "range" then
      if type(item.value) == "number" then
        if meta.is_int then
          eols[#eols + 1] = {
            kind = "eval",
            text = "= " .. fmt_num(item.value, 0) .. " (int 除法)",
            group = "ShaderPeekResultInt",
          }
        else
          eols[#eols + 1] = {
            kind = "eval",
            text = "≈" .. fmt_num(item.value, precision),
            group = "ShaderPeekResult",
          }
        end
      elseif type(item.value) == "table" and #item.value > 0 then
        local nums = {}
        local all_numbers = true
        for _, c in ipairs(item.value) do
          if type(c) ~= "number" then
            all_numbers = false
            break
          end
          nums[#nums + 1] = fmt_num(c, precision)
        end
        if all_numbers then
          eols[#eols + 1] = {
            kind = "eval",
            text = "(" .. table.concat(nums, ", ") .. ")",
            group = "ShaderPeekResult",
          }
        end
      end
    elseif kind == "macro" and item.value ~= nil and type(meta.origin) == "string" then
      -- virt_text 只接受 number/string；表格型 value 交给颜色注解，绝不 tostring 出内存地址。
      local shown = nil
      if type(item.value) == "number" then
        shown = fmt_num(item.value, precision)
      elseif type(item.value) == "string" then
        shown = item.value
      end
      if shown then
        eols[#eols + 1] = {
          kind = "eval",
          text = meta.origin .. " ≈" .. shown,
          group = "ShaderPeekHint",
        }
      end
    end
  end

  return inlines, eols
end

---清空本命名空间的全部装饰。
---@param bufnr integer
function M.clear(bufnr)
  local sp = require("shader-peek")
  if vim.api.nvim_buf_is_valid(bufnr) then
    vim.api.nvim_buf_clear_namespace(bufnr, sp.ns(), 0, -1)
  end
end

local warned_big = {}

---渲染。first/last 是 0-indexed 行号，nil 表示整文件。
---@param bufnr integer
---@param first integer|nil
---@param last integer|nil
---@return integer marks
function M.render(bufnr, first, last)
  local sp = require("shader-peek")
  local cfg = sp.config
  local ns = sp.ns()
  local parse = sp.require_opt("shader-peek.parse")
  if not vim.api.nvim_buf_is_valid(bufnr) or not parse then
    return 0
  end

  if first and last then
    vim.api.nvim_buf_clear_namespace(bufnr, ns, first, last + 1)
  else
    vim.api.nvim_buf_clear_namespace(bufnr, ns, 0, -1)
  end

  local total = vim.api.nvim_buf_line_count(bufnr)
  local max_lines = (cfg.limits and cfg.limits.max_lines) or 20000
  if total > max_lines then
    if not warned_big[bufnr] then
      warned_big[bufnr] = true
      vim.notify(
        ("shader-peek: 文件 %d 行超过 limits.max_lines=%d，装饰已关闭"):format(total, max_lines),
        vim.log.levels.WARN
      )
    end
    return 0
  end

  local ok, items = pcall(parse.scan, bufnr, first and (first + 1) or nil, last and (last + 1) or nil)
  if not ok then
    vim.notify("shader-peek: parse.scan 失败: " .. tostring(items), vim.log.levels.ERROR)
    return 0
  end
  if type(items) ~= "table" then
    return 0
  end

  local max_marks = (cfg.limits and cfg.limits.max_marks) or 2000
  local row_buckets = {}
  local row_order = {}
  for _, item in ipairs(items) do
    local row = item.row
    if not (first and last and (row < first or row > last)) then
      local ok_item, inlines, eols = pcall(collect_item_decor, item, cfg)
      if ok_item and (#(inlines or {}) > 0 or #(eols or {}) > 0) then
        local bucket = row_buckets[row]
        if not bucket then
          bucket = { inlines = {}, eols = {} }
          row_buckets[row] = bucket
          row_order[#row_order + 1] = row
        end
        for _, im in ipairs(inlines) do
          bucket.inlines[#bucket.inlines + 1] = im
        end
        for _, ec in ipairs(eols) do
          bucket.eols[#bucket.eols + 1] = ec
        end
      end
    end
  end

  table.sort(row_order)

  local marks = 0
  for _, row in ipairs(row_order) do
    local bucket = row_buckets[row]
    for _, im in ipairs(bucket.inlines) do
      if marks >= max_marks then
        return marks
      end
      mark(bufnr, row, im.col, im.chunks, "inline", 20)
      marks = marks + 1
    end
    local best_eol = select_eol(bucket.eols)
    if best_eol then
      if marks >= max_marks then
        return marks
      end
      mark(bufnr, row, -1, { { "  " .. best_eol.text, best_eol.group or "ShaderPeekResult" } }, "eol", 5)
      marks = marks + 1
    end
  end
  return marks
end

return M
