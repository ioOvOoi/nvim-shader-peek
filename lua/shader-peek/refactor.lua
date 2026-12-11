-- M2/M3 重构与导航：同值计数与跳转、宏/常量跳定义、极性翻转、提取常量、保存前 diff。
local M = {}

local BAR_CHARS = { "▁", "▂", "▃", "▄", "▅", "▆", "▇", "█" }

local function resolve_bufnr(bufnr)
  if bufnr == nil or bufnr == 0 then
    return vim.api.nvim_get_current_buf()
  end
  return bufnr
end

local function require_opt(name)
  local ok_sp, sp = pcall(require, "shader-peek")
  if ok_sp and type(sp.require_opt) == "function" then
    return sp.require_opt(name)
  end
  local ok, mod = pcall(require, name)
  if ok then
    return mod
  end
  return nil
end

local function sort_items(items)
  table.sort(items, function(a, b)
    if a.row ~= b.row then
      return a.row < b.row
    end
    return a.col_start < b.col_start
  end)
  return items
end

local function scan_literal_fallback(bufnr, text_filter)
  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  local out = {}
  local pat = text_filter and vim.pesc(text_filter) or "[+-]?%d*%.?%d+[fFhH]?"
  for r, line in ipairs(lines) do
    local cleaned = line:gsub("//.*$", "")
    local init = 1
    while true do
      local s, e = cleaned:find(pat, init)
      if not s then
        break
      end
      local matched = cleaned:sub(s, e)
      local prev_ch = s > 1 and cleaned:sub(s - 1, s - 1) or ""
      local next_ch = e < #cleaned and cleaned:sub(e + 1, e + 1) or ""
      local prev_ok = prev_ch == "" or not prev_ch:match("[%w_%.]")
      local next_ok = next_ch == "" or not next_ch:match("[%w_%.]")
      if prev_ok and next_ok and matched:match("%d") then
        out[#out + 1] = {
          kind = "scalar",
          row = r - 1,
          end_row = r - 1,
          col_start = s - 1,
          col_end = e,
          value = tonumber((matched:gsub("[fFhH]$", ""))),
          meta = { text = matched },
        }
      end
      init = e + 1
    end
  end
  return out
end

---查找当前 buffer 内所有与 text 完全匹配的站点（含向量/调用参数内的标量分量）。
---@param bufnr integer|nil
---@param text string
---@return ShaderPeek.Item[]
function M.find_same(bufnr, text)
  bufnr = resolve_bufnr(bufnr)
  local parse = require_opt("shader-peek.parse")
  if not vim.api.nvim_buf_is_valid(bufnr) or type(text) ~= "string" or text == "" then
    return {}
  end
  if not parse or not parse.health(bufnr) then
    return scan_literal_fallback(bufnr, text)
  end
  local ok, items = pcall(parse.scan, bufnr)
  if not ok or type(items) ~= "table" then
    return {}
  end

  local matches = {}
  local seen = {}
  local function push_match(it)
    local key = string.format("%d:%d:%d", it.row, it.col_start, it.col_end)
    if not seen[key] then
      seen[key] = true
      matches[#matches + 1] = it
    end
  end

  for _, item in ipairs(items) do
    local meta = item.meta or {}
    if meta.text == text then
      push_match(item)
    elseif type(meta.components) == "table" then
      for i, c in ipairs(meta.components) do
        if c.text == text then
          push_match({
            kind = "scalar",
            row = c.row or item.row,
            end_row = c.end_row or c.row or item.row,
            col_start = c.col_start,
            col_end = c.col_end,
            value = type(item.value) == "table" and item.value[i] or item.value,
            meta = {
              text = c.text,
              is_int = meta.is_int,
            },
          })
        end
      end
    end
  end

  return sort_items(matches)
end

---F25：统计 buffer 内各标量文本出现的站点列表。
---@param bufnr integer|nil
---@return table<string, ShaderPeek.Item[]>
function M.count_same_map(bufnr)
  bufnr = resolve_bufnr(bufnr)
  local parse = require_opt("shader-peek.parse")
  if not parse or not vim.api.nvim_buf_is_valid(bufnr) then
    return {}
  end
  local ok, items = pcall(parse.scan, bufnr)
  if not ok or type(items) ~= "table" then
    return {}
  end

  local map = {}
  local seen_per_text = {}
  local function add(text, it)
    if type(text) ~= "string" or text == "" then
      return
    end
    map[text] = map[text] or {}
    seen_per_text[text] = seen_per_text[text] or {}
    local key = string.format("%d:%d:%d", it.row, it.col_start, it.col_end)
    if not seen_per_text[text][key] then
      seen_per_text[text][key] = true
      map[text][#map[text] + 1] = it
    end
  end

  for _, item in ipairs(items) do
    local meta = item.meta or {}
    if item.kind == "scalar" or (item.kind == "property" and type(item.value) == "number") then
      add(meta.text, item)
    elseif type(meta.components) == "table" then
      for i, c in ipairs(meta.components) do
        add(c.text, {
          kind = "scalar",
          row = c.row or item.row,
          end_row = c.end_row or c.row or item.row,
          col_start = c.col_start,
          col_end = c.col_end,
          value = type(item.value) == "table" and item.value[i] or item.value,
          meta = { text = c.text, is_int = meta.is_int },
        })
      end
    end
  end

  for _, list in pairs(map) do
    sort_items(list)
  end
  return map
end

---获取光标处对应的数值字面量文本。
---@param bufnr integer
---@param row integer 0-indexed
---@param col integer 0-indexed
---@return string|nil
local function resolve_text_at_cursor(bufnr, row, col)
  local adjust = require_opt("shader-peek.adjust")
  if adjust and type(adjust.resolve_at) == "function" then
    local hit = adjust.resolve_at(bufnr, row, col)
    if hit and hit.text and hit.text ~= "" then
      return hit.text
    end
  end

  local parse = require_opt("shader-peek.parse")
  if parse and parse.health(bufnr) then
    local ok, items = pcall(parse.scan, bufnr, row + 1, row + 1)
    if ok and type(items) == "table" then
      for _, item in ipairs(items) do
        local meta = item.meta or {}
        if type(meta.components) == "table" then
          for _, c in ipairs(meta.components) do
            if (c.row or item.row) == row and c.col_start <= col and col < c.col_end then
              return c.text
            end
          end
        end
        if item.row == row and item.col_start <= col and col < item.col_end and meta.text then
          return meta.text
        end
      end
    end
  else
    for _, item in ipairs(scan_literal_fallback(bufnr, nil)) do
      if item.row == row and item.col_start <= col and col < item.col_end then
        return item.meta.text
      end
    end
  end
  return nil
end

---F25：跳到下一个或上一个同值站点（dir > 0 向后，dir < 0 向前，支持循环）。
---@param bufnr integer|nil
---@param dir integer|nil
---@return boolean
function M.jump_same(bufnr, dir)
  bufnr = resolve_bufnr(bufnr)
  if not vim.api.nvim_buf_is_valid(bufnr) then
    return false
  end
  dir = dir or 1
  local cursor = vim.api.nvim_win_get_cursor(0)
  local row, col = cursor[1] - 1, cursor[2]
  local text = resolve_text_at_cursor(bufnr, row, col)
  if not text then
    return false
  end

  local matches = M.find_same(bufnr, text)
  if #matches <= 1 then
    return false
  end

  local cur_idx = nil
  for i, m in ipairs(matches) do
    if m.row == row and m.col_start <= col and col < m.col_end then
      cur_idx = i
      break
    end
  end

  local target = nil
  if cur_idx then
    if dir >= 0 then
      target = matches[(cur_idx % #matches) + 1]
    else
      target = matches[((cur_idx - 2) % #matches) + 1]
    end
  else
    if dir >= 0 then
      for _, m in ipairs(matches) do
        if m.row > row or (m.row == row and m.col_start > col) then
          target = m
          break
        end
      end
      target = target or matches[1]
    else
      for i = #matches, 1, -1 do
        local m = matches[i]
        if m.row < row or (m.row == row and m.col_start < col) then
          target = m
          break
        end
      end
      target = target or matches[#matches]
    end
  end

  if not target then
    return false
  end
  vim.cmd("normal! m'")
  vim.api.nvim_win_set_cursor(0, { target.row + 1, target.col_start })
  return true
end

---提取光标位置的标识符。
---@param line string
---@param col integer 0-indexed
---@return string|nil
local function ident_at_col(line, col)
  local pos = col + 1
  if pos < 1 or pos > #line then
    return nil
  end
  if not line:sub(pos, pos):match("[%w_]") then
    return nil
  end
  local s = pos
  while s > 1 and line:sub(s - 1, s - 1):match("[%w_]") do
    s = s - 1
  end
  local e = pos
  while e < #line and line:sub(e + 1, e + 1):match("[%w_]") do
    e = e + 1
  end
  local word = line:sub(s, e)
  if word:match("^[%a_][%w_]*$") then
    return word
  end
  return nil
end

---在当前 buffer 查找 #define 或 (static )?const 符号定义位置（0-indexed）。
---@param bufnr integer
---@param name string
---@return integer|nil row, integer|nil col
local function find_symbol_def(bufnr, name)
  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  for i, line in ipairs(lines) do
    local cleaned = line:gsub("//.*$", "")
    local _, def_end = cleaned:find("^%s*#%s*define%s+" .. vim.pesc(name) .. "%f[^%w_]")
    if def_end then
      local col = (cleaned:find(name, 1, true) or 1) - 1
      return i - 1, col
    end
    local _, const_end = cleaned:find("^%s*static%s+const%s+[%w_<>]+%s+" .. vim.pesc(name) .. "%f[^%w_]")
    if not const_end then
      _, const_end = cleaned:find("^%s*const%s+[%w_<>]+%s+" .. vim.pesc(name) .. "%f[^%w_]")
    end
    if const_end then
      local col = (cleaned:find(name, 1, true) or 1) - 1
      return i - 1, col
    end
  end
  return nil, nil
end

---F15：若光标下有 const_ref 或同文件 #define / static const 符号，跳转到定义并推送 jumplist。
---@param bufnr integer|nil
---@return boolean
function M.goto_definition(bufnr)
  bufnr = resolve_bufnr(bufnr)
  if not vim.api.nvim_buf_is_valid(bufnr) then
    return false
  end
  local cursor = vim.api.nvim_win_get_cursor(0)
  local row, col = cursor[1] - 1, cursor[2]

  local parse = require_opt("shader-peek.parse")
  if parse then
    local ok, items = pcall(parse.scan, bufnr, row + 1, row + 1)
    if ok and type(items) == "table" then
      for _, item in ipairs(items) do
        local meta = item.meta or {}
        if meta.const_ref and item.row == row and item.col_start <= col and col < item.col_end then
          local dr = meta.const_ref.def_row
          local dc = meta.const_ref.def_col or 0
          if type(dr) == "number" then
            vim.cmd("normal! m'")
            vim.api.nvim_win_set_cursor(0, { dr + 1, dc })
            return true
          end
        end
      end
    end
  end

  local line = vim.api.nvim_buf_get_lines(bufnr, row, row + 1, false)[1] or ""
  local name = ident_at_col(line, col)
  if not name then
    local cword = vim.fn.expand("<cword>")
    if type(cword) == "string" and cword:match("^[%a_][%w_]*$") then
      name = cword
    end
  end
  if not name then
    return false
  end

  local dr, dc = find_symbol_def(bufnr, name)
  if dr then
    vim.cmd("normal! m'")
    vim.api.nvim_win_set_cursor(0, { dr + 1, dc or 0 })
    return true
  end
  return false
end

---F16：极性翻转（1.0 - x <-> x，* -1 <-> * 1），原地写回且可单步 undo。
---@param bufnr integer|nil
---@return boolean
function M.flip_polarity(bufnr)
  bufnr = resolve_bufnr(bufnr)
  if not vim.api.nvim_buf_is_valid(bufnr) then
    return false
  end
  local cursor = vim.api.nvim_win_get_cursor(0)
  local row = cursor[1] - 1
  local line = vim.api.nvim_buf_get_lines(bufnr, row, row + 1, false)[1]
  if not line then
    return false
  end

  -- 1. 匹配 1.0 - x / 1.0f - x / 1 - x（支持括号或成员/函数表达式）
  local s1, e1, inner1 = line:find("(1%.0?[fFhH]?%s*%-%s*(%b()))")
  if s1 then
    local unwrapped = inner1:sub(2, -2)
    vim.api.nvim_buf_set_text(bufnr, row, s1 - 1, row, e1, { unwrapped })
    return true
  end
  local s2, e2, expr2 = line:find("1%.0?[fFhH]?%s*%-%s*([%a_][%w_%.%(%)]*)")
  if s2 then
    vim.api.nvim_buf_set_text(bufnr, row, s2 - 1, row, e2, { expr2 })
    return true
  end

  -- 2. 匹配 * (-1) / * -1 -> * 1（保留 1.0/1.0f 格式）
  local sn1, en1, num_n1 = line:find("%*%s*%(%s*%-(1%.?0?[fFhH]?)%s*%)")
  if sn1 then
    vim.api.nvim_buf_set_text(bufnr, row, sn1 - 1, row, en1, { "* " .. num_n1 })
    return true
  end
  local sn2, en2, num_n2 = line:find("%*%s*%-(1%.?0?[fFhH]?)%f[^%w_%.]")
  if sn2 then
    vim.api.nvim_buf_set_text(bufnr, row, sn2 - 1, row, en2, { "* " .. num_n2 })
    return true
  end

  -- 3. 匹配 * 1 / * 1.0 -> * -1 / * -1.0
  local sp1, ep1, num_p1 = line:find("%*%s*(1%.?0?[fFhH]?)%f[^%w_%.]")
  if sp1 then
    vim.api.nvim_buf_set_text(bufnr, row, sp1 - 1, row, ep1, { "* -" .. num_p1 })
    return true
  end

  -- 4. 无极性修饰的赋值/return 表达式外包 1.0 - ...
  local eq_s, eq_e, rhs = line:find("=%s*(.-)%s*;")
  if not eq_s then
    eq_s, eq_e, rhs = line:find("return%s+(.-)%s*;")
  end
  if eq_s and rhs and rhs ~= "" then
    local val_start = line:find(rhs, eq_s, true)
    if val_start then
      local val_end = val_start + #rhs - 1
      local wrapped = rhs:find("[%+%-%s]") and ("1.0 - (" .. rhs .. ")") or ("1.0 - " .. rhs)
      vim.api.nvim_buf_set_text(bufnr, row, val_start - 1, row, val_end, { wrapped })
      return true
    end
  end

  return false
end

---寻找合适的全局/作用域常量声明插入行（0-indexed）。
---@param bufnr integer
---@param min_row integer 第一个被替换站点的 0-indexed 行号
---@return integer insert_row
local function find_decl_insert_row(bufnr, min_row)
  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, min_row + 1, false)
  local depth = 0
  local enclosing_open_row = nil
  for r = min_row, 0, -1 do
    local line = lines[r + 1] or ""
    local cleaned = line:gsub("//.*$", "")
    for i = #cleaned, 1, -1 do
      local ch = cleaned:sub(i, i)
      if ch == "}" then
        depth = depth + 1
      elseif ch == "{" then
        depth = depth - 1
        if depth < 0 then
          enclosing_open_row = r
          break
        end
      end
    end
    if enclosing_open_row then
      break
    end
  end

  if enclosing_open_row then
    -- 若 '{' 独占一行，函数签名通常在上一行；往上退到空行、'}' 或 '#' 之后
    local r = enclosing_open_row
    while r > 0 do
      local prev = vim.trim((lines[r] or ""):gsub("//.*$", ""))
      if prev == "" or prev == "}" or prev:match("^#") then
        return r
      end
      r = r - 1
    end
    return 0
  end

  return min_row
end

---执行提取常量的写回与声明插入（使用 undojoin 合并为单步 undo）。
---@param bufnr integer
---@param target_text string
---@param selected_sites ShaderPeek.Item[]
---@param const_name string
---@return boolean
local function apply_extract(bufnr, target_text, selected_sites, const_name)
  if #selected_sites == 0 then
    return false
  end

  local sites = vim.deepcopy(selected_sites)
  table.sort(sites, function(a, b)
    if a.row ~= b.row then
      return a.row > b.row
    end
    return a.col_start > b.col_start
  end)

  local min_row = sites[#sites].row
  local eval = require_opt("shader-peek.eval")
  local parsed = eval and eval.parse_number_literal and eval.parse_number_literal(target_text)
  local ty = (parsed and parsed.is_int) and "int" or "float"
  local ft = vim.bo[bufnr].filetype
  local prefix = (ft == "glsl" or ft == "gdshader") and "const" or "static const"
  local decl_line = string.format("%s %s %s = %s;", prefix, ty, const_name, target_text)

  for i, s in ipairs(sites) do
    if i > 1 then
      pcall(vim.cmd, "undojoin")
    end
    vim.api.nvim_buf_set_text(
      bufnr,
      s.row,
      s.col_start,
      s.end_row or s.row,
      s.col_end,
      { const_name }
    )
  end

  local insert_row = find_decl_insert_row(bufnr, min_row)
  pcall(vim.cmd, "undojoin")
  vim.api.nvim_buf_set_lines(bufnr, insert_row, insert_row, false, { decl_line })
  return true
end

---F26：提取光标处同值字面量为常量。
---无交互测试可传 opts = { sites = {1,2,...} | Item[], name = "CONST_NAME", text = "0.05" }。
---@param bufnr integer|nil
---@param opts table|nil
---@return boolean
function M.extract_const(bufnr, opts)
  bufnr = resolve_bufnr(bufnr)
  if not vim.api.nvim_buf_is_valid(bufnr) then
    return false
  end
  opts = opts or {}

  local cursor = vim.api.nvim_win_get_cursor(0)
  local row, col = cursor[1] - 1, cursor[2]
  local target_text = opts.text or resolve_text_at_cursor(bufnr, row, col)
  if not target_text or target_text == "" then
    return false
  end

  local all_sites = M.find_same(bufnr, target_text)
  if #all_sites == 0 then
    return false
  end

  -- 无交互模式：显式指定了 sites 或 name
  if opts.sites ~= nil or opts.name ~= nil then
    local selected = {}
    if type(opts.sites) == "table" then
      for _, entry in ipairs(opts.sites) do
        if type(entry) == "number" then
          if all_sites[entry] then
            selected[#selected + 1] = all_sites[entry]
          end
        elseif type(entry) == "table" and entry.row ~= nil then
          selected[#selected + 1] = entry
        end
      end
    else
      selected = all_sites
    end
    local const_name = (type(opts.name) == "string" and opts.name ~= "") and opts.name or "EXTRACTED_CONST"
    return apply_extract(bufnr, target_text, selected, const_name)
  end

  -- 交互模式：弹出浮窗预览所有站点并允许 <Space> 勾选 / <CR> 确认 / q|<Esc> 取消
  local checked = {}
  for i = 1, #all_sites do
    checked[i] = true
  end

  local panel_buf = vim.api.nvim_create_buf(false, true)
  vim.bo[panel_buf].bufhidden = "wipe"
  vim.bo[panel_buf].filetype = "shader-peek-extract"

  local width = math.min(80, math.max(52, vim.o.columns - 10))
  local height = math.min(18, math.max(6, #all_sites + 2))
  local win = vim.api.nvim_open_win(panel_buf, true, {
    relative = "editor",
    width = width,
    height = height,
    row = math.max(1, math.floor((vim.o.lines - height) / 2)),
    col = math.max(1, math.floor((vim.o.columns - width) / 2)),
    style = "minimal",
    border = "rounded",
    title = string.format(" Extract '%s' (<Space>: 勾选, <CR>: 确认, q: 取消) ", target_text),
    title_pos = "center",
  })

  local function render()
    if not vim.api.nvim_buf_is_valid(panel_buf) then
      return
    end
    local lines = {}
    for i, s in ipairs(all_sites) do
      local src_line = vim.api.nvim_buf_get_lines(bufnr, s.row, s.row + 1, false)[1] or ""
      local mark = checked[i] and "[x]" or "[ ]"
      lines[i] = string.format("  %s L%d:%d  %s", mark, s.row + 1, s.col_start + 1, vim.trim(src_line))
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

  local map_opts = { buffer = panel_buf, silent = true, nowait = true }
  vim.keymap.set("n", "q", close_panel, map_opts)
  vim.keymap.set("n", "<Esc>", close_panel, map_opts)
  vim.keymap.set("n", "<Space>", function()
    local cur_row = vim.api.nvim_win_get_cursor(win)[1]
    if checked[cur_row] ~= nil then
      checked[cur_row] = not checked[cur_row]
      render()
      vim.api.nvim_win_set_cursor(win, { cur_row, 0 })
    end
  end, map_opts)
  vim.keymap.set("n", "<CR>", function()
    local selected = {}
    for i, s in ipairs(all_sites) do
      if checked[i] then
        selected[#selected + 1] = s
      end
    end
    close_panel()
    if #selected == 0 then
      return
    end
    vim.ui.input({ prompt = "Constant name: ", default = "SHADER_CONST" }, function(input)
      if input and vim.trim(input) ~= "" then
        apply_extract(bufnr, target_text, selected, vim.trim(input))
      end
    end)
  end, map_opts)

  return true
end

---生成 8 格标量条字符串（用于 pre_save_diff）。
---@param item ShaderPeek.Item
---@return string
local function format_scalar_bar(item)
  local val = item.value
  if type(val) ~= "number" then
    if type(val) == "table" and type(val[1]) == "number" then
      val = val[1]
    else
      return "────────"
    end
  end
  local range = (item.meta and item.meta.range) or { min = 0, max = 1 }
  local span = (range.max or 1) - (range.min or 0)
  if span <= 0 then
    span = 1
  end
  local t = math.max(0, math.min(1, (val - (range.min or 0)) / span))
  local filled = math.floor(t * 8 + 0.5)
  local lvl = math.max(1, math.min(8, math.floor(t * 7 + 1.5)))
  if filled <= 0 then
    return string.rep(BAR_CHARS[1], 8)
  end
  return string.rep(BAR_CHARS[lvl], filled) .. string.rep(" ", 8 - filled)
end

---F27：对比初始快照与当前 buffer 中修改过的常量站点，写入 quickfix 并返回条目。
---@param bufnr integer|nil
---@param opts table|nil { baseline_lines?: string[] }
---@return table[]
function M.pre_save_diff(bufnr, opts)
  bufnr = resolve_bufnr(bufnr)
  if not vim.api.nvim_buf_is_valid(bufnr) then
    return {}
  end
  opts = opts or {}

  local ledger = require_opt("shader-peek.ledger")
  local baseline = opts.baseline_lines or (ledger and ledger.get_snapshot and ledger.get_snapshot(bufnr))
  if type(baseline) ~= "table" then
    vim.fn.setqflist({}, "r")
    return {}
  end

  local parse = require_opt("shader-peek.parse")
  if not parse then
    return {}
  end

  local ft = vim.bo[bufnr].filetype
  local tmp_buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(tmp_buf, 0, -1, false, baseline)
  vim.bo[tmp_buf].filetype = ft
  local ok_b, base_items = pcall(parse.scan, tmp_buf)
  vim.api.nvim_buf_delete(tmp_buf, { force = true })
  if not ok_b or type(base_items) ~= "table" then
    base_items = {}
  end

  local ok_c, cur_items = pcall(parse.scan, bufnr)
  if not ok_c or type(cur_items) ~= "table" then
    cur_items = {}
  end

  local base_by_row = {}
  for _, item in ipairs(base_items) do
    base_by_row[item.row] = base_by_row[item.row] or {}
    base_by_row[item.row][#base_by_row[item.row] + 1] = item
  end
  local cur_by_row = {}
  for _, item in ipairs(cur_items) do
    cur_by_row[item.row] = cur_by_row[item.row] or {}
    cur_by_row[item.row][#cur_by_row[item.row] + 1] = item
  end

  local qf_items = {}
  for row, cur_list in pairs(cur_by_row) do
    local base_list = base_by_row[row] or {}
    for idx, cur_item in ipairs(cur_list) do
      local base_item = base_list[idx]
      local cur_meta = cur_item.meta or {}
      local base_meta = base_item and base_item.meta or {}
      local old_t = base_meta.text
      local new_t = cur_meta.text
      if old_t and new_t and old_t ~= new_t then
        local bar = format_scalar_bar(cur_item)
        qf_items[#qf_items + 1] = {
          bufnr = bufnr,
          lnum = cur_item.row + 1,
          col = cur_item.col_start + 1,
          text = string.format("%s -> %s  [%s]", old_t, new_t, bar),
          old_text = old_t,
          new_text = new_t,
        }
      end
    end
  end

  table.sort(qf_items, function(a, b)
    if a.lnum ~= b.lnum then
      return a.lnum < b.lnum
    end
    return a.col < b.col
  end)

  vim.fn.setqflist(qf_items, "r")
  return qf_items
end

return M
