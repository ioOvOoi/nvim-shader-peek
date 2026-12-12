local M = {}
local options = {}
local pending = {}

---返回当前所有窗口中该缓冲区的可见行区间，行号从零开始。
function M.ranges(bufnr)
  local ranges = {}
  for _, win in ipairs(vim.fn.win_findbuf(bufnr)) do
    if vim.api.nvim_win_is_valid(win) then
      local first, last = vim.api.nvim_win_call(win, function()
        return vim.fn.line("w0") - 1, vim.fn.line("w$") - 1
      end)
      ranges[#ranges + 1] = { first, last }
    end
  end
  table.sort(ranges, function(a, b) return a[1] < b[1] end)
  local merged = {}
  for _, range in ipairs(ranges) do
    local previous = merged[#merged]
    if previous and range[1] <= previous[2] + 1 then
      previous[2] = math.max(previous[2], range[2])
    else
      merged[#merged + 1] = range
    end
  end
  return merged
end

function M.is_large(bufnr)
  local cfg = require("shader-peek").config
  return vim.api.nvim_buf_line_count(bufnr) > ((cfg.limits and cfg.limits.max_lines) or 20000)
end

local function refresh(bufnr)
  local sp = require("shader-peek")
  if not (vim.api.nvim_buf_is_valid(bufnr) and sp.enabled(bufnr) and M.is_large(bufnr)) then return end
  local seen = {}
  for _, range in ipairs(M.ranges(bufnr)) do
    for row = range[1], range[2] do seen[row] = true end
  end
  for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(bufnr, sp.ns(), 0, -1, {})) do
    if not seen[mark[2]] then
      vim.api.nvim_buf_clear_namespace(bufnr, sp.ns(), mark[2], mark[2] + 1)
    end
  end
  for _, range in ipairs(M.ranges(bufnr)) do
    require("shader-peek.decor").render(bufnr, range[1], range[2], true)
  end
end

function M.setup(opts)
  options = vim.tbl_extend("force", { debounce_ms = 60 }, vim.g.shader_peek_view or {}, opts or {})
  local group = vim.api.nvim_create_augroup("shader_peek_viewport", { clear = true })
  vim.api.nvim_create_autocmd({ "WinScrolled", "WinResized", "BufWinEnter", "WinClosed" }, {
    group = group,
    callback = function()
      for _, buf in ipairs(vim.api.nvim_list_bufs()) do
        local sp = require("shader-peek")
        if vim.api.nvim_buf_is_loaded(buf) and sp.enabled(buf) and M.is_large(buf) and not pending[buf] then
          pending[buf] = true
          vim.defer_fn(function()
            pending[buf] = nil
            refresh(buf)
          end, options.debounce_ms)
        end
      end
    end,
  })
end

return M
