-- 分量浮窗（<leader>ss）：展开光标处站点的全部分量，用 h/l 调节、H/L 大步、j/k 切分量、q 关、<CR> 提交。
-- 每次写回源码前尝试 undojoin（首次不 join），保证整段浮窗调节可一次 u 撤销。
local M = {}

M._state = nil

---从站点构造可编辑的分量列表。
---在源 buffer 上下文中执行 undojoin。浮窗打开后当前 buffer 是 fbuf，
---直接 `:undojoin` 只会作用在 fbuf 上，钻不进真正被写的 src_buf。
---@param bufnr integer
---@return boolean
local function join_undo(bufnr)
  if not vim.api.nvim_buf_is_valid(bufnr) then
    return false
  end
  return vim.api.nvim_buf_call(bufnr, function()
    return pcall(vim.cmd, "undojoin")
  end)
end

---撤销一次（在源 buffer 上下文中）。
---@param bufnr integer
local function undo_once(bufnr)
  vim.api.nvim_buf_call(bufnr, function()
    pcall(vim.cmd, "silent undo")
  end)
end

---@param bufnr integer
---@param item ShaderPeek.Item
---@return table[] comps
local function extract_components(bufnr, item)
  local meta = item.meta or {}
  if type(meta.components) == "table" and #meta.components > 0 then
    local out = {}
    for i, c in ipairs(meta.components) do
      local row = c.row or item.row
      local line = vim.api.nvim_buf_get_lines(bufnr, row, row + 1, false)[1] or ""
      local text = c.text or line:sub(c.col_start + 1, c.col_end)
      out[i] = {
        label = (#meta.components <= 4) and ({ "x", "y", "z", "w" })[i] or tostring(i),
        row = row,
        col_start = c.col_start,
        col_end = c.col_end,
        text = text,
      }
    end
    return out
  end
  local line = vim.api.nvim_buf_get_lines(bufnr, item.row, item.row + 1, false)[1] or ""
  local text = meta.text or line:sub(item.col_start + 1, item.col_end)
  return {
    {
      label = "val",
      row = item.row,
      col_start = item.col_start,
      col_end = item.col_end,
      text = text,
    },
  }
end

---在当前行找到光标命中（或整行首个）站点。
---@param bufnr integer
---@param row integer 0-indexed
---@param col integer 0-indexed
---@return ShaderPeek.Item|nil
local function find_item(bufnr, row, col)
  local sp = require("shader-peek")
  local parse = sp.require_opt("shader-peek.parse")
  if not parse then
    return nil
  end
  local ok, items = pcall(parse.scan, bufnr, row + 1, row + 1)
  if not ok or type(items) ~= "table" or #items == 0 then
    return nil
  end
  for _, item in ipairs(items) do
    if item.row == row and item.col_start <= col and col < item.col_end then
      return item
    end
  end
  return items[1]
end

local function close_win()
  local st = M._state
  if not st then
    return
  end
  if st.win and vim.api.nvim_win_is_valid(st.win) then
    pcall(vim.api.nvim_win_close, st.win, true)
  end
  if st.buf and vim.api.nvim_buf_is_valid(st.buf) then
    pcall(vim.api.nvim_buf_delete, st.buf, { force = true })
  end
  M._state = nil
end

local function render_float()
  local st = M._state
  if not st or not vim.api.nvim_buf_is_valid(st.buf) then
    return
  end
  local lines = {}
  local meta = st.item.meta or {}
  local header = ("shader-peek  %s"):format(st.item.kind or "const")
  if meta.origin then
    header = header .. "  " .. meta.origin
  end
  if type(meta.known_const) == "string" and meta.known_const ~= "" then
    header = header .. "  ⟵ " .. meta.known_const
  end
  lines[1] = header

  local info_parts = {}
  if type(meta.unit_desc) == "string" and meta.unit_desc ~= "" then
    info_parts[#info_parts + 1] = meta.unit_desc
  end
  if st.item.kind == "vector" or type(meta.vector_len) == "number" then
    local sum = 0
    local count = 0
    for _, c in ipairs(st.comps) do
      local cv = tonumber(((c.text or ""):gsub("[fFhH]$", "")))
      if cv then
        sum = sum + cv * cv
        count = count + 1
      end
    end
    local vlen = count > 0 and math.sqrt(sum) or meta.vector_len
    if type(vlen) == "number" then
      local norm = math.abs(vlen - 1) < 1e-3
      info_parts[#info_parts + 1] = norm and ("len %.3f ✓"):format(vlen) or ("len %.3f ⚠ 未归一化"):format(vlen)
    end
  end
  if #info_parts > 0 then
    lines[#lines + 1] = table.concat(info_parts, "  ·  ")
  end

  local width = 48
  for _, l in ipairs(lines) do
    width = math.max(width, vim.fn.strdisplaywidth(l) + 2)
  end
  local sep = string.rep("─", math.min(width - 2, 72))
  lines[#lines + 1] = sep

  for i, c in ipairs(st.comps) do
    local prefix = (i == st.idx) and "▶ " or "  "
    local val = tonumber(((c.text or ""):gsub("[fFhH]$", "")))
    local bar = ""
    if val then
      local t = math.max(0, math.min(1, val))
      local filled = math.floor(t * 8 + 0.5)
      bar = "  [" .. string.rep("█", filled) .. string.rep("░", 8 - filled) .. "]"
    end
    local row_line = ("%s%s: %-12s%s"):format(prefix, c.label, c.text, bar)
    width = math.max(width, vim.fn.strdisplaywidth(row_line) + 2)
    lines[#lines + 1] = row_line
  end

  lines[#lines + 1] = sep
  lines[#lines + 1] = "h/l 微调  H/L ×10  j/k 切分量  <CR> 提交  q 取消"

  vim.bo[st.buf].modifiable = true
  vim.api.nvim_buf_set_lines(st.buf, 0, -1, false, lines)
  vim.bo[st.buf].modifiable = false

  if st.win and vim.api.nvim_win_is_valid(st.win) then
    vim.api.nvim_win_set_config(st.win, {
      relative = "cursor",
      row = 1,
      col = 0,
      width = math.min(width, 80),
      height = #lines,
    })
  end
end

---把第 idx 个分量的最新值写回源 buffer，并更新后续分量偏移。
---@param delta_mul integer 步数倍率（±1 或 ±10）
local function nudge(delta_mul)
  local st = M._state
  if not st or not vim.api.nvim_buf_is_valid(st.src_buf) then
    close_win()
    return
  end
  local sp = require("shader-peek")
  local step_mod = sp.require_opt("shader-peek.step")
  if not step_mod then
    vim.notify("shader-peek: 缺少 core 模块 shader-peek.step，无法调节", vim.log.levels.ERROR)
    return
  end
  local c = st.comps[st.idx]
  if not c then
    return
  end
  local v = tonumber(((c.text or ""):gsub("[fFhH]$", "")))
  if not v then
    return
  end
  local step = step_mod.step_for(c.text)
  local repl = step_mod.format_like(c.text, v + step * delta_mul)
  if repl == c.text then
    return
  end

  local old_text = c.text
  local diff = #repl - #old_text
  if st.joined then
    join_undo(st.src_buf)
  end
  vim.api.nvim_buf_set_text(st.src_buf, c.row, c.col_start, c.row, c.col_end, { repl })
  st.joined = true
  st.writes = (st.writes or 0) + 1
  c.col_end = c.col_start + #repl
  c.text = repl

  local ledger = sp.require_opt("shader-peek.ledger")
  if ledger and type(ledger.record) == "function" then
    local meta = st.item.meta or {}
    pcall(ledger.record, st.src_buf, {
      row = c.row,
      name = meta.origin or meta.name or (c.label ~= "val" and c.label) or st.item.kind or "const",
      old_text = old_text,
      new_text = repl,
      col_start = c.col_start,
      col_end = c.col_end,
      time = os.time(),
    })
  end

  -- 同一行后续分量的列偏移同步平移。
  if diff ~= 0 then
    for i = st.idx + 1, #st.comps do
      local next_c = st.comps[i]
      if next_c.row == c.row then
        next_c.col_start = next_c.col_start + diff
        next_c.col_end = next_c.col_end + diff
      end
    end
  end

  render_float()
  sp.render_now(st.src_buf, "full")
end

---撤销浮窗期间的全部改动并关闭。
local function cancel()
  local st = M._state
  if not st then
    return
  end
  local src = st.src_buf
  local joined = st.joined
  local snapshot = st.snapshot
  local undo_seq = st.undo_seq
  local writes = st.writes or 0
  close_win()
  if joined and vim.api.nvim_buf_is_valid(src) then
    undo_once(src)
    -- 正常路径下整段会话只有一条 undo 条目，一次就回到打开前。
    -- 若 undojoin 在某次写入上失败，每次调节会各成一条，继续退到打开前的序号。
    local guard = writes + 1
    while guard > 0 do
      if snapshot and vim.deep_equal(vim.api.nvim_buf_get_lines(src, 0, -1, false), snapshot) then
        break
      end
      local seq_cur = vim.fn.undotree(src).seq_cur or 0
      if seq_cur <= (undo_seq or 0) then
        break
      end
      undo_once(src)
      guard = guard - 1
    end
    require("shader-peek").render_now(src, "full")
  end
end

function M.open()
  local sp = require("shader-peek")
  local bufnr = vim.api.nvim_get_current_buf()
  if not sp.enabled(bufnr) or not sp.config.features.float then
    return
  end
  if not sp.require_opt("shader-peek.parse") then
    vim.notify("shader-peek: core 模块 shader-peek.parse 缺失，无法打开浮窗", vim.log.levels.ERROR)
    return
  end

  local pos = vim.api.nvim_win_get_cursor(0)
  local item = find_item(bufnr, pos[1] - 1, pos[2])
  if not item then
    vim.notify("shader-peek: 当前行没有可编辑常量", vim.log.levels.INFO)
    return
  end

  close_win()
  local comps = extract_components(bufnr, item)
  local idx = 1
  for i, c in ipairs(comps) do
    if c.row == pos[1] - 1 and c.col_start <= pos[2] and pos[2] < c.col_end then
      idx = i
      break
    end
  end

  local fbuf = vim.api.nvim_create_buf(false, true)
  vim.bo[fbuf].bufhidden = "wipe"
  vim.bo[fbuf].filetype = "shader-peek-float"

  local win = vim.api.nvim_open_win(fbuf, true, {
    relative = "cursor",
    row = 1,
    col = 0,
    width = 48,
    height = math.max(5, #comps + 4),
    style = "minimal",
    border = "rounded",
    title = " shader-peek ",
    title_pos = "center",
  })

  M._state = {
    src_buf = bufnr,
    item = item,
    comps = comps,
    idx = idx,
    buf = fbuf,
    win = win,
    joined = false,
    writes = 0,
    -- 打开前快照与 undo 序号：取消时就退到这里，保证字节级一致。
    snapshot = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false),
    undo_seq = vim.fn.undotree(bufnr).seq_cur or 0,
  }
  render_float()

  local map = function(lhs, fn)
    vim.keymap.set("n", lhs, fn, { buffer = fbuf, nowait = true, silent = true })
  end
  map("h", function() nudge(-1) end)
  map("l", function() nudge(1) end)
  map("H", function() nudge(-10) end)
  map("L", function() nudge(10) end)
  map("j", function()
    if M._state then
      M._state.idx = (M._state.idx % #M._state.comps) + 1
      render_float()
    end
  end)
  map("k", function()
    if M._state then
      M._state.idx = ((M._state.idx - 2) % #M._state.comps) + 1
      render_float()
    end
  end)
  map("<CR>", close_win)
  map("q", cancel)
  map("<Esc>", cancel)

  vim.api.nvim_create_autocmd("BufLeave", {
    buffer = fbuf,
    once = true,
    callback = close_win,
  })
end

function M.close()
  close_win()
end

M._saved = {}

---@param bufnr integer
function M.bind(bufnr)
  local sp = require("shader-peek")
  local lhs = sp.config.keymaps.float_open
  if not lhs or lhs == "" then
    return
  end
  M._saved[bufnr] = true
  vim.keymap.set("n", lhs, M.open, { buffer = bufnr, desc = "shader-peek: 打开分量浮窗", silent = true })
end

---@param bufnr integer
function M.unbind(bufnr)
  if not M._saved[bufnr] or not vim.api.nvim_buf_is_valid(bufnr) then
    return
  end
  local sp = require("shader-peek")
  local lhs = sp.config.keymaps.float_open
  if lhs and lhs ~= "" then
    pcall(vim.api.nvim_buf_del_keymap, bufnr, "n", lhs)
  end
  M._saved[bufnr] = nil
end

return M
