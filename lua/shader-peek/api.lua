-- 只执行用户在 Neovim 配置中显式注册的 Lua 回调，项目文件不加载代码。
local M = {}
local registry = { functions = {}, units = {}, constants = {}, colors = {}, parameters = {} }

function M.register(kind, name, callback)
  local group = assert(registry[kind], '未知的扩展类型')
  assert(type(name) == 'string' and name ~= '' and type(callback) == 'function', '需要名称和回调')
  local entry = { run = callback }
  group[name] = entry
  return function()
    if group[name] == entry then group[name] = nil end
  end
end

function M.call(kind, name, ...)
  local entry = registry[kind][name]
  if entry then
    local ok, value = pcall(entry.run, ...)
    if ok then return value end
  end
end

function M.each(kind, visit, ...)
  if not next(registry[kind]) then return end
  local names = vim.tbl_keys(registry[kind])
  table.sort(names)
  for _, name in ipairs(names) do
    local value = M.call(kind, name, ...)
    if value ~= nil then visit(name, value) end
  end
end

function M.constant(value, source)
  local label
  M.each('constants', function(_, result)
    if type(result) == 'string' then label = label or result end
  end, value, source)
  return label
end

function M.parameters(bufnr)
  local items = {}
  M.each('parameters', function(_, result)
    if type(result) ~= 'table' then return end
    for _, item in ipairs(result) do
      if type(item) == 'table' and type(item.name) == 'string' and type(item.row) == 'number'
        and item.row >= 0 and item.row % 1 == 0 and item.row < vim.api.nvim_buf_line_count(bufnr) then
        items[#items+1] = item
      end
    end
  end, bufnr)
  return items
end

return M
