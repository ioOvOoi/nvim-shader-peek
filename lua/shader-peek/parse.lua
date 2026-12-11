local eval = require("shader-peek.eval")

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

local function collect_shader_lang(bufnr, root, query, start_row, stop_row, items)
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
    if not is_claimed(claimed, sr, sc, er, ec) then
      if cname == "macro" then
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
            table.insert(items, {
              kind = "macro",
              row = arg_rows[start_idx] or vsr,
              col_start = arg_cols[start_idx] or vsc,
              end_row = arg_rows[stop_idx] or ver,
              col_end = arg_cols[stop_idx] or vec,
              value = value,
              meta = meta,
            })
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

          -- 1. range 站点：smoothstep(a, b, x) / clamp(x, min, max)
          if fn_name == "smoothstep" or fn_name == "clamp" then
            local b1_idx = (fn_name == "smoothstep") and 1 or 2
            local b2_idx = (fn_name == "smoothstep") and 2 or 3
            if args[b1_idx] and args[b2_idx] then
              local r1 = eval.eval_node(args[b1_idx], bufnr)
              local r2 = eval.eval_node(args[b2_idx], bufnr)
              if r1.ok and r2.ok and type(r1.value) == "number" and type(r2.value) == "number" then
                local full = eval.eval_node(node, bufnr)
                local comps = {}
                for _, a in ipairs(args) do
                  if is_number_node(a) then
                    table.insert(comps, node_component(a, bufnr))
                  end
                end
                table.insert(items, {
                  kind = "range",
                  row = sr,
                  col_start = sc,
                  end_row = er,
                  col_end = ec,
                  value = full.ok and full.value or nil,
                  meta = {
                    range = { min = r1.value, max = r2.value },
                    is_int = full.ok and full.is_int or false,
                    components = #comps > 0 and comps or nil,
                    text = vim.treesitter.get_node_text(node, bufnr),
                  },
                })
                claim(claimed, sr, sc, er, ec)
                handled = true
              end
            end
          end

          -- 2. 颜色构造器：3 或 4 个 [0,1] 字面量参数
          if not handled and is_ctor_name(fn_name) and not fn_name:match("^[iub]vec") then
            if #args == 3 or #args == 4 then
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

          -- 3. 其它可静态求值的函数调用或非颜色向量构造器
          if not handled then
            local res = eval.eval_node(node, bufnr)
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
              table.insert(items, {
                kind = "expr",
                row = sr,
                col_start = sc,
                end_row = er,
                col_end = ec,
                value = res.value,
                meta = meta,
              })
              claim(claimed, sr, sc, er, ec)
            end
          end
        end
      elseif cname == "binary" or cname == "unary" or cname == "field" then
        local res = eval.eval_node(node, bufnr)
        if res.ok then
          local meta = {
            is_int = res.is_int,
            text = vim.treesitter.get_node_text(node, bufnr),
          }
          if type(res.value) == "table" then
            meta.width = #res.value
          end
          table.insert(items, {
            kind = "expr",
            row = sr,
            col_start = sc,
            end_row = er,
            col_end = ec,
            value = res.value,
            meta = meta,
          })
          claim(claimed, sr, sc, er, ec)
        end
      elseif cname == "number" then
        local parent = node:parent()
        if not (parent and parent:type() == "array_declarator") then
          local res = eval.eval_node(node, bufnr)
          if res.ok then
            local txt = vim.treesitter.get_node_text(node, bufnr)
            table.insert(items, {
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
            })
            claim(claimed, sr, sc, er, ec)
          end
        end
      end
    end
  end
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
  local parser = vim.treesitter.get_parser(bufnr, ft)
  if not parser then
    return {}
  end
  parser:parse(true)

  local line_count = vim.api.nvim_buf_line_count(bufnr)
  local start_row = first_row and math.max(0, first_row - 1) or 0
  local stop_row = last_row and math.min(line_count, last_row + 1) or -1
  local items = {}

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
          collect_shader_lang(bufnr, root, hl_query, start_row, stop_row, items)
        end
      end
    end
  else
    local query = get_query(ft)
    if query then
      for _, tree in ipairs(parser:trees()) do
        collect_shader_lang(bufnr, tree:root(), query, start_row, stop_row, items)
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
