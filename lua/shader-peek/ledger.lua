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

local function resolve_bufnr(bufnr)
  if bufnr == nil or bufnr == 0 then
    return vim.api.nvim_get_current_buf()
  end
  return bufnr
end

local function ensure_bucket(bufnr)
  if not store[bufnr] then
    store[bufnr] = { snapshot = nil, entries = {} }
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
  return vim.deepcopy(bucket.entries)
end

---在目标行中定位 new_text 的起始 0-indexed 列；优先精确位置，其次取离 col_start 最近的匹配。
---@param line string
---@param new_text string
---@param expected_col integer
---@return integer|nil
local function find_target_col(line, new_text, expected_col)
  if new_text == "" then
    return nil
  end
  if line:sub(expected_col + 1, expected_col + #new_text) == new_text then
    return expected_col
  end
  local best_cs = nil
  local best_dist = math.huge
  local init = 1
  while true do
    local s = line:find(new_text, init, true)
    if not s then
      break
    end
    local cs = s - 1
    local dist = math.abs(cs - expected_col)
    if dist < best_dist then
      best_dist = dist
      best_cs = cs
    end
    init = s + 1
  end
  return best_cs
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

  local row = entry.row
  local line_count = vim.api.nvim_buf_line_count(bufnr)
  if row < 0 or row >= line_count then
    return false
  end
  local line = vim.api.nvim_buf_get_lines(bufnr, row, row + 1, false)[1] or ""
  local cs = find_target_col(line, entry.new_text, entry.col_start)
  if not cs then
    return false
  end

  local ce = cs + #entry.new_text
  vim.api.nvim_buf_set_text(bufnr, row, cs, row, ce, { entry.old_text })

  -- 同步修正同一行位于该站点之后的其它台账条目列偏移
  local delta = #entry.old_text - #entry.new_text
  if delta ~= 0 then
    for i, other in ipairs(bucket.entries) do
      if i ~= index and other.row == row and other.col_start > cs then
        other.col_start = other.col_start + delta
        other.col_end = other.col_end + delta
      end
    end
  end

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
end

return M
