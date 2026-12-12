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
local fg_bg_cache = {}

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
    fg_bg_cache = {}
  end
  local set = function(name, val)
    vim.api.nvim_set_hl(0, name, val)
  end
  set("ShaderPeekResult", { fg = "#8fa1b3", italic = true })
  set("ShaderPeekResultInt", { fg = "#e06c75", bold = true })
  set("ShaderPeekHint", { fg = "#5c6370", italic = true })
  set("ShaderPeekRangeMid", { fg = "#c678dd" })
  set("ShaderPeekHdr", { fg = "#e5c07b" })
  set("ShaderPeekWarn", { fg = "#e5c07b", bold = true })
  set("ShaderPeekCurve", { fg = "#61afef" })
  set("ShaderPeekDetail", { fg = "#98c379", italic = true })
  -- M4：代入虚拟输入后的近似值（必须能一眼看出是假设值）与值域区间。
  set("ShaderPeekProbe", { fg = "#56b6c2", bold = true })
  set("ShaderPeekInterval", { fg = "#7f9cc0", italic = true })
  for i, color in ipairs(BAR_COLORS) do
    set("ShaderPeekBar" .. i, { fg = color })
  end
  set("ShaderPeekFloatActive", { bold = true, underline = true })
end

---把 fg + bg hex 量化成 5 bit/通道后缓存一个高亮组名（用于 F2 半格块 ▀）。
---@param fg_hex string "#rrggbb"
---@param bg_hex string "#rrggbb"
---@return string
local function fg_bg_group(fg_hex, bg_hex)
  local r = tonumber(fg_hex:sub(2, 3), 16) or 0
  local g = tonumber(fg_hex:sub(4, 5), 16) or 0
  local b = tonumber(fg_hex:sub(6, 7), 16) or 0
  local qr, qg, qb = math.floor(r / 8), math.floor(g / 8), math.floor(b / 8)
  local key = ("%d_%d_%d_%s"):format(qr, qg, qb, bg_hex:sub(2))
  local name = fg_bg_cache[key]
  if not name then
    name = "ShaderPeekFgBg_" .. key
    vim.api.nvim_set_hl(0, name, {
      fg = ("#%02x%02x%02x"):format(qr * 8, qg * 8, qb * 8),
      bg = bg_hex,
    })
    fg_bg_cache[key] = name
  end
  return name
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

---计算压缩编码后的 hex（Reinhard HDR 压缩 + 非 srgb 下 linear_to_srgb）。
---@param rgb number[]
---@param color_space string|nil "auto" | "linear" | "srgb"
---@return string hex
local function encoded_hex(rgb, color_space)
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
  return rgb_hex({ r, g, b })
end

---色块：space * width + 背景色。
---对超 1 的 HDR 值先做 Reinhard 压缩，并在非 srgb 模式下应用 linear_to_srgb，
---使终端画出的色块与真实颜色一致，而不是直接截断亮度或跳过色彩空间转换。
---@param rgb number[] 0..1 或 HDR
---@param width integer
---@param color_space string|nil "auto" | "linear" | "srgb"
---@return table chunks
local function swatch_chunks(rgb, width, color_space)
  local hex = encoded_hex(rgb, color_space)
  return { { (" "):rep(width), bg_group(hex) } }
end

---F2 RGBA 双色块：alpha < 1 且非 ambiwidth=double 时用 ▀（fg=rgb, bg=#808080）。
---@param rgb number[]
---@param width integer
---@param color_space string|nil
---@return table chunks
local function rgba_swatch_chunks(rgb, width, color_space)
  local alpha = rgb[4]
  if type(alpha) == "number" and alpha < 1 and vim.o.ambiwidth ~= "double" then
    local hex = encoded_hex(rgb, color_space)
    return { { ("▀"):rep(width), fg_bg_group(hex, "#808080") } }
  end
  return swatch_chunks(rgb, width, color_space)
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

-- eol 优先级：eval（纯常量折叠）> probe > interval > range > color > 其它。
-- 每行只保留排名最高的一个候选，同排名保留先入者的文本。
local EOL_PRIORITY = {
  eval = 1,
  probe = 2,
  interval = 3,
  range = 4,
  color = 5,
  vector = 6,
  freq = 6,
  quantize = 6,
  array = 6,
  scalar = 7,
}

---集中裁决单行 eol 候选：数值越小优先级越高，同优先级保留首个候选。
---@param candidates { kind: string, text: string, group: string }[]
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

-- M4 探测不代入的内建常量名（与 parse 的自由变量判定保持一致）。
local M4_BUILTIN_CONSTS = {
  PI = true,
  TAU = true,
  TWO_PI = true,
  HALF_PI = true,
  INV_PI = true,
  E = true,
  UNITY_PI = true,
  UNITY_TWO_PI = true,
  UNITY_HALF_PI = true,
  UNITY_INV_PI = true,
}

---从表达式节点收集自由变量名：跳过函数名、字段（swizzle）名、env 内符号与内建常量。
---@param node TSNode|nil
---@param bufnr integer
---@param env table|nil
---@return string[] names
local function expr_var_names(node, bufnr, env)
  local names = {}
  local seen = {}
  local function add(txt)
    if type(txt) ~= "string" or txt == "" then
      return
    end
    if M4_BUILTIN_CONSTS[txt] or seen[txt] or (env and env[txt] ~= nil) then
      return
    end
    seen[txt] = true
    names[#names + 1] = txt
  end
  local function walk(n)
    local t = n:type()
    if t == "call_expression" then
      -- 函数名不是变量，只看实参。
      local args = n:field("arguments")[1]
      if args then
        for child in args:iter_children() do
          if child:named() then
            walk(child)
          end
        end
      end
      return
    elseif t == "field_expression" then
      -- 只走左侧；右侧 swizzle 字段名（.xy / .rgb）不是变量。
      local arg = n:field("argument")[1]
      if arg then
        walk(arg)
      end
      return
    elseif t == "identifier" then
      add(vim.treesitter.get_node_text(n, bufnr))
      return
    end
    for child in n:iter_children() do
      if child:named() then
        walk(child)
      end
    end
  end
  walk(node)
  return names
end

---@param v any
---@param precision integer
---@return string|nil
local function fmt_probe_value(v, precision)
  if type(v) == "number" then
    return fmt_num(v, precision)
  end
  if type(v) == "table" and #v > 0 then
    local parts = {}
    for _, c in ipairs(v) do
      if type(c) ~= "number" then
        return nil
      end
      parts[#parts + 1] = fmt_num(c, precision)
    end
    return "(" .. table.concat(parts, ", ") .. ")"
  end
  return nil
end

---@param names string[]
---@param semantics table|nil
---@return string 形如 "[uv∈0..1]"；没有可判定值域时返回 ""
local function interval_prefix(names, semantics)
  if type(semantics) ~= "table" or type(semantics.interval_for) ~= "function" then
    return ""
  end
  local parts = {}
  for _, name in ipairs(names) do
    local ok, iv = pcall(semantics.interval_for, name)
    if ok and type(iv) == "table" and type(iv.lo) == "number" and type(iv.hi) == "number" then
      parts[#parts + 1] = ("%s∈%s..%s"):format(name, fmt_num(iv.lo, 2), fmt_num(iv.hi, 2))
      if #parts >= 3 then
        break
      end
    end
  end
  if #parts == 0 then
    return ""
  end
  return "[" .. table.concat(parts, ", ") .. "]"
end

---M4：为单个站点推导 probe（代入虚拟输入）与 interval（值域）候选。
---所有对 probe/eval/semantics 的调用都 pcall 包裹：模块缺席或抛错时返回 nil，
---渲染静默退化为 M3 行为。
---@param item ShaderPeek.Item
---@param cfg table
---@param bufnr integer
---@param cached_env table|nil 已在 render 层按 buffer 缓存好的 probe 输入；nil 时回退单次查询
---@return { probe: table|nil, interval: table|nil, assumptions: string|nil, interval_line: string|nil }|nil
local function collect_m4(item, cfg, bufnr, cached_env)
  local feats = cfg.features or {}
  if not feats.probe and not feats.interval then
    return nil
  end
  local kind = item.kind
  if kind ~= "expr" and kind ~= "range" and kind ~= "curve" then
    return nil
  end
  local meta = item.meta or {}
  if meta.structural then
    return nil
  end
  local sp = require("shader-peek")
  local eval_mod = sp.require_opt("shader-peek.eval")
  if type(eval_mod) ~= "table" then
    return nil
  end
  local probe = feats.probe and sp.require_opt("shader-peek.probe") or nil
  local semantics = sp.require_opt("shader-peek.semantics")
  local precision = cfg.precision or 4
  local node = meta.node or item.node

  -- 变量名：优先用 parse 给的 meta.vars，其次从节点自己走一遍。
  local names = {}
  if type(meta.vars) == "table" then
    if vim.islist(meta.vars) then
      for _, v in ipairs(meta.vars) do
        if type(v) == "string" then
          names[#names + 1] = v
        end
      end
    else
      for k, v in pairs(meta.vars) do
        if type(k) == "string" and v ~= nil then
          names[#names + 1] = k
        end
      end
    end
  elseif node then
    local ok_n, derived = pcall(expr_var_names, node, bufnr, nil)
    if ok_n and type(derived) == "table" then
      names = derived
    end
  end

  local env = {}
  if type(cached_env) == "table" then
    env = cached_env
  elseif type(probe) == "table" and type(probe.inputs) == "function" then
    local ok_env, res = pcall(probe.inputs, bufnr)
    if ok_env and type(res) == "table" then
      env = res
    end
  end

  -- 不含变量的表达式没有可探测的东西：常量已经在 eval 里折叠过了。
  if #names == 0 then
    return nil
  end

  local probe_names = {}
  if feats.probe then
    for _, name in ipairs(names) do
      if env[name] ~= nil then
        probe_names[#probe_names + 1] = name
      end
    end
  end

  local has_resolvable = #probe_names > 0
  if not has_resolvable and feats.interval and type(semantics) == "table" and type(semantics.interval_for) == "function" then
    for _, name in ipairs(names) do
      local ok_iv, iv = pcall(semantics.interval_for, name)
      if ok_iv and type(iv) == "table" then
        has_resolvable = true
        break
      end
    end
  end
  if not has_resolvable then
    return nil
  end

  local out = {}

  -- 值域必须只用「名字规则」推导，不能带入探测值：带入会把区间压成一个点，
  -- 例如 uv=0.5 时 `uv.x * 2.0 - 1.0` 会得到 [0,0] 而不是真实的 [-1,1]。
  local function compute_interval()
    if not feats.interval then
      return nil
    end
    if type(semantics) ~= "table" or type(semantics.format_interval) ~= "function" then
      return nil
    end
    local iv
    if node and type(eval_mod.eval_interval) == "function" then
      local ok_i, res = pcall(eval_mod.eval_interval, node, bufnr, {})
      if ok_i and type(res) == "table" and res.ok then
        iv = res
      end
    end
    if
      not iv
      and type(meta.text) == "string"
      and meta.text ~= ""
      and type(eval_mod.eval_text_interval) == "function"
    then
      local ok_i, res = pcall(eval_mod.eval_text_interval, meta.text, {})
      if ok_i and type(res) == "table" and res.ok then
        iv = res
      end
    end
    if type(iv) == "table" and type(iv.lo) == "number" and type(iv.hi) == "number" then
      return iv
    end
    return nil
  end

  if feats.probe and #probe_names > 0 and type(probe) == "table" and type(probe.describe) == "function" then
    local ok_d, desc = pcall(probe.describe, probe_names, env)
    if ok_d and type(desc) == "string" and desc ~= "" then
      local shown
      if node then
        if type(eval_mod.eval_node_with_env) == "function" then
          local ok_e, res = pcall(eval_mod.eval_node_with_env, node, bufnr, env)
          if ok_e and type(res) == "table" and res.ok then
            shown = fmt_probe_value(res.value, precision)
          end
        end
      elseif type(meta.text) == "string" and meta.text ~= "" and type(eval_mod.eval_text) == "function" then
        local ok_e, res = pcall(eval_mod.eval_text, meta.text, env)
        if ok_e and type(res) == "table" and res.ok then
          shown = fmt_probe_value(res.value, precision)
        end
      end
      if shown then
        -- 探测值是单点，值域是区间：两者都拿到时合并成一条，避免第二个 eol。
        local suffix = ""
        local iv = compute_interval()
        if type(iv) == "table" and iv.hi - iv.lo > 1e-6 then
          local ok_f, s = pcall(semantics.format_interval, iv.lo, iv.hi, precision, true)
          if ok_f and type(s) == "string" and s ~= "" then
            suffix = " " .. s
            out.interval_line = s
          end
        end
        out.probe = {
          kind = "probe",
          text = "[" .. desc .. "] ≈" .. shown .. suffix,
          group = "ShaderPeekProbe",
        }
        -- 假设清单只用于展开态；条数超限时 probe.assumptions 自己返回 nil。
        if type(probe.assumptions) == "function" then
          local ok_a, list = pcall(probe.assumptions, probe_names, env)
          if ok_a and type(list) == "table" then
            local parts = {}
            for _, s in ipairs(list) do
              if type(s) == "string" and s ~= "" then
                parts[#parts + 1] = s
              end
            end
            if #parts > 0 then
              out.assumptions = table.concat(parts, ", ")
            end
          end
        end
      end
    end
  end

  -- interval 只在 probe 没有给出确定值时单独渲染为一条 eol。
  if feats.interval
    and out.probe == nil
    and type(semantics) == "table"
    and type(semantics.format_interval) == "function"
  then
    local iv = compute_interval()
    if type(iv) == "table" then
      local ok_f, s = pcall(semantics.format_interval, iv.lo, iv.hi, precision, true)
      if ok_f and type(s) == "string" and s ~= "" then
        local prefix = interval_prefix(names, semantics)
        out.interval = {
          kind = "interval",
          text = prefix ~= "" and (prefix .. " " .. s) or s,
          group = "ShaderPeekInterval",
        }
        out.interval_line = s
      end
    end
  end

  if out.probe == nil and out.interval == nil and out.assumptions == nil then
    return nil
  end
  return out
end

---@param item ShaderPeek.Item
---@param semantics table|nil
---@return string|nil text
---@return boolean|nil normalized
local function format_vector_info(item, semantics)
  local meta = item.meta or {}
  if semantics and type(semantics.vector_info) == "function" and type(item.value) == "table" then
    local ok, info = pcall(semantics.vector_info, item.value)
    if ok and type(info) == "table" and type(info.text) == "string" then
      return info.text, info.normalized
    end
  end
  local len = meta.vector_len
  if type(len) ~= "number" and type(item.value) == "table" then
    local sum = 0
    for _, v in ipairs(item.value) do
      if type(v) == "number" then
        sum = sum + v * v
      end
    end
    len = math.sqrt(sum)
  end
  if type(len) ~= "number" then
    return nil, nil
  end
  local norm = meta.normalized
  if norm == nil then
    norm = math.abs(len - 1) < 1e-3
  end
  local text = norm and ("len %.3f ✓"):format(len) or ("len %.3f ⚠ 未归一化"):format(len)
  return text, norm
end

---@param val number
---@param width integer
---@param semantics table|nil
---@return { bar: string, text: string, level: integer }
local function format_log_bar(val, width, semantics)
  if semantics and type(semantics.log_bar) == "function" then
    local ok, res = pcall(semantics.log_bar, val, width)
    if ok and type(res) == "table" and type(res.bar) == "string" then
      return res
    end
  end
  local abs_v = math.abs(val)
  local log10_v = abs_v > 0 and (math.log10 and math.log10(abs_v) or (math.log(abs_v) / math.log(10))) or 0
  local level = abs_v > 0 and math.floor(log10_v + 1e-12) or 0
  local t = math.max(0, math.min(1, (level + 2) / 6))
  local lv = math.floor(t * 7 + 0.5) + 1
  return {
    bar = (BAR_CHARS[lv]):rep(width),
    text = ("1e%d"):format(level),
    level = level,
  }
end

---@param item ShaderPeek.Item
---@param semantics table|nil
---@return string|nil
local function format_freq_info(item, semantics)
  local meta = item.meta or {}
  local fi = meta.freq_info
  if type(fi) == "table" then
    if type(fi.text) == "string" and fi.text ~= "" then
      return fi.text
    end
    if fi.mode == "time" then
      return ("%.3f Hz"):format(fi.hz or 0)
    elseif fi.mode == "spatial" then
      return ("每 uv %s 周期 · 特征尺寸 %s"):format(
        fmt_num(fi.cycles or 0, 2),
        fmt_num(fi.feature_size or 0, 3)
      )
    end
  end
  if semantics and type(semantics.freq_info) == "function" and type(meta.origin) == "string" then
    local ok, res = pcall(semantics.freq_info, meta.origin, tonumber(item.value) or 1, false)
    if ok and type(res) == "table" and type(res.text) == "string" then
      return res.text
    end
  end
  return nil
end

---@param levels integer
---@param width integer
---@param curve table|nil
---@return string
local function format_quantize(levels, width, curve)
  if curve and type(curve.quantize_band) == "function" then
    local ok, s = pcall(curve.quantize_band, levels, width)
    if ok and type(s) == "string" then
      return s
    end
  end
  local pairs_n = math.min(8, math.max(2, math.floor(levels / 2)))
  return ("▐▌"):rep(pairs_n) .. (" %d 级 · 硬边"):format(levels)
end

---@param fn fun(x: number): number
---@param min_x number
---@param max_x number
---@param steps integer
---@return number[]
local function sample_curve(fn, min_x, max_x, steps)
  local vals = {}
  local span = max_x - min_x
  for i = 0, steps - 1 do
    local t = steps > 1 and (i / (steps - 1)) or 0
    local x = min_x + span * t
    local ok, y = pcall(fn, x)
    vals[#vals + 1] = (ok and type(y) == "number") and y or 0
  end
  return vals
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
---@param bufnr integer
---@param m4 table|nil collect_m4 的结果（M4 probe/interval 候选）
---@return { col: integer, chunks: table }[] inlines
---@return { kind: string, text: string, group: string }[] eols
local function collect_item_decor(item, cfg, bufnr, m4)
  local sp = require("shader-peek")
  local semantics = sp.require_opt("shader-peek.semantics")
  local curve = sp.require_opt("shader-peek.curve")
  local feats = cfg.features
  local meta = item.meta or {}
  local precision = cfg.precision or 4
  local kind = item.kind
  local inlines = {}
  local eols = {}

  local rgb = color_rgb(item.value)
  if feats.swatch and rgb and is_color_target(item, cfg) then
    local width = math.max(1, cfg.swatch_width or 2)
    inlines[#inlines + 1] = { col = item.col_start, chunks = rgba_swatch_chunks(rgb, width, cfg.color_space) }

    -- 行尾：色彩空间双解（F3）+ HDR 标注（F4）+ alpha 标注（F2）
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
    if type(rgb[4]) == "number" and rgb[4] < 1 then
      text = text .. "  α" .. fmt_num(rgb[4], precision)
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

  if feats.bar and type(item.value) == "number" and (is_bar_target(item, cfg) or meta.scale == "log") then
    -- 默认与 swatch_width 同宽（config 默认 bar_width = 2）。
    local width = math.max(1, cfg.bar_width or 2)
    if meta.scale == "log" then
      local res = format_log_bar(item.value, width, semantics)
      inlines[#inlines + 1] = {
        col = item.col_start,
        chunks = { { res.bar, "ShaderPeekBar4" } },
      }
      eols[#eols + 1] = {
        kind = "range",
        text = res.text,
        group = "ShaderPeekHint",
      }
    else
      local min, max = item_range(item)
      if min and max then
        local level, t = bar_level(item.value, min, max)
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
  end

  if feats.eval then
    -- `expr` 是纯表达式，`range` 是 smoothstep/clamp 这类区间调用：
    -- 两者都能折成一个数值。默认 bar_scope 不给 range 挂条，但结果仍要显示，
    -- 否则 smoothstep(0.2, 0.8, 0.5) 在默认配置下什么都看不到。
    if (kind == "expr" or kind == "range") and not meta.structural then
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

  -- M4：probe（代入虚拟输入）> interval（值域）。优先级由 select_eol 统一裁决，
  -- 这里只负责挂候选：常量折叠（eval）仍排第一位。
  if m4 then
    if m4.probe then
      eols[#eols + 1] = m4.probe
    end
    if m4.interval then
      eols[#eols + 1] = m4.interval
    end
  end

  -- F8 向量模
  if kind == "vector" or type(meta.vector_len) == "number" then
    local vtext, norm = format_vector_info(item, semantics)
    if vtext then
      eols[#eols + 1] = {
        kind = "vector",
        text = vtext,
        group = norm and "ShaderPeekResult" or "ShaderPeekWarn",
      }
    end
  end

  -- F23 频率换算
  if kind == "freq" or type(meta.freq_info) == "table" then
    local ftext = format_freq_info(item, semantics)
    if ftext then
      eols[#eols + 1] = {
        kind = "freq",
        text = ftext,
        group = "ShaderPeekHint",
      }
    end
  end

  -- F20 量化阶梯带
  if (kind == "quantize" or type(meta.quant_levels) == "number") and feats.curve then
    local levels = meta.quant_levels or tonumber(item.value) or 8
    eols[#eols + 1] = {
      kind = "quantize",
      text = format_quantize(levels, 16, curve),
      group = "ShaderPeekCurve",
    }
  end

  -- F21 / F22 调色板与颜色数组
  if kind == "palette" or kind == "array" then
    if type(meta.palette_colors) == "table" and #meta.palette_colors > 0 then
      if meta.palette_params or #meta.palette_colors > 12 then
        if feats.curve then
          eols[#eols + 1] = {
            kind = "array",
            text = ("cosine palette (%d 色)"):format(#meta.palette_colors),
            group = "ShaderPeekCurve",
          }
        end
      else
        if feats.swatch then
          local chunks = {}
          for _, c in ipairs(meta.palette_colors) do
            if type(c) == "table" and #c >= 3 then
              if #chunks > 0 then
                chunks[#chunks + 1] = { " ", "Normal" }
              end
              chunks[#chunks + 1] = { "  ", bg_group(encoded_hex(c, cfg.color_space)) }
            end
          end
          if #chunks > 0 then
            inlines[#inlines + 1] = { col = item.col_start, chunks = chunks }
          end
        end
        eols[#eols + 1] = {
          kind = "array",
          text = ("%d 色"):format(#meta.palette_colors),
          group = "ShaderPeekHint",
        }
      end
    elseif meta.palette_params and feats.curve then
      eols[#eols + 1] = {
        kind = "array",
        text = "cosine palette",
        group = "ShaderPeekCurve",
      }
    end
  end

  -- F18 / F19 传递曲线单行 sparkline 预览
  if (kind == "curve" or type(meta.curve_fn) == "function") and feats.curve then
    if type(meta.curve_fn) == "function" and curve and type(curve.sparkline) == "function" then
      local dom = meta.curve_domain or { min = 0, max = 1 }
      local vals = sample_curve(meta.curve_fn, dom.min or 0, dom.max or 1, 16)
      local ok_s, spark = pcall(curve.sparkline, vals, 16)
      if ok_s and type(spark) == "string" and spark ~= "" then
        eols[#eols + 1] = {
          kind = "eval",
          text = spark,
          group = "ShaderPeekCurve",
        }
      end
    end
  end

  -- F13 / F14 / F25 语义后缀：合入当前最佳 eol 或作为兜底 scalar eol，保持每行最多 1 个 eol。
  local suffixes = {}
  if type(meta.unit_desc) == "string" and meta.unit_desc ~= "" then
    suffixes[#suffixes + 1] = meta.unit_desc
  end
  if type(meta.known_const) == "string" and meta.known_const ~= "" then
    suffixes[#suffixes + 1] = "⟵ " .. meta.known_const
  end
  if feats.refactor and type(meta.same_count) == "number" and meta.same_count > 1 then
    suffixes[#suffixes + 1] = "×" .. meta.same_count
  end
  if #suffixes > 0 then
    local extra = table.concat(suffixes, " · ")
    if #eols > 0 then
      local top = select_eol(eols)
      if top then
        top.text = top.text .. " · " .. extra
      end
    else
      eols[#eols + 1] = {
        kind = "scalar",
        text = extra,
        group = "ShaderPeekHint",
      }
    end
  end

  return inlines, eols
end

---收集展开态的 virt_lines（F13/F14/F17/F18/F19/F20/F21/F22/F23/F25）。
---@param item ShaderPeek.Item
---@param cfg table
---@return table[] virt_lines
local function collect_expanded_lines(item, cfg, m4)
  local sp = require("shader-peek")
  local semantics = sp.require_opt("shader-peek.semantics")
  local curve = sp.require_opt("shader-peek.curve")
  local feats = cfg.features
  local meta = item.meta or {}
  local kind = item.kind
  local vlines = {}

  -- F18 传递曲线 4 行 braille 点阵 + F19 sparkline
  if feats.curve and (kind == "curve" or type(meta.curve_fn) == "function") and type(meta.curve_fn) == "function" then
    local dom = meta.curve_domain or { min = 0, max = 1 }
    local dmin, dmax = dom.min or 0, dom.max or 1
    if curve and type(curve.braille_plot) == "function" then
      local ok, lines = pcall(curve.braille_plot, meta.curve_fn, dmin, dmax, 48, 4)
      if ok and type(lines) == "table" then
        for _, line in ipairs(lines) do
          vlines[#vlines + 1] = { { "  " .. line, "ShaderPeekCurve" } }
        end
      end
    end
    if curve and type(curve.sparkline) == "function" then
      local vals = sample_curve(meta.curve_fn, dmin, dmax, 16)
      local ok_s, spark = pcall(curve.sparkline, vals, 16)
      if ok_s and type(spark) == "string" and spark ~= "" then
        vlines[#vlines + 1] = { { "  spark: " .. spark, "ShaderPeekCurve" } }
      end
    end
  end

  -- F20 量化阶梯带
  if feats.curve and (kind == "quantize" or type(meta.quant_levels) == "number") then
    local levels = meta.quant_levels or tonumber(item.value) or 8
    vlines[#vlines + 1] = { { "  " .. format_quantize(levels, 16, curve), "ShaderPeekCurve" } }
  end

  -- F21 cosine palette 60 格连续色带
  if feats.curve and (kind == "palette" or type(meta.palette_params) == "table") then
    local colors = nil
    if type(meta.palette_colors) == "table" and #meta.palette_colors >= 20 then
      colors = meta.palette_colors
    elseif type(meta.palette_params) == "table" and curve and type(curve.cosine_palette) == "function" then
      local p = meta.palette_params
      local ok, res = pcall(curve.cosine_palette, p.a, p.b, p.c, p.d, 60)
      if ok and type(res) == "table" then
        colors = res
      end
    end
    if colors and #colors > 0 then
      local chunks = { { "  ", "Normal" } }
      for _, c in ipairs(colors) do
        if type(c) == "table" and #c >= 3 then
          chunks[#chunks + 1] = { " ", bg_group(rgb_hex(c)) }
        end
      end
      vlines[#vlines + 1] = chunks
    end
  end

  -- F22 调色板数组色块序列 + 0 1 2... 索引
  if (kind == "array" or (kind == "palette" and not meta.palette_params))
    and type(meta.palette_colors) == "table"
    and #meta.palette_colors > 0
    and #meta.palette_colors <= 12
  then
    local color_chunks = { { "  ", "Normal" } }
    local idx_parts = { "  " }
    for i, c in ipairs(meta.palette_colors) do
      if type(c) == "table" and #c >= 3 then
        if i > 1 then
          color_chunks[#color_chunks + 1] = { " ", "Normal" }
          idx_parts[#idx_parts + 1] = " "
        end
        color_chunks[#color_chunks + 1] = { "  ", bg_group(encoded_hex(c, cfg.color_space)) }
        idx_parts[#idx_parts + 1] = ("%-2d"):format(i - 1)
      end
    end
    vlines[#vlines + 1] = color_chunks
    vlines[#vlines + 1] = { { table.concat(idx_parts), "ShaderPeekHint" } }
  end

  -- F17 区间端点标注
  if kind == "range" and type(meta.range) == "table" and type(meta.range.min) == "number" and type(meta.range.max) == "number" then
    local ep_text
    if semantics and type(semantics.range_endpoints) == "function" then
      local ok, s = pcall(semantics.range_endpoints, meta.range.min, meta.range.max, tonumber(item.value) or 0.5)
      if ok and type(s) == "string" then
        ep_text = s
      end
    end
    if not ep_text then
      ep_text = ("└%s──线性 %s──%s┘"):format(
        fmt_num(meta.range.min, 2),
        fmt_num(tonumber(item.value) or 0, 2),
        fmt_num(meta.range.max, 2)
      )
    end
    vlines[#vlines + 1] = { { "  " .. ep_text, "ShaderPeekRangeMid" } }
  end

  -- F13 / F14 / F23 / F25 详情
  if type(meta.unit_desc) == "string" and meta.unit_desc ~= "" then
    vlines[#vlines + 1] = { { "  单位: " .. meta.unit_desc, "ShaderPeekDetail" } }
  end
  if type(meta.known_const) == "string" and meta.known_const ~= "" then
    vlines[#vlines + 1] = { { "  身份: " .. meta.known_const, "ShaderPeekDetail" } }
  end
  if type(meta.freq_info) == "table" then
    local ftext = format_freq_info(item, semantics)
    if ftext then
      vlines[#vlines + 1] = { { "  频率: " .. ftext, "ShaderPeekDetail" } }
    end
  end
  if meta.structural == true then
    vlines[#vlines + 1] = { { "  结构/方向常量：用 <leader>sf 翻转极性", "ShaderPeekWarn" } }
  end
  if feats.refactor and type(meta.same_count) == "number" and meta.same_count > 1 then
    vlines[#vlines + 1] = { { ("  同值出现: ×%d"):format(meta.same_count), "ShaderPeekHint" } }
  end

  -- M4 展开态：假设清单与值域，缺内容则跳过该行。
  if type(m4) == "table" then
    if type(m4.assumptions) == "string" and m4.assumptions ~= "" then
      vlines[#vlines + 1] = { { "  假设: " .. m4.assumptions, "ShaderPeekProbe" } }
    end
    if type(m4.interval_line) == "string" and m4.interval_line ~= "" then
      vlines[#vlines + 1] = { { "  值域: " .. m4.interval_line, "ShaderPeekInterval" } }
    end
  end

  return vlines
end

---清空本命名空间的全部装饰。
---@param bufnr integer
function M.clear(bufnr)
  local sp = require("shader-peek")
  if vim.api.nvim_buf_is_valid(bufnr) then
    vim.api.nvim_buf_clear_namespace(bufnr, sp.ns(), 0, -1)
  end
end

---渲染。first/last 是 0-indexed 行号，nil 表示整文件。
---@param bufnr integer
---@param first integer|nil
---@param last integer|nil
---@return integer marks
function M.render(bufnr, first, last, viewport_pass)
  local sp = require("shader-peek")
  local cfg = sp.config
  local ns = sp.ns()
  local parse = sp.require_opt("shader-peek.parse")
  if not vim.api.nvim_buf_is_valid(bufnr) or not parse then
    return 0
  end

  local total = vim.api.nvim_buf_line_count(bufnr)
  local max_lines = (cfg.limits and cfg.limits.max_lines) or 20000
  if total > max_lines and not viewport_pass then
    vim.api.nvim_buf_clear_namespace(bufnr, ns, 0, -1)
    local marks = 0
    for _, range in ipairs(require("shader-peek.viewport").ranges(bufnr)) do
      marks = marks + M.render(bufnr, range[1], range[2], true)
    end
    return marks
  end

  if first and last then
    vim.api.nvim_buf_clear_namespace(bufnr, ns, first, last + 1)
  else
    vim.api.nvim_buf_clear_namespace(bufnr, ns, 0, -1)
  end

  local ok, items = pcall(parse.scan, bufnr, first and (first + 1) or nil, last and (last + 1) or nil)
  if not ok then
    vim.notify("shader-peek: parse.scan 失败: " .. tostring(items), vim.log.levels.ERROR)
    return 0
  end
  if type(items) ~= "table" then
    return 0
  end

  local same_counts = {}
  if not viewport_pass and cfg.features and cfg.features.refactor then
    local refactor = sp.require_opt("shader-peek.refactor")
    if refactor and type(refactor.count_same_map) == "function" then
      local ok_same, map = pcall(refactor.count_same_map, bufnr)
      if ok_same and type(map) == "table" then
        for text, sites in pairs(map) do
          if type(sites) == "table" and #sites > 1 then
            same_counts[text] = #sites
          end
        end
      end
    end
  end

  -- M4：每次 render 只解析一次 probe.inputs(bufnr)（内部会读 shaderlab Properties），
  -- 避免每个 item 重复扫描整棵 treesitter 树。
  local probe_env
  if cfg.features and cfg.features.probe then
    probe_env = {}
    local probe_mod = sp.require_opt("shader-peek.probe")
    if type(probe_mod) == "table" and type(probe_mod.inputs) == "function" then
      local ok_p, res_p = pcall(probe_mod.inputs, bufnr)
      if ok_p and type(res_p) == "table" then
        probe_env = res_p
      end
    end
  end

  local expanded_rows = (sp._expanded and sp._expanded[bufnr]) or {}
  local max_marks = (cfg.limits and cfg.limits.max_marks) or 2000
  local row_buckets = {}
  local row_order = {}
  for _, item in ipairs(items) do
    local row = item.row
    if not (first and last and (row < first or row > last)) then
      if cfg.features and cfg.features.refactor and type(item.meta) == "table" and item.meta.same_count == nil then
        local cnt = type(item.meta.text) == "string" and same_counts[item.meta.text] or nil
        if cnt and cnt > 1 then
          item.meta.same_count = cnt
        end
      end
      -- M4 探测整体 pcall：probe/eval/semantics 任一缺席或抛错都退化为 M3 行为。
      local ok_m4, m4 = pcall(collect_m4, item, cfg, bufnr, probe_env)
      if not ok_m4 or type(m4) ~= "table" then
        m4 = nil
      end
      local ok_item, inlines, eols = pcall(collect_item_decor, item, cfg, bufnr, m4)
      local vlines = {}
      if expanded_rows[row] then
        local ok_exp, exp = pcall(collect_expanded_lines, item, cfg, m4)
        if ok_exp and type(exp) == "table" then
          vlines = exp
        end
      end
      if ok_item and (#(inlines or {}) > 0 or #(eols or {}) > 0 or #vlines > 0) then
        local bucket = row_buckets[row]
        if not bucket then
          bucket = { inlines = {}, eols = {}, virt_lines = {} }
          row_buckets[row] = bucket
          row_order[#row_order + 1] = row
        end
        for _, im in ipairs(inlines) do
          bucket.inlines[#bucket.inlines + 1] = im
        end
        for _, ec in ipairs(eols) do
          bucket.eols[#bucket.eols + 1] = ec
        end
        for _, vl in ipairs(vlines) do
          bucket.virt_lines[#bucket.virt_lines + 1] = vl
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
    if #bucket.virt_lines > 0 then
      if marks >= max_marks then
        return marks
      end
      vim.api.nvim_buf_set_extmark(bufnr, ns, row, 0, {
        virt_lines = bucket.virt_lines,
        priority = 5,
        undo_restore = false,
        strict = false,
      })
      marks = marks + 1
    end
  end
  return marks
end

return M
