-- F29 include 影响分析：扫描 #include 依赖图并统计导出符号的跨文件引用。
local M = {}

local SHADER_EXTS = {
  hlsl = true,
  hlsli = true,
  cginc = true,
  usf = true,
  ush = true,
  shader = true,
  glsl = true,
}

local SKIP_DIRS = {
  [".git"] = true,
  node_modules = true,
  Library = true,
  Temp = true,
  Obj = true,
  Build = true,
  Logs = true,
}

local function resolve_bufnr(bufnr)
  if bufnr == nil or bufnr == 0 then
    return vim.api.nvim_get_current_buf()
  end
  return bufnr
end

local function norm_path(p)
  return vim.fs.normalize(vim.fn.fnamemodify(p, ":p"))
end

local function path_key(p)
  local np = norm_path(p)
  if vim.fn.has("win32") == 1 or vim.fn.has("win64") == 1 then
    return np:lower()
  end
  return np
end

local function is_shader_file(name)
  local ext = name:match("%.([^%.]+)$")
  return ext ~= nil and SHADER_EXTS[ext:lower()] == true
end

---递归扫描目录下的全部 shader 文件。
---@param root_dir string
---@return string[]
local function collect_shader_files(root_dir)
  local out = {}
  local function walk(dir)
    local handle = vim.uv.fs_scandir(dir)
    if not handle then
      return
    end
    while true do
      local name, typ = vim.uv.fs_scandir_next(handle)
      if not name then
        break
      end
      if typ == "directory" then
        if not SKIP_DIRS[name] then
          walk(dir .. "/" .. name)
        end
      elseif typ == "file" then
        if is_shader_file(name) then
          out[#out + 1] = norm_path(dir .. "/" .. name)
        end
      end
    end
  end
  walk(norm_path(root_dir))
  table.sort(out)
  return out
end

---推导默认扫描根目录：优先 git root，其次当前文件所在目录，最后 cwd。
---@param cur_path string
---@return string
local function infer_root_dir(cur_path)
  local base = (cur_path ~= "" and vim.fs.dirname(cur_path)) or vim.fn.getcwd()
  local git_hit = vim.fs.find(".git", { path = base, upward = true })[1]
  if git_hit then
    return norm_path(vim.fs.dirname(git_hit))
  end
  return norm_path(base)
end

---@param lines string[]
---@return string
local function strip_comments(lines)
  local text = table.concat(lines, "\n")
  text = text:gsub("/%*.-%*/", function(comment)
    return (comment:gsub("[^\n]", " "))
  end)
  text = text:gsub("//[^\n]*", "")
  return text
end

---从单行文本提取导出的 #define 或 (static )?const 符号名。
---@param line string
---@return string|nil
local function extract_symbol_from_line(line)
  if type(line) ~= "string" then
    return nil
  end
  local cleaned = line:gsub("//.*$", "")
  local def_name = cleaned:match("^%s*#%s*define%s+([%a_][%w_]*)")
  if def_name then
    return def_name
  end
  local const_name = cleaned:match("^%s*static%s+const%s+[%w_<>]+%s+([%a_][%w_]*)%s*[=%[]")
  if const_name then
    return const_name
  end
  const_name = cleaned:match("^%s*const%s+[%w_<>]+%s+([%a_][%w_]*)%s*[=%[]")
  if const_name then
    return const_name
  end
  return nil
end

---从文件行列表提取全部导出符号。
---@param lines string[]
---@return string[]
local function extract_exported_symbols(lines)
  local seen = {}
  local syms = {}
  for _, line in ipairs(lines) do
    local sym = extract_symbol_from_line(line)
    if sym and not seen[sym] then
      seen[sym] = true
      syms[#syms + 1] = sym
    end
  end
  return syms
end

---判断文本中是否按完整标识符引用了 symbol。
---@param stripped_text string
---@param symbol string
---@return boolean
local function text_references_symbol(stripped_text, symbol)
  local init = 1
  local len = #symbol
  while true do
    local s, e = stripped_text:find(symbol, init, true)
    if not s then
      break
    end
    local prev_ch = s > 1 and stripped_text:sub(s - 1, s - 1) or ""
    local next_ch = e < #stripped_text and stripped_text:sub(e + 1, e + 1) or ""
    local prev_ok = prev_ch == "" or not prev_ch:match("[%w_]")
    local next_ok = next_ch == "" or not next_ch:match("[%w_]")
    if prev_ok and next_ok then
      return true
    end
    init = s + len
  end
  return false
end

---解析一条 #include 路径到已扫描文件集合中的 key。
---@param from_file string
---@param inc_path string
---@param root_dir string
---@param key_to_path table<string, string>
---@return string|nil
local function resolve_include_target(from_file, inc_path, root_dir, key_to_path)
  local dir = vim.fs.dirname(from_file)
  local cand1 = path_key(dir .. "/" .. inc_path)
  if key_to_path[cand1] then
    return cand1
  end
  local cand2 = path_key(root_dir .. "/" .. inc_path)
  if key_to_path[cand2] then
    return cand2
  end
  return nil
end

---扫描 root_dir 下所有 shader 文件的 #include 关系与符号影响。
---@param bufnr integer|nil
---@param root_dir string|nil
---@return { files: string[], symbols: table<string, string[]> }
function M.scan_includes(bufnr, root_dir)
  bufnr = resolve_bufnr(bufnr)
  local cur_raw = vim.api.nvim_buf_is_valid(bufnr) and vim.api.nvim_buf_get_name(bufnr) or ""
  if cur_raw == "" then
    return { files = {}, symbols = {} }
  end

  local cur_path = norm_path(cur_raw)
  local cur_key = path_key(cur_path)
  local effective_root = root_dir and norm_path(root_dir) or infer_root_dir(cur_path)

  local all_files = collect_shader_files(effective_root)
  local key_to_path = {}
  for _, f in ipairs(all_files) do
    key_to_path[path_key(f)] = f
  end
  if not key_to_path[cur_key] then
    key_to_path[cur_key] = cur_path
    all_files[#all_files + 1] = cur_path
  end

  local file_lines_cache = {}
  local function read_file_lines(f, fk)
    if fk == cur_key and vim.api.nvim_buf_is_valid(bufnr) then
      return vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
    end
    if not file_lines_cache[fk] then
      local ok, lines = pcall(vim.fn.readfile, f)
      file_lines_cache[fk] = ok and lines or {}
    end
    return file_lines_cache[fk]
  end

  -- 反向依赖图：target_key -> { includer_key = true }
  local dependents = {}
  for _, f in ipairs(all_files) do
    local fk = path_key(f)
    local lines = vim.split(strip_comments(read_file_lines(f, fk)), "\n", { plain = true })
    for _, line in ipairs(lines) do
      local inc = line:match('^%s*#%s*include%s*"([^"]+)"')
        or line:match("^%s*#%s*include%s*<([^>]+)>")
      if inc then
        local target_k = resolve_include_target(f, inc, effective_root, key_to_path)
        if target_k and target_k ~= fk then
          dependents[target_k] = dependents[target_k] or {}
          dependents[target_k][fk] = true
        end
      end
    end
  end

  -- BFS 收集所有直接或间接包含当前文件的文件
  local visited = { [cur_key] = true }
  local queue = { cur_key }
  local dependent_keys = {}
  local head = 1
  while head <= #queue do
    local node_k = queue[head]
    head = head + 1
    for inc_k, _ in pairs(dependents[node_k] or {}) do
      if not visited[inc_k] then
        visited[inc_k] = true
        queue[#queue + 1] = inc_k
        dependent_keys[#dependent_keys + 1] = inc_k
      end
    end
  end

  local files = {}
  for _, dk in ipairs(dependent_keys) do
    files[#files + 1] = key_to_path[dk]
  end
  table.sort(files)

  -- 统计当前文件导出符号在各引用文件中的出现情况
  local cur_lines = read_file_lines(cur_path, cur_key)
  local exported = extract_exported_symbols(vim.split(strip_comments(cur_lines), "\n", { plain = true }))
  local symbols = {}
  for _, sym in ipairs(exported) do
    symbols[sym] = {}
  end

  for _, f in ipairs(files) do
    local fk = path_key(f)
    local source = vim.split(strip_comments(read_file_lines(f, fk)), "\n", { plain = true })
    for row, line in ipairs(source) do
      source[row] = line:match("^%s*#%s*include%s") and "" or line:gsub('%b""', " ")
    end
    local stripped = table.concat(source, "\n")
    for _, sym in ipairs(exported) do
      if text_references_symbol(stripped, sym) then
        symbols[sym][#symbols[sym] + 1] = f
      end
    end
  end

  return {
    files = files,
    symbols = symbols,
  }
end

---返回指定行定义的符号被哪些文件引用（row 为 0-indexed）。
---@param bufnr integer|nil
---@param row integer|nil
---@param root_dir string|nil
---@return { symbol: string, files: string[] }|nil
function M.impact_for_line(bufnr, row, root_dir)
  bufnr = resolve_bufnr(bufnr)
  if not vim.api.nvim_buf_is_valid(bufnr) then
    return nil
  end
  if row == nil then
    row = vim.api.nvim_win_get_cursor(0)[1] - 1
  end
  if row < 0 or row >= vim.api.nvim_buf_line_count(bufnr) then
    return nil
  end
  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  local clean = vim.split(strip_comments(lines), "\n", { plain = true })
  local sym = extract_symbol_from_line(clean[row + 1])
  if not sym then
    return nil
  end
  local res = M.scan_includes(bufnr, root_dir)
  return {
    symbol = sym,
    files = res.symbols[sym] or {},
  }
end

---打开浮动窗口展示 :ShaderPeekInclude 影响清单。
---@param bufnr integer|nil
---@param root_dir string|nil
---@return integer|nil win_id
function M.open_panel(bufnr, root_dir)
  bufnr = resolve_bufnr(bufnr)
  if not vim.api.nvim_buf_is_valid(bufnr) then
    return nil
  end

  local cur_raw = vim.api.nvim_buf_get_name(bufnr)
  local effective_root = root_dir and norm_path(root_dir)
    or (cur_raw ~= "" and infer_root_dir(norm_path(cur_raw)) or norm_path(vim.fn.getcwd()))
  local res = M.scan_includes(bufnr, effective_root)

  local function rel(p)
    if p:sub(1, #effective_root) == effective_root then
      local r = p:sub(#effective_root + 1):gsub("^/", "")
      return r ~= "" and r or p
    end
    return p
  end

  local lines = {}
  lines[#lines + 1] = string.format("  被 %d 个文件直接或间接引用", #res.files)
  lines[#lines + 1] = ""
  if #res.files == 0 then
    lines[#lines + 1] = "  (无其他文件 #include 当前文件)"
  else
    lines[#lines + 1] = "  引用文件:"
    for _, f in ipairs(res.files) do
      lines[#lines + 1] = "    - " .. rel(f)
    end
  end

  local sym_names = vim.tbl_keys(res.symbols)
  table.sort(sym_names)
  if #sym_names > 0 then
    lines[#lines + 1] = ""
    lines[#lines + 1] = "  导出符号引用:"
    for _, name in ipairs(sym_names) do
      local refs = res.symbols[name] or {}
      if #refs > 0 then
        local rels = {}
        for _, f in ipairs(refs) do
          rels[#rels + 1] = rel(f)
        end
        lines[#lines + 1] = string.format("    %s (%d): %s", name, #refs, table.concat(rels, ", "))
      else
        lines[#lines + 1] = string.format("    %s (0)", name)
      end
    end
  end

  local panel_buf = vim.api.nvim_create_buf(false, true)
  vim.bo[panel_buf].bufhidden = "wipe"
  vim.bo[panel_buf].filetype = "shader-peek-include"
  vim.api.nvim_buf_set_lines(panel_buf, 0, -1, false, lines)
  vim.bo[panel_buf].modifiable = false

  local width = math.min(84, math.max(50, vim.o.columns - 8))
  local height = math.min(20, math.max(8, #lines + 2))
  local win = vim.api.nvim_open_win(panel_buf, true, {
    relative = "editor",
    width = width,
    height = height,
    row = math.max(1, math.floor((vim.o.lines - height) / 2)),
    col = math.max(1, math.floor((vim.o.columns - width) / 2)),
    style = "minimal",
    border = "rounded",
    title = " ShaderPeek Include Impact (q: 关闭) ",
    title_pos = "center",
  })

  local function close_panel()
    if vim.api.nvim_win_is_valid(win) then
      vim.api.nvim_win_close(win, true)
    end
  end

  local map_opts = { buffer = panel_buf, silent = true, nowait = true }
  vim.keymap.set("n", "q", close_panel, map_opts)
  vim.keymap.set("n", "<Esc>", close_panel, map_opts)

  return win
end

return M
