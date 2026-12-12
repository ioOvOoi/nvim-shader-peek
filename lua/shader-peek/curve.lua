local M = {}

local SPARK_CHARS = { "▁", "▂", "▃", "▄", "▅", "▆", "▇", "█" }

-- Braille 2x4 点阵位掩码：[col 0..1][row 0..3]
local BRAILLE_DOTS = {
  [0] = { [0] = 0x01, [1] = 0x02, [2] = 0x04, [3] = 0x40 },
  [1] = { [0] = 0x08, [1] = 0x10, [2] = 0x20, [3] = 0x80 },
}

local function encode_braille(mask)
  local cp = 0x2800 + mask
  local b1 = 0xE0 + math.floor(cp / 4096)
  local b2 = 0x80 + (math.floor(cp / 64) % 64)
  local b3 = 0x80 + (cp % 64)
  return string.char(b1, b2, b3)
end

local function fmt_num(x)
  if math.abs(x - math.floor(x + 0.5)) < 1e-4 then
    return string.format("%d", math.floor(x + 0.5))
  end
  local s = string.format("%.2f", x)
  s = s:gsub("0+$", ""):gsub("%.$", "")
  return s
end

---F18 生成 2x4 Braille 点阵传递函数曲线，返回长度为 rows 的字符串数组。
---@param fn fun(x: number): number|nil
---@param min_x number|nil
---@param max_x number|nil
---@param cols integer|nil
---@param rows integer|nil
---@return string[]
function M.braille_plot(fn, min_x, max_x, cols, rows)
  cols = math.max(1, cols or 48)
  rows = math.max(1, rows or 4)
  min_x = min_x or 0.0
  max_x = max_x or 1.0
  if max_x == min_x then
    max_x = min_x + 1.0
  end

  local px_w = cols * 2
  local px_h = rows * 4

  local ys = {}
  local min_y, max_y = math.huge, -math.huge
  for ix = 0, px_w - 1 do
    local t = px_w > 1 and (ix / (px_w - 1)) or 0
    local x = min_x + (max_x - min_x) * t
    local ok, y = pcall(fn, x)
    if ok and type(y) == "number" and y == y and y ~= math.huge and y ~= -math.huge then
      ys[ix] = y
      if y < min_y then
        min_y = y
      end
      if y > max_y then
        max_y = y
      end
    end
  end

  if min_y == math.huge then
    min_y, max_y = 0.0, 1.0
  elseif min_y >= -1e-4 and max_y <= 1.0 + 1e-4 then
    min_y, max_y = 0.0, 1.0
  elseif math.abs(max_y - min_y) < 1e-6 then
    min_y = min_y - 0.5
    max_y = max_y + 0.5
  end

  local grid = {}
  for r = 0, rows - 1 do
    grid[r] = {}
    for c = 0, cols - 1 do
      grid[r][c] = 0
    end
  end

  local function set_pixel(px, py)
    if px < 0 or px >= px_w or py < 0 or py >= px_h then
      return
    end
    local c = math.floor(px / 2)
    local r = math.floor(py / 4)
    local cx = px % 2
    local cy = py % 4
    grid[r][c] = grid[r][c] + (BRAILLE_DOTS[cx][cy] - (grid[r][c] % (BRAILLE_DOTS[cx][cy] * 2) >= BRAILLE_DOTS[cx][cy] and BRAILLE_DOTS[cx][cy] or 0))
  end

  local function y_to_py(y)
    local norm = (y - min_y) / (max_y - min_y)
    norm = math.max(0.0, math.min(1.0, norm))
    return math.floor((1.0 - norm) * (px_h - 1) + 0.5)
  end

  local prev_py = nil
  for ix = 0, px_w - 1 do
    local y = ys[ix]
    if y ~= nil then
      local py = y_to_py(y)
      set_pixel(ix, py)
      if prev_py ~= nil and math.abs(py - prev_py) > 1 then
        local step = py > prev_py and 1 or -1
        for interp = prev_py + step, py - step, step do
          set_pixel(ix, interp)
        end
      end
      prev_py = py
    else
      prev_py = nil
    end
  end

  local y0_str = ys[0] and fmt_num(ys[0]) or "?"
  local y1_str = ys[px_w - 1] and fmt_num(ys[px_w - 1]) or "?"
  local mid_row = math.floor((rows - 1) / 2)

  local out = {}
  for r = 0, rows - 1 do
    local chars = {}
    for c = 0, cols - 1 do
      chars[c + 1] = encode_braille(grid[r][c])
    end
    local line = table.concat(chars)
    if r == 0 then
      line = line .. string.format(" %s (y0=%s)", fmt_num(max_y), y0_str)
    elseif r == mid_row and min_y <= 0.5 and max_y >= 0.5 then
      line = line .. " y=0.5"
    elseif r == rows - 1 then
      line = line .. string.format(" %s (y1=%s)", fmt_num(min_y), y1_str)
    end
    out[r + 1] = line
  end
  return out
end

---F19 生成单行 sparkline 字符串。
---@param values number[]
---@param width integer|nil
---@return string
function M.sparkline(values, width)
  if type(values) ~= "table" or #values == 0 then
    return ""
  end
  local samples = values
  if width and width > 0 and width ~= #values then
    samples = {}
    for i = 1, width do
      local pos = width > 1 and ((i - 1) / (width - 1)) * (#values - 1) + 1 or 1
      local idx = math.max(1, math.min(#values, math.floor(pos + 0.5)))
      samples[i] = values[idx]
    end
  end

  local min_v, max_v = math.huge, -math.huge
  for _, v in ipairs(samples) do
    if type(v) == "number" then
      if v < min_v then
        min_v = v
      end
      if v > max_v then
        max_v = v
      end
    end
  end
  if min_v == math.huge then
    return ""
  end

  local span = max_v - min_v
  local chars = {}
  for i, v in ipairs(samples) do
    local norm = span > 1e-9 and ((v - min_v) / span) or 0.5
    local idx = math.max(1, math.min(8, math.floor(norm * 7 + 0.5) + 1))
    chars[i] = SPARK_CHARS[idx]
  end
  return table.concat(chars)
end

---F20 生成量化阶梯带文本。
---@param levels integer
---@param width integer|nil
---@return string
function M.quantize_band(levels, width)
  local n = math.max(1, math.floor(tonumber(levels) or 1))
  local w = math.max(2, width or 16)
  local band = {}
  for i = 1, w do
    band[i] = (i % 2 == 1) and "▐" or "▌"
  end
  return string.format("%s %d 级 · 硬边", table.concat(band), n)
end

local function clamp01(x)
  if x < 0 then
    return 0
  elseif x > 1 then
    return 1
  end
  return x
end

---F21 计算 Inigo Quilez cosine palette 采样色带。
---@param a number[]
---@param b number[]
---@param c number[]
---@param d number[]
---@param count integer|nil
---@return number[][]
function M.cosine_palette(a, b, c, d, count)
  local n = math.max(1, count or 60)
  local tau = 2.0 * math.pi
  local out = {}
  for i = 1, n do
    local t = n > 1 and ((i - 1) / (n - 1)) or 0.0
    local rgb = {}
    for k = 1, 3 do
      local av = (a and a[k]) or 0.5
      local bv = (b and b[k]) or 0.5
      local cv = (c and c[k]) or 1.0
      local dv = (d and d[k]) or 0.0
      rgb[k] = clamp01(av + bv * math.cos(tau * (cv * t + dv)))
    end
    out[i] = rgb
  end
  return out
end

---多条曲线共用坐标轴；owners 按字符列记录涉及的曲线编号。
function M.braille_multi(series, min_y, max_y, cols, rows)
  local grid, owners = {}, {}
  for r = 0, rows - 1 do
    grid[r] = {}
    for c = 0, cols - 1 do grid[r][c] = 0 end
  end
  for c = 0, cols - 1 do owners[c] = {} end
  for index, line in ipairs(series) do
    for ix = 0, cols * 2 - 1 do
      local y = line.ys[ix + 1]
      if type(y) == "number" and y == y and y ~= math.huge and y ~= -math.huge then
        local py = math.floor((max_y - y) / (max_y - min_y) * (rows * 4 - 1) + 0.5)
        py = math.max(0, math.min(rows * 4 - 1, py))
        local r, c = math.floor(py / 4), math.floor(ix / 2)
        grid[r][c] = bit.bor(grid[r][c], BRAILLE_DOTS[ix % 2][py % 4])
        owners[c][index] = true
      end
    end
  end
  local out = {}
  for r = 0, rows - 1 do
    local chars = {}
    for c = 0, cols - 1 do chars[#chars + 1] = encode_braille(grid[r][c]) end
    out[#out + 1] = table.concat(chars)
  end
  return out, owners
end

return M
