-- 调节层：<C-a>/<C-x> 智能步进、视觉模式多行调节、operatorfunc 重放。
--
-- 为什么不是 expr 映射：expr 映射求值时带 textlock，不能写 buffer；而浮点步进必须
-- 写回源码。所以这里用普通映射 + 回调：可调时走 operatorfunc（这样 `.` 能重放），
-- 不可调（整数 / hex / 无命中 / core 缺失）时用 :normal! 交回原生行为。
local M = {}

-- 最近一次调节参数，供 `.` 重放（重放不再经过映射）。
M._last = nil
M._pending = nil

local function termcodes(s)
  return vim.api.nvim_replace_termcodes(s, true, false, true)
end

---文本是不是浮点字面量（决定是否接管）。
---整数、hex、二进制、八进制一律返回 false，交给原生 <C-a>。
---@param text string|nil
---@return boolean
function M.is_float(text)
  if type(text) ~= "string" then
    return false
  end
  local t = text:gsub("^[+-]", "")
  t = t:gsub("[fFhH]$", "")
  if t == "" then
    return false
  end
  if t:match("^0[xX]") or t:match("^0[bB]") or t:match("^0[oO]") then
    return false
  end
  if t:match("^%d+$") then
    return false
  end
  return t:match("[%.eE]") ~= nil
end

---property 声明前缀里的数字（Range(0, 1) / Vector(...) 等参数）不是用户要调的
---值，只看默认真身；否则行首按 <C-a> 会被这些参数挡住。
---@param hit table
---@return boolean
local function digits_are_declaration_prefix(hit)
  return hit.item ~= nil and hit.item.kind == "property"
end

---在指定行列找可调分量。
---优先精确命中（光标落在分量 / 站点范围内部）；没有精确命中时，在同一行向右侧
---找 col_start >= col 的最近候选。边界保护：光标到命中的 col_start 之间若还夹着
---更近的、未被 treesitter 捕获的数字，则不越过它，交回原生 <C-a>（property 声明
---前缀里的 Range 参数例外，见上）。
---@param bufnr integer
---@param row integer 0-indexed
---@param col integer 0-indexed byte
---@return table|nil hit { item, comp?, index?, row, col_start, col_end, text }
function M.resolve_at(bufnr, row, col)
  local sp = require("shader-peek")
  local parse = sp.require_opt("shader-peek.parse")
  if not parse then
    return nil
  end
  local ok, items = pcall(parse.scan, bufnr, row + 1, row + 1)
  if not ok or type(items) ~= "table" then
    return nil
  end
  local line = vim.api.nvim_buf_get_lines(bufnr, row, row + 1, false)[1] or ""
  local function text_of(cs, ce)
    return line:sub(cs + 1, ce)
  end

  local exact_item
  local right
  local function consider(cand)
    if cand.row ~= row then
      return
    end
    if cand.col_start >= col and (not right or cand.col_start < right.col_start) then
      right = cand
    end
  end

  for _, item in ipairs(items) do
    local meta = item.meta or {}
    local comps = meta.components
    if type(comps) == "table" then
      for i, c in ipairs(comps) do
        local crow = c.row or row
        if crow == row then
          local cand = {
            item = item,
            comp = c,
            index = i,
            row = row,
            col_start = c.col_start,
            col_end = c.col_end,
            text = c.text or text_of(c.col_start, c.col_end),
          }
          if c.col_start <= col and col < c.col_end then
            return cand
          end
          consider(cand)
        end
      end
    end
    if item.row == row then
      local cand = {
        item = item,
        row = row,
        col_start = item.col_start,
        col_end = item.col_end,
        text = meta.text or text_of(item.col_start, item.col_end),
      }
      if item.col_start <= col and col < item.col_end and not exact_item then
        exact_item = cand
      end
      consider(cand)
    end
  end

  if exact_item then
    return exact_item
  end
  if not right then
    return nil
  end
  if right.col_start > col then
    local between = line:sub(col + 1, right.col_start)
    if between:find("%d") and not digits_are_declaration_prefix(right) then
      return nil
    end
  end
  return right
end

---@param hit table
---@return boolean
local function adjustable(hit)
  if not hit then
    return false
  end
  local meta = hit.item.meta or {}
  if meta.is_int then
    return false
  end
  return M.is_float(hit.text)
end

---写一块 buffer 文本。joined 为 true 时并入上一步 undo，只用于同一次
---operator() 调用内的多次写回（多行 visual）；跨按键始终分开成新的 undo 步。
local function write(bufnr, row, cs, ce, repl, joined)
  if joined then
    pcall(vim.cmd, "undojoin")
  else
    -- 强制收尾上一个 undo 块：即使上一笔改动来自 Lua/API（尚未 u_sync），
    -- 本次调节也自成一步，不会把别人的改动一起撤掉。
    vim.o.undolevels = vim.o.undolevels
  end
  vim.api.nvim_buf_set_text(bufnr, row, cs, row, ce, { repl })
end

---对单个命中点算新值并写回。返回新的起始列与结束列。
local function apply_hit(bufnr, hit, dir, count, step_mod, joined)
  local text = hit.text
  local v = tonumber((text:gsub("[fFhH]$", "")))
  if not v then
    return nil
  end
  local st = step_mod.step_for(text)
  local newv = v + dir * st * count
  local repl = step_mod.format_like(text, newv)
  if repl == text then
    return nil
  end
  write(bufnr, hit.row, hit.col_start, hit.col_end, repl, joined)
  return hit.col_start, hit.col_start + #repl
end

---operatorfunc 真身。normal 模式取当前光标，visual 模式按 '[ '] 行范围。
function M.operator()
  local p = M._pending or M._last
  if not p then
    return
  end
  local sp = require("shader-peek")
  local step_mod = sp.require_opt("shader-peek.step")
  local bufnr = vim.api.nvim_get_current_buf()
  if not step_mod or not vim.api.nvim_buf_is_valid(bufnr) then
    return
  end

  local hits = {}
  if p.mode == "visual" then
    local first = vim.fn.line("'[") - 1
    local last = vim.fn.line("']") - 1
    if last < first then
      first, last = last, first
    end
    for row = first, last do
      local hit = M.resolve_at(bufnr, row, p.col)
      if adjustable(hit) then
        hits[#hits + 1] = hit
      end
    end
  else
    local pos = vim.api.nvim_win_get_cursor(0)
    local hit = M.resolve_at(bufnr, pos[1] - 1, pos[2])
    if not adjustable(hit) and p.row and p.col then
      hit = M.resolve_at(bufnr, p.row, p.col)
    end
    if adjustable(hit) then
      hits[1] = hit
    end
  end

  if #hits == 0 then
    vim.notify("shader-peek: 光标处没有可调的浮点常量", vim.log.levels.WARN)
    M._pending = nil
    return
  end

  local last_row, last_col
  -- 只有同一次 operator() 里的第二笔及之后才 undojoin；第一笔永远开启新的 undo 步。
  local joined = false
  for _, hit in ipairs(hits) do
    local s = apply_hit(bufnr, hit, p.dir, p.count, step_mod, joined)
    if s then
      last_row, last_col = hit.row, s
      joined = true
    end
  end
  M._pending = nil
  -- `.` 重放使用同一份参数。
  M._last = { dir = p.dir, count = p.count, mode = p.mode, col = p.col, row = p.row }
  if last_row then
    pcall(vim.api.nvim_win_set_cursor, 0, { last_row + 1, last_col })
  end
end

_G.ShaderPeekOp = M.operator

---<C-a>/<C-x> 的映射回调。dir: 1 加，-1 减。
---@param dir integer
function M.handle(dir)
  local sp = require("shader-peek")
  local bufnr = vim.api.nvim_get_current_buf()
  local count = vim.v.count1
  local native = ("normal! %s%s"):format(count > 1 and tostring(count) or "", termcodes(dir > 0 and "<C-a>" or "<C-x>"))

  local step_mod = sp.require_opt("shader-peek.step")
  local pos = vim.api.nvim_win_get_cursor(0)
  local hit = M.resolve_at(bufnr, pos[1] - 1, pos[2])

  if not (sp.enabled(bufnr) and sp.config.features.adjust and step_mod and adjustable(hit)) then
    -- 原生行为：保留 nrformats、hex、count 语义。
    vim.cmd(native)
    return
  end

  M._pending = { dir = dir, count = count, mode = "normal", row = hit.row, col = hit.col_start }
  vim.go.operatorfunc = "v:lua.ShaderPeekOp"
  vim.cmd("normal! g@l")
end

---视觉模式多行调节：整段走一次 operatorfunc，一次 undo。
---@param dir integer
function M.visual(dir)
  local sp = require("shader-peek")
  local bufnr = vim.api.nvim_get_current_buf()
  local step_mod = sp.require_opt("shader-peek.step")
  if not (sp.enabled(bufnr) and sp.config.features.adjust and step_mod) then
    return
  end
  local first = math.min(vim.fn.line("v"), vim.fn.line(".")) - 1
  local last = math.max(vim.fn.line("v"), vim.fn.line(".")) - 1
  local col = math.min(vim.fn.col("v"), vim.fn.col(".")) - 1

  -- 以选区起点列找可调分量；找不到就在各行的同一列再试。
  local hit
  for row = first, last do
    hit = M.resolve_at(bufnr, row, col)
    if adjustable(hit) then
      break
    end
    hit = nil
  end
  if not hit then
    -- 选区里没有可调浮点：交回原生 <C-a>/<C-x>，保全整数、hex 等行为。
    local n = vim.v.count1
    local keys = (n > 1 and tostring(n) or "") .. termcodes(dir > 0 and "<C-a>" or "<C-x>")
    vim.api.nvim_feedkeys(termcodes("<Esc>gv") .. keys, "n", false)
    return
  end

  M._pending = { dir = dir, count = vim.v.count1, mode = "visual", col = hit.col_start, row = hit.row }
  vim.go.operatorfunc = "v:lua.ShaderPeekOp"
  vim.api.nvim_feedkeys(termcodes("<Esc>gvg@"), "nx", false)
end

local function save_prev(bufnr, mode, lhs)
  local prev = vim.fn.maparg(lhs, mode, false, true)
  if type(prev) == "table" and prev.rhs and prev.rhs ~= "" and not prev.callback then
    return { rhs = prev.rhs, noremap = prev.noremap == 1, expr = prev.expr == 1, silent = prev.silent == 1, desc = prev.desc }
  end
  return nil
end

local function restore_prev(bufnr, mode, lhs, prev)
  if prev and prev.rhs then
    vim.api.nvim_buf_set_keymap(bufnr, mode, lhs, prev.rhs, {
      noremap = prev.noremap,
      expr = prev.expr,
      silent = prev.silent,
      desc = prev.desc,
    })
  else
    pcall(vim.api.nvim_buf_del_keymap, bufnr, mode, lhs)
  end
end

M._saved = {}

---给 buffer 挂 <C-a>/<C-x>（含视觉模式）。重复调用无副作用。
---@param bufnr integer
function M.bind(bufnr)
  local sp = require("shader-peek")
  local km = sp.config.keymaps
  M._saved[bufnr] = M._saved[bufnr] or {}
  local saved = M._saved[bufnr]
  local defs = {
    { mode = "n", lhs = km.adjust_next, fn = function() M.handle(1) end, desc = "shader-peek: 加一步" },
    { mode = "n", lhs = km.adjust_prev, fn = function() M.handle(-1) end, desc = "shader-peek: 减一步" },
    { mode = "x", lhs = km.adjust_next, fn = function() M.visual(1) end, desc = "shader-peek: 选中行加一步" },
    { mode = "x", lhs = km.adjust_prev, fn = function() M.visual(-1) end, desc = "shader-peek: 选中行减一步" },
  }
  for _, d in ipairs(defs) do
    local key = d.mode .. ":" .. d.lhs
    if not saved[key] then
      saved[key] = save_prev(bufnr, d.mode, d.lhs) or false
    end
    vim.keymap.set(d.mode, d.lhs, d.fn, { buffer = bufnr, desc = d.desc, nowait = true })
  end
end

---摘掉映射，并尽量还原被覆盖的用户映射。
---@param bufnr integer
function M.unbind(bufnr)
  if not vim.api.nvim_buf_is_valid(bufnr) then
    return
  end
  local sp = require("shader-peek")
  local km = sp.config.keymaps
  local saved = (M._saved[bufnr]) or {}
  for _, d in ipairs({
    { mode = "n", lhs = km.adjust_next },
    { mode = "n", lhs = km.adjust_prev },
    { mode = "x", lhs = km.adjust_next },
    { mode = "x", lhs = km.adjust_prev },
  }) do
    local key = d.mode .. ":" .. d.lhs
    local prev = saved[key]
    pcall(vim.api.nvim_buf_del_keymap, bufnr, d.mode, d.lhs)
    if type(prev) == "table" then
      restore_prev(bufnr, d.mode, d.lhs, prev)
    end
  end
  M._saved[bufnr] = nil
end

return M
