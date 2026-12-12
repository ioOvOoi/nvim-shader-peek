local M = {}
local namespace = vim.api.nvim_create_namespace("shader_peek_params_watch")
local watches = {}

---列出解析器可识别的参数；行列均为零基。
function M.list(bufnr, opts)
  bufnr = bufnr and bufnr ~= 0 and bufnr or vim.api.nvim_get_current_buf()
  opts = opts or {}
  local query = (opts.query or ""):lower()
  local entries = {}
  local parse = require("shader-peek.parse")
  local ok, items = pcall(parse.scan, bufnr)
  if not ok then
    vim.notify("shader-peek: 当前 buffer 无法解析参数", vim.log.levels.WARN)
    return {}
  end
  for _, item in ipairs(items) do
    local meta = item.meta or {}
    local name = meta.name or meta.origin or item.kind
    local text = meta.text or ""
    if (name .. " " .. text .. " " .. item.kind):lower():find(query, 1, true) then
      entries[#entries + 1] = {
        bufnr = bufnr, name = name, group = item.kind, text = text,
        row = item.row, col = item.col_start,
      }
    end
  end
  for _, item in ipairs(require('shader-peek.api').parameters(bufnr)) do
    if item.name:lower():find(query, 1, true) then
      entries[#entries + 1] = { bufnr = bufnr, name = item.name, group = 'custom',
        text = tostring(item.text or ''), row = item.row, col = 0 }
    end
  end
  table.sort(entries, function(a, b)
    if a.group ~= b.group then return a.group < b.group end
    if a.row ~= b.row then return a.row < b.row end
    return a.col < b.col
  end)
  return entries
end

function M.jump(entry)
  if not vim.api.nvim_buf_is_valid(entry.bufnr) then
    vim.notify("shader-peek: 参数所在缓冲区已关闭", vim.log.levels.WARN)
    return false
  end
  for _, win in ipairs(vim.api.nvim_list_wins()) do
    if vim.api.nvim_win_get_buf(win) == entry.bufnr then
      vim.api.nvim_set_current_win(win)
      vim.api.nvim_win_set_cursor(win, { entry.row + 1, entry.col })
      return true
    end
  end
  vim.api.nvim_set_current_buf(entry.bufnr)
  vim.api.nvim_win_set_cursor(0, { entry.row + 1, entry.col })
  return true
end

function M.watched(bufnr)
  bufnr = bufnr and bufnr ~= 0 and bufnr or vim.api.nvim_get_current_buf()
  local entries = M.list(bufnr)
  local result = {}
  for _, watch in ipairs(watches[bufnr] or {}) do
    local pos = vim.api.nvim_buf_get_extmark_by_id(bufnr, namespace, watch.id, {})
    if #pos > 0 then
      for _, entry in ipairs(entries) do
        if entry.row == pos[1] and entry.name == watch.name and entry.group == watch.group then
          result[#result + 1] = entry
          break
        end
      end
    end
  end
  return result
end

function M.toggle_watch(entry)
  local buf = entry.bufnr
  if not watches[buf] then
    watches[buf] = {}
    vim.api.nvim_create_autocmd("BufWipeout", {
      buffer = buf,
      once = true,
      callback = function() watches[buf] = nil end,
    })
  end
  for i, watch in ipairs(watches[buf]) do
    local pos = vim.api.nvim_buf_get_extmark_by_id(buf, namespace, watch.id, {})
    if #pos > 0 and pos[1] == entry.row and watch.name == entry.name and watch.group == entry.group then
      vim.api.nvim_buf_del_extmark(buf, namespace, watch.id)
      table.remove(watches[buf], i)
      return false
    end
  end
  local id = vim.api.nvim_buf_set_extmark(buf, namespace, entry.row, entry.col, {})
  watches[buf][#watches[buf] + 1] = { id = id, name = entry.name, group = entry.group }
  return true
end

local function label(entry)
  return string.format("[%s] %s = %s  (%d:%d)", entry.group, entry.name, entry.text, entry.row + 1, entry.col + 1)
end

local function choose_action(entry)
  vim.ui.select({ "跳转", "切换收藏" }, { prompt = label(entry) }, function(action)
    if action == "跳转" then
      M.jump(entry)
    elseif action == "切换收藏" then
      local added = M.toggle_watch(entry)
      vim.notify(added and "shader-peek: 已收藏" or "shader-peek: 已取消收藏")
    end
  end)
end

local function pick(entries, opts, title)
  if #entries == 0 then
    vim.notify("shader-peek: 没有匹配的参数", vim.log.levels.INFO)
    return
  end
  if opts.picker == "native" then
    vim.ui.select(entries, { prompt = title, format_item = label }, function(entry)
      if entry then choose_action(entry) end
    end)
  elseif opts.picker == "telescope" then
    local pickers = require("telescope.pickers")
    local finders = require("telescope.finders")
    local conf = require("telescope.config").values
    local actions = require("telescope.actions")
    local state = require("telescope.actions.state")
    pickers.new({}, {
      prompt_title = title,
      finder = finders.new_table({ results = entries, entry_maker = function(entry)
        local display = label(entry)
        return { value = entry, display = display, ordinal = display }
      end }),
      sorter = conf.generic_sorter({}),
      attach_mappings = function(prompt_bufnr, map)
        local function select(action)
          local selected = state.get_selected_entry()
          actions.close(prompt_bufnr)
          if not selected then return end
          if action == "watch" then
            local added = M.toggle_watch(selected.value)
            vim.notify(added and "shader-peek: 已收藏" or "shader-peek: 已取消收藏")
          else
            M.jump(selected.value)
          end
        end
        actions.select_default:replace(function() select("jump") end)
        map("i", "<C-w>", function() select("watch") end)
        map("n", "w", function() select("watch") end)
        return true
      end,
    }):find()
  elseif opts.picker == "snacks" then
    local items = {}
    for _, entry in ipairs(entries) do
      items[#items + 1] = { text = label(entry), entry = entry }
    end
    require("snacks").picker.pick({
      title = title,
      items = items,
      format = "text",
      confirm = function(picker, item)
        picker:close()
        if item then M.jump(item.entry) end
      end,
      actions = {
        watch = function(picker, item)
          picker:close()
          if not item then return end
          local added = M.toggle_watch(item.entry)
          vim.notify(added and "shader-peek: 已收藏" or "shader-peek: 已取消收藏")
        end,
      },
      win = { input = { keys = { ["<C-w>"] = { "watch", mode = { "i", "n" } } } } },
    })
  else
    error("shader-peek: 未知参数选择器: " .. tostring(opts.picker))
  end
end

local function options(opts)
  return vim.tbl_extend("force", { picker = "native" }, vim.g.shader_peek_params or {}, opts or {})
end

function M.open(bufnr, opts)
  opts = options(opts)
  bufnr = bufnr and bufnr ~= 0 and bufnr or vim.api.nvim_get_current_buf()
  pick(M.list(bufnr, opts), opts, "ShaderPeek 参数")
end

function M.open_watch(bufnr, opts)
  opts = options(opts)
  bufnr = bufnr and bufnr ~= 0 and bufnr or vim.api.nvim_get_current_buf()
  pick(M.watched(bufnr), opts, "ShaderPeek 收藏")
end

function M.register(opts)
  vim.api.nvim_create_user_command("ShaderPeekParams", function(args)
    local settings = vim.tbl_extend("force", {}, opts or {}, { query = args.args })
    M.open(0, settings)
  end, { nargs = "*", desc = "搜索并浏览 shader 参数" })
  vim.api.nvim_create_user_command("ShaderPeekWatch", function()
    M.open_watch(0, opts)
  end, { desc = "浏览收藏的 shader 参数" })
end

return M
