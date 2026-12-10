local M = {}
M.config = {}

M.schema = {
  keywords = {
    type = "table",
    default = { ["@t"] = "☑️ ", ["@w"] = "⚠️ ", ["@f"] = "⛏ ", ["@n"] = " " },
  },
  cache = {
    type = "table",
    deep_extend = true,
    default = { data = {} },
  },
  save_file = {
    type = "string",
    default = vim.fn.expand("$HOME/.bookmarks"),
  },
  scope_file = {
    type = "string",
    default = ".bms",
  },
  format = {
    type = "string",
    default = "json",
  },
  save_on_exit = {
    type = "boolean",
    default = true,
  },
  auto_close_list = {
    type = "boolean",
    default = false,
  },
  qf_position = {
    type = "string",
    default = "bottom",
  },
  sign_priority = {
    type = "number",
    default = 6,
  },
  signcolumn = {
    type = "boolean",
    default = true,
  },
  numhl = {
    type = "boolean",
    default = false,
  },
  linehl = {
    type = "boolean",
    default = false,
  },
  virt_text = {
    type = "boolean",
    default = false,
  },
  on_attach = {
    type = "function",
    default = nil,
  },
  signs = {
    type = "table",
    deep_extend = true,
    default = {
      add = { hl = "BookMarksAdd", text = "⚑", numhl = "BookMarksAddNr", linehl = "BookMarksAddLn" },
      ann = { hl = "BookMarksAnn", text = "♥", numhl = "BookMarksAnnNr", linehl = "BookMarksAnnLn" },
    },
  },
}

-- Neovim 0.11 deprecated the table form in favor of positional parameters.
local validate_args = vim.fn.has("nvim-0.11") == 1

local warn = function(s, ...)
  vim.notify(s:format(...), vim.log.levels.WARN, { title = "bookmarks" })
end

local function validate_config(config)
  for k, v in pairs(config) do
    local kschema = M.schema[k]
    if kschema == nil then
      warn("bookmarks: Ignoring invalid configuration field '%s'", k)
    elseif kschema.type then
      if type(kschema.type) == "string" then
        if validate_args then
          vim.validate(k, v, kschema.type)
        else
          vim.validate({
            [k] = { v, kschema.type },
          })
        end
      end
    end
  end
end

local function resolve_default(v)
  if type(v.default) == "function" and v.type ~= "function" then
    return (v.default)()
  elseif type(v.default) == "table" then
    -- Hand out a copy. config is mutated at runtime -- config.cache holds the
    -- bookmarks, the display toggles flip config.signcolumn -- so returning the
    -- schema's own table would make those changes part of the defaults, and
    -- every later setup() would inherit them.
    return vim.deepcopy(v.default)
  else
    return v.default
  end
end

function M.build(user_config)
  user_config = user_config or {}
  validate_config(user_config)
  local config = M.config
  for k, v in pairs(M.schema) do
    if user_config[k] ~= nil then
      if v.deep_extend then
        local d = resolve_default(v)
        config[k] = vim.tbl_deep_extend("force", d, user_config[k])
      else
        config[k] = user_config[k]
      end
    else
      config[k] = resolve_default(v)
    end
  end
end

return M
