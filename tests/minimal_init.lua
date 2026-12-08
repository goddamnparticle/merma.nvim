-- nvim -u tests/minimal_init.lua examples/demo.md
local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")
vim.opt.rtp:prepend(root)
vim.o.termguicolors = true
vim.g.mapleader = " "
vim.cmd("filetype plugin on | syntax on")
require("merma").setup({})
