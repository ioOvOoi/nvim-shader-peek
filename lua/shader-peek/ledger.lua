-- F28 会话级改动台账：记录常量调节历史、保存初始快照并支持精准逐条回退。
local M = {}

---@class ShaderPeek.LedgerEntry
---@field row integer       -- 0-indexed 行号
---@field name string       -- 变量/常量名（可为空字符串）
---@field old_text string
---@field new_text string
---@field col_start integer -- 0-indexed byte，含
---@field col_end integer   -- 0-indexed byte，不含
---@field time integer      -- Unix 时间戳

---@type table<integer, { snapshot: string[]|nil, entries: ShaderPeek.LedgerEntry[] }>
local store = {}
local ns = vim.api.nvim_create_namespace("shader_peek_ledger")

local function resolve_bufnr(bufnr)
  if bufnr == nil or bufnr == 0 then
    return vim.api.nvim_get_current_buf()
  end
  return bufnr
end

local function ensure_bucket(bufnr)
  if not store[bufnr] then
    store[bufnr] = { snapshot = nil, entries = {} }
    vim.api.nvim_create_autocmd({ "BufDelete", "BufWipeout" }, {
      buffer = bufnr,
      once = true,
      callback = function()
        M.clear(bufnr)
      end,
    })
  end
  return store[bufnr]
end

---获取 buffer 的初始快照（若尚未记录则返回 nil）。
---@param bufnr integer|nil
---@return string[]|nil
function M.get_snapshot(bufnr)
  bufnr = resolve_bufnr(bufnr)
  local bucket = store[bufnr]
  if not bucket or not bucket.snapshot then
    return nil
  end
  return vim.deepcopy(bucket.snapshot)
end

---显式保存（或初始化）buffer 的初始快照。
---@param bufnr integer|nil
---@param lines string[]|nil
---@return string[]|nil
function M.set_snapshot(bufnr, lines)
  bufnr = resolve_bufnr(bufnr)
  if not vim.api.nvim_buf_is_valid(bufnr) then
    return nil
  end
  local bucket = ensure_bucket(bufnr)
  if type(lines) == "table" then
    bucket.snapshot = vim.deepcopy(lines)
  else
    bucket.snapshot = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  end
  return vim.deepcopy(bucket.snapshot)
end

---从当前 buffer 文本反推首次改动前的快照（兼容先写回后 record 与先 record 后写回两种顺序）。
---@param bufnr integer
---@param entry table
---@return string[]
local function infer_initial_snapshot(bufnr, entry)
  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  local row = entry.row
  local cs = entry.col_start
  local old_t = entry.old_text
  local new_t = entry.new_text
  if type(row) == "number" and type(cs) == "number" and type(old_t) == "string" and type(new_t) == "string" then
    local line = lines[row + 1]
    if line then
      local cur_slice = line:sub(cs + 1, cs + #new_t)
      if cur_slice == new_t then
        lines[row + 1] = line:sub(1, cs) .. old_t .. line:sub(cs + #new_t + 1)
      end
    end
  end
  return lines
end

---记录一次常量改动。
---@param bufnr integer|nil
---@param entry table { row, name?, old_text, new_text, col_start, col_end?, time?, snapshot? }
---@return ShaderPeek.LedgerEntry|nil
function M.record(bufnr, entry)
  bufnr = resolve_bufnr(bufnr)
  if not vim.api.nvim_buf_is_valid(bufnr) or type(entry) ~= "table" then
    return nil
  end
  local bucket = ensure_bucket(bufnr)
  if not bucket.snapshot then
    if type(entry.snapshot) == "table" then
      bucket.snapshot = vim.deepcopy(entry.snapshot)
    else
      bucket.snapshot = infer_initial_snapshot(bufnr, entry)
    end
  end

  local old_text = tostring(entry.old_text or "")
  local new_text = tostring(entry.new_text or "")
  local col_start = tonumber(entry.col_start) or 0
  local col_end = tonumber(entry.col_end) or (col_start + #old_text)

  local item = {
    row = tonumber(entry.row) or 0,
    name = tostring(entry.name or ""),
    old_text = old_text,
    new_text = new_text,
    col_start = col_start,
    col_end = col_end,
    time = tonumber(entry.time) or os.time(),
  }
  item.mark = vim.api.nvim_buf_set_extmark(bufnr, ns, item.row, item.col_start, {
    end_col = item.col_start + #new_text,
    right_gravity = false,
    end_right_gravity = true,
  })
  bucket.entries[#bucket.entries + 1] = item
  return item
end

---返回指定 buffer 的台账条目列表。
---@param bufnr integer|nil
---@return ShaderPeek.LedgerEntry[]
function M.list(bufnr)
  bufnr = resolve_bufnr(bufnr)
  local bucket = store[bufnr]
  if not bucket then
    return {}
  end
  local entries = vim.deepcopy(bucket.entries)
  for _, entry in ipairs(entries) do
    local mark = vim.api.nvim_buf_get_extmark_by_id(bufnr, ns, entry.mark, { details = true })
    if mark[1] then
      entry.row, entry.col_start, entry.col_end = mark[1], mark[2], mark[3].end_col
    end
    entry.mark = nil
  end
  return entries
end

---精准回退指定索引的台账条目（1-indexed）。
---@param bufnr integer|nil
---@param index integer
---@return boolean
function M.rollback(bufnr, index)
  bufnr = resolve_bufnr(bufnr)
  if not vim.api.nvim_buf_is_valid(bufnr) then
    return false
  end
  local bucket = store[bufnr]
  if not bucket or type(index) ~= "number" then
    return false
  end
  local entry = bucket.entries[index]
  if not entry then
    return false
  end

  local mark = vim.api.nvim_buf_get_extmark_by_id(bufnr, ns, entry.mark, { details = true })
  local row, col, details = unpack(mark)
  if not details or details.end_row ~= row or not vim.bo[bufnr].modifiable then
    return false
  end

  -- 如果同一站点还有后续改动，保留当前值并传递回退基线。
  local successor
  for i = index + 1, #bucket.entries do
    local other = bucket.entries[i]
    local pos = vim.api.nvim_buf_get_extmark_by_id(bufnr, ns, other.mark, { details = true })
    if pos[1] == row and pos[2] == col and pos[3].end_row == row and pos[3].end_col == details.end_col then
      if other.old_text ~= entry.new_text then
        return false
      end
      successor = other
      break
    end
  end
  if successor then
    successor.old_text = entry.old_text
  else
    local current = vim.api.nvim_buf_get_text(bufnr, row, col, row, details.end_col, {})[1]
    if current ~= entry.new_text then
      return false
    end
    vim.api.nvim_buf_set_text(bufnr, row, col, row, details.end_col, { entry.old_text })
  end

  vim.api.nvim_buf_del_extmark(bufnr, ns, entry.mark)
  table.remove(bucket.entries, index)
  return true
end

---打开浮动台账窗口，`d` / `u` 回退光标所在行条目，`q` / `<Esc>` 关闭。
---@param bufnr integer|nil
---@return integer|nil win_id
function M.open_panel(bufnr)
  bufnr = resolve_bufnr(bufnr)
  if not vim.api.nvim_buf_is_valid(bufnr) then
    return nil
  end

  local panel_buf = vim.api.nvim_create_buf(false, true)
  vim.bo[panel_buf].bufhidden = "wipe"
  vim.bo[panel_buf].filetype = "shader-peek-ledger"

  local width = 64
  local height = 12
  local win = vim.api.nvim_open_win(panel_buf, true, {
    relative = "editor",
    width = width,
    height = height,
    row = math.max(1, math.floor((vim.o.lines - height) / 2)),
    col = math.max(1, math.floor((vim.o.columns - width) / 2)),
    style = "minimal",
    border = "rounded",
    title = " ShaderPeek Ledger (d/u: 回退, q: 关闭) ",
    title_pos = "center",
  })

  local line_to_idx = {}

  local function render()
    if not vim.api.nvim_buf_is_valid(panel_buf) then
      return
    end
    local entries = M.list(bufnr)
    local lines = {}
    line_to_idx = {}
    if #entries == 0 then
      lines[1] = "  (当前 buffer 暂无改动记录)"
    else
      -- 按时间倒序显示，方便用户先看到最近修改并回退
      for i = #entries, 1, -1 do
        local e = entries[i]
        local name_part = (e.name ~= "" and (e.name .. " ") or "")
        local time_str = os.date("%H:%M:%S", e.time)
        local row_idx = #lines + 1
        lines[row_idx] = string.format(
          "  #%d  L%d  %s%s -> %s  (%s)",
          i,
          e.row + 1,
          name_part,
          e.old_text,
          e.new_text,
          time_str
        )
        line_to_idx[row_idx] = i
      end
    end
    vim.bo[panel_buf].modifiable = true
    vim.api.nvim_buf_set_lines(panel_buf, 0, -1, false, lines)
    vim.bo[panel_buf].modifiable = false
  end

  render()

  local function close_panel()
    if vim.api.nvim_win_is_valid(win) then
      vim.api.nvim_win_close(win, true)
    end
  end

  local function rollback_under_cursor()
    if not vim.api.nvim_win_is_valid(win) then
      return
    end
    local cur_row = vim.api.nvim_win_get_cursor(win)[1]
    local idx = line_to_idx[cur_row]
    if not idx then
      return
    end
    local ok = M.rollback(bufnr, idx)
    if not ok then
      vim.notify("shader-peek: 无法回退该条目（可能已被后续改动覆盖）", vim.log.levels.WARN)
      return
    end
    render()
  end

  local map_opts = { buffer = panel_buf, silent = true, nowait = true }
  vim.keymap.set("n", "q", close_panel, map_opts)
  vim.keymap.set("n", "<Esc>", close_panel, map_opts)
  vim.keymap.set("n", "d", rollback_under_cursor, map_opts)
  vim.keymap.set("n", "u", rollback_under_cursor, map_opts)

  return win
end

---清理指定 buffer 的台账与快照。
---@param bufnr integer|nil
function M.clear(bufnr)
  bufnr = resolve_bufnr(bufnr)
  store[bufnr] = nil
  if vim.api.nvim_buf_is_loaded(bufnr) then
    vim.api.nvim_buf_clear_namespace(bufnr, ns, 0, -1)
  end
end

return M
