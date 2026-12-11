-- 健康检查：供 :checkhealth shader-peek 与 :ShaderPeekHealth 共用。
local M = {}

local CORE = {
  "shader-peek.config",
  "shader-peek.parse",
  "shader-peek.eval",
  "shader-peek.color",
  "shader-peek.step",
}

local EXTRAS = {
  "shader-peek.semantics",
  "shader-peek.curve",
  "shader-peek.refactor",
  "shader-peek.ledger",
  "shader-peek.include",
}

local function check_core(report)
  local sp = require("shader-peek")
  local ok_all = true
  for _, name in ipairs(CORE) do
    local ok, mod = pcall(sp.require_opt, name)
    if ok and mod then
      report.ok("core 模块就绪: " .. name)
    elseif ok and not mod then
      ok_all = false
      report.error("core 模块缺失: " .. name .. "（请按 docs/CONTRACT.md 实现）")
    else
      ok_all = false
      report.error("core 模块加载报错: " .. name .. " -> " .. tostring(mod))
    end
  end
  return ok_all
end

local function check_extras(report)
  local sp = require("shader-peek")
  local info_fn = type(report.info) == "function" and report.info or report.warn
  for _, name in ipairs(EXTRAS) do
    local ok, mod = pcall(sp.require_opt, name)
    if ok and mod then
      report.ok("M2/M3 模块就绪: " .. name)
    elseif ok and not mod then
      info_fn("M2/M3 模块未加载（可选）: " .. name)
    else
      report.error("M2/M3 模块加载报错: " .. name .. " -> " .. tostring(mod))
    end
  end
end

---收集汇总信息，供 :ShaderPeekHealth 弹窗/通知展示。
---@param bufnr integer|nil
---@return string[] lines
function M.summary(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  local sp = require("shader-peek")
  local lines = {}
  lines[#lines + 1] = ("shader-peek  Neovim %d.%d.%d"):format(vim.version().major, vim.version().minor, vim.version().patch)
  lines[#lines + 1] = ("setup: %s"):format(sp._setup_done and "done" or "not called")
  if sp.config then
    lines[#lines + 1] = ("features: %s"):format(sp.feature_summary())
  end

  local missing = {}
  for _, name in ipairs(CORE) do
    local ok, mod = pcall(sp.require_opt, name)
    if not ok or not mod then
      missing[#missing + 1] = name
    end
  end
  lines[#lines + 1] = ("core: %s"):format(#missing == 0 and "all loaded" or ("missing: " .. table.concat(missing, ", ")))

  local missing_extras = {}
  for _, name in ipairs(EXTRAS) do
    local ok, mod = pcall(sp.require_opt, name)
    if not ok or not mod then
      missing_extras[#missing_extras + 1] = name
    end
  end
  lines[#lines + 1] = ("extras(M2/M3): %s"):format(
    #missing_extras == 0 and "all loaded" or ("missing: " .. table.concat(missing_extras, ", "))
  )

  local ft = vim.api.nvim_buf_is_valid(bufnr) and vim.bo[bufnr].filetype or ""
  lines[#lines + 1] = ("buffer #%d filetype=%q"):format(bufnr, ft)

  local parse = sp.require_opt("shader-peek.parse")
  if parse and type(parse.health) == "function" then
    local ok, p_ok, reason = pcall(parse.health, bufnr)
    if ok then
      lines[#lines + 1] = ("parser: %s%s"):format(p_ok and "ok" or "unavailable", reason and (" (" .. reason .. ")") or "")
    else
      lines[#lines + 1] = ("parser: error (%s)"):format(tostring(p_ok))
    end
  else
    local has_hlsl = pcall(vim.treesitter.language.inspect, "hlsl")
    local has_glsl = pcall(vim.treesitter.language.inspect, "glsl")
    lines[#lines + 1] = ("parsers(ts): hlsl=%s glsl=%s"):format(tostring(has_hlsl), tostring(has_glsl))
  end

  if parse and type(parse.scan) == "function" and sp.enabled(bufnr) then
    local ok, items = pcall(parse.scan, bufnr)
    lines[#lines + 1] = ("sites(current buf): %s"):format(ok and type(items) == "table" and tostring(#items) or "error")
  end

  return lines
end

---供 Neovim 标准 `:checkhealth shader-peek` 调用。
function M.check()
  local h = vim.health
  h.start("shader-peek")

  if vim.fn.has("nvim-0.10") == 1 then
    h.ok(("Neovim %d.%d.%d"):format(vim.version().major, vim.version().minor, vim.version().patch))
  else
    h.error("需要 Neovim >= 0.10")
  end

  check_core(h)
  check_extras(h)

  for _, lang in ipairs({ "hlsl", "glsl", "shaderlab", "gdshader" }) do
    local ok = pcall(vim.treesitter.language.inspect, lang)
    if ok then
      h.ok("Treesitter parser 已安装: " .. lang)
    else
      h.warn("Treesitter parser 缺失: " .. lang .. "（可用 :TSInstall " .. lang .. " 安装）")
    end
  end

  local sp = require("shader-peek")
  if sp._setup_done then
    h.ok("已调用 setup(): " .. sp.feature_summary())
  else
    h.warn("尚未调用 require('shader-peek').setup{}")
  end
end

---`:ShaderPeekHealth` 命令入口。
function M.run_command()
  local lines = M.summary(vim.api.nvim_get_current_buf())
  vim.notify(table.concat(lines, "\n"), vim.log.levels.INFO)
end

return M
