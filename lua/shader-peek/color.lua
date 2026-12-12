local M = {}

local hl_cache = {}

local function clamp01(x)
  if x < 0 then
    return 0
  elseif x > 1 then
    return 1
  end
  return x
end

local function round_byte(x)
  local b = math.floor(clamp01(x) * 255 + 0.5)
  if b < 0 then
    return 0
  elseif b > 255 then
    return 255
  end
  return b
end

local function linear_to_srgb(c)
  c = clamp01(c)
  if c <= 0.0031308 then
    return c * 12.92
  end
  return 1.055 * (c ^ (1.0 / 2.4)) - 0.055
end

local function to_hex(r, g, b)
  return string.format("#%02x%02x%02x", round_byte(r), round_byte(g), round_byte(b))
end

---@param rgb number[] 0..1 线性
---@return { hex_srgb: string, hex_linear: string, luminance: number }
function M.analyze(rgb)
  local r = tonumber(rgb and rgb[1]) or 0
  local g = tonumber(rgb and rgb[2]) or 0
  local b = tonumber(rgb and rgb[3]) or 0

  -- 输入当线性，编码到 sRGB 后的展示 hex
  local hex_srgb = to_hex(linear_to_srgb(r), linear_to_srgb(g), linear_to_srgb(b))
  -- 输入当 sRGB，原样转成 hex
  local hex_linear = to_hex(r, g, b)
  local luminance = 0.2126 * clamp01(r) + 0.7152 * clamp01(g) + 0.0722 * clamp01(b)

  local annotations
  require('shader-peek.api').each('colors', function(name, result)
    if type(result) == 'string' then
      annotations = annotations or {}
      annotations[name] = result
    end
  end, r, g, b, rgb[4])
  return {
    hex_srgb = hex_srgb,
    hex_linear = hex_linear,
    luminance = luminance,
    annotations = annotations,
  }
end

---@param hex string "#rrggbb"
---@return string hl_group
function M.hl_for(hex)
  assert(type(hex) == "string", "hex must be a string")
  local norm = hex:lower()
  local digits = norm:match("^#(%x%x%x%x%x%x)$")
  assert(digits ~= nil, "invalid hex color: " .. tostring(hex))

  if hl_cache[digits] then
    return hl_cache[digits]
  end

  local group = "ShaderPeekColor_" .. digits
  local rgb_val = tonumber(digits, 16)
  vim.api.nvim_set_hl(0, group, { bg = rgb_val })
  hl_cache[digits] = group
  return group
end

function M.clear_cache()
  hl_cache = {}
end

return M
