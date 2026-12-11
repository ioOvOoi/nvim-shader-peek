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

return M
