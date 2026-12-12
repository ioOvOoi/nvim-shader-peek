local eval = require("shader-peek.eval")
local M = { namespace = vim.api.nvim_create_namespace("shader-peek.math") }

local function copy(v)
  if type(v) ~= "table" then return v end
  local out = {}
  for i, x in ipairs(v) do out[i] = x end
  return out
end

local function value(node, buf, env)
  local result = eval.eval_node_with_env(node, buf, env)
  if result.ok then return result.value end
end

local function lookup(env, node, buf)
  if node:type() ~= "identifier" then return value(node, buf, env) end
  local name = vim.treesitter.get_node_text(node, buf)
  local entry = env[name]
  if entry then return copy(entry.value) end
  return value(node, buf, env)
end

local function define(node, buf, env)
  if node:type() ~= "declaration" then return end
  local type_node = node:field("type")[1]
  local type_name = type_node and vim.treesitter.get_node_text(type_node, buf) or ""
  if type_name:match("^const ") then return end
  for child in node:iter_children() do
    if child:type() == "init_declarator" then
      local name_node, initial = child:field("declarator")[1], child:field("value")[1]
      local v = initial and lookup(env, initial, buf)
      if name_node and v ~= nil then env[vim.treesitter.get_node_text(name_node, buf)] = { value = copy(v) } end
    end
  end
end

local function all_zero(v)
  if type(v) ~= "table" or #v == 0 then
    return false
  end
  for _, component in ipairs(v) do
    if component ~= 0 then return false end
  end
  return true
end

local function any(v, predicate)
  if type(v) == "number" then return predicate(v) end
  if type(v) == "table" then
    for _, x in ipairs(v) do
      if type(x) ~= "number" then return false end
      if predicate(x) then return true end
    end
  end
  return false
end

function M.run(buf, opts)
  buf = (buf == nil or buf == 0) and vim.api.nvim_get_current_buf() or buf
  opts = opts or vim.g.shader_peek_math or {}
  local parser = vim.treesitter.get_parser(buf, vim.bo[buf].filetype)
  parser:parse(true)
  local results = {}
  local function report(node, code, message, severity)
    if opts[code] == false then return end
    local sr, sc, er, ec = node:range()
    results[#results + 1] = { lnum = sr, col = sc, end_lnum = er, end_col = ec,
      severity = severity or vim.diagnostic.severity.WARN, source = "shader-peek", code = code, message = message }
  end
  local function walk(node, env)
    local kind = node:type()
    if kind == "compound_statement" or kind == "function_definition" then env = vim.deepcopy(env) end
    if kind == "declaration" then
      local type_node = node:field("type")[1]
      local type_name = type_node and vim.treesitter.get_node_text(type_node, buf)
      if type_name and type_name:match("^half[234]?$") then
        for child in node:iter_children() do
          if child:type() == "init_declarator" then
            local initial = child:field("value")[1]
            local v = initial and lookup(env, initial, buf)
            if any(v, function(x) return math.abs(x) > 65504 or (x ~= 0 and math.abs(x) < 2 ^ -24) end) then
              report(initial, "half_precision", "数值超出 IEEE binary16 有限范围或小于最小非零值")
            end
          end
        end
      end
      define(node, buf, env)
    elseif kind == "binary_expression" then
      local left, right = node:field("left")[1], node:field("right")[1]
      if left and right then
        local text
        for child in node:iter_children() do
          if not child:named() then
            local candidate = vim.trim(vim.treesitter.get_node_text(child, buf))
            if candidate == "/" or candidate == "%" or candidate == "*" or candidate == "+" or candidate == "-" then text = candidate end
          end
        end
        local lv, rv = lookup(env, left, buf), lookup(env, right, buf)
        if (text == "/" or text == "%") and any(rv, function(x) return x == 0 end) then
          report(right, "division_zero", "除数为零")
        elseif ((text == "*" or text == "/") and rv == 1 or (text == "+" or text == "-") and rv == 0) and lv == nil then
          report(node, "redundant", "恒等运算可能冗余", vim.diagnostic.severity.HINT)
        end
      end
    elseif kind == "call_expression" then
      local fn, args = node:field("function")[1], node:field("arguments")[1]
      if fn and args then
        local name = vim.treesitter.get_node_text(fn, buf)
        local children = {}
        for child in args:iter_children() do
          if child:named() and child:type() ~= "comment" then children[#children + 1] = child end
        end
        local v = children[1] and lookup(env, children[1], buf)
        if name == "sqrt" and any(v, function(x) return x < 0 end) then
          report(children[1], "negative_sqrt", "sqrt 参数为负数")
        elseif (name == "rsqrt" or name == "inversesqrt" or name == "log" or name == "log2" or name == "log10") and any(v, function(x) return x <= 0 end) then
          report(children[1], "invalid_domain", name .. " 参数必须大于零")
        elseif name == "normalize" and all_zero(v) then
          report(children[1], "zero_vector", "无法归一化零向量")
        elseif name == "smoothstep" and children[2] then
          local v2 = lookup(env, children[2], buf)
          if type(v) == "number" and type(v2) == "number" and v >= v2 then
            report(node, "smoothstep_bounds", "smoothstep 边界必须递增")
          end
        end
      end
    end
    for child in node:iter_children() do
      if child:named() then walk(child, env) end
    end
  end
  parser:for_each_tree(function(tree) walk(tree:root(), {}) end)
  vim.diagnostic.set(M.namespace, buf, results)
  return results
end

function M.register(opts)
  vim.api.nvim_create_user_command("ShaderPeekDiagnose", function() M.run(0, opts) end,
    { desc = "诊断当前着色器的静态数值问题", force = true })
end

return M
