local M = {}

local BAR_CHARS = { "▁", "▂", "▃", "▄", "▅", "▆", "▇", "█" }

local function fmt_compact(x)
  if type(x) ~= "number" then
    return tostring(x)
  end
  if math.abs(x - math.floor(x + 0.5)) < 1e-6 then
    return string.format("%d", math.floor(x + 0.5))
  end
  local s = string.format("%.4f", x)
  s = s:gsub("0+$", ""):gsub("%.$", "")
  return s
end

local KNOWN_CONSTANTS = {
  { val = 2.2, tol = 1e-4, label = "伽马" },
  { val = 1.0 / 2.2, tol = 1e-4, label = "逆伽马" },
  { val = 0.299, tol = 1e-4, label = "Rec.601 luma" },
  { val = 0.587, tol = 1e-4, label = "Rec.601 luma" },
  { val = 0.114, tol = 1e-4, label = "Rec.601 luma" },
  { val = 0.2126, tol = 1e-4, label = "Rec.709 luma" },
  { val = 0.7152, tol = 1e-4, label = "Rec.709 luma" },
  { val = 0.0722, tol = 1e-4, label = "Rec.709 luma" },
  { val = 0.0031308, tol = 1e-6, label = "sRGB 线性阈值" },
  { val = 0.04045, tol = 1e-5, label = "sRGB 线性阈值" },
  { val = 1.0 / 255.0, tol = 1e-5, label = "8-bit 步长" },
  { val = 1.61803398875, tol = 1e-4, label = "黄金比例" },
  { val = 0.01745329252, tol = 1e-5, label = "deg→rad" },
  { val = 57.2957795131, tol = 1e-3, label = "rad→deg" },
}

---F14 识别已知图形学/数学常量身份。
---@param val number|nil
---@param text string|nil
---@return string|nil
function M.identify_constant(val, text)
  local label = require('shader-peek.api').constant(val, text)
  if label then return label end
  if type(text) == "string" then
    local cleaned = text:gsub("%s+", ""):gsub("[fFhHlL]+$", "")
    if cleaned == "1/255" or cleaned == "1.0/255.0" or cleaned == "1.0/255" or cleaned == "1/255.0" then
      return "8-bit 步长"
    elseif cleaned == "1/2.2" or cleaned == "1.0/2.2" then
      return "逆伽马"
    end
  end
  if type(val) ~= "number" then
    return nil
  end
  for _, entry in ipairs(KNOWN_CONSTANTS) do
    if math.abs(val - entry.val) <= entry.tol then
      return entry.label
    end
  end
  return nil
end

---F13 按单位与量程格式化标量值。
---@param val number
---@param unit string
---@param range table|nil
---@return string
function M.format_unit(val, unit, range)
  local label = require('shader-peek.api').call('units', unit, val, range)
  if type(label) == 'string' then return label end
  if type(val) ~= "number" then
    return tostring(unit or "")
  end
  if unit == "uv" then
    local pct = val * 100.0
    if math.abs(pct - math.floor(pct + 0.5)) < 1e-4 then
      return string.format("uv: 屏高 %d%%", math.floor(pct + 0.5))
    end
    return string.format("uv: 屏高 %s%%", fmt_compact(pct))
  elseif unit == "world" then
    if math.abs(val) < 1.0 then
      return string.format("world: %.1fcm", val * 100.0)
    end
    return string.format("world: %sm", fmt_compact(val))
  elseif unit == "deg" then
    return string.format("deg: %s°", fmt_compact(val))
  elseif unit == "step" then
    local max_v = 256
    if type(range) == "table" then
      max_v = tonumber(range[2] or range.max) or 256
    end
    return string.format("step: %d/%d", math.floor(val + 0.5), math.floor(max_v + 0.5))
  elseif unit == "hz" then
    return string.format("hz: %.1f Hz", val)
  elseif unit == "log" then
    return string.format("log: %.3g", val)
  end
  return string.format("%s: %s", tostring(unit), fmt_compact(val))
end

---F8 计算向量模长与归一化状态。
---@param vec number[]
---@return { len: number, normalized: boolean, text: string }
function M.vector_info(vec)
  local sum = 0.0
  for _, c in ipairs(vec or {}) do
    if type(c) == "number" then
      sum = sum + c * c
    end
  end
  local len = math.sqrt(sum)
  local normalized = math.abs(len - 1.0) < 1e-3
  local text = normalized
    and string.format("len %.3f ✓", len)
    or string.format("len %.3f ⚠ 未归一化", len)
  return {
    len = len,
    normalized = normalized,
    text = text,
  }
end

---F9 生成十进制对数刻度条与数量级标记。
---@param val number
---@param width integer|nil
---@return { bar: string, text: string, level: integer }
function M.log_bar(val, width)
  width = math.max(1, width or 8)
  if type(val) ~= "number" or val <= 0 then
    return {
      bar = string.rep(BAR_CHARS[1], width),
      text = "0",
      level = 0,
    }
  end
  local log_v = math.log10(val)
  local level = math.floor(log_v)
  -- 映射到 [-3, 4] 区间
  local norm = math.max(0.0, math.min(1.0, (log_v + 3.0) / 7.0))
  local filled = norm * width
  local chars = {}
  for i = 1, width do
    local frac = filled - (i - 1)
    if frac >= 1.0 then
      chars[i] = BAR_CHARS[8]
    elseif frac <= 0.0 then
      chars[i] = BAR_CHARS[1]
    else
      local idx = math.max(1, math.min(8, math.floor(frac * 7) + 1))
      chars[i] = BAR_CHARS[idx]
    end
  end
  return {
    bar = table.concat(chars),
    text = string.format("1e%d", level),
    level = level,
  }
end

---F17 格式化区间端点与中点标注。
---@param min number
---@param max number
---@param mid number|nil
---@return string
function M.range_endpoints(min, max, mid)
  local lo = tonumber(min) or 0
  local hi = tonumber(max) or 1
  local center = tonumber(mid) or ((lo + hi) * 0.5)
  local span = math.abs(hi - lo)
  return string.format(
    "└%s──线性 %s──%s┘ 中点 %s",
    fmt_compact(lo),
    fmt_compact(span),
    fmt_compact(hi),
    fmt_compact(center)
  )
end

---F23 换算空间频率或时间频率。
---@param expr_text string
---@param factor number
---@param is_time boolean|nil
---@return { mode: "spatial"|"time", cycles: number?, feature_size: number?, hz: number?, period: number?, text: string }
function M.freq_info(expr_text, factor, is_time)
  local k = math.abs(tonumber(factor) or 0)
  if is_time then
    local hz = k / (2.0 * math.pi)
    local period = hz > 0 and (1.0 / hz) or 0
    local hz_str = hz >= 10 and fmt_compact(hz) or string.format("%.3f", hz):gsub("0+$", ""):gsub("%.$", "")
    local period_str = string.format("%.2f", period)
    return {
      mode = "time",
      hz = hz,
      period = period,
      text = string.format("%s Hz · 周期 %ss", hz_str, period_str),
      expr = expr_text,
    }
  end
  local feature = k > 0 and (1.0 / k) or 0
  return {
    mode = "spatial",
    cycles = k,
    feature_size = feature,
    text = string.format("每 uv %s 周期 · 特征尺寸 %s", fmt_compact(k), fmt_compact(feature)),
    expr = expr_text,
  }
end

local function is_finite(x)
  return type(x) == "number" and x == x and x ~= math.huge and x ~= -math.huge
end

local function unpack_iv(iv)
  if type(iv) == "number" then
    if not is_finite(iv) then
      return nil, nil
    end
    return iv, iv
  end
  if type(iv) ~= "table" then
    return nil, nil
  end
  local lo = iv.lo ~= nil and iv.lo or iv[1]
  local hi = iv.hi ~= nil and iv.hi or iv[2]
  if not is_finite(lo) or not is_finite(hi) then
    return nil, nil
  end
  if lo > hi then
    lo, hi = hi, lo
  end
  return lo, hi
end

local function make_iv(lo, hi)
  if not is_finite(lo) or not is_finite(hi) then
    return nil
  end
  if lo > hi then
    lo, hi = hi, lo
  end
  return { lo = lo, hi = hi }
end

---M4 根据标识符名称推导已知值域；未知名称返回 nil（不猜）。
---@param name string
---@return { lo: number, hi: number }|nil
function M.interval_for(name)
  if type(name) ~= "string" or name == "" then
    return nil
  end
  local lower = name:lower()
  if name == "uv" or name:match("^uv%d+$") or lower:match("^texcoord") then
    return { lo = 0, hi = 1 }
  end
  if lower:find("ndotl", 1, true) then
    return { lo = -1, hi = 1 }
  end
  if name:match("[Mm]ask$") then
    return { lo = 0, hi = 1 }
  end
  return nil
end

---M4 一元函数区间传递。
---@param fn_name string
---@param iv { lo: number, hi: number }|number[]|number
---@return { lo: number, hi: number }|nil
function M.interval_unary(fn_name, iv)
  local lo, hi = unpack_iv(iv)
  if not lo then
    return nil
  end

  if fn_name == "saturate" then
    return make_iv(math.max(0, math.min(1, lo)), math.max(0, math.min(1, hi)))
  elseif fn_name == "step" or fn_name == "frac" or fn_name == "fract" or fn_name == "smoothstep" then
    return { lo = 0, hi = 1 }
  elseif fn_name == "abs" then
    if lo >= 0 then
      return make_iv(lo, hi)
    elseif hi <= 0 then
      return make_iv(-hi, -lo)
    end
    return make_iv(0, math.max(-lo, hi))
  elseif fn_name == "sin" or fn_name == "cos" then
    return { lo = -1, hi = 1 }
  elseif fn_name == "exp" then
    return make_iv(math.exp(lo), math.exp(hi))
  elseif fn_name == "exp2" then
    return make_iv(2.0 ^ lo, 2.0 ^ hi)
  elseif fn_name == "log" then
    if lo <= 0 then
      return nil
    end
    return make_iv(math.log(lo), math.log(hi))
  elseif fn_name == "log2" then
    if lo <= 0 then
      return nil
    end
    local ln2 = math.log(2)
    return make_iv(math.log(lo) / ln2, math.log(hi) / ln2)
  elseif fn_name == "log10" then
    if lo <= 0 then
      return nil
    end
    return make_iv(math.log10(lo), math.log10(hi))
  elseif fn_name == "sqrt" then
    if lo < 0 then
      return nil
    end
    return make_iv(math.sqrt(lo), math.sqrt(hi))
  elseif fn_name == "floor" then
    return make_iv(math.floor(lo), math.floor(hi))
  elseif fn_name == "ceil" then
    return make_iv(math.ceil(lo), math.ceil(hi))
  elseif fn_name == "round" then
    local r_lo = lo >= 0 and math.floor(lo + 0.5) or math.ceil(lo - 0.5)
    local r_hi = hi >= 0 and math.floor(hi + 0.5) or math.ceil(hi - 0.5)
    return make_iv(r_lo, r_hi)
  elseif fn_name == "trunc" then
    local t_lo = lo >= 0 and math.floor(lo) or math.ceil(lo)
    local t_hi = hi >= 0 and math.floor(hi) or math.ceil(hi)
    return make_iv(t_lo, t_hi)
  elseif fn_name == "radians" then
    local k = math.pi / 180.0
    return make_iv(lo * k, hi * k)
  elseif fn_name == "degrees" then
    local k = 180.0 / math.pi
    return make_iv(lo * k, hi * k)
  elseif fn_name == "sign" then
    local s_lo = lo > 0 and 1 or (lo < 0 and -1 or 0)
    local s_hi = hi > 0 and 1 or (hi < 0 and -1 or 0)
    return make_iv(s_lo, s_hi)
  elseif fn_name == "-" or fn_name == "neg" then
    return make_iv(-hi, -lo)
  end

  return nil
end

---M4 二元运算区间算术；除数为含 0 区间时返回 nil。
---@param op string
---@param a { lo: number, hi: number }|number[]|number
---@param b { lo: number, hi: number }|number[]|number
---@return { lo: number, hi: number }|nil
function M.interval_binary(op, a, b)
  local alo, ahi = unpack_iv(a)
  local blo, bhi = unpack_iv(b)
  if not alo or not blo then
    return nil
  end

  if op == "+" then
    return make_iv(alo + blo, ahi + bhi)
  elseif op == "-" then
    return make_iv(alo - bhi, ahi - blo)
  elseif op == "*" then
    local p1, p2, p3, p4 = alo * blo, alo * bhi, ahi * blo, ahi * bhi
    return make_iv(math.min(p1, p2, p3, p4), math.max(p1, p2, p3, p4))
  elseif op == "/" then
    if blo <= 0 and bhi >= 0 then
      return nil
    end
    local q1, q2, q3, q4 = alo / blo, alo / bhi, ahi / blo, ahi / bhi
    return make_iv(math.min(q1, q2, q3, q4), math.max(q1, q2, q3, q4))
  elseif op == "min" then
    return make_iv(math.min(alo, blo), math.min(ahi, bhi))
  elseif op == "max" then
    return make_iv(math.max(alo, blo), math.max(ahi, bhi))
  elseif op == "pow" then
    return M.interval_pow(a, b)
  end

  return nil
end

---M5 pow 区间推导：正底数、负底数整数幂、零底数与指数区间。
---负底数配非整数指数在实数域无定义，返回 nil 交给调用方诊断。
---@param a { lo: number, hi: number }|number[]|number
---@param b { lo: number, hi: number }|number[]|number
---@return { lo: number, hi: number }|nil
function M.interval_pow(a, b)
  local alo, ahi = unpack_iv(a)
  local blo, bhi = unpack_iv(b)
  if not alo or not blo then
    return nil
  end

  local function is_int(x)
    return x == math.floor(x)
  end

  local function finite_pow(x, p)
    if x < 0 and not is_int(p) then
      return nil
    end
    if x == 0 and p < 0 then
      return nil
    end
    local v = x ^ p
    if v ~= v or v == math.huge or v == -math.huge then
      return nil
    end
    return v
  end

  if blo == bhi then
    local p = blo
    if p == 0 then
      if alo <= 0 and ahi >= 0 then
        return nil
      end
      return { lo = 1, hi = 1 }
    end
    if p > 0 then
      if alo >= 0 then
        return make_iv(alo ^ p, ahi ^ p)
      end
      if ahi < 0 then
        if not is_int(p) then
          return nil
        end
        if p % 2 == 1 then
          return make_iv(alo ^ p, ahi ^ p)
        end
        return make_iv(math.min(alo ^ p, ahi ^ p), math.max(alo ^ p, ahi ^ p))
      end
      if not is_int(p) then
        return nil
      end
      if p % 2 == 1 then
        return make_iv(alo ^ p, ahi ^ p)
      end
      return make_iv(0, math.max(alo ^ p, ahi ^ p))
    end
    -- p < 0：实数域要求底数严格为正。
    if alo <= 0 then
      return nil
    end
    return make_iv(ahi ^ p, alo ^ p)
  end

  if alo == ahi then
    if alo == 0 then
      if blo <= 0 then
        return nil
      end
      return { lo = 0, hi = 0 }
    end
    if alo < 0 then
      return nil
    end
    local v1 = finite_pow(alo, blo)
    local v2 = finite_pow(alo, bhi)
    if not v1 or not v2 then
      return nil
    end
    return make_iv(math.min(v1, v2), math.max(v1, v2))
  end

  if alo > 0 then
    local corners = {
      finite_pow(alo, blo),
      finite_pow(alo, bhi),
      finite_pow(ahi, blo),
      finite_pow(ahi, bhi),
    }
    if not corners[1] or not corners[2] or not corners[3] or not corners[4] then return nil end
    local lo_v, hi_v
    for _, v in ipairs(corners) do
      if not v then
        return nil
      end
      lo_v = lo_v and math.min(lo_v, v) or v
      hi_v = hi_v and math.max(hi_v, v) or v
    end
    -- 指数区间跨 0（任何正底数的 0 次幂）或底数区间含 1 时，1 一定可取到。
    if (blo <= 0 and bhi >= 0) or (alo <= 1 and ahi >= 1) then
      lo_v = math.min(lo_v, 1)
      hi_v = math.max(hi_v, 1)
    end
    return make_iv(lo_v, hi_v)
  end

  -- 底数区间跨 0 或含负值：只在指数全为正时给出保守上界。
  if alo < 0 or blo <= 0 then
    return nil
  end
  local v1 = finite_pow(ahi, blo)
  local v2 = finite_pow(ahi, bhi)
  if not v1 or not v2 then
    return nil
  end
  return make_iv(0, math.max(v1, v2))
end

---M5 lerp/mix 区间推导：多元线性函数极值必在 8 个角点。
---@param a { lo: number, hi: number }|number[]|number
---@param b { lo: number, hi: number }|number[]|number
---@param t { lo: number, hi: number }|number[]|number
---@return { lo: number, hi: number }|nil
function M.interval_lerp(a, b, t)
  local alo, ahi = unpack_iv(a)
  local blo, bhi = unpack_iv(b)
  local tlo, thi = unpack_iv(t)
  if not alo or not blo or not tlo then
    return nil
  end
  local lo_v, hi_v = math.huge, -math.huge
  for _, av in ipairs({ alo, ahi }) do
    for _, bv in ipairs({ blo, bhi }) do
      for _, tv in ipairs({ tlo, thi }) do
        local v = av + (bv - av) * tv
        if v ~= v or v == math.huge or v == -math.huge then
          return nil
        end
        lo_v = math.min(lo_v, v)
        hi_v = math.max(hi_v, v)
      end
    end
  end
  return make_iv(lo_v, hi_v)
end

---M5 clamp 区间推导；上下界反序时返回 nil。
---@param x { lo: number, hi: number }|number[]|number
---@param lo_b { lo: number, hi: number }|number[]|number
---@param hi_b { lo: number, hi: number }|number[]|number
---@return { lo: number, hi: number }|nil
function M.interval_clamp(x, lo_b, hi_b)
  local xlo, xhi = unpack_iv(x)
  local blo, bhi = unpack_iv(lo_b)
  local hlo, hhi = unpack_iv(hi_b)
  if not xlo or not blo or not hlo then
    return nil
  end
  if bhi > hlo then
    return nil
  end
  return make_iv(math.max(blo, math.min(hlo, xlo)), math.max(bhi, math.min(hhi, xhi)))
end

---M5 dot 区间推导：逐分量乘加，输入为标量区间数组。
---@param a_comps { lo: number, hi: number }[]
---@param b_comps { lo: number, hi: number }[]
---@return { lo: number, hi: number }|nil
function M.interval_dot(a_comps, b_comps)
  if type(a_comps) ~= "table" or type(b_comps) ~= "table" then
    return nil
  end
  if #a_comps == 0 or #a_comps ~= #b_comps then
    return nil
  end
  local lo_sum, hi_sum = 0, 0
  for i = 1, #a_comps do
    local alo, ahi = unpack_iv(a_comps[i])
    local blo, bhi = unpack_iv(b_comps[i])
    if not alo or not blo then
      return nil
    end
    local p1, p2, p3, p4 = alo * blo, alo * bhi, ahi * blo, ahi * bhi
    lo_sum = lo_sum + math.min(p1, p2, p3, p4)
    hi_sum = hi_sum + math.max(p1, p2, p3, p4)
  end
  return make_iv(lo_sum, hi_sum)
end

---M4 格式化区间文本；`lo == hi` 时返回 `"= 0.50"`。
---@param lo number
---@param hi number
---@param precision integer|nil
---@param trim boolean|nil true 时去掉小数尾部的零（`[0.0000, 1.0000]` → `[0, 1]`）
---@return string
function M.format_interval(lo, hi, precision, trim)
  local prec = type(precision) == "number" and math.max(0, math.floor(precision)) or 2
  local fmt = "%." .. tostring(prec) .. "f"
  local eps = 0.5 * (10 ^ -prec)
  local nlo = math.abs(lo) < eps and 0 or lo
  local nhi = math.abs(hi) < eps and 0 or hi
  local function fmt_bound(x)
    local s = string.format(fmt, x)
    if trim then
      s = s:gsub("0+$", ""):gsub("%.$", "")
      if s == "-0" then
        s = "0"
      end
    end
    return s
  end
  if nlo == nhi then
    return "= " .. fmt_bound(nlo)
  end
  return "∈ [" .. fmt_bound(nlo) .. ", " .. fmt_bound(nhi) .. "]"
end

return M
