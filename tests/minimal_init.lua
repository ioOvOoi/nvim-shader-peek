local this_file = debug.getinfo(1, "S").source:sub(2)
local root = vim.fn.fnamemodify(this_file, ":p:h:h")

vim.opt.runtimepath:prepend(root)

local localappdata = vim.env.LOCALAPPDATA or vim.fn.expand("~/.local/share")
local data_paths = {
  localappdata .. "/nvim-data/lazy/plenary.nvim",
  localappdata .. "/nvim-data/lazy/nvim-treesitter",
  localappdata .. "/nvim-data/site",
}

for _, p in ipairs(data_paths) do
  if vim.fn.isdirectory(p) == 1 then
    vim.opt.runtimepath:append(p)
  end
end

vim.o.swapfile = false
vim.cmd("runtime! plugin/plenary.vim")
