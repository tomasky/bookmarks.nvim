local M = {}

function M.autocmd(event, opts)
  vim.api.nvim_create_autocmd(event, opts)
end

function M.augroup(name, opts)
  vim.api.nvim_create_augroup(name, opts or {})
end

function M.command(name, fn, opts)
  vim.api.nvim_create_user_command(name, fn, opts)
end

function M.highlight(group, opts)
  vim.api.nvim_set_hl(0, group, opts)
end

return M
