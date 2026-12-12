local params = require("shader-peek.params")

local lines = {
  'Shader "Test" {',
  'Properties {',
  '  _Tint ("Tint", Color) = (1, 0, 0, 1)',
  '  _Width ("Width", Range(0, 1)) = 0.25',
  '}',
  '}',
}

describe("参数浏览器", function()
  local buf
  before_each(function()
    buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    vim.bo[buf].filetype = "shaderlab"
    vim.api.nvim_set_current_buf(buf)
  end)
  after_each(function()
    if vim.api.nvim_buf_is_valid(buf) then vim.api.nvim_buf_delete(buf, { force = true }) end
  end)

  it("Telescope 选择器能实际打开参数列表", function()
    local path = vim.env.SHADER_PEEK_TEST_TELESCOPE
    if not path or vim.fn.isdirectory(path) ~= 1 then
      pending("未设置 SHADER_PEEK_TEST_TELESCOPE")
      return
    end
    vim.opt.runtimepath:append(path)
    params.open(buf, { picker = "telescope", query = "_Width" })
    assert.equals("TelescopePrompt", vim.bo.filetype)
    require("telescope.actions").close(vim.api.nvim_get_current_buf())
  end)

  it("Snacks 选择器能实际打开参数列表", function()
    local path = vim.env.LOCALAPPDATA .. "/nvim-data/lazy/snacks.nvim"
    if vim.fn.isdirectory(path) ~= 1 then
      pending("snacks.nvim 未安装")
      return
    end
    vim.opt.runtimepath:append(path)
    params.open(buf, { picker = "snacks", query = "_Width" })
    local picker = require("snacks").picker.get()[1]
    assert.is_not_nil(picker)
    picker:close()
  end)

  it("命令无匹配结果时提示，取消选择不移动光标", function()
    local old_select, old_notify = vim.ui.select, vim.notify
    local messages = {}
    vim.notify = function(message) messages[#messages + 1] = message end
    vim.ui.select = function(_, _, callback) callback(nil) end
    local ok, err = pcall(function()
      params.register({ picker = "native" })
      vim.cmd("ShaderPeekParams not-present")
      assert.matches("没有匹配", messages[1])
      vim.api.nvim_win_set_cursor(0, { 2, 0 })
      vim.cmd("ShaderPeekParams _Tint")
      assert.equals(2, vim.api.nvim_win_get_cursor(0)[1])
    end)
    vim.ui.select, vim.notify = old_select, old_notify
    if not ok then error(err) end
  end)

  it("命令使用原生选择器搜索、收藏并从收藏跳转", function()
    local old_select = vim.ui.select
    local selections = { 1, 2, 1, 1 }
    vim.ui.select = function(items, _, callback)
      callback(items[table.remove(selections, 1)])
    end
    local ok, err = pcall(function()
      params.register({ picker = "native" })
      vim.cmd("ShaderPeekParams _Width")
      assert.equals(1, #params.watched(buf))
      vim.cmd("ShaderPeekWatch")
      assert.equals(4, vim.api.nvim_win_get_cursor(0)[1])
    end)
    vim.ui.select = old_select
    if not ok then error(err) end
  end)

  it("收藏跟随插入行移动，并可取消收藏", function()
    local entry = params.list(buf, { query = "_Width" })[1]
    assert.is_true(params.toggle_watch(entry))
    vim.api.nvim_buf_set_lines(buf, 0, 0, false, { "// inserted" })
    local watched = params.watched(buf)
    assert.equals(1, #watched)
    assert.equals(4, watched[1].row)
    assert.is_false(params.toggle_watch(params.list(buf, { query = "_Width" })[1]))
    assert.equals(0, #params.watched(buf))
  end)

  it("跳转复用已显示目标文件的窗口", function()
    vim.cmd("tabnew")
    local ok, err = pcall(function()
      vim.api.nvim_set_current_buf(buf)
      local other = vim.api.nvim_create_buf(false, true)
      vim.api.nvim_buf_set_lines(other, 0, -1, false, { "other" })
      vim.cmd("vsplit")
      local source = vim.api.nvim_get_current_win()
      local target = vim.fn.win_findbuf(buf)[1]
      vim.api.nvim_set_current_win(target)
      vim.api.nvim_win_set_buf(source, other)
      params.jump(params.list(buf)[1])
      assert.equals(target, vim.api.nvim_get_current_win())
      assert.equals(buf, vim.api.nvim_win_get_buf(target))
      assert.equals(other, vim.api.nvim_win_get_buf(source))
      vim.api.nvim_buf_delete(other, { force = true })
    end)
    vim.cmd("tabclose")
    if not ok then error(err) end
  end)

  it("无解析器的空 buffer 返回空列表而不报错", function()
    local empty = vim.api.nvim_create_buf(false, true)
    local ok, result = pcall(params.list, empty)
    vim.api.nvim_buf_delete(empty, { force = true })
    assert.is_true(ok)
    assert.equals(0, #result)
  end)

  it("搜索实际解析出的属性并跳到对应值", function()
    local entries = params.list(buf, { query = "width" })
    assert.equals(1, #entries)
    assert.equals("_Width", entries[1].name)
    assert.equals("property", entries[1].group)
    params.jump(entries[1])
    assert.equals(4, vim.api.nvim_win_get_cursor(0)[1])
  end)
end)
