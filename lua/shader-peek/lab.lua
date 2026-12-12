local probe = require('shader-peek.probe')
local eval = require('shader-peek.eval')
local curve = require('shader-peek.curve')
local M = {}

local builtin = {
  center = { uv = { 0.5, 0.5, 0, 0 }, nDotL = 0.5, time = 0 },
  edge = { uv = { 1, 1, 0, 0 }, nDotL = 1, time = 0 },
  lit = { nDotL = 1 },
  unlit = { nDotL = 0 },
}
local current = { preset = nil }
local panels = {}

local function settings(key, opts)
  local global = vim.g.shader_peek_probe or {}
  local merged = vim.deepcopy(global[key] or {})
  for k, v in pairs(opts or {}) do merged[k] = vim.deepcopy(v) end
  return merged
end

local function finite(x)
  return type(x) == 'number' and x == x and x ~= math.huge and x ~= -math.huge
end

function M.format_value(value)
  if type(value) == 'table' then
    local out = {}
    for _, v in ipairs(value) do out[#out + 1] = M.format_value(v) end
    return '(' .. table.concat(out, ',') .. ')'
  end
  return string.format('%.4f', value):gsub('0+$', ''):gsub('%.$', '')
end

function M.parse_value(text)
  if type(text) ~= 'string' then return { ok = false, reason = 'expected text' } end
  local tuple = text:match('^%s*%((.-)%)%s*$')
  if tuple and tuple:find(',', 1, true) then text = 'float' .. select(2, tuple:gsub(',', '')) + 1 .. '(' .. tuple .. ')' end
  return eval.eval_text(text)
end

function M.presets()
  local global = vim.g.shader_peek_probe or {}
  local presets = vim.deepcopy(builtin)
  for name, values in pairs(global.presets or {}) do presets[name] = vim.deepcopy(values) end
  return presets
end
function M.preset_names()
  local names = vim.tbl_keys(M.presets())
  table.sort(names)
  return names
end
function M.state() return vim.deepcopy(current) end

function M.refresh(buf)
  local entry = require('shader-peek')
  if type(entry.refresh) ~= 'function' then return false, 'shader-peek.refresh 不可用' end
  entry.refresh(buf)
  return true
end

local render_probe
function M.set_input(name, value)
  if not probe.set_override(name, value) then return { ok = false, reason = '无效的输入名称或值' } end
  M.refresh(current.source)
  if render_probe then render_probe() end
  return { ok = true }
end
function M.apply_preset(name)
  local preset = M.presets()[name]
  if not preset then return { ok = false, reason = '未知预设: ' .. tostring(name) } end
  if not probe.set_overrides(preset) then return { ok = false, reason = '预设含无效输入: ' .. name } end
  current.preset = name
  M.refresh(current.source)
  if render_probe then render_probe() end
  return { ok = true, name = name }
end
function M.next_preset(delta)
  local names = M.preset_names()
  if #names == 0 then return { ok = false, reason = '没有预设' } end
  local index = 0
  for i, name in ipairs(names) do if name == current.preset then index = i end end
  return M.apply_preset(names[(index - 1 + (delta or 1)) % #names + 1])
end
function M.restore()
  probe.clear_overrides()
  current.preset = nil
  M.refresh(current.source)
  if render_probe then render_probe() end
  return { ok = true }
end

local function env_for(x, variable, extra)
  local env = probe.inputs(current.source)
  for k, v in pairs(extra or {}) do env[k] = v end
  env[variable or 'x'] = x
  return env
end
local function evaluate(expr, env)
  local result = eval.eval_text(expr, env)
  if not result.ok then return nil, result.reason end
  if not finite(result.value) then return nil, '表达式必须产生有限标量' end
  return result.value
end
function M.slope(expr, x, opts)
  opts = opts or {}
  local lo, hi = opts.x_min or 0, opts.x_max or 1
  local h = (hi - lo) * 0.001
  if h <= 0 then return { ok = false, reason = '无效的 x 范围' } end
  local y, reason = evaluate(expr, env_for(x, opts.variable, opts.values))
  if not y then return { ok = false, reason = reason } end
  local a, b = math.max(lo, x - h), math.min(hi, x + h)
  local ya, ea = evaluate(expr, env_for(a, opts.variable, opts.values))
  local yb, eb = evaluate(expr, env_for(b, opts.variable, opts.values))
  if not ya or not yb or a == b then return { ok = false, y = y, reason = ea or eb or '无法计算斜率' } end
  return { ok = true, y = y, slope = (yb - ya) / (b - a) }
end

function M.plot(opts)
  opts = settings('plot', opts)
  local cols, rows = opts.cols or 40, opts.rows or 4
  local lo, hi = opts.x_min or 0, opts.x_max or 1
  local x = opts.x or (lo + hi) / 2
  local curves = opts.curves or { { label = 'x', expr = 'x' } }
  if not finite(lo) or not finite(hi) or hi <= lo or not finite(x) or not finite(cols) or not finite(rows) or cols < 1 or rows < 1 or cols > 160 or rows > 40 then
    return { ok = false, reason = '无效的绘图范围或尺寸' }
  end
  cols, rows = math.floor(cols), math.floor(rows)
  x = math.max(lo, math.min(hi, x))
  local series, legend, result = {}, {}, {}
  local ymin, ymax = math.huge, -math.huge
  for i, item in ipairs(curves) do
    local expr = item.expr
    if type(expr) ~= 'string' then return { ok = false, reason = '缺少表达式' } end
    local ys = {}
    for n = 1, cols * 2 do
      local px = lo + (hi - lo) * (n - 1) / (cols * 2 - 1)
      local y = evaluate(expr, env_for(px, opts.variable, opts.values))
      if y then ys[n] = y; ymin = math.min(ymin, y); ymax = math.max(ymax, y) end
    end
    series[i] = { ys = ys }
    legend[i] = { label = item.label or expr, expr = expr }
    local s = M.slope(expr, x, { x_min = lo, x_max = hi, variable = opts.variable, values = opts.values })
    result[i] = { label = item.label or expr, y = s.y, slope = s.slope, reason = s.reason }
  end
  if ymin == math.huge then return { ok = false, reason = '所有采样均无法求值' } end
  if ymin == ymax then ymin, ymax = ymin - 0.5, ymax + 0.5 end
  local lines, owners = curve.braille_multi(series, ymin, ymax, cols, rows)
  return { ok = true, lines = lines, series = series, owners = owners, legend = legend, y_min = ymin, y_max = ymax,
    cursor = { x = x, col = math.min(cols - 1, math.floor((x - lo) / (hi - lo) * cols)), rows = result } }
end

function M.sweep(opts)
  opts = settings('sweep', opts)
  local expr, var = opts.expr or 'pow(x,k)', opts.var or 'k'
  local from, to, steps, x = opts.from or 1, opts.to or 3, opts.steps or 3, opts.x or 0.5
  if type(expr) ~= 'string' or type(var) ~= 'string' or not var:match('^[%a_][%w_]*$') or var == 'x' or not finite(from) or not finite(to) or not finite(x) or not finite(steps) or steps < 2 or steps > 200 or steps % 1 ~= 0 then
    return { ok = false, reason = '无效的扫描参数' }
  end
  local out, values = {}, {}
  for i = 1, steps do
    local v = from + (to - from) * (i - 1) / (steps - 1)
    local env = env_for(x, 'x', opts.values)
    env[var] = v
    local y, reason = evaluate(expr, env)
    if not y then return { ok = false, reason = reason } end
    out[i], values[i] = { value = v, result = y }, y
  end
  local up, down = true, true
  for i = 2, #values do up = up and values[i] >= values[i - 1]; down = down and values[i] <= values[i - 1] end
  local trend = up and down and '→' or up and '↑' or down and '↓' or '↕'
  return { ok = true, expr = expr, var = var, x = x, rows = out, trend = trend, spark = curve.sparkline(values) }
end
function M.sweep_lines(r)
  local lines = { 'sweep: ' .. r.expr .. '  x=' .. M.format_value(r.x), r.trend .. ' ' .. r.spark }
  for _, row in ipairs(r.rows) do lines[#lines + 1] = r.var .. '=' .. M.format_value(row.value) .. ' → ' .. M.format_value(row.result) end
  return lines
end

local reference = {
  { '插值', 'saturate', 'saturate(x)', '限制到 0..1', 'saturate(x)' },
  { '插值', 'smoothstep', 'smoothstep(edge0, edge1, x)', '平滑过渡；端点不能相同', 'smoothstep(0,1,x)' },
  { '插值', 'step', 'step(edge, x)', '硬阈值', 'step(0.5,x)' },
  { '插值', 'lerp', 'lerp(a, b, t)', '线性插值', 'lerp(0,1,x)' },
  { '插值', 'mix', 'mix(a, b, t)', '线性插值', 'mix(0,1,x)' },
  { '数学', 'pow', 'pow(x, y)', '幂；注意定义域', 'pow(x,2)' },
  { '数学', 'sqrt', 'sqrt(x)', '平方根；x 非负', 'sqrt(x)' },
  { '数学', 'abs', 'abs(x)', '绝对值', 'abs(x)' },
  { '数学', 'sin', 'sin(x)', '弧度正弦', 'sin(x)' },
  { '数学', 'cos', 'cos(x)', '弧度余弦', 'cos(x)' },
  { '数学', 'exp', 'exp(x)', '自然指数', 'exp(x)' },
  { '数学', 'log', 'log(x)', '自然对数；x 必须大于零', 'log(x)' },
  { '数学', 'frac', 'frac(x)', '小数部分', 'frac(x)' },
  { '数学', 'clamp', 'clamp(x, lo, hi)', '限制范围', 'clamp(x,0,1)' },
}
function M.functions()
  local out = {}
  for _, f in ipairs(reference) do out[#out + 1] = { group = f[1], name = f[2], signature = f[3], note = f[4], expr = f[5], x_min = 0, x_max = 1 } end
  return out
end
function M.func_lines()
  local lines = { '函数速查：回车绘图，q 关闭' }
  for _, f in ipairs(M.functions()) do lines[#lines + 1] = f.group .. '  ' .. f.signature .. '  ' .. f.note end
  return lines
end

local function window(lines, title)
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = 'wipe'
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  local width = math.max(1, math.min(80, vim.o.columns - 4))
  local height = math.max(1, math.min(#lines, vim.o.lines - 4))
  local win = vim.api.nvim_open_win(buf, true, { relative = 'editor', width = width, height = height, row = 1, col = math.max(0, math.floor((vim.o.columns - width) / 2)), style = 'minimal', border = 'single', title = title })
  vim.keymap.set('n', 'q', function() if vim.api.nvim_win_is_valid(win) then vim.api.nvim_win_close(win, true) end end, { buffer = buf })
  panels[#panels + 1] = { buf = buf, win = win }
  return { buf = buf, win = win }
end
local function replace_lines(buf, lines)
  if vim.api.nvim_buf_is_valid(buf) then
    vim.bo[buf].modifiable = true
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    vim.bo[buf].modifiable = false
  end
end
local panel
render_probe = function()
  if not panel or not vim.api.nvim_buf_is_valid(panel.buf) then return end
  local lines = { 'preset: ' .. (current.preset or '(无)'), '回车编辑  a 新增  ]/[ 预设  r 刷新  R 恢复  q 关闭' }
  local inputs = probe.inputs(current.source)
  local names = vim.tbl_keys(inputs); table.sort(names)
  for _, name in ipairs(names) do lines[#lines + 1] = name .. ' = ' .. M.format_value(inputs[name]) end
  replace_lines(panel.buf, lines)
end
function M.open_probe()
  current.source = vim.api.nvim_get_current_buf()
  panel = window({ 'probe' }, 'Probe')
  render_probe()
  vim.keymap.set('n', '<CR>', function()
    local line = vim.api.nvim_get_current_line()
    local name, value = line:match('^([%a_][%w_]*) = (.+)$')
    if not name then return end
    vim.ui.input({ prompt = name .. ' = ', default = value }, function(text)
      if not text then return end
      local parsed = M.parse_value(text)
      if parsed.ok then local r = M.set_input(name, parsed.value); if not r.ok then vim.notify(r.reason, vim.log.levels.ERROR) end
      else vim.notify(parsed.reason, vim.log.levels.ERROR) end
    end)
  end, { buffer = panel.buf })
  vim.keymap.set('n', 'a', function()
    vim.ui.input({ prompt = '输入名称: ' }, function(name)
      if not name or name == '' then return end
      vim.ui.input({ prompt = name .. ' = ' }, function(text)
        if not text then return end
        local parsed = M.parse_value(text)
        local result = parsed.ok and M.set_input(name, parsed.value) or parsed
        if not result.ok then vim.notify(result.reason, vim.log.levels.ERROR) end
      end)
    end)
  end, { buffer = panel.buf })
  vim.keymap.set('n', ']', function() M.next_preset(1) end, { buffer = panel.buf })
  vim.keymap.set('n', '[', function() M.next_preset(-1) end, { buffer = panel.buf })
  vim.keymap.set('n', 'r', function() M.refresh(current.source); render_probe() end, { buffer = panel.buf })
  vim.keymap.set('n', 'R', M.restore, { buffer = panel.buf })
  return panel
end
local function plot_lines(p)
  local lines = { 'Plot  x=' .. M.format_value(p.cursor.x) .. '  y=[' .. M.format_value(p.y_min) .. ',' .. M.format_value(p.y_max) .. ']', 'h/l 移动游标  q 关闭' }
  vim.list_extend(lines, p.lines)
  lines[#lines + 1] = string.rep(' ', p.cursor.col) .. '^'
  for _, row in ipairs(p.cursor.rows) do lines[#lines + 1] = row.label .. ': y=' .. (row.y and M.format_value(row.y) or '?') .. ' dy/dx=' .. (row.slope and M.format_value(row.slope) or '?') .. (row.reason and ' (' .. row.reason .. ')' or '') end
  for i, entry in ipairs(p.legend) do
    lines[#lines + 1] = i .. ': ' .. entry.label .. ' = ' .. entry.expr
    local individual = curve.braille_multi({ p.series[i] }, p.y_min, p.y_max, vim.fn.strchars(p.lines[1]), #p.lines)
    vim.list_extend(lines, individual)
  end
  return lines
end
function M.open_plot(opts)
  opts = settings('plot', opts)
  local p = M.plot(opts)
  if not p.ok then vim.notify(p.reason, vim.log.levels.ERROR); return p end
  local view = window(plot_lines(p), 'Plot')
  for _, key in ipairs({ 'h', 'l' }) do
    vim.keymap.set('n', key, function()
      local step = ((opts.x_max or 1) - (opts.x_min or 0)) / (opts.cols or 40)
      opts.x = p.cursor.x + (key == 'h' and -step or step)
      p = M.plot(opts)
      if p.ok then replace_lines(view.buf, plot_lines(p)) end
    end, { buffer = view.buf })
  end
  return view
end
function M.open_sweep(opts)
  local result = M.sweep(opts)
  if not result.ok then vim.notify(result.reason, vim.log.levels.ERROR); return result end
  return window(M.sweep_lines(result), 'Sweep')
end
function M.open_functions()
  local view = window(M.func_lines(), 'Functions')
  vim.keymap.set('n', '<CR>', function()
    local item = M.functions()[vim.api.nvim_win_get_cursor(0)[1] - 1]
    if item then M.open_plot({ curves = { { label = item.name, expr = item.expr } }, x_min = item.x_min, x_max = item.x_max }) end
  end, { buffer = view.buf })
  return view
end
function M.reset()
  for _, view in ipairs(panels) do if vim.api.nvim_win_is_valid(view.win) then vim.api.nvim_win_close(view.win, true) end end
  panels, panel, current = {}, nil, { preset = nil }
end
function M.register()
  local function command(name, callback, opts) vim.api.nvim_create_user_command('ShaderPeek' .. name, callback, opts or {}) end
  command('Probe', M.open_probe)
  command('ProbePreset', function(a) local r = M.apply_preset(a.args); if not r.ok then vim.notify(r.reason, vim.log.levels.ERROR) end end, { nargs = 1, complete = function() return M.preset_names() end })
  command('ProbeRefresh', function() M.refresh(current.source) end)
  command('ProbeRestore', M.restore)
  command('Plot', function(a)
    local curves = {}
    for _, expr in ipairs(a.fargs) do curves[#curves + 1] = { expr = expr, label = expr } end
    M.open_plot(#curves > 0 and { curves = curves } or nil)
  end, { nargs = '*' })
  command('Sweep', function(a)
    if #a.fargs == 0 then M.open_sweep(); return end
    if #a.fargs ~= 5 then vim.notify('用法: ShaderPeekSweep 表达式 变量 起点 终点 步数', vim.log.levels.ERROR); return end
    local from, to, steps = tonumber(a.fargs[3]), tonumber(a.fargs[4]), tonumber(a.fargs[5])
    if not from or not to or not steps then vim.notify('扫描范围和步数必须是数字', vim.log.levels.ERROR); return end
    M.open_sweep({ expr = a.fargs[1], var = a.fargs[2], from = from, to = to, steps = steps })
  end, { nargs = '*' })
  command('Functions', M.open_functions)
end
return M
