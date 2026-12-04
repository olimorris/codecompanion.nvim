local BufferContext = require("codecompanion.interactions.shared.editor_context.buffer")
local goto_file = require("codecompanion.interactions.cli.goto_file")

local api = vim.api

local M = {}

local TRIGGER = "#buffer"

local BACKSPACE_KEYS = {
  [vim.keycode("<BS>")] = true,
  [vim.keycode("<C-h>")] = true,
  ["\127"] = true,
}

local namespace = nil ---@type number|nil
local typed = ""
local typed_bufnr = nil ---@type number|nil

---@param key string
---@return boolean
local function is_printable(key)
  local byte = key:byte(1)
  -- 128 leads Neovim's special keys, such as arrows, which are not text
  return byte ~= nil and byte >= 32 and byte ~= 127 and byte ~= 128
end

---@param key string
---@return nil
local function record_key(key)
  if BACKSPACE_KEYS[key] then
    typed = typed:sub(1, -2)
  elseif is_printable(key) then
    -- Room for the trigger and the character before it
    typed = (typed .. key):sub(-(#TRIGGER + 1))
  else
    typed = ""
  end
end

---@return boolean
local function is_trigger_typed()
  return (" " .. typed):sub(-(#TRIGGER + 1)) == " " .. TRIGGER
end

---Replace the typed trigger in the agent's prompt with an `@` mention of the user's code buffer
---@param bufnr number
---@return boolean
local function expand(bufnr)
  local winnr = goto_file.get_code_window()
  if not winnr then
    return false
  end

  local rendered = BufferContext.new({ buffer_context = { bufnr = api.nvim_win_get_buf(winnr) } }):cli_render()
  if not rendered then
    return false
  end

  vim.fn.chansend(vim.bo[bufnr].channel, string.rep("\127", #TRIGGER) .. rendered.inline .. " ")
  return true
end

---@param key string
---@return string|nil
local function on_key(key)
  local bufnr = api.nvim_get_current_buf()
  if api.nvim_get_mode().mode ~= "t" or vim.bo[bufnr].filetype ~= "codecompanion_cli" then
    return
  end

  if bufnr ~= typed_bufnr then
    typed = ""
    typed_bufnr = bufnr
  end

  if key == " " and is_trigger_typed() then
    typed = ""
    if expand(bufnr) then
      -- Discard the space, as the mention already ends with one
      return ""
    end
  end

  record_key(key)
end

---Expand `#buffer` into an `@` mention as the user types it into a CLI agent
---@return nil
function M.track()
  if namespace then
    return
  end
  namespace = api.nvim_create_namespace("codecompanion.cli.mentions")
  vim.on_key(on_key, namespace)
end

return M
