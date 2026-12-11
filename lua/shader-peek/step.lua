local M = {}

local function parse_number_parts(text)
  local trimmed = vim.trim(text)
  local sign, rest = trimmed:match("^([+-]?)(.*)$")
  local body, suffix = rest:match("^(.-)([fFhHlL]?)$")
  -- 防止十六进制末尾的 f/h 被当成浮点后缀
  if body:match("^0[xX]") then
    body = rest
    suffix = ""
  end
  return sign, body, suffix
end

---@param text string
---@return number step
function M.step_for(text)
  if type(text) ~= "string" then
    return 0.01
  end
  local _, body = parse_number_parts(text)
  if body == "" then
    return 0.01
  end

  -- 科学计数法：按有效尾数小数位与指数共同决定步长
  local mantissa, exp_str = body:match("^([^eE]+)[eE]([+-]?%d+)$")
  if mantissa and exp_str then
    local exp = tonumber(exp_str) or 0
    local frac = mantissa:match("%.(%d*)$")
    local decimals = frac and #frac or 0
    return 10 ^ (exp - decimals)
  end

  -- 普通小数：按文本小数位数推导步长
  local frac = body:match("%.(%d*)$")
  if frac then
    if #frac > 0 then
      return 10 ^ (-#frac)
    end
    return 1
  end

  local v = tonumber(body)
  if v == 0 then
    return 0.01
  end
  return 1
end

---@param original string 原文本（保留宽度与后缀）
---@param value number
---@return string
function M.format_like(original, value)
  if type(original) ~= "string" then
    return tostring(value)
  end
  local _, body, suffix = parse_number_parts(original)

  -- 科学计数法保留 e/E 与小数位
  local mantissa, exp_char, _ = body:match("^([^eE]+)([eE])([+-]?%d+)$")
  if mantissa and exp_char then
    local frac = mantissa:match("%.(%d*)$")
    local decimals = frac and #frac or 0
    local formatted = string.format("%." .. decimals .. exp_char, value)
    return formatted .. suffix
  end

  local frac = body:match("%.(%d*)$")
  if frac then
    local decimals = #frac
    if decimals == 0 then
      local v = math.abs(value) < 0.5 and 0 or value
      return string.format("%.0f.%s", v, suffix)
    end
    -- 消除 -0.00 这类负零输出
    if math.abs(value) < 0.5 * (10 ^ (-decimals)) then
      value = 0
    end
    local formatted = string.format("%." .. decimals .. "f", value)
    -- 保留如 ".5" / "-.5" 这类省略前导 0 的写法
    if body:match("^%.") then
      if formatted:match("^0%.") then
        formatted = formatted:sub(2)
      elseif formatted:match("^%-0%.") then
        formatted = "-" .. formatted:sub(4)
      end
    end
    return formatted .. suffix
  end

  -- 无小数点的情况
  if value == math.floor(value) then
    return string.format("%d%s", value, suffix)
  end
  local formatted = string.format("%.6f", value):gsub("0+$", ""):gsub("%.$", "")
  if formatted == "-0" then
    formatted = "0"
  end
  return formatted .. suffix
end

return M
