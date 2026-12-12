-- 独立调参浮窗：颜色与数值先暂存在窗口状态中。
-- 只有确认时才把整组变化一次写入源文件，因此一次 undo 可撤销全部变化；
-- 取消只关闭窗口，不创建 undo 记录，也不改源文件。
local M = {}

local function clamp(x, lo, hi)
  return math.max(lo, math.min(hi, x))
end

local function number(text)
  return tonumber((text:gsub("[fFhH]$", "")))
end

local function options(opts)
  return vim.tbl_extend("force", { step = 0.01, fine_step = 0.001, range = nil }, vim.g.shader_peek_tune or {}, opts or {})
end

local function srgb_to_linear(x)
  if x <= 0.04045 then
    return x / 12.92
  end
  return ((x + 0.055) / 1.055) ^ 2.4
end

local function linear_to_srgb(x)
  x = clamp(x, 0, 1)
  if x <= 0.0031308 then
    return x * 12.92
  end
  return 1.055 * x ^ (1 / 2.4) - 0.055
end

local function luminance(rgb)
  return 0.2126 * rgb[1] + 0.7152 * rgb[2] + 0.0722 * rgb[3]
end

local function rgb_to_hsv(rgb)
  local r = linear_to_srgb(rgb[1])
  local g = linear_to_srgb(rgb[2])
  local b = linear_to_srgb(rgb[3])
  local hi = math.max(r, g, b)
  local lo = math.min(r, g, b)
  local d = hi - lo
  local h = 0
  if d ~= 0 then
    if hi == r then
      h = ((g - b) / d) % 6
    elseif hi == g then
      h = (b - r) / d + 2
    else
      h = (r - g) / d + 4
    end
    h = h * 60
  end
  return { h, hi == 0 and 0 or d / hi, hi }
end

local function hsv_to_rgb(hsv)
  local h = (hsv[1] % 360) / 60
  local s = clamp(hsv[2], 0, 1)
  local v = clamp(hsv[3], 0, 1)
  local c = v * s
  local x = c * (1 - math.abs(h % 2 - 1))
  local m = v - c
  local rgb
  if h < 1 then
    rgb = { c, x, 0 }
  elseif h < 2 then
    rgb = { x, c, 0 }
  elseif h < 3 then
    rgb = { 0, c, x }
  elseif h < 4 then
    rgb = { 0, x, c }
  elseif h < 5 then
    rgb = { x, 0, c }
  else
    rgb = { c, 0, x }
  end
  for i = 1, 3 do
    rgb[i] = srgb_to_linear(rgb[i] + m)
  end
  return rgb
end

local function valid_component(c, row)
  return type(c) == "table"
    and (c.row or row) == row
    and (not c.end_row or c.end_row == row)
    and number(c.text or "") ~= nil
end

local function editable_item(item, row, color_only)
  local meta = item.meta or {}
  local comps = meta.components
  local is_color = type(item.value) == "table" and (meta.width == 3 or meta.width == 4)
  if type(comps) ~= "table" or #comps == 0 or meta.structural or (color_only and not is_color) then
    return false
  end
  if is_color and #comps ~= meta.width then
    return false
  end
  for _, c in ipairs(comps) do
    if not valid_component(c, row) then
      return false
    end
  end
  return true
end

local function resolve(buf, row, col, color_only)
  local items = require("shader-peek.parse").scan(buf, row + 1, row + 1)
  local best
  for _, item in ipairs(items) do
    if editable_item(item, row, color_only) then
      local comps = item.meta.components
      local start_col = comps[1].col_start
      local end_col = comps[#comps].col_end
      local inside_item = item.row == row and item.col_start <= col and col < item.col_end
      if inside_item or (start_col <= col and col < end_col) then
        return item
      end
      if not best or start_col < best.meta.components[1].col_start then
        best = item
      end
    end
  end
  return best
end

function M.cursor_kind()
  local pos = vim.api.nvim_win_get_cursor(0)
  local item = resolve(vim.api.nvim_get_current_buf(), pos[1] - 1, pos[2], false)
  if not item then return end
  if type(item.value) ~= 'table' then return 'scalar' end
  return item.meta.width == 2 and 'vector' or 'color'
end

local function session(opts, color_only)
  local buf = vim.api.nvim_get_current_buf()
  local pos = vim.api.nvim_win_get_cursor(0)
  local row = pos[1] - 1
  local item = assert(resolve(buf, row, pos[2], color_only), "shader-peek.tune: 当前行没有可编辑的字面量")
  local comps = item.meta.components
  local values = {}
  for i, c in ipairs(comps) do
    values[i] = number(c.text)
  end
  local cfg = options(opts)
  assert(type(cfg.step) == "number" and cfg.step > 0, "shader-peek.tune: step 必须为正数")
  assert(type(cfg.fine_step) == "number" and cfg.fine_step > 0, "shader-peek.tune: fine_step 必须为正数")
  local range = cfg.range or item.meta.range
  if range then
    local lo = range.min or range[1]
    local hi = range.max or range[2]
    assert(type(lo) == "number" and type(hi) == "number" and lo <= hi, "shader-peek.tune: range 无效")
    range = { lo, hi }
  end
  return {
    buf = buf,
    row = row,
    item = item,
    comps = comps,
    values = values,
    original = vim.deepcopy(values),
    tick = vim.api.nvim_buf_get_changedtick(buf),
    cfg = cfg,
    range = range,
    color = #values == 3 or #values == 4,
    idx = 1,
    mode = "RGB",
    link = false,
    lock = false,
  }
end

local function bounded(st, value)
  if st.range then
    return clamp(value, st.range[1], st.range[2])
  end
  if st.color then
    return clamp(value, 0, 1)
  end
  return value
end

local function format_value(original, value)
  local suffix = original:match("([fFhH])$") or ""
  local text = string.format("%.9f", value):gsub("0+$", ""):gsub("%.$", "")
  if text == "-0" then
    text = "0"
  end
  if not text:find(".", 1, true) then
    text = text .. ".0"
  end
  return text .. suffix
end

local function commit(st)
  assert(vim.api.nvim_buf_is_valid(st.buf), "shader-peek.tune: 源 buffer 已失效")
  assert(vim.api.nvim_buf_get_changedtick(st.buf) == st.tick, "shader-peek.tune: 源文件已改变，请重新打开")
  if vim.deep_equal(st.values, st.original) then
    return false
  end
  local first = st.comps[1]
  local last = st.comps[#st.comps]
  local line = vim.api.nvim_buf_get_lines(st.buf, st.row, st.row + 1, false)[1]
  local text = line:sub(first.col_start + 1, last.col_end)
  for i = #st.comps, 1, -1 do
    local c = st.comps[i]
    local a = c.col_start - first.col_start + 1
    local b = c.col_end - first.col_start
    local replacement = st.values[i] == st.original[i] and c.text or format_value(c.text, st.values[i])
    text = text:sub(1, a - 1) .. replacement .. text:sub(b + 1)
  end
  vim.api.nvim_buf_call(st.buf, function()
    vim.o.undolevels = vim.o.undolevels
    vim.api.nvim_buf_set_text(st.buf, st.row, first.col_start, st.row, last.col_end, { text })
  end)
  return true
end

local function finite(value)
  return type(value) == "number" and value == value and value ~= math.huge and value ~= -math.huge
end

local function parse_clip(text)
  local body = text:match("^%s*[fF][lL][oO][aA][tT][34]%s*%((.-)%)%s*$")
  assert(body, "shader-peek.tune: 剪贴板需要 float3(...) 或 float4(...)")
  local values = {}
  for part in (body .. ","):gmatch("(.-),") do
    local value = number(vim.trim(part))
    assert(finite(value), "shader-peek.tune: 剪贴板数字无效")
    values[#values + 1] = value
  end
  local width = tonumber(text:match("[fF][lL][oO][aA][tT]([34])"))
  assert(#values == width, "shader-peek.tune: 剪贴板分量数不匹配")
  return values
end

function M.copy(opts)
  local st = session(opts, true)
  local parts = {}
  for i, value in ipairs(st.values) do
    parts[i] = format_value("", value)
  end
  local text = "float" .. #parts .. "(" .. table.concat(parts, ", ") .. ")"
  vim.fn.setreg("+", text)
  return text
end

function M.paste(opts)
  local st = session(opts, true)
  local values = parse_clip(vim.fn.getreg("+"))
  assert(#values == #st.values, "shader-peek.tune: 源和目标分量数不同")
  for i, value in ipairs(values) do
    st.values[i] = bounded(st, value)
  end
  return commit(st)
end

local function render(st)
  local lines = {
    "shader-peek  " .. st.mode .. "  " .. (st.link and "等比 " or "") .. (st.lock and "亮度锁" or ""),
    "",
  }
  local values = st.mode == "HSV" and rgb_to_hsv(st.values) or st.values
  local names = st.mode == "HSV" and { "H", "S", "V" } or (st.color and { "R", "G", "B", "A" } or { "值" })
  if st.mode == "HSV" and #st.values == 4 then
    values[4] = st.values[4]
    names[4] = "A"
  end
  for i, value in ipairs(values) do
    lines[#lines + 1] = (i == st.idx and "> " or "  ") .. names[i] .. ": " .. string.format("%.6f", value)
  end
  if st.color then
    lines[#lines + 1] = string.format("亮度: %.6f", luminance(st.values))
    lines[#lines + 1] = string.format(
      "Hex (sRGB): #%02X%02X%02X",
      math.floor(linear_to_srgb(st.values[1]) * 255 + 0.5),
      math.floor(linear_to_srgb(st.values[2]) * 255 + 0.5),
      math.floor(linear_to_srgb(st.values[3]) * 255 + 0.5)
    )
  end
  lines[#lines + 1] = "j/k 选择 h/l 步进 H/L 精细"
  lines[#lines + 1] = "m RGB/HSV  x Hex  e 输入  p 等比  b 亮度锁"
  lines[#lines + 1] = "Enter 确认  q/Esc 取消"
  vim.bo[st.ui_buf].modifiable = true
  vim.api.nvim_buf_set_lines(st.ui_buf, 0, -1, false, lines)
  vim.bo[st.ui_buf].modifiable = false
end

local function set_value(st, value)
  if st.mode == "HSV" and st.idx <= 3 then
    local hsv = rgb_to_hsv(st.values)
    hsv[st.idx] = st.idx == 1 and value % 360 or clamp(value, 0, 1)
    local rgb = hsv_to_rgb(hsv)
    for i = 1, 3 do
      st.values[i] = bounded(st, rgb[i])
    end
    return
  end
  local i = st.idx
  local old = st.values[i]
  value = bounded(st, value)
  if st.color and i <= 3 and st.link and old ~= 0 then
    local ratio = value / old
    for j = 1, 3 do
      st.values[j] = bounded(st, st.values[j] * ratio)
    end
  else
    st.values[i] = value
  end
  if st.color and st.lock and i <= 3 then
    local now = luminance(st.values)
    local scale = now > 0 and luminance(st.original) / now or 1
    for j = 1, 3 do
      st.values[j] = bounded(st, st.values[j] * scale)
    end
  end
end

function M.open(opts, color_only)
  local st = session(opts, color_only)
  local buf = vim.api.nvim_create_buf(false, true)
  st.ui_buf = buf
  vim.bo[buf].bufhidden = "wipe"
  st.win = vim.api.nvim_open_win(buf, true, {
    relative = "editor",
    row = 1,
    col = 2,
    width = math.min(58, vim.o.columns - 4),
    height = 12,
    style = "minimal",
    border = "rounded",
    title = " shader-peek tune ",
  })
  local function close()
    if vim.api.nvim_win_is_valid(st.win) then
      vim.api.nvim_win_close(st.win, true)
    end
  end
  local function map(key, fn)
    vim.keymap.set("n", key, function()
      local ok, err = pcall(fn)
      if not ok then
        vim.notify(tostring(err):gsub("^.*: ", ""), vim.log.levels.ERROR)
      end
    end, { buffer = buf, nowait = true, silent = true })
  end
  local function adjust(delta)
    local values = st.mode == "HSV" and st.idx <= 3 and rgb_to_hsv(st.values) or st.values
    local step = st.mode == "HSV" and st.idx == 1 and delta * 360 or delta
    set_value(st, values[st.idx] + step)
    render(st)
  end
  map("h", function() adjust(-st.cfg.step) end)
  map("l", function() adjust(st.cfg.step) end)
  map("H", function() adjust(-st.cfg.fine_step) end)
  map("L", function() adjust(st.cfg.fine_step) end)
  map("j", function()
    st.idx = st.idx % #st.values + 1
    render(st)
  end)
  map("k", function()
    st.idx = (st.idx - 2) % #st.values + 1
    render(st)
  end)
  map("m", function()
    if st.color then
      st.mode = st.mode == "RGB" and "HSV" or "RGB"
      render(st)
    end
  end)
  map("p", function()
    st.link = not st.link
    render(st)
  end)
  map("b", function()
    st.lock = not st.lock
    render(st)
  end)
  map("e", function()
    vim.ui.input({ prompt = "数值: " }, function(input)
      if input == nil then
        return
      end
      local value = tonumber(input)
      if not finite(value) then
        vim.notify("shader-peek.tune: 数值无效", vim.log.levels.ERROR)
        return
      end
      set_value(st, value)
      render(st)
    end)
  end)
  map("x", function()
    if not st.color then
      return
    end
    vim.ui.input({ prompt = "sRGB Hex (#RRGGBB): " }, function(input)
      if input == nil then
        return
      end
      local hex = input:match("^#?(%x%x%x%x%x%x)$")
      if not hex then
        vim.notify("shader-peek.tune: Hex 无效", vim.log.levels.ERROR)
        return
      end
      for i = 1, 3 do
        local byte = tonumber(hex:sub(i * 2 - 1, i * 2), 16)
        st.values[i] = bounded(st, srgb_to_linear(byte / 255))
      end
      render(st)
    end)
  end)
  map("<CR>", function()
    commit(st)
    close()
  end)
  map("q", close)
  map("<Esc>", close)
  render(st)
  return st.win
end

function M.register(opts)
  vim.api.nvim_create_user_command("ShaderPeekColor", function()
    M.open(opts, true)
  end, { desc = "交互调色" })
  vim.api.nvim_create_user_command("ShaderPeekCopy", function()
    M.copy(opts)
  end, { desc = "复制线性颜色" })
  vim.api.nvim_create_user_command("ShaderPeekPaste", function()
    M.paste(opts)
  end, { desc = "粘贴线性颜色" })
  vim.api.nvim_create_user_command("ShaderPeekTune", function()
    M.open(opts, false)
  end, { desc = "调节字面量" })
end

return M
