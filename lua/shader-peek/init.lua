-- shader-peek 入口：配置合并、feature 门、autocmd 与防抖调度。
-- 本文件属于 UI 层（Worker 2），只调用 core 层契约里的函数，不实现解析/求值。
local M = {}

local NS_NAME = "shader_peek"

-- 仅在 core 的 config.lua 缺席时使用。数值与 docs/CONTRACT.md 的「config.lua 默认值」一致。
local FALLBACK_DEFAULTS = {
  features = { swatch = true, bar = true, eval = true, adjust = true, float = true, curve = true, refactor = true },
  filetypes = { "hlsl", "glsl", "shaderlab", "gdshader", "wgsl" },
  color_space = "auto", -- "auto" | "linear" | "srgb"
  bar_scope = "parameters", -- "parameters" | "all"
  color_scope = "constructors", -- "constructors" | "all"
  precision = 4,
  debounce_ms = 120,
  swatch_width = 2,
  bar_width = 8,
  units = {},
  unit_file = ".shader-peek.toml",
  keymaps = {
    enable = true,
    adjust_next = "<C-a>",
    adjust_prev = "<C-x>",
    action = "<C-CR>",
    float_open = "<leader>ss",
    expand_line = "<leader>s<CR>",
    flip_polarity = "<leader>sf",
    next_same = "]s",
    prev_same = "[s",
    goto_def = "<leader>sd",
    lock_comp_prefix = "<leader>s",
  },
  limits = { max_lines = 20000, max_marks = 2000 },
}

M._expanded = {}

-- core 模块里初始化必需的几个。缺任何一个都不阻断 UI 装载，但会明确报告。
local CORE_MODULES = {
  "shader-peek.config",
  "shader-peek.parse",
  "shader-peek.eval",
  "shader-peek.color",
  "shader-peek.step",
}

---require 一个模块，但区分「模块不存在」与「模块自身报错」。
---@param name string
---@return table|nil
local function require_opt(name)
  local ok, mod = pcall(require, name)
  if ok then
    return mod
  end
  if type(mod) == "string" and mod:find("'" .. name .. "' not found", 1, true) then
    return nil
  end
  -- 模块存在但加载失败：必须暴露真实错误，不能吞掉。
  error(mod, 0)
end

M.require_opt = require_opt

---探测缺失的 core 模块。
---@return string[]
local function detect_missing()
  local missing = {}
  for _, name in ipairs(CORE_MODULES) do
    if require_opt(name) == nil then
      missing[#missing + 1] = name
    end
  end
  return missing
end

---未知配置键只 warn 一次（core config 缺席时由 UI 兜底做同一件事）。
---@param opts table
local function warn_unknown_keys(opts)
  local unknown = {}
  for k in pairs(opts) do
    if FALLBACK_DEFAULTS[k] == nil then
      unknown[#unknown + 1] = tostring(k)
    end
  end
  if #unknown > 0 then
    vim.schedule(function()
      vim.notify(
        "shader-peek: 未知配置键 " .. table.concat(unknown, ", ") .. "，已忽略（见 docs/CONTRACT.md）",
        vim.log.levels.WARN
      )
    end)
  end
end

---@param opts table
---@return table
local function build_config(opts)
  local cfg_mod = require_opt("shader-peek.config")
  if cfg_mod and type(cfg_mod.setup) == "function" then
    local ok, merged = pcall(cfg_mod.setup, opts)
    if not ok then
      error("shader-peek: core config.setup 失败: " .. tostring(merged), 0)
    end
    if type(merged) == "table" then
      return merged
    end
  end
  if cfg_mod and type(cfg_mod.defaults) == "table" and not opts then
    return vim.deepcopy(cfg_mod.defaults)
  end
  if not cfg_mod then
    warn_unknown_keys(opts)
  end
  return vim.tbl_deep_extend("force", vim.deepcopy(FALLBACK_DEFAULTS), opts or {})
end

function M.ns()
  if not M._ns then
    M._ns = vim.api.nvim_create_namespace(NS_NAME)
  end
  return M._ns
end

---feature 名白名单，供命令补全与 :ShaderPeekToggle 校验。
M.features = { "swatch", "bar", "eval", "adjust", "float", "curve", "refactor", "probe", "interval" }

---当前 buffer 是否受本插件管理（filetype 命中且至少一个装饰/调节 feature 开）。
---@param bufnr integer|nil
---@return boolean
function M.enabled(bufnr)
  if not M._setup_done then
    return false
  end
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  if bufnr == 0 then
    bufnr = vim.api.nvim_get_current_buf()
  end
  if not vim.api.nvim_buf_is_valid(bufnr) then
    return false
  end
  local ft = vim.bo[bufnr].filetype
  if not vim.tbl_contains(M.config.filetypes, ft) then
    return false
  end
  local f = M.config.features
  return (f.swatch or f.bar or f.eval or f.adjust or f.float or f.curve or f.refactor) == true
end

---装饰是否应该产生 extmark（float 单独算，它没有常驻装饰）。
function M.decor_enabled()
  local f = M.config.features
  return f.swatch or f.bar or f.eval or f.curve
end

---切换指定行（默认光标行）的展开详情状态。
---@param bufnr integer|nil
---@param row integer|nil 0-indexed
---@return boolean expanded
function M.toggle_expand(bufnr, row)
  bufnr = (bufnr and bufnr ~= 0) and bufnr or vim.api.nvim_get_current_buf()
  if not vim.api.nvim_buf_is_valid(bufnr) then
    return false
  end
  row = row ~= nil and row or (vim.api.nvim_win_get_cursor(0)[1] - 1)
  M._expanded[bufnr] = M._expanded[bufnr] or {}
  local next_state = not M._expanded[bufnr][row]
  M._expanded[bufnr][row] = next_state and true or nil
  if M._setup_done then
    M.render_now(bufnr, "full")
  end
  return next_state
end

---把 buffer 绑定到 UI：注册 buffer-local 映射，并做一次全量渲染。
---@param bufnr integer
---@param force boolean|nil 即使已绑定也重做
function M.attach(bufnr, force)
  if not M._setup_done or not vim.api.nvim_buf_is_valid(bufnr) then
    return
  end
  local ft = vim.bo[bufnr].filetype
  if not vim.tbl_contains(M.config.filetypes, ft) then
    return
  end
  if M._attached[bufnr] and not force then
    return
  end
  M._attached[bufnr] = true
  M.rebind(bufnr)
  M.schedule(bufnr, "full", 10)
end

---按当前 feature 状态重新挂/摘 buffer-local 映射。
---@param bufnr integer
function M.rebind(bufnr)
  if not vim.api.nvim_buf_is_valid(bufnr) then
    return
  end
  local adjust = require("shader-peek.adjust")
  local float = require("shader-peek.float")
  if M.config.keymaps.enable and (M.config.features.adjust or M.config.features.refactor or M.decor_enabled()) then
    adjust.bind(bufnr)
  else
    adjust.unbind(bufnr)
  end
  if M.config.features.float and M.config.keymaps.enable then
    float.bind(bufnr)
  else
    float.unbind(bufnr)
  end
  require("shader-peek.action").bind(bufnr, M.config.keymaps.enable and M.config.keymaps.action)
end

-- 每个 buffer 一个 timer；partial 与 full 合并时以 full 优先。
function M.schedule(bufnr, kind, delay)
  if not M._setup_done then
    return
  end
  local prev = M._kind[bufnr]
  if kind == "full" or prev == "full" then
    M._kind[bufnr] = "full"
  else
    M._kind[bufnr] = "partial"
  end
  local t = M._timers[bufnr]
  if not t then
    t = assert(vim.uv.new_timer())
    M._timers[bufnr] = t
  end
  t:stop()
  t:start(delay or M.config.debounce_ms, 0, vim.schedule_wrap(function()
    local k = M._kind[bufnr]
    M._kind[bufnr] = nil
    if vim.api.nvim_buf_is_valid(bufnr) then
      M.render_now(bufnr, k)
    end
  end))
end

function M.cancel(bufnr)
  local t = M._timers[bufnr]
  if t then
    t:stop()
  end
  M._kind[bufnr] = nil
end

---立即渲染。kind 为 "full" 时整缓冲区重建，"partial" 只重建光标行 ±1。
---@param bufnr integer
---@param kind "full"|"partial"|nil
---@return integer marks 写入的 extmark 数
function M.render_now(bufnr, kind)
  local decor = require("shader-peek.decor")
  if not M.enabled(bufnr) or not M.decor_enabled() then
    decor.clear(bufnr)
    M._rendered[bufnr] = nil
    return 0
  end
  if kind == "partial" and vim.api.nvim_get_current_buf() ~= bufnr then
    kind = "full"
  end
  local n
  if kind == "partial" then
    local row = vim.api.nvim_win_get_cursor(0)[1] - 1
    n = decor.render(bufnr, math.max(0, row - 1), math.min(row + 1, vim.api.nvim_buf_line_count(bufnr) - 1))
  else
    n = decor.render(bufnr)
  end
  M._rendered[bufnr] = vim.api.nvim_buf_get_changedtick(bufnr)
  return n
end

---@param bufnr integer|nil
function M.refresh(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  M.schedule(bufnr, "full", 0)
end

---开关 feature。feature 为 nil 时整体启停所有 feature。
---@param feature string|nil
---@return boolean state 切换后的状态
function M.toggle(feature)
  if not M._setup_done then
    error("shader-peek: 请先调用 require('shader-peek').setup{}", 0)
  end
  local feats = M.config.features
  if feature == nil then
    local any_on = false
    for _, name in ipairs(M.features) do
      if feats[name] then
        any_on = true
        break
      end
    end
    for _, name in ipairs(M.features) do
      feats[name] = not any_on
    end
    M.after_toggle()
    return not any_on
  end
  if not vim.tbl_contains(M.features, feature) then
    vim.notify(
      "shader-peek: 未知 feature '" .. tostring(feature) .. "'，可选: " .. table.concat(M.features, " "),
      vim.log.levels.ERROR
    )
    return false
  end
  feats[feature] = not feats[feature]
  M.after_toggle()
  return feats[feature]
end

---toggle 之后：重挂映射 + 重建当前 buffer。
function M.after_toggle()
  local buf = vim.api.nvim_get_current_buf()
  for _, b in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(b) and vim.tbl_contains(M.config.filetypes, vim.bo[b].filetype) then
      M.rebind(b)
    end
  end
  vim.notify("shader-peek: " .. M.feature_summary(), vim.log.levels.INFO)
  if vim.api.nvim_buf_is_valid(buf) then
    M.render_now(buf, "full")
  end
end

---@return string
function M.feature_summary()
  local on, off = {}, {}
  for _, name in ipairs(M.features) do
    if M.config.features[name] then
      on[#on + 1] = name
    else
      off[#off + 1] = name
    end
  end
  return string.format("on[%s] off[%s]", table.concat(on, ","), table.concat(off, ","))
end

function M.register_commands()
  vim.api.nvim_create_user_command("ShaderPeekToggle", function(opts)
    if not M._setup_done then
      M.setup()
    end
    local arg = opts.args ~= "" and opts.args or nil
    M.toggle(arg)
  end, {
    nargs = "?",
    desc = "开关 shader-peek 的全部或单个 feature",
    complete = function(lead)
      return vim.tbl_filter(function(item)
        return vim.startswith(item, lead)
      end, M.features)
    end,
  })

  vim.api.nvim_create_user_command("ShaderPeekHealth", function()
    require("shader-peek.health").run_command()
  end, {
    desc = "显示 shader-peek 运行状态与 parser 检查结果",
  })

  local function run_opt(mod_name, fn_name, label)
    if not M._setup_done then
      M.setup()
    end
    local mod = require_opt(mod_name)
    if not mod or type(mod[fn_name]) ~= "function" then
      vim.notify("shader-peek: " .. label .. " 不可用（缺少 " .. mod_name .. "）", vim.log.levels.WARN)
      return
    end
    mod[fn_name](vim.api.nvim_get_current_buf())
  end

  vim.api.nvim_create_user_command("ShaderPeekDiff", function()
    run_opt("shader-peek.refactor", "pre_save_diff", "保存前 diff")
  end, {
    desc = "对比当前 buffer 常量改动并输出到 quickfix",
  })

  vim.api.nvim_create_user_command("ShaderPeekLedger", function()
    run_opt("shader-peek.ledger", "open_panel", "改动台账")
  end, {
    desc = "打开会话内常量改动台账",
  })

  vim.api.nvim_create_user_command("ShaderPeekInclude", function()
    run_opt("shader-peek.include", "open_panel", "include 影响分析")
  end, {
    desc = "分析当前文件宏/常量的 #include 影响范围",
  })

  vim.api.nvim_create_user_command("ShaderPeekExtract", function()
    run_opt("shader-peek.refactor", "extract_const", "提取为常量")
  end, {
    desc = "将光标处字面量提取为 const / static const",
  })
end

---@param opts table|nil
---@return table config
function M.setup(opts)
  opts = opts or {}
  M.config = build_config(opts)
  M._ns = vim.api.nvim_create_namespace(NS_NAME)
  M._timers = M._timers or {}
  M._kind = M._kind or {}
  M._attached = M._attached or {}
  M._rendered = M._rendered or {}
  M._expanded = M._expanded or {}
  M._setup_done = true
  M.register_commands()
  require("shader-peek.native").setup()

  local aug = vim.api.nvim_create_augroup("shader_peek", { clear = true })
  M.augroup = aug

  vim.api.nvim_create_autocmd("FileType", {
    group = aug,
    callback = function(args)
      if not vim.tbl_contains(M.config.filetypes, vim.bo[args.buf].filetype) then
        require("shader-peek.action").bind(args.buf, false)
        return
      end
      M.attach(args.buf, true)
    end,
  })

  vim.api.nvim_create_autocmd({ "TextChanged", "TextChangedI" }, {
    group = aug,
    callback = function(args)
      if not M.enabled(args.buf) then
        return
      end
      M.schedule(args.buf, "partial")
    end,
  })

  vim.api.nvim_create_autocmd("InsertEnter", {
    group = aug,
    callback = function(args)
      if not M.enabled(args.buf) then
        return
      end
      -- 输入期间冻结：清空装饰，避免 inline 虚拟文本把光标推来推去。
      M.cancel(args.buf)
      require("shader-peek.decor").clear(args.buf)
    end,
  })

  vim.api.nvim_create_autocmd("InsertLeave", {
    group = aug,
    callback = function(args)
      if not M.enabled(args.buf) then
        return
      end
      M.schedule(args.buf, "full", 20)
    end,
  })

  vim.api.nvim_create_autocmd({ "BufEnter", "BufWinEnter" }, {
    group = aug,
    callback = function(args)
      if not M.enabled(args.buf) then
        return
      end
      -- 文本没变就不重画（changedtick 相同视为已渲染）。
      local tick = vim.api.nvim_buf_get_changedtick(args.buf)
      if M._rendered[args.buf] == tick then
        return
      end
      M.schedule(args.buf, "full", 20)
    end,
  })

  vim.api.nvim_create_autocmd({ "BufDelete", "BufWipeout" }, {
    group = aug,
    callback = function(args)
      M.cancel(args.buf)
      local t = M._timers[args.buf]
      if t then
        t:close()
        M._timers[args.buf] = nil
      end
      M._attached[args.buf] = nil
      require("shader-peek.action").forget(args.buf)
      M._rendered[args.buf] = nil
      M._expanded[args.buf] = nil
      local ledger = require_opt("shader-peek.ledger")
      if ledger and type(ledger.clear) == "function" then
        pcall(ledger.clear, args.buf)
      end
    end,
  })

  -- 颜色高亮组重建：`:colorscheme` / `hi clear` 会抹掉所有 ShaderPeek* 组与动态量化组，
  -- 必须强制重建（setup_hl(true) 同时清空量化缓存），再请掉渲染记忆重画已挂载的 buffer。
  vim.api.nvim_create_autocmd("ColorScheme", {
    group = aug,
    callback = function()
      local color = require_opt("shader-peek.color")
      if color and type(color.clear_cache) == "function" then
        pcall(color.clear_cache)
      end
      require("shader-peek.decor").setup_hl(true)
      -- changedtick 没变，不清掉 _rendered 的话 BufEnter 会认定“已渲染”而不重画。
      for buf in pairs(M._attached) do
        if vim.api.nvim_buf_is_valid(buf) then
          M._rendered[buf] = nil
          M.refresh(buf)
        end
      end
      local cur = vim.api.nvim_get_current_buf()
      M._rendered[cur] = nil
      M.refresh(cur)
    end,
  })

  require("shader-peek.decor").setup_hl()

  M._missing = detect_missing()
  if #M._missing > 0 then
    vim.schedule(function()
      vim.notify(
        "shader-peek: core 模块缺失 (" .. table.concat(M._missing, ", ") .. ")。\n"
          .. "UI 层已装载，但没有装饰、没有调节、没有浮窗——所有请求会退回原生行为。\n"
          .. "请先按 docs/CONTRACT.md 落地 core 层；`:ShaderPeekHealth` 可复看缺哪些。",
        vim.log.levels.ERROR
      )
    end)
  end

  -- 补挂 setup 之前就已打开的 shader buffer。
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(buf) and vim.tbl_contains(M.config.filetypes, vim.bo[buf].filetype) then
      M.attach(buf, true)
    end
  end

  return M.config
end

---@return table
function M.health_info()
  return {
    setup_done = M._setup_done == true,
    missing = M._missing or {},
    config = M.config,
    ns = M.ns(),
  }
end

return M
