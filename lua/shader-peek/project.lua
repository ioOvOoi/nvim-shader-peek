local M = {}

M.defaults = { max_files = 5000, filetypes = { "hlsl", "glsl", "shaderlab", "wgsl" }, include_mappings = {} }

local extensions = { hlsl = true, hlsli = true, hlslinc = true, cginc = true, compute = true, usf = true, ush = true, shader = true, glsl = true, wgsl = true }
local excluded = { [".git"] = true, node_modules = true, Library = true, Temp = true, Build = true }

local function normalize(path)
  return vim.fs.normalize(vim.fn.fnamemodify(path, ":p")):gsub("/$", "")
end

local function key(path)
  local p = normalize(path)
  return vim.fn.has("win32") == 1 and p:lower() or p
end

local function inside(path, root)
  local p, r = key(path), key(root)
  return p == r or p:sub(1, #r + 1) == r .. "/"
end

function M.config(opts)
  local global = vim.g.shader_peek_index
  return vim.tbl_deep_extend("force", vim.deepcopy(M.defaults), type(global) == "table" and global or {}, opts or {})
end

function M.project_root(path)
  local base = path and normalize(path) or normalize(vim.fn.getcwd())
  if vim.fn.isdirectory(base) == 0 then base = vim.fs.dirname(base) end
  local found = vim.fs.find(function(name) return name == ".git" or name:match("%.uproject$") ~= nil end, { path = base, upward = true })[1]
  return found and normalize(vim.fs.dirname(found)) or normalize(base)
end

local function files_under(root, limit)
  local files, truncated = {}, false
  local function walk(dir)
    local entries = {}
    local handle = vim.uv.fs_scandir(dir)
    if not handle then return end
    while true do
      local name, kind = vim.uv.fs_scandir_next(handle)
      if not name then break end
      entries[#entries + 1] = { name, kind }
    end
    table.sort(entries, function(a, b) return a[1] < b[1] end)
    for _, entry in ipairs(entries) do
      local path = dir .. "/" .. entry[1]
      if entry[2] == "directory" and not excluded[entry[1]] then
        walk(path)
      elseif entry[2] == "file" and extensions[(entry[1]:match("%.([^%.]+)$") or ""):lower()] then
        if #files < limit then files[#files + 1] = normalize(path) else truncated = true end
      end
    end
  end
  walk(root)
  return files, truncated
end

-- 保留列号和换行，排除注释及字符串内的伪引用。
local function clean(text)
  local result, i, mode = {}, 1, "code"
  while i <= #text do
    local c, n = text:sub(i, i), text:sub(i + 1, i + 1)
    if mode == "code" then
      if c == "/" and (n == "/" or n == "*") then
        mode = n == "/" and "line" or "block"; result[#result + 1] = "  "; i = i + 2
      elseif c == '"' or c == "'" then
        mode = c; result[#result + 1] = " "; i = i + 1
      else result[#result + 1] = c; i = i + 1 end
    elseif mode == "line" then
      if c == "\n" then mode = "code"; result[#result + 1] = c else result[#result + 1] = " " end
      i = i + 1
    elseif mode == "block" and c == "*" and n == "/" then
      mode = "code"; result[#result + 1] = "  "; i = i + 2
    elseif mode == '"' or mode == "'" then
      if c == "\\" and n ~= "" then result[#result + 1] = "  "; i = i + 2
      else if c == mode then mode = "code" end; result[#result + 1] = c == "\n" and "\n" or " "; i = i + 1 end
    else result[#result + 1] = c == "\n" and "\n" or " "; i = i + 1 end
  end
  return table.concat(result)
end

local function source(path)
  local buf = vim.fn.bufnr(path)
  if buf ~= -1 and vim.api.nvim_buf_is_loaded(buf) then return vim.api.nvim_buf_get_lines(buf, 0, -1, false) end
  return vim.fn.readfile(path)
end

local function add(index, path, row, line, name, kind, typ, extra)
  local col = line:find(name, 1, true)
  if not col then return end
  local d = { name = name, kind = kind, type = typ, file = path, row = row, col = col - 1 }
  for k, v in pairs(extra or {}) do d[k] = v end
  index.decls[#index.decls + 1] = d
  index.by_name[name] = index.by_name[name] or {}
  table.insert(index.by_name[name], d)
end

local function declarations(index, path, lines)
  local wgsl = path:lower():match("%.wgsl$") ~= nil
  local depth, block = 0, nil
  for row, line in ipairs(lines) do
    local name, typ, kind, extra
    if wgsl then
      if depth == 0 then
        local group, binding = line:match("@group%s*%(%s*(%d+)%s*%).-@binding%s*%(%s*(%d+)%s*%)")
        name, typ = line:match("%f[%a]var%s*<[^>]+>%s*([%a_][%w_]*)%s*:%s*([^;]+)")
        if not name then name, typ = line:match("%f[%a]var%s+([%a_][%w_]*)%s*:%s*([^;]+)") end
        if name then kind = "wgsl_binding"; extra = { group = tonumber(group), binding = tonumber(binding) } end
        if not name then name, typ = line:match("^%s*const%s+([%a_][%w_]*)%s*:%s*([^=;]+)"); kind = "const" end
        if not name then name, typ = line:match("^%s*override%s+([%a_][%w_]*)%s*:%s*([^=;]+)"); kind = "override" end
        if not name then name = line:match("^%s*struct%s+([%a_][%w_]*)"); kind = "struct"; if name then block = "struct" end end
      elseif depth == 1 and block == "struct" then
        name, typ = line:match("^%s*([%a_][%w_]*)%s*:%s*([^,]+)"); kind = "field"
      end
    else
      if depth == 0 or depth == 1 then
        typ, name = line:match("^%s*SHADER_PARAMETER[%w_]*%s*%(%s*([^,]+)%s*,%s*([%a_][%w_]*)")
        if name then kind = "param" end
      end
      if not name then name = line:match("^%s*#%s*define%s+([%a_][%w_]*)") end
      if name and not kind then
        kind = "macro"
        local params = line:match("^%s*#%s*define%s+" .. name .. "%(([^)]*)%)")
        if params then extra = { params = {} }; for p in params:gmatch("[%a_][%w_]*") do table.insert(extra.params, p) end end
      elseif not name and depth == 0 then
        name = line:match("^%s*cbuffer%s+([%a_][%w_]*)")
        if name then kind = "cbuffer"; block = "cbuffer" end
        if not name then
          typ, name = line:match("^%s*static%s+const%s+([%w_<>]+)%s+([%a_][%w_]*)")
          if not name then typ, name = line:match("^%s*const%s+([%w_<>]+)%s+([%a_][%w_]*)") end
          if name then kind = "const" end
        end
        if not name and not line:find("%(") then
          typ, name = line:match("^%s*([%w_<>]+)%s+([%a_][%w_]*)%s*[%[;:=]")
          if name then kind = "param" end
        end
      elseif not name and depth == 1 and block == "cbuffer" then
        typ, name = line:match("^%s*([%w_<>]+)%s+([%a_][%w_]*)%s*[%[;:=]"); kind = "param"
      end
    end
    if name then add(index, path, row - 1, line, name, kind, typ and vim.trim(typ), extra) end
    local _, opens = line:gsub("{", "")
    local _, closes = line:gsub("}", "")
    depth = math.max(0, depth + opens - closes)
    if closes > 0 and depth == 0 then block = nil end
  end
end

local function resolve(index, from, target)
  local candidates = {}
  local prefixes = vim.tbl_keys(index.config.include_mappings or {})
  table.sort(prefixes, function(a, b) return #a > #b end)
  for _, prefix in ipairs(prefixes) do
    local directory = index.config.include_mappings[prefix]
    if target == prefix or target:sub(1, #prefix + 1) == prefix .. "/" then
      local base = directory:match("^[/\\]") or directory:match("^%a:")
      candidates[#candidates + 1] = (base and directory or index.root .. "/" .. directory) .. target:sub(#prefix + 1)
    end
  end
  candidates[#candidates + 1] = vim.fs.dirname(from) .. "/" .. target
  candidates[#candidates + 1] = index.root .. "/" .. target
  for _, candidate in ipairs(candidates) do
    if inside(candidate, index.root) and index.file_keys[key(candidate)] then return index.file_keys[key(candidate)] end
  end
end

function M.include_target(path)
  return resolve(M.build(), normalize(vim.api.nvim_buf_get_name(0)), path)
end

function M.build(opts)
  local cfg = M.config(opts)
  local root = normalize(cfg.root or M.project_root(vim.api.nvim_buf_get_name(0)))
  local files, truncated = files_under(root, cfg.max_files)
  local index = { root = root, config = cfg, files = files, truncated = truncated, decls = {}, by_name = {}, file_keys = {}, lines = {}, includes = {}, dependents = {} }
  for _, path in ipairs(files) do index.file_keys[key(path)] = path end
  for _, path in ipairs(files) do
    local raw = source(path)
    local lines = vim.split(clean(table.concat(raw, "\n")), "\n", { plain = true })
    index.lines[path] = lines
    declarations(index, path, lines)
    index.includes[path] = {}
    for row, line in ipairs(raw) do
      local target
      if lines[row]:match("^%s*#%s*include%f[%W]") then
        target = line:match('^%s*#%s*include%s*"([^"]+)"') or line:match('^%s*#%s*include%s*<([^>]+)>')
      end
      if target then
        local resolved = resolve(index, path, target)
        if resolved then
          table.insert(index.includes[path], resolved)
          index.dependents[resolved] = index.dependents[resolved] or {}
          table.insert(index.dependents[resolved], path)
        end
      end
    end
  end
  return index
end

function M.references(index, name)
  local result = {}
  for _, path in ipairs(index.files) do
    for row, line in ipairs(index.lines[path]) do
      if not line:match("^%s*#%s*include%f[%W]") then
        for start, token in line:gmatch("()([%a_][%w_]*)") do
          if token == name then
            result[#result + 1] = { filename = path, lnum = row, col = start, text = vim.trim(line) }
          end
        end
      end
    end
  end
  return result
end

function M.impact(index, path)
  path = index.file_keys[key(path)]
  if not path then return {} end
  local visited, queue, result = { [path] = true }, { path }, {}
  local i = 1
  while i <= #queue do
    for _, dependent in ipairs(index.dependents[queue[i]] or {}) do
      if not visited[dependent] then visited[dependent] = true; queue[#queue + 1] = dependent; result[#result + 1] = dependent end
    end
    i = i + 1
  end
  table.sort(result)
  return result
end

local function quickfix(title, items)
  vim.fn.setqflist({}, " ", { title = title, items = items })
  if #items > 0 then vim.cmd("copen") else vim.notify("shader-peek: 没有结果", vim.log.levels.INFO) end
end

function M.register(opts)
  local function index() return M.build(opts) end
  vim.api.nvim_create_user_command("ShaderPeekIndex", function()
    local idx = index()
    local items = {}
    for _, d in ipairs(idx.decls) do items[#items + 1] = { filename = d.file, lnum = d.row + 1, col = d.col + 1, text = d.kind .. " " .. d.name } end
    quickfix("ShaderPeek Index" .. (idx.truncated and " (truncated)" or ""), items)
  end, { desc = "索引项目 shader 参数" })
  vim.api.nvim_create_user_command("ShaderPeekReferences", function(args)
    local name = args.args ~= "" and args.args or vim.fn.expand("<cword>")
    quickfix("ShaderPeek References: " .. name, M.references(index(), name))
  end, { nargs = "?", desc = "查找项目内符号引用" })
  vim.api.nvim_create_user_command("ShaderPeekImpact", function()
    local idx = index()
    local items = {}
    for _, path in ipairs(M.impact(idx, vim.api.nvim_buf_get_name(0))) do items[#items + 1] = { filename = path, lnum = 1, col = 1, text = "include 依赖" } end
    quickfix("ShaderPeek Impact", items)
  end, { desc = "查找项目内传递 include 依赖" })
end

return M
