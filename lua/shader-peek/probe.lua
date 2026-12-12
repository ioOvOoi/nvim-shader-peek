local config = require("shader-peek.config")
local eval = require("shader-peek.eval")

local M = {}

local function fmt_num(x)
  if type(x) ~= "number" then
    return tostring(x)
  end
  if math.abs(x) < 1e-9 then
    x = 0
  end
  if math.abs(x - math.floor(x + 0.5)) < 1e-6 then
    return string.format("%d", math.floor(x + 0.5))
  end
  local s = string.format("%.4f", x)
  s = s:gsub("0+$", ""):gsub("%.$", "")
  return s
end

local function normalize_prop_type(type_text)
  if type(type_text) ~= "string" then
    return nil
  end
  local trimmed = vim.trim(type_text)
  if trimmed == "Color" then
    return "Color"
  elseif trimmed == "Vector" then
    return "Vector"
  elseif trimmed == "Float" then
    return "Float"
  elseif trimmed == "Int" or trimmed == "Integer" then
    return "Int"
  elseif trimmed:match("^Range%s*%(") then
    return "Range"
  end
  return nil
end

local function parse_tuple_numbers(def_text)
  local inner = def_text:match("^%s*%((.-)%)%s*$")
  if not inner then
    return nil
  end
  local vals = {}
  for part in inner:gmatch("[^,]+") do
    local r = eval.parse_number_literal(part)
    if not r.ok or type(r.value) ~= "number" then
      return nil
    end
    table.insert(vals, r.value)
  end
  return vals
end

---解析 ShaderLab `Properties` 块的默认值。
---仅当 filetype == "shaderlab" 且 treesitter shaderlab 解析器可用时解析；其余情况返回 `{}`。
---单条解析失败跳过不抛错。
---@param bufnr integer|nil
---@return table<string, number|number[]>
function M.properties_defaults(bufnr)
  bufnr = (bufnr == nil or bufnr == 0) and vim.api.nvim_get_current_buf() or bufnr
  if not bufnr or not vim.api.nvim_buf_is_valid(bufnr) then
    return {}
  end
  if vim.bo[bufnr].filetype ~= "shaderlab" then
    return {}
  end

  local ok_parser, parser = pcall(vim.treesitter.get_parser, bufnr, "shaderlab")
  if not ok_parser or not parser then
    return {}
  end

  local ok_query, query = pcall(vim.treesitter.query.parse, "shaderlab", "(property_declaration) @prop")
  if not ok_query or not query then
    return {}
  end

  local ok_trees, trees = pcall(function()
    return parser:parse()
  end)
  if not ok_trees or not trees or not trees[1] then
    return {}
  end

  local root = trees[1]:root()
  local defaults = {}

  for _, prop_node in query:iter_captures(root, bufnr, 0, -1) do
    pcall(function()
      if prop_node:type() ~= "property_declaration" then
        return
      end
      local name_node = prop_node:field("name")[1]
      local type_node = prop_node:field("type")[1]
      local def_nodes = prop_node:field("default")
      if not name_node or not type_node or not def_nodes or #def_nodes == 0 then
        return
      end

      local prop_name = vim.trim(vim.treesitter.get_node_text(name_node, bufnr))
      if prop_name == "" then
        return
      end

      local type_text = vim.treesitter.get_node_text(type_node, bufnr)
      local prop_type = normalize_prop_type(type_text)
      if not prop_type then
        return
      end

      local first_def = def_nodes[1]
      local last_def = def_nodes[#def_nodes]
      local dsr, dsc = first_def:start()
      local der, dec = last_def:end_()
      local def_lines = vim.api.nvim_buf_get_text(bufnr, dsr, dsc, der, dec, {})
      local def_text = table.concat(def_lines, "\n")

      if prop_type == "Color" then
        local vals = parse_tuple_numbers(def_text)
        if vals and #vals == 4 then
          defaults[prop_name] = vals
        end
      elseif prop_type == "Vector" then
        local vals = parse_tuple_numbers(def_text)
        if vals and #vals >= 1 then
          defaults[prop_name] = vals
        end
      elseif prop_type == "Range" or prop_type == "Float" or prop_type == "Int" then
        local r = eval.parse_number_literal(def_text)
        if r.ok and type(r.value) == "number" then
          defaults[prop_name] = r.value
        end
      end
    end)
  end

  return defaults
end

---汇总当前 buffer 可用的基础探测输入（config.probe.values -> Unity Properties 默认值）。
---名称匹配区分大小写，只做精确匹配。临时覆盖不在此函数里。
---@param bufnr integer|nil
---@return table<string, number|number[]>
function M.base_inputs(bufnr)
  local cfg = config.get()
  local out = {}
  local probe_cfg = cfg and cfg.probe
  if type(probe_cfg) == "table" and type(probe_cfg.values) == "table" then
    for k, v in pairs(probe_cfg.values) do
      if type(k) == "string" then
        if type(v) == "number" then
          out[k] = v
        elseif type(v) == "table" then
          out[k] = vim.deepcopy(v)
        end
      end
    end
  end

  local prop_defs = M.properties_defaults(bufnr)
  for k, v in pairs(prop_defs) do
    out[k] = type(v) == "table" and vim.deepcopy(v) or v
  end

  return out
end

-- 会话内临时覆盖：来自 lab 面板与预设，不写 config，窗口/预设切换只改这张表。
local overrides = {}

local function valid_override_value(value)
  if type(value) == "number" then
    return value == value and value ~= math.huge and value ~= -math.huge
  end
  if type(value) == "table" then
    if #value == 0 or #value > 4 or not vim.islist(value) then
      return false
    end
    for _, item in ipairs(value) do
      if type(item) ~= "number" or item ~= item or item == math.huge or item == -math.huge then
        return false
      end
    end
    return true
  end
  return false
end

---设置单条临时覆盖；value 为 nil 时删除该条。非法值返回 false。
---@param name string
---@param value number|number[]|nil
---@return boolean
function M.set_override(name, value)
  if type(name) ~= "string" or not name:match("^[%a_][%w_]*$") then
    return false
  end
  if value == nil then
    overrides[name] = nil
    return true
  end
  if not valid_override_value(value) then
    return false
  end
  overrides[name] = type(value) == "table" and vim.deepcopy(value) or value
  return true
end

---整体替换临时覆盖表；任何条目非法时保留原状态。
---@param values table<string, number|number[]>
---@return boolean
function M.set_overrides(values)
  if type(values) ~= "table" then
    return false
  end
  for k, v in pairs(values) do
    if type(k) ~= "string" or not k:match("^[%a_][%w_]*$") or not valid_override_value(v) then
      return false
    end
  end
  overrides = vim.deepcopy(values)
  return true
end

---@return table<string, number|number[]>
function M.get_overrides()
  return vim.deepcopy(overrides)
end

function M.clear_overrides()
  overrides = {}
end

---汇总探测输入：基础输入之上再应用临时覆盖（覆盖优先级最高）。
---@param bufnr integer|nil
---@return table<string, number|number[]>
function M.inputs(bufnr)
  local out = M.base_inputs(bufnr)
  for k, v in pairs(overrides) do
    out[k] = type(v) == "table" and vim.deepcopy(v) or v
  end
  return out
end

local function format_assumption_value(val)
  if type(val) == "number" then
    return fmt_num(val)
  elseif type(val) == "table" then
    local parts = {}
    for _, c in ipairs(val) do
      if type(c) ~= "number" then
        return nil
      end
      table.insert(parts, fmt_num(c))
    end
    if #parts == 0 then
      return nil
    end
    return "(" .. table.concat(parts, ",") .. ")"
  end
  return nil
end

local function get_max_assumptions()
  local cfg = config.get()
  local probe_cfg = cfg and cfg.probe
  if type(probe_cfg) == "table" and type(probe_cfg.max_assumptions) == "number" then
    return probe_cfg.max_assumptions
  end
  return 3
end

---生成假设列表（如 `"uv=(0.5,0.5,0,0)"`）；超过 `max_assumptions` 时返回 nil。
---@param names string[]
---@param inputs table<string, number|number[]>|nil
---@return string[]|nil
function M.assumptions(names, inputs)
  if type(names) ~= "table" then
    return {}
  end
  inputs = type(inputs) == "table" and inputs or {}
  local max_assumptions = get_max_assumptions()
  local out = {}
  local seen = {}

  for _, name in ipairs(names) do
    if type(name) == "string" and not seen[name] then
      seen[name] = true
      local val = inputs[name]
      if val ~= nil then
        local formatted = format_assumption_value(val)
        if formatted then
          table.insert(out, name .. "=" .. formatted)
          if #out > max_assumptions then
            return nil
          end
        end
      end
    end
  end

  return out
end

---生成简短的 eol 假设前缀（如 `"uv=0.5, nDotL=0.5"`）；无匹配或超限时返回 nil。
---@param names string[]
---@param inputs table<string, number|number[]>|nil
---@return string|nil
function M.describe(names, inputs)
  if type(names) ~= "table" then
    return nil
  end
  inputs = type(inputs) == "table" and inputs or {}
  local max_assumptions = get_max_assumptions()
  local parts = {}
  local seen = {}

  for _, name in ipairs(names) do
    if type(name) == "string" and not seen[name] then
      seen[name] = true
      local val = inputs[name]
      if val ~= nil then
        local scalar_repr = nil
        if type(val) == "number" then
          scalar_repr = fmt_num(val)
        elseif type(val) == "table" and type(val[1]) == "number" then
          scalar_repr = fmt_num(val[1])
        end
        if scalar_repr then
          table.insert(parts, name .. "=" .. scalar_repr)
          if #parts > max_assumptions then
            return nil
          end
        end
      end
    end
  end

  if #parts == 0 then
    return nil
  end
  return table.concat(parts, ", ")
end

return M
