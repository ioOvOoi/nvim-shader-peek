-- 命名参数快照：只替换经过静态求值验证的单行声明值。
local M = {}
local states = {}

local function buf_id(buf)
  return (buf and buf ~= 0) and buf or vim.api.nvim_get_current_buf()
end

local function collect(lines)
  local values = {}
  local in_comment = false
  for row, line in ipairs(lines) do
    -- 注释和代码混合的行不采集，避免把注释中的声明当成可写参数。
    local code = line
    if in_comment then
      if line:find("*/", 1, true) then in_comment = false end
      code = ""
    elseif line:find("/*", 1, true) then
      in_comment = not line:find("*/", line:find("/*", 1, true) + 2, true)
      code = ""
    else
      code = line:match("^(.-)//") or line
    end
    local name, expr, start_col, signature
    local prefix, rest = code:match("^(%s*#%s*define%s+)(.+)$")
    if prefix then
      local key, gap, value = rest:match("^([%a_][%w_]*)(%s+)(.-)%s*$")
      if key and value ~= "" then
        name, expr, start_col, signature = key, value, #prefix + #key + #gap, "define"
      end
    else
      local left, value = code:match("^(.-=%s*)(.-)%s*;%s*$")
      if left then
        local declaration = left:match("^%s*(.-)%s*=%s*$")
        name = declaration and declaration:match("[%w_]+%s+([%a_][%w_]*)$")
        if name and declaration:match("^[%w_%s]+$") then
          expr, start_col, signature = value, #left, declaration:gsub("%s+", " ")
        end
      else
        left, value = code:match("^(%s*[%a_][%w_]*%s*%b()%s*=%s*)(.-)%s*$")
        if left then
          name = left:match("^%s*([%a_][%w_]*)")
          expr, start_col, signature = value, #left, left:gsub("%s+", " ")
        end
      end
    end
    if name and expr and expr ~= "" then
      local check = expr
      if check:match("^%b()$") and check:find(",", 1, true) then
        check = "float" .. tostring(select(2, check:gsub(",", "")) + 1) .. check
      end
      local result = require("shader-peek.eval").eval_text(check)
      if result.ok then
        local entry = { name = name, text = expr, row = row - 1, col = start_col, signature = signature }
        if values[name] then
          values[name].duplicate = true
        else
          values[name] = entry
        end
      end
    end
  end
  return values
end

local function state(buf)
  if not states[buf] then
    states[buf] = { snapshots = {} }
    vim.api.nvim_create_autocmd({ "BufDelete", "BufWipeout" }, {
      buffer = buf, once = true, callback = function() states[buf] = nil end,
    })
  end
  return states[buf]
end

function M.save(buf, name)
  buf = buf_id(buf)
  assert(type(name) == "string" and name ~= "", "snapshot name required")
  assert(name ~= "current" and name ~= "initial" and name ~= "disk", "reserved snapshot name")
  local values = collect(vim.api.nvim_buf_get_lines(buf, 0, -1, false))
  assert(next(values), "no supported parameters found")
  for _, value in pairs(values) do
    assert(not value.duplicate, "duplicate parameter: " .. value.name)
  end
  state(buf).snapshots[name] = values
  return vim.deepcopy(values)
end

function M.restore(buf, name)
  buf = buf_id(buf)
  local target = assert(state(buf).snapshots[name], "snapshot not found: " .. tostring(name))
  local current = collect(vim.api.nvim_buf_get_lines(buf, 0, -1, false))
  local edits = {}
  for key, value in pairs(target) do
    local now = current[key]
    if not now or now.duplicate or now.signature ~= value.signature then
      return false, "conflict: missing, duplicate or changed declaration " .. key
    end
    if now.text ~= value.text then
      edits[#edits + 1] = { row = now.row, col = now.col, old = now.text, new = value.text }
    end
  end
  table.sort(edits, function(a, b) return a.row > b.row or (a.row == b.row and a.col > b.col) end)
  if #edits > 0 then
    vim.api.nvim_buf_call(buf, function()
      vim.o.undolevels = vim.o.undolevels
      for i, edit in ipairs(edits) do
        if i > 1 then vim.cmd("undojoin") end
        vim.api.nvim_buf_set_text(buf, edit.row, edit.col, edit.row, edit.col + #edit.old, { edit.new })
      end
    end)
  end
  return true
end

function M.capture_initial(buf)
  buf = buf_id(buf)
  local s = state(buf)
  if not s.initial then
    s.initial = collect(vim.api.nvim_buf_get_lines(buf, 0, -1, false))
  end
end

local function source(buf, name)
  if name == "current" then
    return collect(vim.api.nvim_buf_get_lines(buf, 0, -1, false))
  elseif name == "initial" then
    return assert(state(buf).initial, "initial snapshot unavailable")
  elseif name == "disk" then
    local path = vim.api.nvim_buf_get_name(buf)
    assert(path ~= "" and vim.fn.filereadable(path) == 1, "disk file unavailable")
    return collect(vim.fn.readfile(path))
  end
  return assert(state(buf).snapshots[name], "snapshot not found: " .. tostring(name))
end

function M.compare(buf, left, right)
  buf = buf_id(buf)
  local a, b = source(buf, left), source(buf, right or "current")
  local names, diff = {}, {}
  for name in pairs(a) do names[name] = true end
  for name in pairs(b) do names[name] = true end
  for name in pairs(names) do
    local x, y = a[name], b[name]
    assert(not (x and x.duplicate) and not (y and y.duplicate), "duplicate parameter: " .. name)
    if not x or not y or x.text ~= y.text or x.signature ~= y.signature then
      diff[#diff + 1] = { name = name, old = x and x.text or nil, new = y and y.text or nil,
        row = y and y.row or (x and x.row) }
    end
  end
  table.sort(diff, function(x, y) return x.name < y.name end)
  return diff
end

function M.switch(buf, a, b)
  buf = buf_id(buf)
  local da, db = M.compare(buf, a, "current"), M.compare(buf, b, "current")
  if #da == 0 then return M.restore(buf, b) end
  if #db == 0 then return M.restore(buf, a) end
  return false, "conflict: current parameters differ from both snapshots"
end

local function report(fn)
  local ok, result, detail = pcall(fn)
  if not ok or result == false then
    vim.notify("shader-peek snapshot: " .. tostring(ok and detail or result), vim.log.levels.ERROR)
  end
end

function M.register(opts)
  opts = opts or vim.g.shader_peek_snap or {}
  local aug = vim.api.nvim_create_augroup("shader_peek_snapshot", { clear = true })
  local function capture(buf)
    local cfg = require('shader-peek').config
    if cfg and vim.api.nvim_buf_is_loaded(buf) and not vim.bo[buf].modified
      and vim.tbl_contains(cfg.filetypes, vim.bo[buf].filetype)
      and not require('shader-peek.viewport').is_large(buf) then
      M.capture_initial(buf)
    end
  end
  vim.api.nvim_create_autocmd({ 'FileType', 'BufReadPost' }, {
    group = aug, callback = function(args) capture(args.buf) end,
  })
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do capture(buf) end
  vim.api.nvim_create_user_command("ShaderPeekSnapshot", function(args)
    report(function() M.save(0, args.args) end)
  end, { nargs = 1, desc = "保存命名参数快照" })
  vim.api.nvim_create_user_command("ShaderPeekRestore", function(args)
    report(function() return M.restore(0, args.args) end)
  end, { nargs = 1, desc = "恢复命名参数快照" })
  vim.api.nvim_create_user_command("ShaderPeekCompare", function(args)
    report(function()
      local left, right = args.fargs[1], args.fargs[2] or "current"
      if left == "switch" then return M.switch(0, right, args.fargs[3] or "B") end
      local buf = vim.api.nvim_get_current_buf()
      local items = {}
      for _, item in ipairs(M.compare(buf, left, right)) do
        items[#items + 1] = { bufnr = buf, lnum = item.row + 1, col = 1,
          text = string.format("%s: %s → %s", item.name, item.old or "(无)", item.new or "(无)") }
      end
      vim.fn.setqflist({}, " ", { title = "ShaderPeek " .. left .. " / " .. right, items = items })
      if opts.open_quickfix ~= false then vim.cmd("copen") end
    end)
  end, { nargs = "+", desc = "比较参数；switch A B 切换快照" })
end

return M
