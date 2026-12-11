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

local function mask_text(text)
  return (text:gsub("[^\n]", " "))
end

local function source_lines(bufnr)
  local source = table.concat(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), "\n")
  source = source:gsub("/%*.-%*/", mask_text):gsub("//[^\n]*", mask_text):gsub('%b""', mask_text)
  return vim.split(source, "\n", { plain = true })
end

local function scan_literal_fallback(bufnr, text_filter)
  local out = {}
  local eval = require("shader-peek.eval")
  for r, line in ipairs(source_lines(bufnr)) do
    if not line:match("^%s*#") or line:match("^%s*#%s*define%s") then
      local init = 1
      while true do
        local s, e = line:find("%f[%d.]%d*%.?%d+", init)
        if not s then
          break
        end
        local tail = line:sub(e + 1)
        local exponent = tail:match("^[eE][+-]?%d+") or ""
        e = e + #exponent
        local suffix = line:sub(e + 1, e + 1)
        if suffix:match("[fFhH]") then
          e = e + 1
        end
        local prev, next_char = line:sub(s - 1, s - 1), line:sub(e + 1, e + 1)
        local matched = line:sub(s, e)
        if not prev:match("[%w_.]") and not next_char:match("[%w_.]")
          and (not text_filter or matched == text_filter) then
          local parsed = eval.parse_number_literal(matched)
          if parsed.ok then
            out[#out + 1] = {
              kind = "scalar",
              row = r - 1,
              end_row = r - 1,
              col_start = s - 1,
              col_end = e,
              value = parsed.value,
              meta = { text = matched, is_int = parsed.is_int },
            }
          end
        end
        init = e + 1
      end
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
  if not vim.api.nvim_buf_is_valid(bufnr) then
    return {}
  end
  local items
  if parse and parse.health(bufnr) then
    local ok, parsed = pcall(parse.scan, bufnr)
    items = ok and parsed or {}
  else
    items = scan_literal_fallback(bufnr)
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
  local target = "()" .. vim.pesc(name) .. "%f[^%w_]"
  for i, line in ipairs(source_lines(bufnr)) do
    local pos = line:match("^%s*#%s*define%s+" .. target)
      or line:match("^%s*static%s+const%s+[%w_<>]+%s+" .. target)
      or line:match("^%s*const%s+[%w_<>]+%s+" .. target)
    if pos then
      return i - 1, pos - 1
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

local function find_assign_rhs(code)
  local pos = 1
  while true do
    local eq_pos = code:find("=", pos, true)
    if not eq_pos then
      return nil
    end
    local prev_ch = eq_pos > 1 and code:sub(eq_pos - 1, eq_pos - 1) or ""
    local next_ch = code:sub(eq_pos + 1, eq_pos + 1)
    if prev_ch ~= "=" and prev_ch ~= "!" and prev_ch ~= "<" and prev_ch ~= ">" and next_ch ~= "=" then
      local start, rhs, stop = code:match("^%s*()([^;]-)%s*();", eq_pos + 1)
      if start then
        return start, rhs, stop
      end
    end
    pos = eq_pos + 1
  end
end

---F16：极性翻转（1.0 - x <-> x，* -1 <-> * 1），原地写回且可单步 undo。
---@param bufnr integer|nil
---@return boolean
function M.flip_polarity(bufnr)
  bufnr = resolve_bufnr(bufnr)
  if not vim.api.nvim_buf_is_valid(bufnr) or not vim.bo[bufnr].modifiable then
    return false
  end
  local cursor = vim.api.nvim_win_get_cursor(0)
  local row = cursor[1] - 1
  local line = vim.api.nvim_buf_get_lines(bufnr, row, row + 1, false)[1]
  if not line then
    return false
  end

  local code = line:gsub("//.*$", "")
  local start, rhs, stop = find_assign_rhs(code)
  if not start then
    start, rhs, stop = code:match("%f[%w_]return%s+()(.-)%s*();")
  end
  local number = "%d+%.?%d*[fFhH]?"
  local function is_one(text)
    return text and tonumber((text:gsub("[fFhH]$", ""))) == 1
  end
  local function replace(first, last, text)
    vim.api.nvim_buf_set_text(bufnr, row, first - 1, row, last - 1, { text })
    return true
  end

  if start and rhs ~= "" then
    local lhs, operand = rhs:match("^(" .. number .. ")%s*%-%s*(.+)$")
    if is_one(lhs) then
      local inner = operand:match("^(%b())$")
      return replace(start, stop, inner and inner:sub(2, -2) or operand)
    end
  end

  local first, sign, factor, last = code:match("%*%s*()(-?)(" .. number .. ")()%f[^%w_%.]")
  if not is_one(factor) then
    first, sign, factor, last = code:match("%*%s*%(%s*()(-?)(" .. number .. ")()%s*%)")
  end
  if is_one(factor) then
    return replace(first, last, sign == "-" and factor or "-" .. factor)
  end

  if start and rhs ~= "" then
    local atomic = rhs:match("^[%a_][%w_%.]*$") or rhs:match("^%b()$")
    return replace(start, stop, "1.0 - " .. (atomic and rhs or "(" .. rhs .. ")"))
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

  if not vim.api.nvim_buf_is_loaded(bufnr) or not vim.bo[bufnr].modifiable
    or not const_name:match("^[%a_][%w_]*$") then
    return false
  end
  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  local name_pattern = "%f[%w_]" .. vim.pesc(const_name) .. "%f[^%w_]"
  for _, line in ipairs(lines) do
    if line:find(name_pattern) then
      return false
    end
  end

  local sites = {}
  local seen = {}
  for _, site in ipairs(selected_sites) do
    local line = lines[site.row + 1]
    if not line or (site.end_row or site.row) ~= site.row
      or line:sub(site.col_start + 1, site.col_end) ~= target_text then
      return false
    end
    local key = site.row .. ":" .. site.col_start
    if not seen[key] then
      seen[key] = true
      sites[#sites + 1] = site
    end
  end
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
  local insert_row = find_decl_insert_row(bufnr, min_row)
  if ft == "shaderlab" then
    -- ShaderLab 只允许在同一个嵌入程序块内共享这条声明。
    local program_start
    local count = 0
    for row, line in ipairs(lines) do
      local tag = vim.trim(line:gsub("//.*$", ""))
      if tag == "CGPROGRAM" or tag == "HLSLPROGRAM" or tag == "CGINCLUDE" or tag == "HLSLINCLUDE" then
        program_start = row
      elseif tag == "ENDCG" or tag == "ENDHLSL" then
        program_start = nil
      end
      if row == min_row + 1 then
        if not program_start then
          return false
        end
        insert_row = program_start
      end
      while sites[#sites - count] and sites[#sites - count].row == row - 1 do
        if program_start ~= insert_row then
          return false
        end
        count = count + 1
      end
      if count == #sites then
        break
      end
    end
  elseif ft == "glsl" then
    -- #version 必须保留为第一条指令。
    for row = 1, min_row do
      if lines[row]:match("^%s*#%s*version%s") then
        insert_row = math.max(insert_row, row)
      end
    end
  end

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
  if not target_text or not require("shader-peek.eval").parse_number_literal(target_text).ok then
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
  local changedtick = vim.api.nvim_buf_get_changedtick(bufnr)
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
      if input and vim.api.nvim_buf_is_loaded(bufnr) then
        if vim.api.nvim_buf_get_changedtick(bufnr) ~= changedtick
          or not apply_extract(bufnr, target_text, selected, vim.trim(input)) then
          vim.notify("shader-peek: 无法应用提取，请检查常量名和预览站点", vim.log.levels.WARN)
        end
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
  local baseline = opts.baseline_lines or (ledger and ledger.get_snapshot(bufnr))
  local filename = vim.api.nvim_buf_get_name(bufnr)
  if not baseline and filename ~= "" and vim.fn.filereadable(filename) == 1 then
    baseline = vim.fn.readfile(filename)
  end
  if type(baseline) ~= "table" then
    vim.fn.setqflist({}, "r")
    return {}
  end

  local function sites_by_line(buf)
    local by_line = {}
    for _, sites in pairs(M.count_same_map(buf)) do
      for _, site in ipairs(sites) do
        if (site.end_row or site.row) == site.row then
          local row = site.row + 1
          by_line[row] = by_line[row] or {}
          by_line[row][#by_line[row] + 1] = site
        end
      end
    end
    for _, sites in pairs(by_line) do
      sort_items(sites)
    end
    return by_line
  end

  local tmp_buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(tmp_buf, 0, -1, false, baseline)
  vim.bo[tmp_buf].filetype = vim.bo[bufnr].filetype
  local old_sites = sites_by_line(tmp_buf)
  vim.api.nvim_buf_delete(tmp_buf, { force = true })
  local new_sites = sites_by_line(bufnr)
  local current = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)

  -- 只比对差异块内结构一致的行，避免插入行后把不同站点配成一对。
  local function line_shape(line, sites)
    local parts, col = {}, 0
    for _, site in ipairs(sites) do
      parts[#parts + 1] = line:sub(col + 1, site.col_start)
      col = site.col_end
    end
    parts[#parts + 1] = line:sub(col + 1)
    return table.concat(parts, "\0")
  end

  local qf_items = {}
  local diff = vim.text and vim.text.diff or vim.diff
  local hunks = diff(table.concat(baseline, "\n") .. "\n", table.concat(current, "\n") .. "\n", {
    result_type = "indices",
  })
  for _, hunk in ipairs(hunks) do
    local by_shape = {}
    for row = hunk[1], hunk[1] + hunk[2] - 1 do
      if old_sites[row] then
        local shape = line_shape(baseline[row], old_sites[row])
        by_shape[shape] = by_shape[shape] == nil and old_sites[row] or false
      end
    end
    for row = hunk[3], hunk[3] + hunk[4] - 1 do
      local sites = new_sites[row]
      local shape = sites and line_shape(current[row], sites)
      local previous = shape and by_shape[shape]
      if previous then
        by_shape[shape] = nil
        for i, site in ipairs(sites) do
          local old_t, new_t = previous[i].meta.text, site.meta.text
          if old_t ~= new_t then
            qf_items[#qf_items + 1] = {
              bufnr = bufnr,
              lnum = row,
              col = site.col_start + 1,
              text = string.format("%s → %s  [%s]", old_t, new_t, format_scalar_bar(site)),
              old_text = old_t,
              new_text = new_t,
            }
          end
        end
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
