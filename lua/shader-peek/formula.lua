-- 公式解释：逐步代入、向量关系、可复制的 LaTeX 文本。
-- 预览默认关闭。打开浮窗不会跟踪光标；只有显式打开预览才挂 CursorMoved。
local M = {}

local GROUP = "shader_peek_formula"
local DEFAULTS = {
  precision = 4,
  angle_unit = "deg", -- "deg" | "rad"
  preview = false,
}

local current = nil
local current_source = nil
local preview_on = false

local OPS = {
  ["+"] = { p = 1, a = "left" },
  ["-"] = { p = 1, a = "left" },
  ["*"] = { p = 2, a = "left" },
  ["/"] = { p = 2, a = "left" },
  ["%"] = { p = 2, a = "left" },
}
local RIGHT_OPS = { ["^"] = { p = 3, a = "right" } }

---@param opts table|nil
---@return table
function M.config(opts)
  if opts ~= nil then
    if type(opts) ~= "table" then
      error("shader-peek.formula: config expects a table", 0)
    end
    local merged = vim.tbl_deep_extend("force", vim.deepcopy(DEFAULTS), opts)
    merged._global = nil
    if merged.angle_unit ~= "deg" and merged.angle_unit ~= "rad" then
      error("shader-peek.formula: angle_unit must be 'deg' or 'rad'", 0)
    end
    if type(merged.precision) ~= "number" or merged.precision < 0 or merged.precision > 12 then
      error("shader-peek.formula: precision must be a number from 0 to 12", 0)
    end
    merged.precision = math.floor(merged.precision)
    merged.preview = merged.preview == true
    current = merged
    current_source = "explicit"
    preview_on = merged.preview
    return vim.deepcopy(merged)
  end
  local global = vim.g.shader_peek_formula
  if type(global) == "table" then
    if current_source ~= "global" or not vim.deep_equal(current and current._global or {}, global) then
      local merged = M.config(global)
      current_source = "global"
      current._global = vim.deepcopy(global)
      return merged
    end
  elseif current == nil then
    current = vim.deepcopy(DEFAULTS)
    current_source = "default"
    preview_on = false
  end
  return vim.deepcopy(current)
end

local function cfg()
  return M.config()
end

local function eval_mod()
  return require("shader-peek.eval")
end

---@param value number
---@return string
local function fmt_number(value)
  local text = string.format("%." .. cfg().precision .. "f", value)
  text = text:gsub("(%..-)0+$", "%1"):gsub("%.$", "")
  if text == "-0" then
    return "0"
  end
  return text
end

---@param value any
---@return string
local function fmt_value(value)
  if type(value) == "number" then
    return fmt_number(value)
  end
  if type(value) == "table" then
    local parts = {}
    for i, v in ipairs(value) do
      parts[i] = type(v) == "number" and fmt_number(v) or tostring(v)
    end
    return "(" .. table.concat(parts, ", ") .. ")"
  end
  return tostring(value)
end

local function is_vector(value)
  return type(value) == "table"
    and #value > 0
    and (function()
      for _, v in ipairs(value) do
        if type(v) ~= "number" then
          return false
        end
      end
      return true
    end)()
end

---@param text string
---@return string
local function latex_escape(text)
  return (text:gsub("([\\%%&_#{}])", "\\%1"))
end

-- ---------------------------------------------------------------------------
-- 表达式树：只为解释和 LaTeX 服务，数值仍交给 eval.lua。
-- ---------------------------------------------------------------------------

local function node(kind, fields)
  fields.kind = kind
  return fields
end

local function strip_comments(text)
  local out = text:gsub("/%*.-%*/", function(m)
    return string.rep(" ", #m)
  end)
  return (out:gsub("//[^\n]*", ""))
end

local function read_number(text, i)
  local n = #text
  if text:sub(i, i + 1):match("^0[xX]") and text:sub(i + 2, i + 2):match("[%da-fA-F]") then
    local j = i + 2
    while j <= n and text:sub(j, j):match("[%da-fA-F]") do
      j = j + 1
    end
    while j <= n and text:sub(j, j):match("[uUlL]") do
      j = j + 1
    end
    return text:sub(i, j - 1), j
  end
  local j = i
  while j <= n and text:sub(j, j):match("%d") do
    j = j + 1
  end
  if j <= n and text:sub(j, j) == "." and text:sub(j + 1, j + 1):match("%d") then
    j = j + 1
    while j <= n and text:sub(j, j):match("%d") do
      j = j + 1
    end
  end
  if j == i then
    return nil, i
  end
  if j <= n and text:sub(j, j):match("[eE]") and text:sub(j + 1, j + 1):match("[%d+-]") then
    local k = j + 1
    if text:sub(k, k):match("[+-]") then
      k = k + 1
    end
    if text:sub(k, k):match("%d") then
      while k <= n and text:sub(k, k):match("%d") do
        k = k + 1
      end
      j = k
    end
  end
  if j <= n and text:sub(j, j):match("[fFhHlL]") then
    j = j + 1
  end
  return text:sub(i, j - 1), j
end

local function tokenize(text)
  local tokens = {}
  local i, n = 1, #text
  while i <= n do
    local ch = text:sub(i, i)
    if ch:match("%s") then
      i = i + 1
    elseif text:sub(i, i + 1) == "/*" or text:sub(i, i + 1) == "//" then
      return nil, "comment left inside expression"
    elseif ch:match("%d") or (ch == "." and text:sub(i + 1, i + 1):match("%d")) then
      local literal, next_i = read_number(text, i)
      if not literal then
        return nil, "bad number"
      end
      tokens[#tokens + 1] = { kind = "number", text = literal }
      i = next_i
    elseif ch:match("[%a_]") then
      local s = i
      i = i + 1
      while i <= n and text:sub(i, i):match("[%w_]") do
        i = i + 1
      end
      tokens[#tokens + 1] = { kind = "name", text = text:sub(s, i - 1) }
    elseif ch == "." then
      tokens[#tokens + 1] = { kind = "dot", text = "." }
      i = i + 1
    elseif OPS[ch] or RIGHT_OPS[ch] or ch == "(" or ch == ")" or ch == "," then
      tokens[#tokens + 1] = { kind = "punct", text = ch }
      i = i + 1
    else
      return nil, "unsupported character '" .. ch .. "'"
    end
  end
  return tokens
end

local Parser = {}
Parser.__index = Parser

function Parser.new(tokens)
  return setmetatable({ tokens = tokens, pos = 1 }, Parser)
end

function Parser:peek()
  return self.tokens[self.pos]
end

function Parser:take()
  local tok = self.tokens[self.pos]
  self.pos = self.pos + 1
  return tok
end

function Parser:parse(min_prec)
  local left, err = self:prefix()
  if not left then
    return nil, err
  end
  while true do
    local tok = self:peek()
    local op = tok and (OPS[tok.text] or RIGHT_OPS[tok.text])
    if not op or op.p < min_prec then
      break
    end
    self:take()
    local next_prec = op.a == "right" and op.p or op.p + 1
    local right, right_err = self:parse(next_prec)
    if not right then
      return nil, right_err or ("missing right side of '" .. tok.text .. "'")
    end
    left = node("binary", { op = tok.text, left = left, right = right })
  end
  return left
end

function Parser:prefix()
  local tok = self:take()
  if not tok then
    return nil, "unexpected end"
  end
  if tok.text == "+" or tok.text == "-" then
    local arg = self:parse(4)
    if not arg then
      return nil, "missing operand"
    end
    return node("unary", { op = tok.text, arg = arg })
  end
  if tok.kind == "number" then
    return node("number", { text = tok.text })
  end
  if tok.kind == "name" then
    return self:finish_name(tok.text)
  end
  if tok.text == "(" then
    local inner = self:parse(1)
    if not inner or not self:peek() or self:peek().text ~= ")" then
      return nil, "unclosed '('"
    end
    self:take()
    return node("group", { arg = inner })
  end
  return nil, "cannot read '" .. tok.text .. "'"
end

function Parser:finish_name(name)
  local tok = self:peek()
  if tok and tok.text == "(" then
    self:take()
    local args = {}
    if not self:peek() or self:peek().text ~= ")" then
      while true do
        local arg = self:parse(1)
        if not arg then
          return nil, "bad argument of " .. name
        end
        args[#args + 1] = arg
        local sep = self:peek()
        if sep and sep.text == "," then
          self:take()
        else
          break
        end
      end
    end
    if not self:peek() or self:peek().text ~= ")" then
      return nil, "unclosed call " .. name
    end
    self:take()
    return self:finish_postfix(node("call", { name = name, args = args }))
  end
  return self:finish_postfix(node("name", { name = name }))
end

function Parser:finish_postfix(base)
  local tok = self:peek()
  if tok and tok.kind == "dot" then
    self:take()
    local field = self:take()
    if not field or field.kind ~= "name" then
      return nil, "missing swizzle"
    end
    return self:finish_postfix(node("swizzle", { arg = base, field = field.text }))
  end
  return base
end

---@param text string
---@return table|nil, string|nil
local function parse_expr(text)
  local tokens, err = tokenize(strip_comments(text))
  if not tokens then
    return nil, err
  end
  if #tokens == 0 then
    return nil, "empty expression"
  end
  local parser = Parser.new(tokens)
  local tree, parse_err = parser:parse(1)
  if not tree then
    return nil, parse_err or "cannot parse expression"
  end
  if parser:peek() then
    return nil, "unexpected '" .. parser:peek().text .. "'"
  end
  return tree
end

local function source_of(tree)
  if tree.kind == "number" or tree.kind == "name" then
    return tree.text or tree.name
  end
  if tree.kind == "unary" then
    return tree.op .. source_of(tree.arg)
  end
  if tree.kind == "group" then
    return "(" .. source_of(tree.arg) .. ")"
  end
  if tree.kind == "binary" then
    return source_of(tree.left) .. " " .. tree.op .. " " .. source_of(tree.right)
  end
  if tree.kind == "swizzle" then
    return source_of(tree.arg) .. "." .. tree.field
  end
  local args = {}
  for i, arg in ipairs(tree.args) do
    args[i] = source_of(arg)
  end
  return tree.name .. "(" .. table.concat(args, ", ") .. ")"
end

local CALL_NOTES = {
  smoothstep = "两端之间的平滑插值，中点为 0.5",
  saturate = "夹到 [0, 1]",
  clamp = "夹到给定两端之间",
  lerp = "按第三个参数在前两个值之间插值",
  dot = "对应分量乘积之和",
  length = "分量平方和的平方根",
  distance = "两点之差的长度",
  normalize = "除以自身长度；零向量没有方向",
  cross = "只对两个三维向量有定义",
  reflect = "按法线反射入射方向",
  pow = "左边为底，右边为指数",
}

local function walk(tree, steps, failed)
  if failed[1] then
    return nil
  end
  local function child(part)
    local value = walk(part, steps, failed)
    if value == nil then
      failed[1] = failed[1] or "无法计算"
    end
    return value
  end

  if tree.kind == "number" then
    local res = eval_mod().eval_text(tree.text)
    if not res.ok then
      failed[1] = res.reason or ("无法读取 " .. tree.text)
      return nil
    end
    steps[#steps + 1] = tree.text .. " = " .. fmt_value(res.value)
    return res.value
  end
  if tree.kind == "name" then
    local res = eval_mod().eval_text(tree.name)
    if not res.ok then
      failed[1] = "未知标识符 " .. tree.name .. "，没有代入值"
      return nil
    end
    steps[#steps + 1] = tree.name .. " = " .. fmt_value(res.value)
    return res.value
  end
  if tree.kind == "group" then
    return child(tree.arg)
  end
  if tree.kind == "unary" or tree.kind == "binary" or tree.kind == "call" or tree.kind == "swizzle" then
    local expr = source_of(tree)
    local shown = {}
    local function take(part)
      local value = child(part)
      if value == nil then
        return nil
      end
      if part.kind ~= "group" then
        shown[#shown + 1] = source_of(part) .. " = " .. fmt_value(value)
      end
      return value
    end
    if tree.kind == "unary" then
      if take(tree.arg) == nil then
        return nil
      end
    elseif tree.kind == "binary" then
      if take(tree.left) == nil or take(tree.right) == nil then
        return nil
      end
    elseif tree.kind == "swizzle" then
      if take(tree.arg) == nil then
        return nil
      end
    else
      for _, arg in ipairs(tree.args) do
        if take(arg) == nil then
          return nil
        end
      end
    end
    local res = eval_mod().eval_text(expr)
    if not res.ok then
      failed[1] = (res.reason or "无法计算") .. "：" .. expr
      return nil
    end
    local line = expr .. " = " .. fmt_value(res.value)
    if #shown > 0 then
      line = line .. "    （" .. table.concat(shown, "，") .. "）"
    end
    local note = tree.kind == "call" and CALL_NOTES[tree.name]
    if note then
      line = line .. "  — " .. note
    end
    steps[#steps + 1] = line
    return res.value
  end
  failed[1] = "不支持的表达式"
  return nil
end

---@param text string
---@return table
function M.inspect_text(text)
  if type(text) ~= "string" or vim.trim(text) == "" then
    return { ok = false, source = text or "", steps = {}, lines = {}, reason = "表达式为空" }
  end
  local tree, err = parse_expr(text)
  if not tree then
    return { ok = false, source = vim.trim(text), steps = {}, lines = {}, reason = err }
  end
  local steps, failed = {}, {}
  local value = walk(tree, steps, failed)
  local lines = { "公式  " .. vim.trim(text) }
  for i, step in ipairs(steps) do
    lines[#lines + 1] = string.format("%d. %s", i, step)
  end
  if failed[1] then
    lines[#lines + 1] = "停止  " .. failed[1]
    return {
      ok = false,
      source = vim.trim(text),
      steps = steps,
      lines = lines,
      reason = failed[1],
    }
  end
  lines[#lines + 1] = "结果  " .. fmt_value(value)
  return {
    ok = true,
    source = vim.trim(text),
    value = value,
    steps = steps,
    lines = lines,
  }
end

local function as_vector(text, label)
  local res = eval_mod().eval_text(text)
  if not res.ok then
    return nil, (res.reason or "无法计算") .. "：" .. label
  end
  if not is_vector(res.value) then
    return nil, label .. " 不是向量"
  end
  return res.value
end

local function length_of(vec)
  local sum = 0
  for _, v in ipairs(vec) do
    sum = sum + v * v
  end
  return math.sqrt(sum)
end

---@param left string
---@param right string
---@return table
function M.analyze_text(left, right)
  local a, a_err = as_vector(left, "左向量")
  if not a then
    return { ok = false, lines = { "停止  " .. a_err }, reason = a_err }
  end
  local b, b_err = as_vector(right, "右向量")
  if not b then
    return { ok = false, lines = { "停止  " .. b_err }, reason = b_err }
  end
  if #a ~= #b then
    local reason = string.format("两个向量宽度不同：%d 与 %d", #a, #b)
    return { ok = false, lines = { "停止  " .. reason }, reason = reason }
  end
  local la, lb = length_of(a), length_of(b)
  if la == 0 or lb == 0 then
    local reason = "零向量没有方向，不能计算夹角、投影或归一化"
    return {
      ok = false,
      left = { value = a, length = la, normalized = false },
      right = { value = b, length = lb, normalized = false },
      lines = { "停止  " .. reason },
      reason = reason,
    }
  end
  local dot = 0
  for i = 1, #a do
    dot = dot + a[i] * b[i]
  end
  local cos_theta = math.max(-1, math.min(1, dot / (la * lb)))
  local radians = math.acos(cos_theta)
  local unit = cfg().angle_unit
  local angle = unit == "rad" and radians or math.deg(radians)
  local proj = {}
  for i = 1, #a do
    proj[i] = (dot / (lb * lb)) * b[i]
  end
  local function side(label, text, vec, len)
    local state = math.abs(len - 1) <= 1e-3 and "已归一化" or "未归一化"
    return string.format("%s  %s  长度 %s  %s", label, text, fmt_number(len), state)
  end
  local lines = {
    side("左", left, a, la),
    side("右", right, b, lb),
    "点积  " .. fmt_number(dot),
    string.format("夹角  %s %s", fmt_number(angle), unit),
    "左在右上的投影  " .. fmt_value(proj),
  }
  return {
    ok = true,
    left = { value = a, length = la, normalized = math.abs(la - 1) <= 1e-3 },
    right = { value = b, length = lb, normalized = math.abs(lb - 1) <= 1e-3 },
    dot = dot,
    angle = angle,
    angle_unit = unit,
    projection = proj,
    lines = lines,
  }
end

-- ---------------------------------------------------------------------------
-- LaTeX：输出文本，不输出图片。
-- ---------------------------------------------------------------------------

local function latex_of(tree)
  if tree.kind == "number" then
    return latex_escape(tree.text)
  end
  if tree.kind == "name" then
    return latex_escape(tree.name)
  end
  if tree.kind == "group" then
    return "\\left(" .. latex_of(tree.arg) .. "\\right)"
  end
  if tree.kind == "unary" then
    return tree.op .. latex_of(tree.arg)
  end
  if tree.kind == "binary" then
    -- 分数的分子分母自带分组，源码里仅为除法加的括号不再重复。
    local function operand(part)
      if tree.op == "/" and part.kind == "group" then
        return latex_of(part.arg)
      end
      return latex_of(part)
    end
    local l, r = operand(tree.left), operand(tree.right)
    if tree.op == "/" then
      return "\\frac{" .. l .. "}{" .. r .. "}"
    end
    if tree.op == "*" then
      return l .. " \\cdot " .. r
    end
    if tree.op == "^" then
      return l .. "^{" .. r .. "}"
    end
    return l .. " " .. tree.op .. " " .. r
  end
  if tree.kind == "swizzle" then
    return latex_of(tree.arg) .. "." .. tree.field
  end
  local args = {}
  for i, arg in ipairs(tree.args) do
    args[i] = latex_of(arg)
  end
  local rendered = "\\left(" .. table.concat(args, ", ") .. "\\right)"
  local command = tree.name:match("^float[2-4]$") and "mathrm" or "operatorname"
  return "\\" .. command .. "{" .. tree.name .. "}" .. rendered
end

---@param text string
---@return string
function M.to_latex(text)
  if type(text) ~= "string" or vim.trim(text) == "" then
    return ""
  end
  local tree = parse_expr(text)
  if not tree then
    return ""
  end
  return latex_of(tree)
end

---@param lines string[]
---@return { row: integer, latex: string }[]
function M.extract_latex_from_lines(lines)
  local found = {}
  for row, line in ipairs(lines or {}) do
    local comments = {}
    for block in line:gmatch("/%*(.-)%*/") do
      comments[#comments + 1] = block
    end
    local slash = line:find("//", 1, true)
    if slash then
      comments[#comments + 1] = line:sub(slash + 2)
    end
    for _, comment in ipairs(comments) do
      for body in comment:gmatch("%$%$(.-)%$%$") do
        if vim.trim(body) ~= "" then
          found[#found + 1] = { row = row, latex = vim.trim(body) }
        end
      end
      local without_display = comment:gsub("%$%$.-%$%$", "")
      for body in without_display:gmatch("%$(.-)%$") do
        if vim.trim(body) ~= "" then
          found[#found + 1] = { row = row, latex = vim.trim(body) }
        end
      end
    end
  end
  return found
end

-- ---------------------------------------------------------------------------
-- 光标上的表达式：优先 treesitter 的值表达式，解析器不可用时退回本行。
-- ---------------------------------------------------------------------------

local VALUE_NODES = {
  call_expression = true,
  binary_expression = true,
  parenthesized_expression = true,
  unary_expression = true,
  conditional_expression = true,
  cast_expression = true,
  field_expression = true,
  subscript_expression = true,
  number_literal = true,
  identifier = true,
}

local function expression_at_cursor()
  local bufnr = vim.api.nvim_get_current_buf()
  local pos = vim.api.nvim_win_get_cursor(0)
  local row, col = pos[1] - 1, pos[2]
  local line = vim.api.nvim_buf_get_lines(bufnr, row, row + 1, false)[1] or ""
  local ok_parser, parser = pcall(vim.treesitter.get_parser, bufnr)
  if ok_parser and parser then
    local tree = parser:parse()[1]
    if tree then
      local node_at = tree:root():named_descendant_for_range(row, col, row, col + 1)
        or tree:root():named_descendant_for_range(row, col, row, col)
      local cur = node_at
      local best = nil
      while cur do
        local ntype = cur:type()
        if ntype == "init_declarator" then
          break
        end
        if VALUE_NODES[ntype] then
          best = cur
        end
        -- 声明层不是表达式：停在它下面最外层的值节点。
        if ntype == "init_declarator" or ntype == "declaration" or ntype == "assignment_expression" then
          break
        end
        cur = cur:parent()
      end
      if best then
        local srow, scol, erow, ecol = best:range()
        if srow == erow then
          return vim.treesitter.get_node_text(best, bufnr), srow, scol, ecol
        end
        -- 跨行时只取光标这一行，避免把整段函数送去解释。
        local slice_end = (row == erow) and ecol or #line
        local slice_start = (row == srow) and scol or 0
        return line:sub(slice_start + 1, slice_end), row, slice_start, slice_end
      end
    end
  end
  local comment = line:find("//", 1, true)
  local body = comment and line:sub(1, comment - 1) or line
  local eq = body:find("=", 1, true)
  local expr = vim.trim(eq and body:sub(eq + 1) or body)
  expr = expr:gsub(";%s*$", "")
  return expr, row, 0, #line
end

-- ---------------------------------------------------------------------------
-- 浮窗。q / Esc 关闭。预览关闭时不监听 CursorMoved。
-- ---------------------------------------------------------------------------

local view = nil

local function close_view()
  if not view then
    return
  end
  pcall(vim.api.nvim_clear_autocmds, { group = GROUP, buffer = view.src })
  if view.win and vim.api.nvim_win_is_valid(view.win) then
    pcall(vim.api.nvim_win_close, view.win, true)
  end
  if view.buf and vim.api.nvim_buf_is_valid(view.buf) then
    pcall(vim.api.nvim_buf_delete, view.buf, { force = true })
  end
  view = nil
end

function M.close()
  close_view()
end

---@return integer|nil
function M.preview_win()
  if view and view.win and vim.api.nvim_win_is_valid(view.win) then
    return view.win
  end
  return nil
end

local function open_view(title, lines, mode)
  close_view()
  local bufnr = vim.api.nvim_create_buf(false, true)
  vim.bo[bufnr].bufhidden = "wipe"
  vim.bo[bufnr].filetype = "plain"
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)
  vim.bo[bufnr].modifiable = false
  local width = 48
  for _, line in ipairs(lines) do
    width = math.max(width, vim.fn.strdisplaywidth(line) + 2)
  end
  width = math.min(width, 100)
  local height = math.min(math.max(#lines, 1), 24)
  local win = vim.api.nvim_open_win(bufnr, false, {
    relative = "editor",
    width = width,
    height = height,
    row = 1,
    col = math.max(0, vim.o.columns - width - 2),
    style = "minimal",
    border = "rounded",
    title = " " .. title .. " ",
    title_pos = "center",
  })
  view = {
    buf = bufnr,
    win = win,
    src = vim.api.nvim_get_current_buf(),
    mode = mode,
  }
  vim.keymap.set("n", "q", function()
    M.close()
  end, { buffer = bufnr, nowait = true, silent = true })
  vim.keymap.set("n", "<Esc>", function()
    M.close()
  end, { buffer = bufnr, nowait = true, silent = true })
  M.sync_preview()
end

local function replace_view(lines)
  if not view or not vim.api.nvim_buf_is_valid(view.buf) then
    return
  end
  vim.bo[view.buf].modifiable = true
  vim.api.nvim_buf_set_lines(view.buf, 0, -1, false, lines)
  vim.bo[view.buf].modifiable = false
end

---@param enabled boolean
function M.set_preview(enabled)
  preview_on = enabled == true
  if current then
    current.preview = preview_on
  end
  M.sync_preview()
end

function M.sync_preview()
  if not view then
    return
  end
  pcall(vim.api.nvim_create_augroup, GROUP, { clear = false })
  pcall(vim.api.nvim_clear_autocmds, { group = GROUP, buffer = view.src })
  if not preview_on then
    return
  end
  vim.api.nvim_create_autocmd("CursorMoved", {
    group = GROUP,
    buffer = view.src,
    callback = function()
      if not view or not vim.api.nvim_win_is_valid(view.win) then
        return
      end
      local expr = expression_at_cursor()
      if view.mode == "inspect" then
        replace_view(M.inspect_text(expr).lines)
      else
        local latex = M.to_latex(expr)
        replace_view(latex == "" and { "（光标处没有可转换的表达式）" } or vim.split(latex, "\n", { plain = true }))
      end
    end,
  })
end

function M.inspect_cursor()
  local expr = expression_at_cursor()
  if expr == "" then
    vim.notify("shader-peek: 光标处没有表达式", vim.log.levels.INFO)
    return
  end
  local report = M.inspect_text(expr)
  open_view("formula inspect", report.lines, "inspect")
  if not report.ok then
    vim.notify("shader-peek: " .. report.reason, vim.log.levels.WARN)
  end
end

function M.formula_cursor()
  local expr = expression_at_cursor()
  local latex = M.to_latex(expr)
  if latex == "" then
    vim.notify("shader-peek: 光标处的表达式不能转成 LaTeX", vim.log.levels.WARN)
    return
  end
  open_view("formula latex", vim.split(latex, "\n", { plain = true }), "latex")
end

function M.copy_cursor()
  local expr = expression_at_cursor()
  local latex = M.to_latex(expr)
  if latex == "" then
    vim.notify("shader-peek: 没有可复制的 LaTeX", vim.log.levels.WARN)
    return
  end
  vim.fn.setreg("+", latex)
  vim.fn.setreg('"', latex)
  vim.notify("shader-peek: 已复制 LaTeX", vim.log.levels.INFO)
end

function M.extract_cursor()
  local bufnr = vim.api.nvim_get_current_buf()
  local found = M.extract_latex_from_lines(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false))
  if #found == 0 then
    vim.notify("shader-peek: 注释里没有 $...$ 或 $$...$$", vim.log.levels.INFO)
    return
  end
  local lines = {}
  for _, item in ipairs(found) do
    lines[#lines + 1] = string.format("L%d  %s", item.row, item.latex)
  end
  open_view("formula comments", lines, "extract")
end

local function define(name, fn, desc)
  vim.api.nvim_create_user_command(name, fn, { desc = desc })
end

---注册四条命令。重复调用会替换同名命令，不重复叠加。
function M.register()
  M.config()
  define("ShaderPeekInspect", function()
    M.inspect_cursor()
  end, "逐步解释并代入光标处的 shader 公式")
  define("ShaderPeekFormula", function()
    M.formula_cursor()
  end, "把光标处的 shader 表达式转成 LaTeX 文本并预览")
  define("ShaderPeekFormulaCopy", function()
    M.copy_cursor()
  end, "复制光标处表达式的 LaTeX 文本")
  define("ShaderPeekFormulaExtract", function()
    M.extract_cursor()
  end, "提取当前 buffer 注释中的 LaTeX 文本")
end

return M
