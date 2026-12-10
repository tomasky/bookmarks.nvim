local void = require("bookmarks.async").void
local scheduler = require("bookmarks.async").scheduler
local api = vim.api
-- local uv = vim.loop
local current_buf = api.nvim_get_current_buf
local config = require("bookmarks.config")
local nvim = require("bookmarks.nvim")
local hl = require("bookmarks.highlight")
local actions = require("bookmarks.actions")

local M = {}

local function wrap_func(fn, ...)
  local args = { ... }
  local nargs = select("#", ...)
  return function()
    fn(unpack(args, 1, nargs))
  end
end
local function autocmd(event, opts)
  local opts0 = {}
  if type(opts) == "function" then
    opts0.callback = wrap_func(opts)
  else
    opts0 = opts
  end
  opts0.group = "bookmarks"
  nvim.autocmd(event, opts0)
end

M.attach = void(function(bufnr)
  bufnr = bufnr or current_buf()
  scheduler()
  actions.loadBookmarks()
  if not api.nvim_buf_is_loaded(bufnr) then
    return
  end
  -- Registers the buffer and runs the user's on_attach hook for it. Every
  -- buffer gets the hook, not just the one nvim started with, which is what
  -- makes buffer-local keymaps in on_attach work.
  actions.attach_to_buffer(bufnr)
end)

M.detach_all = void(function(bufnr)
  bufnr = bufnr or current_buf()
  -- No scheduler() here, on purpose: this runs from VimLeavePre, and a yield
  -- would put the save on the event loop nvim is about to stop. The write is
  -- synchronous for the same reason. Save first: positions are read back from
  -- the extmarks, so the signs must still be alive when we persist.
  if config.config.save_on_exit then
    actions.saveBookmarks({ sync = true })
  end
  actions.detach(bufnr)
end)

local function on_or_after_vimenter(fn)
  if vim.v.vim_did_enter == 1 then
    fn()
  else
    nvim.autocmd("VimEnter", {
      callback = wrap_func(fn),
      once = true,
    })
  end
end

M.setup = void(function(cfg)
  config.build(cfg)
  actions.setup()
  nvim.augroup("bookmarks")
  autocmd("VimLeavePre", M.detach_all)
  autocmd("ColorScheme", hl.setup_highlights)
  nvim.command("BookmarkScope", actions.toggle_scope, {
    desc = "Toggle a project-local bookmarks scope for the current file's directory",
  })
  -- Signs follow their extmarks automatically while editing, so no
  -- TextChanged autocmd is needed, and regaining focus changes nothing, so
  -- neither is FocusGained. Only rebuild when a buffer is (re)loaded, and
  -- drop the memoized path when the file is renamed or written under a new
  -- name.
  nvim.autocmd({ "BufFilePost", "BufWritePost" }, {
    group = "bookmarks",
    callback = function(args)
      actions.invalidate_path(args.buf)
    end,
  })
  on_or_after_vimenter(function()
    hl.setup_highlights()
    M.attach()
    autocmd("BufReadPost", actions.refresh)
  end)
end)

return setmetatable(M, {
  __index = function(_, f)
    return actions[f]
  end,
})
