local approvals = require("codecompanion.interactions.chat.tools.approvals")
local buf_utils = require("codecompanion.utils.buffers")
local diff = require("codecompanion.interactions.chat.tools.builtin.helpers.diff")
local file_utils = require("codecompanion.utils.files")
local log = require("codecompanion.utils.log")
local utils = require("codecompanion.utils")

local api = vim.api
local fmt = string.format

local M = {}

---@class CodeCompanion.Tool.EditFile.Target
---@field bufnr? number
---@field content string
---@field display_name string
---@field ft string
---@field path string
---@field write fun(content: string): { error?: string }

---Check the file exists on disk and is within the size limit
---@param opts { filepath: string, file_size_limit_mb: number }
---@return { path?: string, error?: string }
local function check_file(opts)
  local filepath = opts.filepath
  local path = file_utils.validate_and_normalize_path(filepath)
  local exists = file_utils.exists(path)
  if opts.must_exist and (not exists or file_utils.is_dir(path)) then
    return { error = fmt("`%s` does not exist. Use the path of an existing file", filepath) }
  end

  local stat = exists and not file_utils.is_dir(path) and vim.uv.fs_stat(path) or nil
  if stat and stat.size > opts.file_size_limit_mb * 1024 * 1024 then
    return {
      error = fmt("`%s` is larger than the %s MB limit for editing", filepath, opts.file_size_limit_mb),
    }
  end

  return { path = path }
end

---@param opts { filepath: string, file_size_limit_mb: number }
---@return { target?: CodeCompanion.Tool.EditFile.Target, error?: string }
local function read_from_disk(opts)
  local filepath = opts.filepath
  local checked = check_file({
    filepath = opts.filepath,
    file_size_limit_mb = opts.file_size_limit_mb,
    must_exist = true,
  })
  if checked.error then
    return { error = checked.error }
  end
  local path = checked.path

  local ok, original = pcall(file_utils.read, path)
  if not ok then
    log:error("[Edit File Tool] Could not read %s: %s", path, original)
    return { error = fmt("Could not read `%s`", filepath) }
  end

  local target = {
    content = original,
    display_name = vim.fn.fnamemodify(path, ":."),
    ft = vim.filetype.match({ filename = path }) or "text",
    path = path,
    write = function(content)
      local read_ok, current = pcall(file_utils.read, path)
      if not read_ok or current ~= original then
        return { error = "the file changed after the edit was proposed. Read it again and retry" }
      end

      local write_ok, write_err = pcall(file_utils.write_to_path, path, content)
      if not write_ok then
        log:error("[Edit File Tool] Could not write %s: %s", path, write_err)
        return { error = "the file could not be written" }
      end

      local bufnr = vim.fn.bufnr(path)
      if bufnr ~= -1 and api.nvim_buf_is_loaded(bufnr) then
        vim.cmd.checktime(bufnr)
      end

      return {}
    end,
  }

  return { target = target }
end

---Replace the buffer's lines and save it, putting the original lines back if the save fails
---@param opts { bufnr: number, lines: string[], original_lines: string[] }
---@return { error?: string }
local function save_buffer(opts)
  local bufnr = opts.bufnr
  local was_modified = vim.bo[bufnr].modified
  local set_ok, set_err = pcall(api.nvim_buf_set_lines, bufnr, 0, -1, false, opts.lines)
  if not set_ok then
    log:error("[Edit File Tool] Could not change buffer %d: %s", bufnr, set_err)
    return { error = "the buffer could not be changed. It may not be modifiable" }
  end

  local write_ok, write_err = pcall(api.nvim_buf_call, bufnr, function()
    vim.cmd("silent write")
  end)
  if not write_ok then
    log:error("[Edit File Tool] Could not save buffer %d: %s", bufnr, write_err)
    api.nvim_buf_set_lines(bufnr, 0, -1, false, opts.original_lines)
    vim.bo[bufnr].modified = was_modified
    return { error = "the buffer could not be saved. It may be read-only" }
  end

  return {}
end

local UTF16_BMP_MAX = 0xffff
local UTF16_SURROGATE_OFFSET = 0x10000
local UTF16_HIGH_SURROGATE = 0xd800
local UTF16_LOW_SURROGATE = 0xdc00
local UTF16_SURROGATE_UNITS = 0x400
local BYTE_SIZE = 256
local UTF16_CODE_UNIT_BYTES = 2
local UTF32_CODE_POINT_BYTES = 4
local UTF32_BYTE_3_DIVISOR = BYTE_SIZE ^ 2
local UTF32_BYTE_4_DIVISOR = BYTE_SIZE ^ 3
local UTF32_MAX_CODE_POINT = 0x10ffff

---@param opts { content: string, big_endian: boolean }
---@return string
local function encode_utf16(opts)
  local bytes = {}
  for _, codepoint in ipairs(vim.fn.str2list(opts.content)) do
    local units
    if codepoint > UTF16_BMP_MAX then
      codepoint = codepoint - UTF16_SURROGATE_OFFSET
      units = {
        UTF16_HIGH_SURROGATE + math.floor(codepoint / UTF16_SURROGATE_UNITS),
        UTF16_LOW_SURROGATE + codepoint % UTF16_SURROGATE_UNITS,
      }
    else
      units = { codepoint }
    end
    for _, unit in ipairs(units) do
      local high, low = math.floor(unit / BYTE_SIZE), unit % BYTE_SIZE
      bytes[#bytes + 1] = opts.big_endian and string.char(high, low) or string.char(low, high)
    end
  end
  return table.concat(bytes)
end

---@param opts { content: string, big_endian: boolean }
---@return string
local function encode_utf32(opts)
  local bytes = {}
  for _, codepoint in ipairs(vim.fn.str2list(opts.content)) do
    local byte_1 = codepoint % BYTE_SIZE
    local byte_2 = math.floor(codepoint / BYTE_SIZE) % BYTE_SIZE
    local byte_3 = math.floor(codepoint / UTF32_BYTE_3_DIVISOR) % BYTE_SIZE
    local byte_4 = math.floor(codepoint / UTF32_BYTE_4_DIVISOR) % BYTE_SIZE
    bytes[#bytes + 1] = opts.big_endian and string.char(byte_4, byte_3, byte_2, byte_1)
      or string.char(byte_1, byte_2, byte_3, byte_4)
  end
  return table.concat(bytes)
end

---@param opts { content: string, encoding: string }
---@return string|nil
local function encode_content(opts)
  local encoding = opts.encoding
  if encoding == "utf-8" then
    return opts.content
  end
  if encoding == "latin1" or encoding == "iso-8859-1" then
    local bytes = {}
    for _, codepoint in ipairs(vim.fn.str2list(opts.content)) do
      if codepoint > 255 then
        log:error("[Edit File Tool] Could not encode content as %s: character out of range", encoding)
        return nil
      end
      bytes[#bytes + 1] = string.char(codepoint)
    end
    return table.concat(bytes)
  end
  if encoding == "utf-16le" then
    return encode_utf16({ content = opts.content, big_endian = false })
  end
  if encoding == "utf-16be" then
    return encode_utf16({ content = opts.content, big_endian = true })
  end
  if encoding == "utf-32le" then
    return encode_utf32({ content = opts.content, big_endian = false })
  end
  if encoding == "utf-32be" then
    return encode_utf32({ content = opts.content, big_endian = true })
  end
  local ok, converted = pcall(vim.fn.iconv, opts.content, "utf-8", encoding)
  if not ok then
    log:error("[Edit File Tool] Could not convert content from utf-8 to %s: %s", encoding, converted)
    return nil
  end
  if converted == "" and opts.content ~= "" then
    log:error("[Edit File Tool] Could not convert content from utf-8 to %s: empty result", encoding)
    return nil
  end
  return converted
end

---@param encoding string
---@return string
local function get_bom(encoding)
  return ({
    ["utf-8"] = "\239\187\191",
    ["utf-16le"] = "\255\254",
    ["utf-16be"] = "\254\255",
    ["utf-32le"] = "\255\254\0\0",
    ["utf-32be"] = "\0\0\254\255",
  })[encoding] or ""
end

---Check a file on disk matches the buffer's lines, format, encoding and BOM
---@param opts { on_disk: string, bufnr: number }
---@return boolean
local function has_same_content(opts)
  local bufnr = opts.bufnr
  local eol = ({ unix = "\n", dos = "\r\n", mac = "\r" })[vim.bo[bufnr].fileformat]
  local content = table.concat(api.nvim_buf_get_lines(bufnr, 0, -1, false), eol)
  if vim.bo[bufnr].endofline then
    content = content .. eol
  end
  local encoding = vim.bo[bufnr].fileencoding:lower()
  if encoding == "" then
    encoding = "utf-8"
  elseif encoding == "utf-16" or encoding == "ucs-2" or encoding == "ucs-2be" then
    encoding = "utf-16be"
  elseif encoding == "ucs-2le" then
    encoding = "utf-16le"
  elseif encoding == "utf-32" or encoding == "ucs-4" or encoding == "ucs-4be" then
    encoding = "utf-32be"
  elseif encoding == "ucs-4le" then
    encoding = "utf-32le"
  end
  local ok, encoded = pcall(encode_content, { content = content, encoding = encoding })
  if not ok or not encoded then
    return false
  end
  if vim.bo[bufnr].bomb then
    encoded = get_bom(encoding) .. encoded
  end
  return opts.on_disk == encoded
end

local UTF8_ONE_BYTE_MAX = 0x7F
local UTF8_TWO_BYTE_MIN = 0xC2 -- C0/C1 would encode overlong values
local UTF8_TWO_BYTE_MAX = 0xDF
local UTF8_THREE_BYTE_MIN = 0xE0
local UTF8_THREE_BYTE_MAX = 0xEF
local UTF8_FOUR_BYTE_MIN = 0xF0
local UTF8_FOUR_BYTE_MAX = 0xF4
local UTF8_CONTINUATION_MIN = 0x80
local UTF8_CONTINUATION_MAX = 0xBF
local UTF8_OVERLONG_THREE_BYTE_SECOND_MAX = 0xA0 -- E0 80..9F are overlong
local UTF8_SURROGATE_SECOND_MIN = 0xA0 -- ED A0..BF are surrogates
local UTF8_OVERLONG_FOUR_BYTE_SECOND_MAX = 0x90 -- F0 80..8F are overlong
local UTF8_MAX_CODE_POINT_SECOND_MAX = 0x8F -- F4 90..BF exceed U+10FFFF

---@param opts { text: string, byte_index: number, offset: number }
---@return number|nil
local function get_continuation_byte(opts)
  local index = opts.byte_index + opts.offset
  if index > #opts.text then
    return nil
  end
  return string.byte(opts.text, index)
end

---@param byte number|nil
---@return boolean
local function is_utf8_continuation(byte)
  return byte ~= nil and byte >= UTF8_CONTINUATION_MIN and byte <= UTF8_CONTINUATION_MAX
end

---@param leading_byte number
---@return number|nil
local function get_utf8_sequence_length(leading_byte)
  if leading_byte <= UTF8_ONE_BYTE_MAX then
    return 1
  end
  if leading_byte >= UTF8_TWO_BYTE_MIN and leading_byte <= UTF8_TWO_BYTE_MAX then
    return 2
  end
  if leading_byte >= UTF8_THREE_BYTE_MIN and leading_byte <= UTF8_THREE_BYTE_MAX then
    return 3
  end
  if leading_byte >= UTF8_FOUR_BYTE_MIN and leading_byte <= UTF8_FOUR_BYTE_MAX then
    return 4
  end
  return nil
end

---@param opts { text: string, byte_index: number, leading_byte: number }
---@return boolean
local function is_valid_three_byte_utf8(opts)
  local second_byte = get_continuation_byte({ text = opts.text, byte_index = opts.byte_index, offset = 1 })
  local third_byte = get_continuation_byte({ text = opts.text, byte_index = opts.byte_index, offset = 2 })
  if not is_utf8_continuation(second_byte) or not is_utf8_continuation(third_byte) then
    return false
  end
  if opts.leading_byte == UTF8_THREE_BYTE_MIN and second_byte < UTF8_OVERLONG_THREE_BYTE_SECOND_MAX then
    return false
  end
  if opts.leading_byte == UTF8_THREE_BYTE_MAX - 2 and second_byte >= UTF8_SURROGATE_SECOND_MIN then
    return false
  end
  return true
end

---@param opts { text: string, byte_index: number, leading_byte: number }
---@return boolean
local function is_valid_four_byte_utf8(opts)
  local second_byte = get_continuation_byte({ text = opts.text, byte_index = opts.byte_index, offset = 1 })
  local third_byte = get_continuation_byte({ text = opts.text, byte_index = opts.byte_index, offset = 2 })
  local fourth_byte = get_continuation_byte({ text = opts.text, byte_index = opts.byte_index, offset = 3 })
  if
    not is_utf8_continuation(second_byte)
    or not is_utf8_continuation(third_byte)
    or not is_utf8_continuation(fourth_byte)
  then
    return false
  end
  if opts.leading_byte == UTF8_FOUR_BYTE_MIN and second_byte < UTF8_OVERLONG_FOUR_BYTE_SECOND_MAX then
    return false
  end
  if opts.leading_byte == UTF8_FOUR_BYTE_MAX and second_byte > UTF8_MAX_CODE_POINT_SECOND_MAX then
    return false
  end
  return true
end

---@param text string
---@return boolean
local function is_valid_utf8(text)
  local byte_index = 1
  while byte_index <= #text do
    local leading_byte = string.byte(text, byte_index)
    local sequence_length = get_utf8_sequence_length(leading_byte)
    if not sequence_length then
      return false
    end
    local sequence_is_valid = true
    if sequence_length == 2 then
      local second_byte = get_continuation_byte({ text = text, byte_index = byte_index, offset = 1 })
      sequence_is_valid = is_utf8_continuation(second_byte)
    elseif sequence_length == 3 then
      sequence_is_valid = is_valid_three_byte_utf8({
        text = text,
        byte_index = byte_index,
        leading_byte = leading_byte,
      })
    elseif sequence_length == 4 then
      sequence_is_valid = is_valid_four_byte_utf8({
        text = text,
        byte_index = byte_index,
        leading_byte = leading_byte,
      })
    end
    if not sequence_is_valid then
      return false
    end
    byte_index = byte_index + sequence_length
  end
  return true
end

---@param opts { text: string, index: number, big_endian: boolean }
---@return number
local function get_utf16_unit(opts)
  local first_byte, second_byte = string.byte(opts.text, opts.index, opts.index + 1)
  if opts.big_endian then
    return first_byte * BYTE_SIZE + second_byte
  end
  return second_byte * BYTE_SIZE + first_byte
end

---@param opts { text: string, big_endian: boolean }
---@return boolean
local function is_valid_utf16(opts)
  if #opts.text % UTF16_CODE_UNIT_BYTES ~= 0 then
    return false
  end
  local byte_index = 1
  while byte_index <= #opts.text do
    local unit = get_utf16_unit({ text = opts.text, index = byte_index, big_endian = opts.big_endian })
    local is_high_surrogate = unit >= UTF16_HIGH_SURROGATE and unit < UTF16_HIGH_SURROGATE + UTF16_SURROGATE_UNITS
    local is_low_surrogate = unit >= UTF16_LOW_SURROGATE and unit < UTF16_LOW_SURROGATE + UTF16_SURROGATE_UNITS
    if is_high_surrogate then
      if byte_index + 3 > #opts.text then
        return false
      end
      local low_unit = get_utf16_unit({ text = opts.text, index = byte_index + 2, big_endian = opts.big_endian })
      if low_unit < UTF16_LOW_SURROGATE or low_unit >= UTF16_LOW_SURROGATE + UTF16_SURROGATE_UNITS then
        return false
      end
      byte_index = byte_index + UTF16_CODE_UNIT_BYTES * 2
    elseif is_low_surrogate then
      return false
    else
      byte_index = byte_index + UTF16_CODE_UNIT_BYTES
    end
  end
  return true
end

---@param opts { text: string, big_endian: boolean }
---@return boolean
local function is_valid_utf32(opts)
  if #opts.text % UTF32_CODE_POINT_BYTES ~= 0 then
    return false
  end
  local byte_index = 1
  while byte_index <= #opts.text do
    local byte_1, byte_2, byte_3, byte_4 = string.byte(opts.text, byte_index, byte_index + 3)
    local codepoint
    if opts.big_endian then
      codepoint = (byte_1 * BYTE_SIZE + byte_2) * UTF32_BYTE_3_DIVISOR + byte_3 * BYTE_SIZE + byte_4
    else
      codepoint = (byte_4 * BYTE_SIZE + byte_3) * UTF32_BYTE_3_DIVISOR + byte_2 * BYTE_SIZE + byte_1
    end
    local is_surrogate = codepoint >= UTF16_HIGH_SURROGATE
      and codepoint < UTF16_LOW_SURROGATE + UTF16_SURROGATE_UNITS
    if codepoint > UTF32_MAX_CODE_POINT or is_surrogate then
      return false
    end
    byte_index = byte_index + UTF32_CODE_POINT_BYTES
  end
  return true
end

---@param opts { encoding: string, text: string }
---@return boolean
local function is_valid_wide_encoding(opts)
  local encoding = opts.encoding:lower()
  local big_endian = encoding:sub(-2) ~= "le"
  if encoding:match("^utf%-16") or encoding:match("^ucs%-2") then
    return is_valid_utf16({ text = opts.text, big_endian = big_endian })
  end
  return is_valid_utf32({ text = opts.text, big_endian = big_endian })
end

---@param text string
---@return boolean
local function is_ascii_only(text)
  for byte_index = 1, #text do
    if string.byte(text, byte_index) > 0x7F then
      return false
    end
  end
  return true
end

---@param opts { encoding: string, text: string }
---@return boolean
local function should_keep_encoding(opts)
  local encoding = opts.encoding
  local is_wide_encoding = encoding:match("^utf%-16")
    or encoding:match("^utf%-32")
    or encoding:match("^ucs%-2")
    or encoding:match("^ucs%-4")
  if is_wide_encoding then
    return is_valid_wide_encoding({ encoding = encoding, text = opts.text })
  end
  local valid_utf8 = is_valid_utf8(opts.text)
  if encoding == "utf-8" then
    return valid_utf8
  end
  return not valid_utf8 or is_ascii_only(opts.text)
end

---@param text string
---@return string|nil
local function get_bom_encoding(text)
  if text:sub(1, 4) == "\000\000\254\255" then
    return "utf-32be"
  end
  if text:sub(1, 4) == "\255\254\0\0" then
    return "utf-32le"
  end
  if text:sub(1, 3) == "\239\187\191" then
    return "utf-8"
  end
  if text:sub(1, 2) == "\254\255" then
    return "utf-16be"
  end
  if text:sub(1, 2) == "\255\254" then
    return "utf-16le"
  end
  return nil
end

---@param text string
---@return boolean
local function has_only_crlf_line_endings(text)
  if not text:find("\r\n", 1, true) then
    return false
  end
  return not text:gsub("\r\n", ""):find("[\r\n]")
end

---Reload a buffer with no unsaved changes when its file changed on disk
---@param bufnr number
---@return nil
local function reload_stale_buffer(bufnr)
  if vim.bo[bufnr].modified then
    return
  end

  local path = api.nvim_buf_get_name(bufnr)
  if path == "" or not file_utils.exists(path) or file_utils.is_dir(path) then
    return
  end

  local ok, on_disk = pcall(file_utils.read, path)
  if not ok then
    log:error("[Edit File Tool] Could not read %s to check for changes: %s", path, tostring(on_disk))
    return
  end
  if has_same_content({ on_disk = on_disk, bufnr = bufnr }) then
    return
  end

  local encoding = vim.bo[bufnr].fileencoding
  local lower_encoding = encoding:lower()
  local bom_encoding = get_bom_encoding(on_disk)
  local reload_command = "silent edit!"
  if bom_encoding then
    reload_command = "silent edit! ++enc=" .. vim.fn.fnameescape(bom_encoding)
  elseif encoding ~= "" and should_keep_encoding({ encoding = lower_encoding, text = on_disk }) then
    reload_command = "silent edit! ++enc=" .. vim.fn.fnameescape(encoding)
  end
  if vim.bo[bufnr].fileformat == "mac" and on_disk:find("\r", 1, true) and not on_disk:find("\n", 1, true) then
    reload_command = reload_command .. " ++ff=mac"
  end
  if vim.bo[bufnr].fileformat == "dos" and has_only_crlf_line_endings(on_disk) then
    reload_command = reload_command .. " ++ff=dos"
  end

  local reloaded, reload_err = pcall(api.nvim_buf_call, bufnr, function()
    vim.cmd(reload_command)
  end)
  if not reloaded then
    log:error("[Edit File Tool] Could not reload buffer %d from disk: %s", bufnr, tostring(reload_err))
  end
end

---@param bufnr number
---@return { target: CodeCompanion.Tool.EditFile.Target }
local function read_from_buffer(bufnr)
  if not api.nvim_buf_is_loaded(bufnr) then
    vim.fn.bufload(bufnr)
  end
  reload_stale_buffer(bufnr)
  local path = api.nvim_buf_get_name(bufnr)
  local original_lines = api.nvim_buf_get_lines(bufnr, 0, -1, false)

  local target = {
    bufnr = bufnr,
    content = table.concat(original_lines, "\n"),
    display_name = vim.fn.fnamemodify(path, ":."),
    ft = vim.bo[bufnr].filetype,
    path = path,
    write = function(content)
      if not vim.deep_equal(api.nvim_buf_get_lines(bufnr, 0, -1, false), original_lines) then
        return { error = "the buffer changed after the edit was proposed. Read it again and retry" }
      end

      return save_buffer({
        bufnr = bufnr,
        lines = vim.split(content, "\n", { plain = true }),
        original_lines = original_lines,
      })
    end,
  }

  return { target = target }
end

---@param text string
---@return string[]
local function split_lines(text)
  return vim.split((text:gsub("\r\n", "\n")), "\n", { plain = true })
end

---@param opts { from_lines: string[], to_lines: string[] }
---@return number
local function get_first_changed_line(opts)
  for i = 1, math.max(#opts.from_lines, #opts.to_lines) do
    if opts.from_lines[i] ~= opts.to_lines[i] then
      return i
    end
  end
  return 1
end

---Show the new content for review and write it once accepted
---@param tools CodeCompanion.Tools
---@param opts { content: string, messages: { success: string, failure: string }, output_cb: fun(response: table), target: CodeCompanion.Tool.EditFile.Target, tool_name: string }
---@return nil
function M.review(tools, opts)
  local target = opts.target
  local from_lines = split_lines(target.content)
  local to_lines = split_lines(opts.content)

  return diff.review({
    from_lines = from_lines,
    to_lines = to_lines,
    apply = function()
      local written = target.write(opts.content)
      if written.error then
        return opts.output_cb({ status = "error", data = fmt("%s: %s", opts.messages.failure, written.error) })
      end
      utils.fire("FileEdited", {
        bufnr = target.bufnr,
        line = get_first_changed_line({ from_lines = from_lines, to_lines = to_lines }),
        path = target.path,
        tool = opts.tool_name,
      })
      opts.output_cb({ status = "success", data = opts.messages.success })
    end,
    approved = approvals:is_approved(tools.chat.bufnr, { tool_name = opts.tool_name }),
    chat = tools.chat,
    chat_bufnr = tools.chat.bufnr,
    ft = target.ft,
    output_cb = opts.output_cb,
    require_confirmation_after = tools.tool.opts.require_confirmation_after,
    title = target.display_name,
    tool_name = opts.tool_name,
  })
end

---Read the file from its buffer if it's open in Neovim, otherwise from disk
---@param opts { filepath: string, file_size_limit_mb: number, must_exist?: boolean }
---@return { target?: CodeCompanion.Tool.EditFile.Target, error?: string }
function M.find(opts)
  local bufnr = buf_utils.get_bufnr_from_path(opts.filepath)
  if not bufnr then
    return read_from_disk(opts)
  end

  -- Check disk size before reloading because the file may have grown since the buffer was loaded.
  local checked = check_file(opts)
  if checked.error then
    return { error = checked.error }
  end

  return read_from_buffer(bufnr)
end

return M
