local M = {}

---@class ShaderPeek.Config
M.defaults = {
  features = {
    swatch = true,
    bar = true,
    eval = true,
    adjust = true,
    float = true,
    curve = true,
    refactor = true,
    -- 代入探测输入（uv/time/Properties 默认值）后求值，行尾显示 `[uv=0.5] ≈x`。
    probe = true,
    -- 只推导值域，行尾显示 `∈ [0.20, 0.80]`。
    interval = true,
  },
  units = {},
  unit_file = ".shader-peek.toml",
  -- 虚拟输入探测：把「名字 → 值」代入含变量的表达式。只代入显式声明的名字，
  -- 其余标识符保持未求值（不猜），超过 max_assumptions 条假设则整体放弃探测。
  probe = {
    values = {
      uv = { 0.5, 0.5, 0, 0 },
      uv0 = { 0.5, 0.5, 0, 0 },
      texcoord = { 0.5, 0.5, 0, 0 },
      time = 0,
      _Time = { 0, 1, 2, 3 },
    },
    max_assumptions = 3,
  },
  filetypes = { "hlsl", "glsl", "shaderlab", "gdshader", "wgsl" },
  color_space = "auto", -- "auto" | "linear" | "srgb"
  bar_scope = "parameters", -- "parameters" | "all"
  color_scope = "constructors", -- "constructors" | "all"
  precision = 4,
  debounce_ms = 120,
  swatch_width = 2,
  -- 标量条宽度。默认与色块同宽（swatch_width = 2），避免长条干扰阅读。
  bar_width = 2,
  keymaps = {
    enable = true,
    adjust_next = "<C-a>",
    adjust_prev = "<C-x>",
    action = "<C-CR>",
    float_open = "<leader>ss",
    expand_line = "<leader>s<CR>",
    flip_polarity = "<leader>sf",
    next_same = "]s",
    prev_same = "[s",
    goto_def = "<leader>sd",
    lock_comp_prefix = "<leader>s",
  },
  limits = {
    max_lines = 20000,
    max_marks = 2000,
  },
}

M.values = vim.deepcopy(M.defaults)
M.options = M.values

local function collect_unknown_keys(opts, schema, prefix, out)
  if type(opts) ~= "table" then
    return
  end
  for k, v in pairs(opts) do
    if type(k) == "string" then
      local full_key = prefix ~= "" and (prefix .. "." .. k) or k
      local default_val = schema[k]
      if default_val == nil then
        table.insert(out, full_key)
      elseif full_key ~= "units" and full_key ~= "probe.values" and type(v) == "table" and type(default_val) == "table" and not vim.islist(default_val) then
        collect_unknown_keys(v, default_val, full_key, out)
      end
    end
  end
end

---@param opts table|nil
---@return ShaderPeek.Config
function M.setup(opts)
  local merged = vim.deepcopy(M.defaults)
  if type(opts) == "table" then
    local unknown = {}
    collect_unknown_keys(opts, M.defaults, "", unknown)
    if #unknown > 0 then
      table.sort(unknown)
      vim.notify(
        "shader-peek: unknown config key(s): " .. table.concat(unknown, ", "),
        vim.log.levels.WARN
      )
    end
    merged = vim.tbl_deep_extend("force", merged, opts)
  end
  M.values = merged
  M.options = merged
  return M.values
end

---@return ShaderPeek.Config
function M.get()
  return M.values
end

local function strip_toml_comment(line)
  local in_dq = false
  local in_sq = false
  local i = 1
  while i <= #line do
    local ch = line:sub(i, i)
    if ch == "\\" and in_dq then
      i = i + 2
    elseif ch == '"' and not in_sq then
      in_dq = not in_dq
      i = i + 1
    elseif ch == "'" and not in_dq then
      in_sq = not in_sq
      i = i + 1
    elseif ch == "#" and not in_dq and not in_sq then
      return line:sub(1, i - 1)
    else
      i = i + 1
    end
  end
  return line
end

local function parse_toml_value(raw)
  local s = vim.trim(raw)
  local dq = s:match('^"(.*)"$')
  if dq then
    return dq
  end
  local sq = s:match("^'(.*)'$")
  if sq then
    return sq
  end
  if s == "true" then
    return true
  elseif s == "false" then
    return false
  end
  local arr = s:match("^%[(.*)%]$")
  if arr then
    local out = {}
    for item in arr:gmatch("[^,]+") do
      local v = parse_toml_value(item)
      if v ~= nil then
        table.insert(out, v)
      end
    end
    return out
  end
  local num = tonumber(s)
  if num then
    return num
  end
  return s
end

---@param lines string[]
---@return table<string, table>
local function parse_units_toml(lines)
  local units = {}
  local current_name = nil
  for _, raw_line in ipairs(lines) do
    local line = vim.trim(strip_toml_comment(raw_line))
    if line ~= "" then
      local sec = line:match("^%[(.-)%]$")
      if sec then
        sec = vim.trim(sec)
        local name = sec:match('^units%."(.-)"$')
          or sec:match("^units%.'(.-)'$")
          or sec:match("^units%.([%w_%-%*%.]+)$")
        current_name = name
        if current_name and not units[current_name] then
          units[current_name] = {}
        end
      elseif current_name then
        local k, v = line:match("^([%w_]+)%s*=%s*(.+)$")
        if k and v then
          units[current_name][k] = parse_toml_value(v)
        end
      end
    end
  end

  for _, cfg in pairs(units) do
    if cfg.range == nil and type(cfg.min) == "number" and type(cfg.max) == "number" then
      cfg.range = { cfg.min, cfg.max }
    end
    cfg.min, cfg.max = nil, nil
  end
  return units
end

---向上查找项目级单位配置文件（默认 .shader-peek.toml）并与 config.units 合并。
---@param bufnr integer|nil
---@return table<string, table>
function M.load_project_units(bufnr)
  local base = vim.deepcopy(M.values.units or {})
  bufnr = (bufnr == nil or bufnr == 0) and vim.api.nvim_get_current_buf() or bufnr
  local unit_file = M.values.unit_file or ".shader-peek.toml"
  if type(unit_file) ~= "string" or unit_file == "" then
    return base
  end

  local start_dir = vim.fn.getcwd()
  if vim.api.nvim_buf_is_valid(bufnr) then
    local buf_name = vim.api.nvim_buf_get_name(bufnr)
    if buf_name and buf_name ~= "" then
      local dir = vim.fn.fnamemodify(buf_name, ":p:h")
      if dir and dir ~= "" then
        start_dir = dir
      end
    end
  end

  local found = vim.fs.find(unit_file, { path = start_dir, upward = true, type = "file" })
  local toml_path = found and found[1] or nil
  if not toml_path or vim.fn.filereadable(toml_path) ~= 1 then
    return base
  end

  local ok_read, lines = pcall(vim.fn.readfile, toml_path)
  if not ok_read or type(lines) ~= "table" then
    return base
  end

  local project_units = parse_units_toml(lines)
  return vim.tbl_deep_extend("force", base, project_units)
end

return M
