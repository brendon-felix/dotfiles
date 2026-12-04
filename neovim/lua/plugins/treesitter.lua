return {
  {
    'nvim-treesitter/nvim-treesitter',
    branch = 'main',
    lazy = false,
    build = ':TSUpdate',
    config = function()
      -- Use bundled and installed parsers. Install extras with :TSInstall
      -- when a Tree-sitter CLI and C compiler are available.
      vim.api.nvim_create_autocmd('FileType', {
        group = vim.api.nvim_create_augroup('dotfiles-treesitter', { clear = true }),
        callback = function(event)
          local lang = vim.treesitter.language.get_lang(event.match)
          if not lang or not vim.treesitter.language.add(lang) then
            return
          end

          vim.treesitter.start(event.buf, lang)
          if #vim.treesitter.query.get_files(lang, 'indents') > 0 then
            vim.bo[event.buf].indentexpr = "v:lua.require'nvim-treesitter'.indentexpr()"
          end
        end,
      })
    end,
  },
}
