-- M2 预留：同值计数、]s/[s 跳转、提取为常量、保存前 diff。
-- 当前（M1）默认 features.refactor = false，仅提供安全骨架以免 require 失败。
local M = {}

---@param bufnr integer
---@param text string
---@return ShaderPeek.Item[]
function M.find_same(bufnr, text)
  local sp = require("shader-peek")
  local parse = sp.require_opt("shader-peek.parse")
  if not parse or not vim.api.nvim_buf_is_valid(bufnr) then
    return {}
  end
  local ok, items = pcall(parse.scan, bufnr)
  if not ok or type(items) ~= "table" then
    return {}
  end
  local matches = {}
  for _, item in ipairs(items) do
    local meta = item.meta or {}
    if meta.text == text then
      matches[#matches + 1] = item
    end
  end
  return matches
end

return M
