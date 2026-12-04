-- From the repo root, with the dotfiles linked as your config:
-- nvim --headless -i NONE -u neovim/init.lua -l neovim/checks/treesitter.lua
assert(vim.fn.exists ':TSInstall' == 2, 'nvim-treesitter did not load')
assert(vim.fn.exists '#dotfiles-treesitter#FileType' == 1, 'Tree-sitter setup did not run')

vim.cmd.enew()
vim.bo.filetype = 'lua'
assert(vim.treesitter.highlighter.active[vim.api.nvim_get_current_buf()], 'bundled Lua parser did not highlight')

vim.cmd.enew()
vim.bo.filetype = 'dotfiles_no_parser'
assert(not vim.treesitter.highlighter.active[vim.api.nvim_get_current_buf()], 'missing parser did not fall back')
