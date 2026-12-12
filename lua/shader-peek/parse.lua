local config = require("shader-peek.config")
local curve = require("shader-peek.curve")
local eval = require("shader-peek.eval")
local semantics = require("shader-peek.semantics")

local M = {}

local GDSHADER_QUERY_SRC = [[
(call_expression) @call
(binary_expression) @binary
(unary_expression) @unary
(field_expression) @field
(float) @number
(signed_integer) @number
(unsigned_integer) @number
]]

local REQUIRED_NODES = {
  hlsl = {
    "number_literal",
    "call_expression",
    "binary_expression",
    "field_expression",
    "preproc_def",
    "preproc_arg",
  },
  glsl = {
    "number_literal",
    "call_expression",
    "binary_expression",
    "field_expression",
    "preproc_def",
    "preproc_arg",
  },
  shaderlab = {
    "property_declaration",
    "property_type",
    "color_default",
    "number_literal",
  },
  gdshader = {
    "call_expression",
    "binary_expression",
    "float",
    "signed_integer",
  },
}

local gdshader_query_cache = nil

local function get_query(lang)
  local ok_q, q = pcall(vim.treesitter.query.get, lang, "shader_peek")
  if ok_q and q then
    return q, nil
  end
  if lang == "gdshader" then
    if gdshader_query_cache then
      return gdshader_query_cache, nil
    end
    local ok_p, pq = pcall(vim.treesitter.query.parse, "gdshader", GDSHADER_QUERY_SRC)
    if ok_p and pq then
      gdshader_query_cache = pq
      return pq, nil
    end
    return nil, "failed to parse fallback query for gdshader"
  end
  return nil, string.format("missing or invalid shader_peek query for '%s'", lang)
end

local function check_lang_health(bufnr, lang)
  local ok_add, has_lang = pcall(vim.treesitter.language.add, lang)
  if not (ok_add and has_lang) then
    return false, string.format("treesitter parser for '%s' is not installed (run :TSInstall %s)", lang, lang)
  end

  local ok_p, parser = pcall(vim.treesitter.get_parser, bufnr, lang)
  if not ok_p or not parser then
    return false, string.format("failed to initialize treesitter parser for '%s'", lang)
  end

  local ok_ins, info = pcall(vim.treesitter.language.inspect, lang)
  if ok_ins and info and info.symbols then
    for _, sym in ipairs(REQUIRED_NODES[lang] or {}) do
      if info.symbols[sym] == nil then
        return false, string.format("parser '%s' missing required node '%s'", lang, sym)
      end
    end
  end

  local q, qerr = get_query(lang)
  if not q then
    return false, qerr
  end
  return true, nil
end

---@param bufnr integer
---@return boolean ok, string? reason
function M.health(bufnr)
  bufnr = (bufnr == nil or bufnr == 0) and vim.api.nvim_get_current_buf() or bufnr
  if not vim.api.nvim_buf_is_valid(bufnr) then
    return false, "invalid buffer"
  end
  local ft = vim.bo[bufnr].filetype
  if type(ft) ~= "string" or ft == "" then
    return false, "buffer filetype is empty"
  end

  if ft == "wgsl" then
    local ok, parser = pcall(vim.treesitter.get_parser, bufnr, ft)
    if ok and parser then return true end
    return false, "缺少 WGSL 解析器，请运行 :TSInstall wgsl"
  end
  if ft == "shaderlab" then
    local ok_sl, err_sl = check_lang_health(bufnr, "shaderlab")
    if not ok_sl then
      return false, err_sl
    end
    local ok_hl, err_hl = check_lang_health(bufnr, "hlsl")
    if not ok_hl then
      return false, "shaderlab injected hlsl check failed: " .. tostring(err_hl)
    end
    return true, nil
  elseif ft == "hlsl" or ft == "glsl" or ft == "gdshader" then
    return check_lang_health(bufnr, ft)
  end

  return false, "unsupported filetype: " .. ft
end

local function pos_le(r1, c1, r2, c2)
  return r1 < r2 or (r1 == r2 and c1 <= c2)
end

local function is_claimed(claimed, sr, sc, er, ec)
  for _, span in ipairs(claimed) do
    if pos_le(span.sr, span.sc, sr, sc) and pos_le(er, ec, span.er, span.ec) then
      return true
    end
  end
  return false
end

local function claim(claimed, sr, sc, er, ec)
  table.insert(claimed, { sr = sr, sc = sc, er = er, ec = ec })
end

local function is_ctor_name(name)
  return type(name) == "string"
    and (
      name:match("^float[234]$") ~= nil
      or name:match("^half[234]$") ~= nil
      or name:match("^vec[234]$") ~= nil
      or name:match("^ivec[234]$") ~= nil
      or name:match("^uvec[234]$") ~= nil
      or name:match("^bvec[234]$") ~= nil
    )
end

local function is_number_node(node)
  local t = node:type()
  return t == "number_literal" or t == "float" or t == "signed_integer" or t == "unsigned_integer"
end

local function named_args(args_node)
  local out = {}
  for child in args_node:iter_children() do
    if child:named() and child:type() ~= "comment" then
      table.insert(out, child)
    end
  end
  return out
end

local function node_component(node, bufnr)
  local sr, sc, er, ec = node:range()
  return {
    text = vim.treesitter.get_node_text(node, bufnr),
    row = sr,
    col_start = sc,
    end_row = er,
    col_end = ec,
  }
end

---剥掉续行反斜杠，但保留换行，保证后续行号列号映射仍然成立。
---@param text string
---@return string
local function strip_line_continuations(text)
  return (text:gsub("\\\r?\n", "\n"))
end

---把一段字符串里的字节偏移映射回 buffer 的 0 索引行列。
---返回 rows/cols，下标 1..#text 对应每个字节，下标 #text+1 对应末尾边界。
---@param text string
---@param base_row integer 第一行的 0 索引行号
---@param base_col integer 第一行起始的 0 索引列号
---@return integer[] rows, integer[] cols
local function map_positions(text, base_row, base_col)
  local rows, cols = {}, {}
  local row, col = base_row, base_col
  for i = 1, #text do
    rows[i], cols[i] = row, col
    if text:sub(i, i) == "\n" then
      row, col = row + 1, 0
    else
      col = col + 1
    end
  end
  rows[#text + 1], cols[#text + 1] = row, col
  return rows, cols
end

local function all_in_01(vals)
  for _, v in ipairs(vals) do
    if type(v) ~= "number" or v < 0 or v > 1 then
      return false
    end
  end
  return true
end

local function node_op_text(node, bufnr)
  local op_nodes = node:field("operator")
  if op_nodes and op_nodes[1] then
    return vim.treesitter.get_node_text(op_nodes[1], bufnr)
  end
  for child in node:iter_children() do
    if not child:named() then
      local txt = vim.trim(vim.treesitter.get_node_text(child, bufnr))
      if txt ~= "" then
        return txt
      end
    end
  end
  return nil
end

local function unwrap_parens(node)
  while node and node:type() == "parenthesized_expression" do
    local inner = nil
    for child in node:iter_children() do
      if child:named() then
        inner = child
        break
      end
    end
    if not inner then
      break
    end
    node = inner
  end
  return node
end

---查找节点所属的变量声明名或赋值左值名（供 F13 单位匹配使用）。
local function find_binding_var_name(node, bufnr)
  local cur = node
  while cur do
    local t = cur:type()
    if t == "init_declarator" then
      local decl = cur:field("declarator")[1]
      if decl then
        if decl:type() == "identifier" then
          return vim.treesitter.get_node_text(decl, bufnr)
        end
        local id_node = decl:field("declarator")[1]
        if id_node and id_node:type() == "identifier" then
          return vim.treesitter.get_node_text(id_node, bufnr)
        end
      end
    elseif t == "assignment_expression" then
      local left = cur:field("left")[1]
      if left then
        return vim.treesitter.get_node_text(left, bufnr)
      end
    elseif t == "preproc_def" then
      local name_node = cur:field("name")[1]
      if name_node then
        return vim.treesitter.get_node_text(name_node, bufnr)
      end
    elseif t == "function_definition" or t == "compound_statement" then
      break
    end
    cur = cur:parent()
  end
  return nil
end

local function match_unit_config(var_name, project_units)
  if type(var_name) ~= "string" or var_name == "" or type(project_units) ~= "table" then
    return nil
  end
  if project_units[var_name] then
    return project_units[var_name]
  end
  for pat, cfg in pairs(project_units) do
    if type(pat) == "string" and pat ~= "" then
      local ok, matched = pcall(string.match, var_name, "^" .. pat .. "$")
      if ok and matched then
        return cfg
      end
    end
  end
  return nil
end

local function enrich_item_semantics(item, var_name, project_units)
  local meta = item.meta or {}
  item.meta = meta

  if type(item.value) == "number" then
    if meta.known_const == nil then
      meta.known_const = semantics.identify_constant(item.value, meta.text)
    end
  end

  local ucfg = match_unit_config(var_name or meta.name, project_units)
  if ucfg then
    if ucfg.unit then
      meta.unit = ucfg.unit
    end
    if ucfg.range and not meta.range then
      if type(ucfg.range) == "table" and ucfg.range[1] ~= nil and ucfg.range[2] ~= nil then
        meta.range = { min = ucfg.range[1], max = ucfg.range[2] }
      elseif type(ucfg.range) == "table" and ucfg.range.min ~= nil and ucfg.range.max ~= nil then
        meta.range = { min = ucfg.range.min, max = ucfg.range.max }
      end
    end
    if ucfg.scale then
      meta.scale = ucfg.scale
    end
    if meta.unit and type(item.value) == "number" then
      meta.unit_desc = semantics.format_unit(item.value, meta.unit, meta.range)
    end
  end

  if meta.scale == nil and type(item.value) == "number" and not meta.is_int and math.abs(item.value) > 10 then
    meta.scale = "log"
  end

  if item.kind == "range" and type(meta.range) == "table" and meta.range.min ~= nil and meta.range.max ~= nil then
    meta.range_text = semantics.range_endpoints(meta.range.min, meta.range.max)
  end

  if type(item.value) == "table" and item.kind == "vector" then
    local vinfo = semantics.vector_info(item.value)
    meta.vector_len = vinfo.len
    meta.normalized = vinfo.normalized
    meta.vector_text = vinfo.text
  end
end

---收集同文件 #define 与 const / static const 符号表（F15）。
local function collect_symbols(bufnr, root)
  local bindings = {}

  local function visible(name, row, col)
    local entries = bindings[name] or {}
    for i = #entries, 1, -1 do
      local entry = entries[i]
      if pos_le(entry.from_row, entry.from_col, row, col)
        and (not entry.end_row or not pos_le(entry.end_row, entry.end_col, row, col)) then
        return entry.value ~= nil and entry or nil
      end
    end
  end

  local function env_at(node)
    local row, col = node:start()
    return setmetatable({}, { __index = function(_, name) return visible(name, row, col) end })
  end

  local function record(name_node, position, scope, res)
    local name = vim.treesitter.get_node_text(name_node, bufnr)
    local dr, dc = name_node:start()
    local row, col = position:end_()
    local entry = { def_row = dr, def_col = dc, from_row = row, from_col = col }
    if scope then
      entry.end_row, entry.end_col = scope:end_()
    end
    if res and res.ok then
      entry.value, entry.is_int = res.value, res.is_int
    end
    bindings[name] = bindings[name] or {}
    table.insert(bindings[name], entry)
  end

  local function walk(node, scope)
    local ntype = node:type()
    if ntype == "preproc_def" then
      local name_node = node:field("name")[1]
      local val_node = node:field("value")[1]
      if name_node and val_node then
        local txt = strip_line_continuations(vim.treesitter.get_node_text(val_node, bufnr))
        record(name_node, node, nil, eval.eval_text(txt, env_at(node)))
      end
      return
    elseif ntype == "function_definition" or ntype == "compound_statement" or ntype == "for_statement" then
      scope = node
    elseif ntype == "parameter_declaration" and scope and scope:type() == "function_definition" then
      local decl = node:field("declarator")[1]
      if decl and decl:type() == "identifier" then
        record(decl, decl, scope)
      end
    elseif ntype == "declaration" then
      local is_const = false
      for child in node:iter_children() do
        if child:type() == "type_qualifier" and vim.treesitter.get_node_text(child, bufnr) == "const" then
          is_const = true
          break
        end
      end
      local type_node = node:field("type")[1]
      local type_name = type_node and vim.treesitter.get_node_text(type_node, bufnr)
      for _, child in ipairs(node:field("declarator")) do
        local decl, value = child, nil
        if child:type() == "init_declarator" then
          decl = child:field("declarator")[1]
          value = child:field("value")[1]
        end
        if decl and decl:type() == "identifier" then
          local res
          if is_const and value then
            res = eval.eval_node_with_env(value, bufnr, env_at(value))
            if res.ok and type(res.value) == "number" then
              if type_name == "float" or type_name == "half" then
                res.is_int = false
              elseif type_name == "int" or type_name == "uint" then
                res.value = res.value < 0 and math.ceil(res.value) or math.floor(res.value)
                res.is_int = true
              end
            end
          end
          record(decl, child, scope, res)
        end
      end
    end
    for child in node:iter_children() do
      if child:named() then
        walk(child, scope)
      end
    end
  end

  walk(root)
  return env_at
end

local symbol_cache = {}

local function cached_symbols(bufnr, tree)
  local tick = vim.api.nvim_buf_get_changedtick(bufnr)
  local cached = symbol_cache[bufnr]
  if not cached then
    vim.api.nvim_create_autocmd("BufWipeout", {
      buffer = bufnr,
      once = true,
      callback = function() symbol_cache[bufnr] = nil end,
    })
  end
  if not cached or cached.tick ~= tick then
    cached = { tick = tick, trees = {} }
    symbol_cache[bufnr] = cached
  end
  for _, entry in ipairs(cached.trees) do
    if entry.tree == tree then return entry.env end
  end
  local env = collect_symbols(bufnr, tree:root())
  cached.trees[#cached.trees + 1] = { tree = tree, env = env }
  return env
end

local BUILTIN_FREE_CONSTS = {
  PI = true,
  TAU = true,
  TWO_PI = true,
  HALF_PI = true,
  INV_PI = true,
  E = true,
  UNITY_PI = true,
  UNITY_TWO_PI = true,
  UNITY_HALF_PI = true,
  UNITY_INV_PI = true,
}

---提取表达式中的自由变量（最多 1 个），用于 F18/F19 曲线采样。
local function find_single_free_var(node, bufnr, env)
  local vars = {}
  local count = 0

  local function walk(n)
    local t = n:type()
    if t == "call_expression" then
      local args_node = n:field("arguments")[1]
      if args_node then
        for child in args_node:iter_children() do
          if child:named() then
            walk(child)
          end
        end
      end
      return
    elseif t == "field_expression" then
      local arg = n:field("argument")[1]
      if arg and arg:type() == "identifier" then
        local arg_name = vim.treesitter.get_node_text(arg, bufnr)
        if not BUILTIN_FREE_CONSTS[arg_name] and not (env and env[arg_name]) then
          local txt = vim.treesitter.get_node_text(n, bufnr)
          if not vars[txt] then
            vars[txt] = true
            count = count + 1
          end
          return
        end
      end
      if arg then
        walk(arg)
      end
      return
    elseif t == "identifier" then
      local txt = vim.treesitter.get_node_text(n, bufnr)
      if not BUILTIN_FREE_CONSTS[txt] and not (env and env[txt]) then
        if not vars[txt] then
          vars[txt] = true
          count = count + 1
        end
      end
      return
    end
    for child in n:iter_children() do
      if child:named() then
        walk(child)
      end
    end
  end

  walk(node)
  if count ~= 1 then
    return nil
  end
  for k in pairs(vars) do
    return k
  end
  return nil
end

local function make_curve_fn(node, bufnr, var_name, base_env)
  return function(x)
    local local_env = setmetatable({ [var_name] = { value = x, is_int = false } }, { __index = base_env })
    local res = eval.eval_node_with_env(node, bufnr, local_env)
    if res.ok and type(res.value) == "number" then
      return res.value
    end
    return nil
  end
end

local function to_vec3(val)
  if type(val) == "table" and #val >= 3 then
    return { val[1], val[2], val[3] }
  elseif type(val) == "number" then
    return { val, val, val }
  end
  return nil
end

---F21 识别 cosine palette: a + b * cos(TAU * (c * t + d))
local function match_cosine_palette(node, bufnr, env)
  if node:type() ~= "binary_expression" or node_op_text(node, bufnr) ~= "+" then
    return nil
  end
  local left = unwrap_parens(node:field("left")[1])
  local right = unwrap_parens(node:field("right")[1])
  if not left or not right then
    return nil
  end

  local a_node, mul_node
  local lr = eval.eval_node_with_env(left, bufnr, env)
  local rr = eval.eval_node_with_env(right, bufnr, env)
  if lr.ok and not rr.ok then
    a_node, mul_node = left, right
  elseif rr.ok and not lr.ok then
    a_node, mul_node = right, left
  else
    return nil
  end

  local a_vec = to_vec3((lr.ok and lr or rr).value)
  if not a_vec then
    return nil
  end

  if mul_node:type() ~= "binary_expression" or node_op_text(mul_node, bufnr) ~= "*" then
    return nil
  end
  local ml = unwrap_parens(mul_node:field("left")[1])
  local mr = unwrap_parens(mul_node:field("right")[1])
  if not ml or not mr then
    return nil
  end

  local b_res, cos_node
  local mlr = eval.eval_node_with_env(ml, bufnr, env)
  local mrr = eval.eval_node_with_env(mr, bufnr, env)
  if mlr.ok and mr:type() == "call_expression" then
    b_res, cos_node = mlr, mr
  elseif mrr.ok and ml:type() == "call_expression" then
    b_res, cos_node = mrr, ml
  else
    return nil
  end

  local b_vec = to_vec3(b_res.value)
  if not b_vec then
    return nil
  end

  local fn_node = cos_node:field("function")[1]
  local args_node = cos_node:field("arguments")[1]
  if not fn_node or not args_node or vim.treesitter.get_node_text(fn_node, bufnr) ~= "cos" then
    return nil
  end
  local args = named_args(args_node)
  if #args ~= 1 then
    return nil
  end

  local cos_arg = unwrap_parens(args[1])
  if not cos_arg or cos_arg:type() ~= "binary_expression" or node_op_text(cos_arg, bufnr) ~= "*" then
    return nil
  end
  local cl = unwrap_parens(cos_arg:field("left")[1])
  local cr = unwrap_parens(cos_arg:field("right")[1])
  if not cl or not cr then
    return nil
  end

  local tau_res, phase_node
  local clr = eval.eval_node_with_env(cl, bufnr, env)
  local crr = eval.eval_node_with_env(cr, bufnr, env)
  if clr.ok and type(clr.value) == "number" and math.abs(clr.value - 2 * math.pi) < 0.05 then
    tau_res, phase_node = clr, cr
  elseif crr.ok and type(crr.value) == "number" and math.abs(crr.value - 2 * math.pi) < 0.05 then
    tau_res, phase_node = crr, cl
  else
    return nil
  end
  if not tau_res or not phase_node or phase_node:type() ~= "binary_expression" or node_op_text(phase_node, bufnr) ~= "+" then
    return nil
  end

  local pl = unwrap_parens(phase_node:field("left")[1])
  local pr = unwrap_parens(phase_node:field("right")[1])
  if not pl or not pr then
    return nil
  end
  local d_res, ct_node
  local plr = eval.eval_node_with_env(pl, bufnr, env)
  local prr = eval.eval_node_with_env(pr, bufnr, env)
  if plr.ok and not prr.ok then
    d_res, ct_node = plr, pr
  elseif prr.ok and not plr.ok then
    d_res, ct_node = prr, pl
  else
    return nil
  end

  local d_vec = to_vec3(d_res.value)
  if not d_vec or ct_node:type() ~= "binary_expression" or node_op_text(ct_node, bufnr) ~= "*" then
    return nil
  end
  local ctl = unwrap_parens(ct_node:field("left")[1])
  local ctr = unwrap_parens(ct_node:field("right")[1])
  if not ctl or not ctr then
    return nil
  end
  local ctlr = eval.eval_node_with_env(ctl, bufnr, env)
  local ctrr = eval.eval_node_with_env(ctr, bufnr, env)
  local c_vec = ctlr.ok and to_vec3(ctlr.value) or (ctrr.ok and to_vec3(ctrr.value) or nil)
  if not c_vec then
    return nil
  end

  local colors = curve.cosine_palette(a_vec, b_vec, c_vec, d_vec, 60)
  return {
    palette_colors = colors,
    palette_params = { a = a_vec, b = b_vec, c = c_vec, d = d_vec },
  }
end

---F20 识别量化表达式: floor(x * N) / N 或 round(x * N) / N
local function match_quantize(node, bufnr, env)
  if node:type() ~= "binary_expression" or node_op_text(node, bufnr) ~= "/" then
    return nil
  end
  local left = unwrap_parens(node:field("left")[1])
  local right = unwrap_parens(node:field("right")[1])
  if not left or not right or left:type() ~= "call_expression" then
    return nil
  end
  local rres = eval.eval_node_with_env(right, bufnr, env)
  if not rres.ok or type(rres.value) ~= "number" or rres.value < 2 then
    return nil
  end
  local fn_node = left:field("function")[1]
  local args_node = left:field("arguments")[1]
  if not fn_node or not args_node then
    return nil
  end
  local fn_name = vim.treesitter.get_node_text(fn_node, bufnr)
  if fn_name ~= "floor" and fn_name ~= "round" then
    return nil
  end
  local args = named_args(args_node)
  if #args ~= 1 then
    return nil
  end
  local inner = unwrap_parens(args[1])
  if not inner or inner:type() ~= "binary_expression" or node_op_text(inner, bufnr) ~= "*" then
    return nil
  end
  local il = eval.eval_node_with_env(inner:field("left")[1], bufnr, env)
  local ir = eval.eval_node_with_env(inner:field("right")[1], bufnr, env)
  local n = rres.value
  local matched = (il.ok and type(il.value) == "number" and math.abs(il.value - n) < 1e-4)
    or (ir.ok and type(ir.value) == "number" and math.abs(ir.value - n) < 1e-4)
  if not matched then
    return nil
  end
  return math.floor(n + 0.5)
end

---F23 识别频率表达式: uv * k 或 _Time.y * k / iTime * k
local function match_freq(node, bufnr, env)
  if node:type() ~= "binary_expression" then
    return nil
  end
  local op = node_op_text(node, bufnr)
  if op ~= "*" then
    return nil
  end
  local left = unwrap_parens(node:field("left")[1])
  local right = unwrap_parens(node:field("right")[1])
  if not left or not right then
    return nil
  end
  local lr = eval.eval_node_with_env(left, bufnr, env)
  local rr = eval.eval_node_with_env(right, bufnr, env)
  local var_node, factor_res
  if lr.ok and type(lr.value) == "number" and not rr.ok then
    var_node, factor_res = right, lr
  elseif rr.ok and type(rr.value) == "number" and not lr.ok then
    var_node, factor_res = left, rr
  else
    return nil
  end

  local vtxt = vim.treesitter.get_node_text(var_node, bufnr)
  local is_time = vtxt:match("_Time") ~= nil or vtxt == "iTime" or vtxt == "time" or vtxt == "TIME"
  local is_uv = vtxt == "uv" or vtxt:match("^uv%.") ~= nil or vtxt:match("%.uv") ~= nil or vtxt == "vUv"
  if not is_time and not is_uv then
    return nil
  end
  local expr_text = vim.treesitter.get_node_text(node, bufnr)
  return semantics.freq_info(expr_text, factor_res.value, is_time), factor_res.value
end

---F16 识别结构/方向常量: 1.0 - x / x * -1
local function match_structural(node, bufnr, env)
  if node:type() ~= "binary_expression" then
    return nil
  end
  local op = node_op_text(node, bufnr)
  local left = unwrap_parens(node:field("left")[1])
  local right = unwrap_parens(node:field("right")[1])
  if not left or not right then
    return nil
  end
  local lr = eval.eval_node_with_env(left, bufnr, env)
  local rr = eval.eval_node_with_env(right, bufnr, env)
  if op == "-" and lr.ok and not rr.ok and type(lr.value) == "number" and math.abs(lr.value - 1.0) < 1e-6 then
    return "one_minus", 1.0
  elseif op == "*" then
    if lr.ok and not rr.ok and type(lr.value) == "number" and math.abs(lr.value + 1.0) < 1e-6 then
      return "neg_mul", -1.0
    elseif rr.ok and not lr.ok and type(rr.value) == "number" and math.abs(rr.value + 1.0) < 1e-6 then
      return "neg_mul", -1.0
    end
  end
  return nil
end

local function is_ident_excluded(node)
  local parent = node:parent()
  if not parent then
    return true
  end
  local ptype = parent:type()
  if ptype == "call_expression" then
    local fn = parent:field("function")[1]
    if fn and fn:equal(node) then
      return true
    end
  elseif ptype == "field_expression" then
    local fld = parent:field("field")[1]
    if fld and fld:equal(node) then
      return true
    end
  elseif ptype == "init_declarator" then
    local decl = parent:field("declarator")[1]
    if decl and decl:equal(node) then
      return true
    end
  elseif ptype == "preproc_def" then
    local nm = parent:field("name")[1]
    if nm and nm:equal(node) then
      return true
    end
  elseif ptype == "parameter_declaration" then
    return true
  end
  return false
end

local function is_direction_name(name)
  name = (name or ""):lower()
  return name:find("normal", 1, true) or name:find("direction", 1, true)
    or name == "dir" or name:match("_dir$")
end

---M4：单次 scan 最多产出的未解析表达式 item 数（超出只降级，不报错）。
local MAX_UNRESOLVED = 200

---M4：允许产出的值表达式节点类型（契约 7.1 第 3 条）。
local UNRESOLVED_EXPR_TYPES = {
  call_expression = true,
  binary_expression = true,
  parenthesized_expression = true,
  unary_expression = true,
  conditional_expression = true,
  cast_expression = true,
}

---收集表达式里的自由标识符（M4 用，已排序去重）。
---跳过：函数名、field_expression 的字段名（swizzle/字段）、类型名、
---内建常量、preproc_arg 内的宏名、env 里已知的符号。
---@return string[]
local function collect_free_vars(node, bufnr, env)
  local seen = {}

  local function walk(n)
    local t = n:type()
    if t == "comment" or t == "preproc_arg" or t == "preproc_def" then
      return
    elseif t == "identifier" then
      local name = vim.treesitter.get_node_text(n, bufnr)
      if not BUILTIN_FREE_CONSTS[name] and not (env and env[name]) then
        seen[name] = true
      end
      return
    elseif t == "call_expression" then
      -- 跳过函数名，只走实参
      local args = n:field("arguments")[1]
      if args then
        walk(args)
      end
      return
    elseif t == "field_expression" then
      -- 跳过字段名（swizzle），只走被访问的对象
      local arg = n:field("argument")[1]
      if arg then
        walk(arg)
      end
      return
    elseif t == "cast_expression" then
      -- 跳过类型名，只走被转换的值
      local typ = n:field("type")[1]
      for child in n:iter_children() do
        if child:named() and not (typ and child:equal(typ)) then
          walk(child)
        end
      end
      return
    end
    for child in n:iter_children() do
      if child:named() then
        walk(child)
      end
    end
  end

  walk(node)
  local vars = {}
  for name in pairs(seen) do
    table.insert(vars, name)
  end
  table.sort(vars)
  return vars
end

---行区间是否已被其它 item 覆盖（契约 7.1：已被其它 item 覆盖的行区间不再产出）。
---这里只统计「主 item」（structural / macro / range / curve）：纯常量 item
---（scalar / 折叠后的 expr）不代表该行已有 M4 语义，不应抹掉同行的未解析表达式。
---@return table[]
local function build_primary_spans(items)
  local spans = {}
  for _, it in ipairs(items) do
    local meta = it.meta or {}
    if it.kind == "macro" or it.kind == "range" or it.kind == "curve" or meta.structural then
      table.insert(spans, {
        sr = it.row,
        sc = it.col_start or 0,
        er = it.end_row or it.row,
        ec = it.col_end or it.col_start or 0,
      })
    end
  end
  return spans
end

---节点是否完整包含一个主 item 的区间。
local function contains_span(sr, sc, er, ec, spans)
  for _, span in ipairs(spans) do
    if pos_le(sr, sc, span.sr, span.sc) and pos_le(span.er, span.ec, er, ec) then
      return true
    end
  end
  return false
end

---M4 接线：把 eval 失败的值表达式收成「未解析表达式」item。
---前置条件见 docs/CONTRACT.md 7.1。
local function collect_unresolved_exprs(bufnr, root, start_row, stop_row, items, env_at, claimed)
  local values = config.values or config.defaults or {}
  local features = values.features or {}
  if not features.probe and not features.interval then
    return
  end

  local budget = MAX_UNRESOLVED
  for _, it in ipairs(items) do
    if it.meta and it.meta.unresolved then
      budget = budget - 1
    end
  end
  if budget <= 0 then
    return
  end

  local eff_stop = (stop_row == nil or stop_row < 0) and math.huge or stop_row
  local primary_spans = build_primary_spans(items)

  local function walk(node)
    if budget <= 0 then
      return
    end
    local sr, sc, er, ec = node:range()
    if sr >= eff_stop then
      return
    end
    if er >= start_row then
      local optype = node:type()
      if UNRESOLVED_EXPR_TYPES[optype] then
        if is_claimed(claimed, sr, sc, er, ec) or contains_span(sr, sc, er, ec, primary_spans) then
          -- 已完全被其它 item 覆盖，或包住了一个主 item（range/curve/...）；
          -- 两种情况下都不再重复产出。
          return
        end
        local env = env_at(node)
        local res = eval.eval_node_with_env(node, bufnr, env)
        if not res.ok then
          local text = vim.treesitter.get_node_text(node, bufnr)
          if #text <= 200 then
            local vars = collect_free_vars(node, bufnr, env)
            local nvars = #vars
            if nvars >= 1 and nvars <= 6 then
              table.insert(items, {
                kind = "expr",
                row = sr,
                col_start = sc,
                end_row = er,
                col_end = ec,
                value = nil,
                meta = {
                  unresolved = true,
                  text = text,
                  vars = vars,
                  node_type = optype,
                },
              })
              claim(claimed, sr, sc, er, ec)
              budget = budget - 1
              -- 嵌套去重：只保留最外层未解析表达式
              return
            end
          end
        end
      end
    end
    for child in node:iter_children() do
      if child:named() then
        walk(child)
      end
    end
  end

  walk(root)
end

local function collect_shader_lang(bufnr, root, query, start_row, stop_row, items, env_at, project_units)
  local captures = {}
  local seen_ids = {}
  for id, node in query:iter_captures(root, bufnr, start_row, stop_row) do
    local cname = query.captures[id]
    if cname ~= "macro_name" and cname ~= "macro_value" then
      local nid = node:id()
      local key = cname .. ":" .. nid
      if not seen_ids[key] then
        seen_ids[key] = true
        local sr, sc, er, ec = node:range()
        table.insert(captures, {
          node = node,
          cname = cname,
          sr = sr,
          sc = sc,
          er = er,
          ec = ec,
        })
      end
    end
  end

  -- 保证外层 AST 节点一定先于内层子节点处理
  table.sort(captures, function(a, b)
    if a.sr ~= b.sr then
      return a.sr < b.sr
    end
    if a.sc ~= b.sc then
      return a.sc < b.sc
    end
    if a.er ~= b.er then
      return a.er > b.er
    end
    return a.ec > b.ec
  end)

  local claimed = {}

  for _, cap in ipairs(captures) do
    local node, cname = cap.node, cap.cname
    local sr, sc, er, ec = cap.sr, cap.sc, cap.er, cap.ec
    local env = env_at(node)
    if cname == "ident" or not is_claimed(claimed, sr, sc, er, ec) then
      if cname == "decl" then
        -- F22 调色板数组：float3 palette[N] = { ... }
        for child in node:iter_children() do
          if child:type() == "init_declarator" then
            local decl = child:field("declarator")[1]
            local val_node = child:field("value")[1]
            if decl and val_node and decl:type() == "array_declarator" and val_node:type() == "initializer_list" then
              local colors = {}
              local all_vec = true
              for elem in val_node:iter_children() do
                if elem:named() and elem:type() ~= "comment" then
                  local er_res = eval.eval_node_with_env(elem, bufnr, env)
                  if er_res.ok and type(er_res.value) == "table" and (#er_res.value == 3 or #er_res.value == 4) then
                    table.insert(colors, {
                      er_res.value[1],
                      er_res.value[2],
                      er_res.value[3],
                    })
                  else
                    all_vec = false
                    break
                  end
                end
              end
              if all_vec and #colors > 0 then
                table.insert(items, {
                  kind = "array",
                  row = sr,
                  col_start = sc,
                  end_row = er,
                  col_end = ec,
                  value = colors,
                  meta = {
                    palette_colors = colors,
                    width = #colors,
                    text = vim.treesitter.get_node_text(node, bufnr),
                  },
                })
                claim(claimed, sr, sc, er, ec)
              end
            end
          end
        end
      elseif cname == "macro" then
        local name_node = node:field("name")[1]
        local val_node = node:field("value")[1]
        if name_node and val_node then
          local vsr, vsc, ver, vec = val_node:range()
          -- 宏体自身也可能跨行（#define X (...) 用反斜杠续行），因此不能只处理单行
          local arg_text = strip_line_continuations(vim.treesitter.get_node_text(val_node, bufnr))
          local lead = arg_text:match("^(%s*)") or ""
          local trimmed = vim.trim(arg_text)
          local res = eval.inspect_text(arg_text)
          if res.ok and (res.is_ctor or #trimmed > 0) then
            local arg_rows, arg_cols = map_positions(arg_text, vsr, vsc)
            local comps = nil
            if res.components and #res.components > 0 then
              comps = {}
              for _, c in ipairs(res.components) do
                local cstart = c.col_offset_start + 1
                local cstop = c.col_offset_end + 1
                table.insert(comps, {
                  text = c.text,
                  row = arg_rows[cstart] or vsr,
                  col_start = arg_cols[cstart] or vsc,
                  end_row = arg_rows[cstop] or ver,
                  col_end = arg_cols[cstop] or vec,
                })
              end
            end
            local value = res.value
            local meta = {
              origin = "#define " .. vim.treesitter.get_node_text(name_node, bufnr),
              is_int = res.is_int,
              components = comps,
              text = trimmed,
            }
            if type(value) == "table" then
              meta.width = #value
              if (#value == 3 or #value == 4) and res.all_literals and all_in_01(value) then
                meta.is_color = true
                value = { value[1], value[2], value[3], value[4] or 1.0 }
              end
            end
            local start_idx = #lead + 1
            local stop_idx = #lead + #trimmed + 1
            local item = {
              kind = "macro",
              row = arg_rows[start_idx] or vsr,
              col_start = arg_cols[start_idx] or vsc,
              end_row = arg_rows[stop_idx] or ver,
              col_end = arg_cols[stop_idx] or vec,
              value = value,
              meta = meta,
            }
            enrich_item_semantics(item, vim.treesitter.get_node_text(name_node, bufnr), project_units)
            table.insert(items, item)
            claim(claimed, sr, sc, er, ec)
          end
        end
      elseif cname == "call" then
        local fn_node = node:field("function")[1]
        local args_node = node:field("arguments")[1]
        if fn_node and args_node then
          local fn_name = vim.treesitter.get_node_text(fn_node, bufnr)
          local args = named_args(args_node)
          local handled = false
          local binding_name = find_binding_var_name(node, bufnr)

          -- 1. range 站点：smoothstep(a, b, x) / clamp(x, min, max)
          if fn_name == "smoothstep" or fn_name == "clamp" then
            local b1_idx = (fn_name == "smoothstep") and 1 or 2
            local b2_idx = (fn_name == "smoothstep") and 2 or 3
            if args[b1_idx] and args[b2_idx] then
              local r1 = eval.eval_node_with_env(args[b1_idx], bufnr, env)
              local r2 = eval.eval_node_with_env(args[b2_idx], bufnr, env)
              if r1.ok and r2.ok and type(r1.value) == "number" and type(r2.value) == "number" then
                local full = eval.eval_node_with_env(node, bufnr, env)
                local comps = {}
                for _, a in ipairs(args) do
                  if is_number_node(a) then
                    table.insert(comps, node_component(a, bufnr))
                  end
                end
                local meta = {
                  range = { min = r1.value, max = r2.value },
                  is_int = full.ok and full.is_int or false,
                  components = #comps > 0 and comps or nil,
                  text = vim.treesitter.get_node_text(node, bufnr),
                }
                if not full.ok then
                  local free_var = find_single_free_var(node, bufnr, env)
                  if free_var then
                    local test_fn = make_curve_fn(node, bufnr, free_var, env)
                    if test_fn(0.5) ~= nil then
                      meta.curve_fn = test_fn
                      local lo, hi = math.min(r1.value, r2.value), math.max(r1.value, r2.value)
                      if lo >= 0 and hi <= 1 then
                        meta.curve_domain = { min = 0, max = 1 }
                      else
                        meta.curve_domain = { min = lo, max = hi }
                      end
                    end
                  end
                end
                local item = {
                  kind = "range",
                  row = sr,
                  col_start = sc,
                  end_row = er,
                  col_end = ec,
                  value = full.ok and full.value or nil,
                  meta = meta,
                }
                enrich_item_semantics(item, find_binding_var_name(node, bufnr), project_units)
                table.insert(items, item)
                claim(claimed, sr, sc, er, ec)
                handled = true
              end
            end
          end

          -- 2. 颜色构造器：3 或 4 个 [0,1] 字面量参数
          if not handled and is_ctor_name(fn_name) and not fn_name:match("^[iub]vec") then
            if (#args == 3 or #args == 4) and not is_direction_name(binding_name) then
              local all_lit_01 = true
              local vals = {}
              local comps = {}
              for _, a in ipairs(args) do
                if not is_number_node(a) then
                  all_lit_01 = false
                  break
                end
                local r = eval.eval_node(a, bufnr)
                if not r.ok or type(r.value) ~= "number" or r.value < 0 or r.value > 1 then
                  all_lit_01 = false
                  break
                end
                table.insert(vals, r.value)
                table.insert(comps, node_component(a, bufnr))
              end
              if all_lit_01 then
                table.insert(items, {
                  kind = "color",
                  row = sr,
                  col_start = sc,
                  end_row = er,
                  col_end = ec,
                  value = { vals[1], vals[2], vals[3], vals[4] or 1.0 },
                  meta = {
                    width = #args,
                    components = comps,
                    text = vim.treesitter.get_node_text(node, bufnr),
                  },
                })
                claim(claimed, sr, sc, er, ec)
                handled = true
              end
            end
          end

          -- 3. 其它可静态求值的函数调用或非颜色向量构造器（F8）
          if not handled then
            local res = eval.eval_node_with_env(node, bufnr, env)
            if res.ok then
              local comps = {}
              for _, a in ipairs(args) do
                if is_number_node(a) then
                  table.insert(comps, node_component(a, bufnr))
                end
              end
              local meta = {
                is_int = res.is_int,
                text = vim.treesitter.get_node_text(node, bufnr),
              }
              if type(res.value) == "table" then
                meta.width = #res.value
              end
              if #comps > 0 then
                meta.components = comps
              end
              local kind = "expr"
              if type(res.value) == "table" and (is_ctor_name(fn_name) or fn_name == "normalize") then
                kind = "vector"
              end
              local item = {
                kind = kind,
                row = sr,
                col_start = sc,
                end_row = er,
                col_end = ec,
                value = res.value,
                meta = meta,
              }
              enrich_item_semantics(item, find_binding_var_name(node, bufnr), project_units)
              table.insert(items, item)
              claim(claimed, sr, sc, er, ec)
            elseif fn_name == "pow" or fn_name == "sin" or fn_name == "cos" or fn_name == "exp" or fn_name == "sqrt" or fn_name == "saturate" then
              -- F18/F19 单自由变量传递函数
              local free_var = find_single_free_var(node, bufnr, env)
              if free_var then
                local test_fn = make_curve_fn(node, bufnr, free_var, env)
                if test_fn(0.5) ~= nil then
                  table.insert(items, {
                    kind = "curve",
                    row = sr,
                    col_start = sc,
                    end_row = er,
                    col_end = ec,
                    value = { var = free_var },
                    meta = {
                      curve_fn = test_fn,
                      curve_domain = { min = 0, max = 1 },
                      text = vim.treesitter.get_node_text(node, bufnr),
                    },
                  })
                  claim(claimed, sr, sc, er, ec)
                end
              end
            end
          end
        end
      elseif cname == "binary" then
        local pal = match_cosine_palette(node, bufnr, env)
        if pal then
          table.insert(items, {
            kind = "palette",
            row = sr,
            col_start = sc,
            end_row = er,
            col_end = ec,
            value = pal.palette_colors,
            meta = {
              palette_colors = pal.palette_colors,
              palette_params = pal.palette_params,
              text = vim.treesitter.get_node_text(node, bufnr),
            },
          })
          claim(claimed, sr, sc, er, ec)
        else
          local qlevels = match_quantize(node, bufnr, env)
          if qlevels then
            table.insert(items, {
              kind = "quantize",
              row = sr,
              col_start = sc,
              end_row = er,
              col_end = ec,
              value = qlevels,
              meta = {
                quant_levels = qlevels,
                text = vim.treesitter.get_node_text(node, bufnr),
              },
            })
            claim(claimed, sr, sc, er, ec)
          else
            local finfo, factor = match_freq(node, bufnr, env)
            if finfo then
              table.insert(items, {
                kind = "freq",
                row = sr,
                col_start = sc,
                end_row = er,
                col_end = ec,
                value = factor,
                meta = {
                  freq_info = finfo,
                  text = vim.treesitter.get_node_text(node, bufnr),
                },
              })
              claim(claimed, sr, sc, er, ec)
            else
              local res = eval.eval_node_with_env(node, bufnr, env)
              if res.ok then
                local meta = {
                  is_int = res.is_int,
                  text = vim.treesitter.get_node_text(node, bufnr),
                }
                if type(res.value) == "table" then
                  meta.width = #res.value
                end
                local item = {
                  kind = "expr",
                  row = sr,
                  col_start = sc,
                  end_row = er,
                  col_end = ec,
                  value = res.value,
                  meta = meta,
                }
                enrich_item_semantics(item, find_binding_var_name(node, bufnr), project_units)
                table.insert(items, item)
                claim(claimed, sr, sc, er, ec)
              else
                local pol_kind, pol_val = match_structural(node, bufnr, env)
                if pol_kind then
                  table.insert(items, {
                    kind = "expr",
                    row = sr,
                    col_start = sc,
                    end_row = er,
                    col_end = ec,
                    value = pol_val,
                    meta = {
                      structural = true,
                      polarity_kind = pol_kind,
                      text = vim.treesitter.get_node_text(node, bufnr),
                    },
                  })
                  claim(claimed, sr, sc, er, ec)
                end
              end
            end
          end
        end
      elseif cname == "unary" or cname == "field" then
        local res = eval.eval_node_with_env(node, bufnr, env)
        if res.ok then
          local meta = {
            is_int = res.is_int,
            text = vim.treesitter.get_node_text(node, bufnr),
          }
          if type(res.value) == "table" then
            meta.width = #res.value
          end
          local item = {
            kind = "expr",
            row = sr,
            col_start = sc,
            end_row = er,
            col_end = ec,
            value = res.value,
            meta = meta,
          }
          enrich_item_semantics(item, find_binding_var_name(node, bufnr), project_units)
          table.insert(items, item)
          claim(claimed, sr, sc, er, ec)
        end
      elseif cname == "number" then
        local parent = node:parent()
        if not (parent and parent:type() == "array_declarator") then
          local res = eval.eval_node(node, bufnr)
          if res.ok then
            local txt = vim.treesitter.get_node_text(node, bufnr)
            local item = {
              kind = "scalar",
              row = sr,
              col_start = sc,
              end_row = er,
              col_end = ec,
              value = res.value,
              meta = {
                is_int = res.is_int,
                components = {
                  {
                    text = txt,
                    row = sr,
                    col_start = sc,
                    end_row = er,
                    col_end = ec,
                  },
                },
                text = txt,
              },
            }
            enrich_item_semantics(item, find_binding_var_name(node, bufnr), project_units)
            table.insert(items, item)
            claim(claimed, sr, sc, er, ec)
          end
        end
      elseif cname == "ident" then
        if not is_ident_excluded(node) then
          local name = vim.treesitter.get_node_text(node, bufnr)
          local sym = env[name]
          if sym then
            local kind = "scalar"
            local val = sym.value
            local meta = {
              is_int = sym.is_int,
              text = name,
              const_ref = {
                name = name,
                def_row = sym.def_row,
                def_col = sym.def_col,
              },
            }
            if type(val) == "table" then
              meta.width = #val
              if (#val == 3 or #val == 4) and all_in_01(val) then
                kind = "color"
                val = { val[1], val[2], val[3], val[4] or 1.0 }
              else
                kind = "vector"
              end
            end
            local item = {
              kind = kind,
              row = sr,
              col_start = sc,
              end_row = er,
              col_end = ec,
              value = val,
              meta = meta,
            }
            enrich_item_semantics(item, find_binding_var_name(node, bufnr), project_units)
            table.insert(items, item)
            claim(claimed, sr, sc, er, ec)
          end
        end
      end
    end
  end

  collect_unresolved_exprs(bufnr, root, start_row, stop_row, items, env_at, claimed)
end

local function parse_color_default_components(color_node, bufnr)
  local vals = {}
  local comps = {}
  local pending_minus = nil
  for child in color_node:iter_children() do
    if not child:named() then
      if vim.treesitter.get_node_text(child, bufnr) == "-" then
        pending_minus = child
      else
        pending_minus = nil
      end
    elseif child:type() == "number_literal" then
      local sr, sc = child:start()
      local er, ec = child:end_()
      local txt = vim.treesitter.get_node_text(child, bufnr)
      if pending_minus then
        local msr, msc = pending_minus:start()
        if msr == sr then
          sc = msc
          txt = "-" .. txt
        end
        pending_minus = nil
      end
      local r = eval.parse_number_literal(txt)
      if not r.ok then
        return nil, nil
      end
      table.insert(vals, r.value)
      table.insert(comps, {
        text = txt,
        row = sr,
        col_start = sc,
        col_end = ec,
      })
    end
  end
  return vals, comps
end

local function normalize_property_type(type_text)
  local lower = vim.trim(type_text):lower()
  if lower == "color" then
    return "Color", nil
  elseif lower == "vector" then
    return "Vector", nil
  elseif lower == "float" then
    return "Float", nil
  elseif lower == "int" or lower == "integer" then
    return "Int", nil
  elseif lower:match("^range%s*%(") then
    local min_s, max_s = type_text:match("%(([^,]+)%s*,%s*([^)]+)%)")
    if min_s and max_s then
      local min_v = tonumber(vim.trim(min_s))
      local max_v = tonumber(vim.trim(max_s))
      if min_v and max_v then
        return "Range", { min = min_v, max = max_v }
      end
    end
  end
  return nil, nil
end

local function collect_shaderlab(bufnr, root, query, start_row, stop_row, items)
  for _, prop_node in query:iter_captures(root, bufnr, start_row, stop_row) do
    if prop_node:type() == "property_declaration" then
      local name_node = prop_node:field("name")[1]
      local type_node = prop_node:field("type")[1]
      local def_nodes = prop_node:field("default")
      if type_node and def_nodes and #def_nodes > 0 then
        local type_text = vim.treesitter.get_node_text(type_node, bufnr)
        local prop_type, range_tbl = normalize_property_type(type_text)
        if prop_type then
          local first_def = def_nodes[1]
          local last_def = def_nodes[#def_nodes]
          local dsr, dsc = first_def:start()
          local der, dec = last_def:end_()
          local def_lines = vim.api.nvim_buf_get_text(bufnr, dsr, dsc, der, dec, {})
          local def_text = table.concat(def_lines, "\n")
          local prop_name = name_node and vim.treesitter.get_node_text(name_node, bufnr) or nil

          if (prop_type == "Color" or prop_type == "Vector") and last_def:type() == "color_default" then
            local vals, comps = parse_color_default_components(last_def, bufnr)
            if vals and #vals >= 3 then
              local rgba = { vals[1], vals[2], vals[3], vals[4] or 1.0 }
              table.insert(items, {
                kind = "property",
                row = dsr,
                col_start = dsc,
                end_row = der,
                col_end = dec,
                value = rgba,
                meta = {
                  property_type = prop_type,
                  name = prop_name,
                  width = #vals,
                  components = comps,
                  text = def_text,
                },
              })
            end
          elseif prop_type == "Range" or prop_type == "Float" or prop_type == "Int" then
            local r = eval.parse_number_literal(def_text)
            if r.ok then
              table.insert(items, {
                kind = "property",
                row = dsr,
                col_start = dsc,
                end_row = der,
                col_end = dec,
                value = r.value,
                meta = {
                  property_type = prop_type,
                  name = prop_name,
                  range = range_tbl,
                  is_int = prop_type == "Int" or r.is_int,
                  components = {
                    {
                      text = def_text,
                      row = dsr,
                      col_start = dsc,
                      end_row = der,
                      col_end = dec,
                    },
                  },
                  text = def_text,
                },
              })
            end
          end
        end
      end
    end
  end
end

---扫描 buffer 里可调站点。
---
---每个 Item 的行列契约（全部 0 索引）：
---  row / col_start  站点起始（首行）
---  end_row / col_end 站点结束（末行结束列）；跨行站点 end_row > row，
---                    此时 col_end 可能小于 col_start，属正常，不要当倒挂处理。
---  meta.components[i] 自带 row / col_start / end_row / col_end。
---@param bufnr integer
---@param first_row integer|nil  -- 1-indexed 视觉行；nil = 全文件
---@param last_row integer|nil
---@return ShaderPeek.Item[]
function M.scan(bufnr, first_row, last_row)
  bufnr = (bufnr == nil or bufnr == 0) and vim.api.nvim_get_current_buf() or bufnr
  local ok = M.health(bufnr)
  if not ok then
    return {}
  end

  local ft = vim.bo[bufnr].filetype
  if ft == "wgsl" then return require("shader-peek.wgsl").scan(bufnr, first_row, last_row) end
  local parser = vim.treesitter.get_parser(bufnr, ft)
  if not parser then
    return {}
  end
  if ft == "shaderlab" then
    parser:parse(true)
  else
    parser:parse()
  end

  local line_count = vim.api.nvim_buf_line_count(bufnr)
  local start_row = first_row and math.max(0, first_row - 1) or 0
  local stop_row = last_row and math.min(line_count, last_row + 1) or -1
  local items = {}

  local project_units = config.load_project_units(bufnr)

  if ft == "shaderlab" then
    local sl_query = get_query("shaderlab")
    local hl_query = get_query("hlsl")
    if sl_query then
      for _, tree in ipairs(parser:trees()) do
        collect_shaderlab(bufnr, tree:root(), sl_query, start_row, stop_row, items)
      end
    end
    local hlsl_tree_group = parser:children()["hlsl"]
    if hlsl_tree_group and hl_query then
      hlsl_tree_group:parse(true)
      local effective_stop = stop_row == -1 and line_count or stop_row
      for _, tree in ipairs(hlsl_tree_group:trees()) do
        local root = tree:root()
        local tr_sr, _, tr_er, _ = root:range()
        if tr_er >= start_row and tr_sr < effective_stop then
          local env_at = cached_symbols(bufnr, tree)
          collect_shader_lang(bufnr, root, hl_query, start_row, stop_row, items, env_at, project_units)
        end
      end
    end
  else
    local query = get_query(ft)
    if query then
      for _, tree in ipairs(parser:trees()) do
        local root = tree:root()
        local env_at = cached_symbols(bufnr, tree)
        collect_shader_lang(bufnr, root, query, start_row, stop_row, items, env_at, project_units)
      end
    end
  end

  -- 若调用方指定了 1-indexed 行区间，保留与该区间有交集的站点（含跨行站点）
  if first_row or last_row then
    local min_row = first_row and math.max(0, first_row - 1) or 0
    local max_row = last_row and math.max(0, last_row - 1) or (line_count - 1)
    local filtered = {}
    for _, item in ipairs(items) do
      local item_end = item.end_row or item.row
      if item_end >= min_row and item.row <= max_row then
        table.insert(filtered, item)
      end
    end
    items = filtered
  end

  table.sort(items, function(a, b)
    if a.row ~= b.row then
      return a.row < b.row
    end
    return a.col_start < b.col_start
  end)

  return items
end

return M
