local CodeReview = require("codecompanion.interactions.shared.editor_context.code_review")
local Diagnostics = require("codecompanion.interactions.shared.editor_context.diagnostics")
local Quickfix = require("codecompanion.interactions.shared.editor_context.quickfix")
local config = require("codecompanion.config")
local files = require("codecompanion.utils.files")
local goto_file = require("codecompanion.interactions.cli.goto_file")
local log = require("codecompanion.utils.log")
local utils = require("codecompanion.utils")

local api = vim.api
local fmt = string.format

local M = {}

---@param bufnr number
---@return string
local function mention(bufnr)
  return "@" .. vim.fn.fnamemodify(api.nvim_buf_get_name(bufnr), ":.")
end

---Write content that spans several lines to a file, as a newline would submit the agent's prompt
---@param opts { name: string, content: string }
---@return string|nil
local function mention_temp_file(opts)
  local path = fmt("%s_%s.md", vim.fn.tempname(), opts.name)
  local ok, err = pcall(files.write_to_path, path, opts.content)
  if not ok then
    log:error("Could not write the %s for the agent: %s", opts.name, err)
    return nil
  end
  return "@" .. path
end

---The cursor's line in the user's file, even when the agent has replaced it in its window
---@param bufnr number
---@return number
local function get_cursor_line(bufnr)
  local winnr = goto_file.get_code_window()
  if winnr and api.nvim_win_get_buf(winnr) == bufnr then
    return api.nvim_win_get_cursor(winnr)[1]
  end
  -- Neovim records where the cursor was when the buffer last left a window
  return api.nvim_buf_get_mark(bufnr, '"')[1]
end

---Render a mention from the file the user last edited, leaving it as typed when there is none
---@param render fun(bufnr: number): string|nil
---@return fun(): string|nil
local function from_code_buffer(render)
  return function()
    local bufnr = goto_file.get_code_buffer()
    return bufnr and render(bufnr)
  end
end

---@return string|nil
local function share_comments()
  local code_review = require("codecompanion.interactions.code_review")
  local pending = code_review.pending()
  if #pending == 0 then
    utils.notify("No code review comments found", vim.log.levels.WARN)
    return nil
  end

  -- Write the file first, as consuming the comments closes the round and can't be undone
  local mentioned = mention_temp_file({ name = "comments", content = CodeReview.format_comments(pending) })
  if mentioned and code_review.consume() then
    return mentioned
  end
end

---Each mention renders part of the editor as text for the agent's prompt
---@type table<string, fun(): string|nil>
local MENTIONS = {
  buffer = from_code_buffer(mention),
  buffers = function()
    local mentions = {}
    for _, bufnr in ipairs(api.nvim_list_bufs()) do
      if vim.bo[bufnr].buflisted and vim.bo[bufnr].buftype == "" and api.nvim_buf_get_name(bufnr) ~= "" then
        table.insert(mentions, mention(bufnr))
      end
    end
    return table.concat(mentions, " ")
  end,
  codereview = share_comments,
  comments = share_comments,
  diagnostics = from_code_buffer(function(bufnr)
    if #vim.diagnostic.get(bufnr) == 0 then
      utils.notify(fmt("No diagnostics in %s", mention(bufnr)), vim.log.levels.WARN)
      return nil
    end
    return mention_temp_file({
      name = "diagnostics",
      content = Diagnostics.new({ buffer_context = { bufnr = bufnr } }):format(),
    })
  end),
  line = from_code_buffer(function(bufnr)
    return fmt("%s (line %d)", mention(bufnr), get_cursor_line(bufnr))
  end),
  quickfix = function()
    local rendered = Quickfix.new({}):cli_render()
    return rendered and mention_temp_file({ name = "quickfix", content = rendered.block })
  end,
  selection = from_code_buffer(function(bufnr)
    -- A buffer that has never had a selection reports row 0 for its marks
    local start_row = api.nvim_buf_get_mark(bufnr, "<")[1]
    local end_row = api.nvim_buf_get_mark(bufnr, ">")[1]
    if start_row == 0 then
      utils.notify(fmt("No selection in %s", mention(bufnr)), vim.log.levels.WARN)
      return nil
    end
    return fmt("%s (lines %d-%d)", mention(bufnr), start_row, end_row)
  end),
}

local BACKSPACE_KEYS = {
  [vim.keycode("<BS>")] = true,
  [vim.keycode("<C-h>")] = true,
  ["\127"] = true,
}

-- Room for the longest `#{name` and the character before it
local MAX_TYPED = 0
for name in pairs(MENTIONS) do
  MAX_TYPED = math.max(MAX_TYPED, #name + 3)
end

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
    typed = (typed .. key):sub(-MAX_TYPED)
  else
    typed = ""
  end
end

---A mention the key completes, either `#name` before a space or `#{name}` on its closing brace
---@param key string
---@return { name: string, typed_length: number }|nil
local function find_mention(key)
  local text = " " .. typed
  local name = (key == " " and text:match("%s#(%l+)$")) or (key == "}" and text:match("%s#{(%l+)$"))
  if not name or not MENTIONS[name] then
    return nil
  end
  local prefix = key == "}" and "#{" or "#"
  return { name = name, typed_length = #prefix + #name }
end

---Replace the typed mention in the agent's prompt with what it renders
---@param opts { bufnr: number, found: { name: string, typed_length: number } }
---@return boolean
local function expand(opts)
  -- Every mention shares the user's code, whether as a reference or in a file
  if not config.can_send_code() then
    return false
  end

  local rendered = MENTIONS[opts.found.name]()
  if not rendered or rendered == "" then
    return false
  end

  vim.fn.chansend(vim.bo[opts.bufnr].channel, string.rep("\127", opts.found.typed_length) .. rendered .. " ")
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

  local found = find_mention(key)
  if found then
    typed = ""
    if expand({ bufnr = bufnr, found = found }) then
      -- Discard the key, as the expansion already ends with a space
      return ""
    end
  end

  record_key(key)
end

---Expand mentions such as `#buffer` as the user types them into a CLI agent
---@return nil
function M.track()
  if namespace then
    return
  end
  namespace = api.nvim_create_namespace("codecompanion.cli.mentions")
  vim.on_key(on_key, namespace)
end

return M
