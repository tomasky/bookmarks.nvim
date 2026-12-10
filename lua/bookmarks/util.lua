local uv = vim.loop
local M = {}

function M.path_exists(path)
  return vim.loop.fs_stat(path) and true or false
end

--- Async existence check. Calls cb(true) only when the path is definitely
--- gone (ENOENT). Any other stat failure -- EACCES, ESTALE, an unreachable
--- network mount -- is reported as "still there", so a transient error never
--- erases bookmarks. The stat runs on the libuv thread pool, so a hung mount
--- cannot stall the caller.
function M.path_missing_async(path, cb)
  uv.fs_stat(path, function(err)
    cb(err ~= nil and err:find("ENOENT", 1, true) ~= nil)
  end)
end

local jit_os

if jit then
  jit_os = jit.os:lower()
end

local is_unix = false
if jit_os then
  is_unix = jit_os == "linux" or jit_os == "osx" or jit_os == "bsd"
else
  local binfmt = package.cpath:match("%p[\\|/]?%p(%a+)")
  is_unix = binfmt ~= "dll"
end

--- Precompiled by the assignment below path_sep, so the scope walk's
--- per-directory dirname() does not rebuild the same pattern every time.
local dirname_pat

function M.dirname(file)
  return file:match(dirname_pat)
end

function M.file_lines(file)
  local text = {}
  for line in io.lines(file) do
    text[#text + 1] = line
  end
  return text
end

M.path_sep = package.config:sub(1, 1)
dirname_pat = "^(.+)" .. M.path_sep .. "[^" .. M.path_sep .. "]+"

function M.tmpname()
  if is_unix then
    return os.tmpname()
  end
  return vim.fn.tempname()
end

function M.copy_array(x)
  local r = {}
  for i, e in ipairs(x) do
    r[i] = e
  end
  return r
end

function M.strip_cr(xs0)
  for i = 1, #xs0 do
    if xs0[i]:sub(-1) ~= "\r" then
      return xs0
    end
  end

  local xs = vim.deepcopy(xs0)
  for i = 1, #xs do
    xs[i] = xs[i]:sub(1, -2)
  end
  return xs
end

function M.emptytable()
  return setmetatable({}, {
    __index = function(t, k)
      t[k] = {}
      return t[k]
    end,
  })
end

function M.clear_prompt()
  vim.api.nvim_command("normal! :")
end

function M.prompt_yes_no(prompt, callback, prompt_no_cr)
  prompt = string.format("%s [y/N] ", prompt)
  if prompt_no_cr then -- use getchar so no <cr> is required
    print(prompt)
    local ans = vim.fn.nr2char(vim.fn.getchar())
    local is_confirmed = ans:lower():match("^y")
    M.clear_prompt()
    callback(is_confirmed)
  else -- use vim.ui.input
    vim.ui.input({ prompt = prompt }, function(answer)
      callback(vim.tbl_contains({ "y", "yes" }, answer and answer:lower()))
    end)
  end
end

--- Temp path to write through, in the same directory as `path` so the final
--- rename stays on one filesystem and is therefore atomic. The counter keeps
--- two writes of the same file (a save still in flight, then another one) from
--- sharing a temporary and tearing each other up.
local tmp_seq = 0
local function tmp_for(path)
  tmp_seq = tmp_seq + 1
  return string.format("%s.tmp%d", path, tmp_seq)
end

--- Remove a file we know exists, ignoring failures: this only runs on an error
--- path, where the original problem is the one worth reporting.
local function drop(path)
  uv.fs_unlink(path, function() end)
end

--- Write `content` to `path` atomically and call cb(err) when done. The write
--- goes to a temporary file that is renamed over the target, so an interrupted
--- write (quit, crash, full disk) leaves the previous file intact instead of a
--- truncated one -- which would read as "no bookmarks" and then be overwritten.
M.write_file = function(path, content, cb)
  local tmp = tmp_for(path)
  local function fail(err)
    drop(tmp)
    if cb then
      cb(err or "unknown error")
    end
  end
  uv.fs_open(tmp, "w", 438, function(open_err, fd)
    if not fd then
      return fail(open_err)
    end
    local function write(offset)
      if offset >= #content then
        return uv.fs_close(fd, function(close_err)
          if close_err then
            return fail(close_err)
          end
          uv.fs_rename(tmp, path, function(rename_err)
            if cb then
              cb(rename_err)
            end
          end)
        end)
      end
      uv.fs_write(fd, content, offset, function(write_err, written)
        if write_err then
          return fail(write_err)
        end
        if not written or written == 0 then
          return fail("short write")
        end
        write(offset + written)
      end)
    end
    write(0)
  end)
end

--- Delete a file, ignoring "it was not there". Used when a scope is turned off.
--- Synchronous on purpose: the flush that runs immediately afterwards has to
--- see the file gone, or it would treat the scope as still existing and write
--- its bookmarks straight back.
function M.remove_file(path)
  uv.fs_unlink(path)
end

--- Write `content` to `path`, synchronously. Used when a scope is switched on:
--- the routing that runs immediately afterwards has to see the file on disk,
--- and an async write would not have landed yet.
function M.write_file_sync(path, content)
  local tmp = tmp_for(path)
  local fd, err = uv.fs_open(tmp, "w", 438)
  if not fd then
    return false, err
  end
  local written = 0
  while written < #content do
    local n, write_err = uv.fs_write(fd, content, written)
    if not n or n == 0 then
      uv.fs_close(fd)
      uv.fs_unlink(tmp)
      return false, write_err or "short write"
    end
    written = written + n
  end
  local closed, close_err = uv.fs_close(fd)
  if not closed then
    uv.fs_unlink(tmp)
    return false, close_err
  end
  local renamed, rename_err = uv.fs_rename(tmp, path)
  if not renamed then
    uv.fs_unlink(tmp)
    return false, rename_err
  end
  return true
end

--- Read `path`, synchronously. Returns its contents, "" for an empty file, or
--- nil when it could not be read. Used by flush() to pull in a scope file that
--- was never read into this session: the merge has to happen before the write,
--- and there is no async way to guarantee that ordering.
function M.read_file_sync(path)
  local fd = uv.fs_open(path, "r", 438)
  if not fd then
    return nil
  end
  local stat = uv.fs_fstat(fd)
  if not stat then
    uv.fs_close(fd)
    return nil
  end
  local chunks = {}
  local offset = 0
  while offset < stat.size do
    local data = uv.fs_read(fd, stat.size - offset, offset)
    -- nil is a read error and a zero-length read means the file shrank under
    -- us; either way the rest is not there, and callers treat a short result as
    -- undecodable rather than as a smaller file.
    if not data or #data == 0 then
      break
    end
    chunks[#chunks + 1] = data
    offset = offset + #data
  end
  uv.fs_close(fd)
  return table.concat(chunks)
end

--- Read `path` asynchronously and call cb(data, err). A read that yields less
--- than the file's size is retried: one fs_read is not guaranteed to return the
--- whole file, and a truncated buffer would fail to decode.
M.read_file = function(path, callback)
  uv.fs_open(path, "r", 438, function(open_err, fd)
    if not fd then
      return callback(nil, open_err)
    end
    uv.fs_fstat(fd, function(stat_err, stat)
      if not stat then
        uv.fs_close(fd)
        return callback(nil, stat_err)
      end
      local chunks = {}
      local function read(offset)
        if offset >= stat.size then
          return uv.fs_close(fd, function(close_err)
            callback(table.concat(chunks), close_err)
          end)
        end
        uv.fs_read(fd, stat.size - offset, offset, function(read_err, data)
          if read_err then
            uv.fs_close(fd)
            return callback(nil, read_err)
          end
          if not data or #data == 0 then
            uv.fs_close(fd)
            return callback(nil, "short read")
          end
          chunks[#chunks + 1] = data
          read(offset + #data)
        end)
      end
      read(0)
    end)
  end)
end

function M.warn(...)
  vim.notify(string.format(...), vim.log.levels.WARN)
end

function M.error(...)
  vim.notify(string.format(...), vim.log.levels.ERROR)
end

function M.lazy(fn)
  local cached
  return function(...)
    if cached == nil then
      cached = fn(...)
      assert(cached ~= nil, "lazy: fn returned nil")
    end
    return cached
  end
end

--- Where the quickfix window is opened. Anything unrecognized opens at the
--- bottom.
local QF_OPEN = {
  bottom = "botright copen",
  right = "vertical botright copen",
}

function M.setqflist(content, opts)
  if type(opts) == "string" then
    opts = { cwd = opts }
    if opts.cwd:sub(1, 4) == "cwd=" then
      opts.cwd = opts.cwd:sub(5)
    end
  end
  opts = opts or {}
  if opts.open == nil then
    opts.open = true
  end
  vim.fn.setqflist({}, " ", { title = "Bookmarks", id = "$", items = content })
  if not opts.open then
    return
  end
  -- copen only honours its position modifiers when it has to create the
  -- window, so an already-open one is closed first.
  vim.cmd([[silent! cclose]])
  vim.cmd(QF_OPEN[opts.position] or QF_OPEN.bottom)
  if opts.close_on_select then
    local winid = vim.fn.getqflist({ winid = true }).winid
    local bufnr = winid ~= 0 and vim.api.nvim_win_get_buf(winid) or nil
    if bufnr then
      -- Jump to the entry as usual, then close the list. remap = true so the
      -- <CR> on the right goes through the quickfix window's own <CR>
      -- handling (the qf window has no <CR> mapping, it is built in).
      vim.keymap.set("n", "<CR>", "<CR><Cmd>cclose<CR>", {
        buffer = bufnr,
        silent = true,
        remap = true,
      })
    end
  end
end

return M
