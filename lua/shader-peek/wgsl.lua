-- szebniok/tree-sitter-wgsl 使用旧版全局 let 语法。仅在解析副本上等宽替换，
-- 站点和数字始终从源缓冲区读取，保持 UTF-8 字节列不变。
local M = {}
local eval = require('shader-peek.eval')
local cache = {}
vim.api.nvim_create_autocmd('BufWipeout', {
  group = vim.api.nvim_create_augroup('shader_peek_wgsl', { clear = true }),
  callback = function(ev) cache[ev.buf] = nil end,
})

local function item(buf, node)
  if node:has_error() then return end
  local row, col, last, stop = node:range()
  if row ~= last then return end
  local line = vim.api.nvim_buf_get_lines(buf, row, row + 1, false)[1]
  local decl = line:sub(col + 1, stop)
  local name, offset, text = decl:match('%f[%a]const%s+([%w_]+)[^=]*=%s*()([^;]+)')
  if not name then name, offset, text = decl:match('%f[%a]override%s+([%w_]+)[^=]*=%s*()([^;]+)') end
  if not name then name, offset, text = decl:match('^let%s+([%w_]+)[^=]*=%s*()([^;]+)') end
  if not name then return end
  local first = col + offset - 1
  local meta = { name = name, text = text, origin = name, components = {} }
  local function literal(start, token)
    local parsed = eval.parse_number_literal(token)
    if not parsed.ok then return end
    local at = first + start - 1
    table.insert(meta.components, { row = row, col_start = at, col_end = at + #token, text = token, value = parsed.value })
    return parsed.value
  end
  local width, start, parts = text:match('^vec([234])%s*<%s*f32%s*>%s*%(()([^()]*)%)%s*$')
  if not width then width, start, parts = text:match('^vec([234])f?%s*%(()([^()]*)%)%s*$') end
  local value, kind
  if width then
    meta.width = tonumber(width)
    value = {}
    for pos, token in parts:gmatch('()([^,%s]+)') do
      local number = literal(start + pos - 1, token)
      if not number then return end
      table.insert(value, number)
    end
    if #value ~= meta.width then return end
    kind = #value >= 3 and 'color' or 'vector'
    if #value == 3 then value[4] = 1 end
  else
    value = literal(1, vim.trim(text))
    if not value then return end
    kind = 'scalar'
    meta.is_int = eval.parse_number_literal(text).is_int
  end
  return { row = row, end_row = row, col_start = first, col_end = first + #text,
    value = value, kind = kind, meta = meta }
end

function M.scan(buf, first, last)
  local tick = vim.api.nvim_buf_get_changedtick(buf)
  if not cache[buf] or cache[buf].tick ~= tick then
    local source = table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), '\n')
    source = source:gsub('%f[%w_]const%f[^%w_]', 'let  ')
    local parser = vim.treesitter.get_string_parser(source, 'wgsl')
    local root = parser:parse()[1]:root()
    local query = vim.treesitter.query.parse('wgsl', '[(global_constant_declaration) (variable_statement)] @decl')
    local items = {}
    for _, node in query:iter_captures(root, source) do
      local entry = item(buf, node)
      if entry then table.insert(items, entry) end
    end
    cache[buf] = { tick = tick, items = items }
  end
  local result = {}
  for _, entry in ipairs(cache[buf].items) do
    if (not first or entry.row + 1 >= first) and (not last or entry.row + 1 <= last) then
      table.insert(result, vim.deepcopy(entry))
    end
  end
  return result
end

return M
