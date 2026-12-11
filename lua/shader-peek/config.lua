local M = {}

---@class ShaderPeek.Config
M.defaults = {
  features = {
    swatch = true,
    bar = true,
    eval = true,
    adjust = true,
    float = true,
    refactor = false,
  },
  filetypes = { "hlsl", "glsl", "shaderlab", "gdshader" },
  color_space = "auto", -- "auto" | "linear" | "srgb"
  bar_scope = "parameters", -- "parameters" | "all"
  color_scope = "constructors", -- "constructors" | "all"
  precision = 4,
  debounce_ms = 120,
  swatch_width = 2,
  bar_width = 8,
  keymaps = {
    enable = true,
    adjust_next = "<C-a>",
    adjust_prev = "<C-x>",
    float_open = "<leader>ss",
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
      elseif type(v) == "table" and type(default_val) == "table" and not vim.islist(default_val) then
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

return M
