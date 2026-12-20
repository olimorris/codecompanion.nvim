local h = require("tests.helpers")

local new_set = MiniTest.new_set

local child = MiniTest.new_child_neovim()
local T = new_set({
  hooks = {
    pre_case = function()
      h.child_start(child)
      child.lua([[
        _G.TEST_FILE = vim.fn.tempname() .. ".lua"
        h = require('tests.helpers')
        chat, tools = h.setup_chat_buffer()

        _G.run_edit = function(args)
          args.filepath = _G.TEST_FILE
          args.replace_all = args.replace_all or false
          tools:execute(chat, { { ["function"] = { name = "edit_file", arguments = vim.json.encode(args) } } })
          vim.wait(10)
          return chat.messages[#chat.messages].content
        end

        _G.write_raw = function(content)
          local f = assert(io.open(_G.TEST_FILE, "wb"))
          f:write(content)
          f:close()
        end

        _G.read_raw = function()
          local f = assert(io.open(_G.TEST_FILE, "rb"))
          local content = f:read("*a")
          f:close()
          return content
        end

        _G.read_hex = function()
          local content = _G.read_raw()
          return (content:gsub(".", function(char)
            return string.format("%02x", char:byte())
          end))
        end
      ]])
    end,
    post_case = function()
      child.lua([[
        pcall(vim.uv.fs_unlink, _G.TEST_FILE)
        h.teardown_chat_buffer()
      ]])
    end,
    post_once = child.stop,
  },
})

T["Edit File"] = new_set()

T["Edit File"]["edits a file"] = function()
  child.lua([[
    _G.write_raw("local x = 1\nlocal y = 2\n")
    _G.run_edit({ old_string = "local y = 2", new_string = "local y = 3" })
  ]])
  h.eq("local x = 1\nlocal y = 3\n", child.lua_get("_G.read_raw()"))
end

T["Edit File"]["reads a buffer whose file changed on disk after it was loaded"] = function()
  child.lua([[
    _G.write_raw("local greeting = 'hello'\nlocal y = 2\n")
    vim.cmd("edit " .. _G.TEST_FILE)
    _G.write_raw("local greeting = 'world'\nlocal y = 2\n")
    _G.run_edit({ old_string = "local greeting = 'world'", new_string = "local greeting = 'hi'" })
  ]])
  h.eq("local greeting = 'hi'\nlocal y = 2\n", child.lua_get("_G.read_raw()"))
end

T["Edit File"]["DOES NOT reload a buffer when the file on disk did not change"] = function()
  child.lua([[
    _G.write_raw("local x = 1\n")
    vim.cmd("edit " .. _G.TEST_FILE)
    _G.reloads = 0
    vim.api.nvim_create_autocmd("BufReadPost", {
      callback = function()
        _G.reloads = _G.reloads + 1
      end,
    })
    _G.run_edit({ old_string = "local x = 1", new_string = "local x = 2" })
  ]])
  h.eq(0, child.lua_get("_G.reloads"))
  h.eq("local x = 2\n", child.lua_get("_G.read_raw()"))
end

T["Edit File"]["DOES NOT reload an unchanged buffer with a UTF-8 BOM"] = function()
  child.lua([[
    _G.write_raw("\239\187\191local x = 1\n")
    vim.cmd("edit " .. _G.TEST_FILE)
    _G.reloads = 0
    vim.api.nvim_create_autocmd("BufReadPost", {
      callback = function()
        _G.reloads = _G.reloads + 1
      end,
    })
    _G.run_edit({ old_string = "local x = 1", new_string = "local x = 2" })
  ]])
  h.eq(0, child.lua_get("_G.reloads"))
  h.eq("\239\187\191local x = 2\n", child.lua_get("_G.read_raw()"))
end

T["Edit File"]["DOES NOT reload an unchanged buffer with a UTF-16LE BOM"] = function()
  child.lua([[
    _G.write_raw(
      "\255\254\108\000\111\000\099\000\097\000\108\000\032\000\120\000\032\000\061\000\032\000\049\000\010\000"
    )
    vim.cmd("edit " .. _G.TEST_FILE)
    _G.reloads = 0
    vim.api.nvim_create_autocmd("BufReadPost", {
      callback = function()
        _G.reloads = _G.reloads + 1
      end,
    })
    _G.run_edit({ old_string = "local x = 1", new_string = "local x = 2" })
  ]])
  h.eq(0, child.lua_get("_G.reloads"))
  h.eq("fffe6c006f00630061006c002000780020003d00200032000a00", child.lua_get("_G.read_hex()"))
end

T["Edit File"]["DOES NOT reload an unchanged buffer with a cp1252 encoding"] = function()
  child.lua([[
    _G.write_raw("local x = '\233'\n")
    vim.cmd("edit ++enc=cp1252 " .. vim.fn.fnameescape(_G.TEST_FILE))
    _G.reloads = 0
    vim.api.nvim_create_autocmd("BufReadPost", {
      callback = function()
        _G.reloads = _G.reloads + 1
      end,
    })
    _G.run_edit({ old_string = "local x = 'é'", new_string = "local x = 'ü'" })
  ]])
  h.eq(0, child.lua_get("_G.reloads"))
  h.eq("local x = '\252'\n", child.lua_get("_G.read_raw()"))
end

T["Edit File"]["preserves a selected cp1252 encoding when reloading a changed non-BOM file"] = function()
  local output = child.lua([[
    vim.o.fileencodings = "ucs-bom,utf-8,latin1"
    _G.write_raw("local x = '" .. string.char(0x80) .. "'\n")
    vim.cmd("edit ++enc=cp1252 " .. vim.fn.fnameescape(_G.TEST_FILE))
    _G.write_raw("local x = '" .. string.char(0x80) .. "'\nlocal y = 2\n")
    _G.reloads = 0
    vim.api.nvim_create_autocmd("BufReadPost", {
      callback = function()
        _G.reloads = _G.reloads + 1
      end,
    })
    return _G.run_edit({ old_string = "local x = '€'", new_string = "local x = 'ü'" })
  ]])
  h.expect_contains("Edited", output)
  h.eq(1, child.lua_get("_G.reloads"))
  h.eq("local x = '\252'\nlocal y = 2\n", child.lua_get("_G.read_raw()"))
  h.eq("cp1252", child.lua_get("vim.bo[vim.fn.bufnr(_G.TEST_FILE)].fileencoding"))
end

T["Edit File"]["keeps a selected UTF-8 encoding when reloading valid UTF-8 with latin1-only fileencodings"] = function()
  local output = child.lua([[
    vim.o.fileencodings = "latin1"
    _G.write_raw("local x = 'é'\n")
    vim.cmd("edit ++enc=utf-8 " .. vim.fn.fnameescape(_G.TEST_FILE))
    _G.write_raw("local x = 'é'\nlocal y = 2\n")
    return _G.run_edit({ old_string = "local x = 'é'", new_string = "local x = 'ü'" })
  ]])
  h.expect_contains("Edited", output)
  h.eq("local x = '\195\188'\nlocal y = 2\n", child.lua_get("_G.read_raw()"))
  h.eq("utf-8", child.lua_get("vim.bo[vim.fn.bufnr(_G.TEST_FILE)].fileencoding"))
end

T["Edit File"]["reloads a converted Latin-1 file as UTF-8"] = function()
  local output = child.lua([[
    vim.o.fileencodings = "ucs-bom,utf-8,latin1"
    _G.write_raw("local x = '" .. string.char(0xE9) .. "'\n")
    vim.cmd("edit " .. vim.fn.fnameescape(_G.TEST_FILE))
    _G.write_raw("local x = '\195\169'\nlocal y = 2\n")
    return _G.run_edit({ old_string = "local x = 'é'", new_string = "local x = 'ü'" })
  ]])
  h.expect_contains("Edited", output)
  h.eq("local x = '\195\188'\nlocal y = 2\n", child.lua_get("_G.read_raw()"))
  h.eq("utf-8", child.lua_get("vim.bo[vim.fn.bufnr(_G.TEST_FILE)].fileencoding"))
end

T["Edit File"]["reloads a UTF-8 buffer converted to Latin-1"] = function()
  local output = child.lua([[
    vim.o.fileencodings = "ucs-bom,utf-8,latin1"
    _G.write_raw("local x = 'é'\n")
    vim.cmd("edit " .. vim.fn.fnameescape(_G.TEST_FILE))
    _G.write_raw("local x = '\233'\nlocal y = 2\n")
    return _G.run_edit({ old_string = "local x = 'é'", new_string = "local x = 'ü'" })
  ]])
  h.expect_contains("Edited", output)
  h.eq("local x = '\252'\nlocal y = 2\n", child.lua_get("_G.read_raw()"))
  h.eq("latin1", child.lua_get("vim.bo[vim.fn.bufnr(_G.TEST_FILE)].fileencoding"))
end

T["Edit File"]["keeps a UTF-16LE encoding when reloading a BOM-less changed file"] = function()
  local output = child.lua([[
    vim.o.fileencodings = "ucs-bom,utf-8,latin1"
    _G.write_raw(
      "\108\000\111\000\099\000\097\000\108\000\032\000\120\000\032\000\061\000\032\000\049\000\010\000"
    )
    vim.cmd("edit ++enc=utf-16le " .. vim.fn.fnameescape(_G.TEST_FILE))
    _G.write_raw(
      "\108\000\111\000\099\000\097\000\108\000\032\000\120\000\032\000\061\000\032\000\049\000\010\000"
        .. "\108\000\111\000\099\000\097\000\108\000\032\000\121\000\032\000\061\000\032\000\050\000\010\000"
    )
    return _G.run_edit({ old_string = "local x = 1", new_string = "local x = 2" })
  ]])
  h.expect_contains("Edited", output)
  h.eq("local y = 2", child.lua_get("vim.api.nvim_buf_get_lines(vim.fn.bufnr(_G.TEST_FILE), 1, 2, false)[1]"))
  h.eq("utf-16le", child.lua_get("vim.bo[vim.fn.bufnr(_G.TEST_FILE)].fileencoding"))
end

T["Edit File"]["keeps a selected legacy encoding when reloading an ASCII-only change"] = function()
  local output = child.lua([[
    _G.write_raw("local x = 1\n")
    vim.cmd("edit ++enc=cp1252 " .. vim.fn.fnameescape(_G.TEST_FILE))
    _G.write_raw("local x = 1\nlocal y = 2\n")
    return _G.run_edit({ old_string = "local y = 2", new_string = "local y = 'é'" })
  ]])
  h.expect_contains("Edited", output)
  h.eq("local x = 1\nlocal y = '\233'\n", child.lua_get("_G.read_raw()"))
  h.eq("cp1252", child.lua_get("vim.bo[vim.fn.bufnr(_G.TEST_FILE)].fileencoding"))
end

T["Edit File"]["reloads a BOM-marked UTF-8 file explicitly when fileencodings is latin1"] = function()
  local output = child.lua([[
    vim.o.fileencodings = "latin1"
    _G.write_raw("\239\187\191local x = 1\n")
    vim.cmd("edit ++enc=utf-8 " .. vim.fn.fnameescape(_G.TEST_FILE))
    _G.write_raw("\239\187\191local x = 1\nlocal y = 2\n")
    return _G.run_edit({ old_string = "local y = 2", new_string = "local y = 'é'" })
  ]])
  h.expect_contains("Edited", output)
  h.eq("\239\187\191local x = 1\nlocal y = '\195\169'\n", child.lua_get("_G.read_raw()"))
  h.eq("utf-8", child.lua_get("vim.bo[vim.fn.bufnr(_G.TEST_FILE)].fileencoding"))
end

T["Edit File"]["does not force DOS format when a changed file has mixed line endings"] = function()
  local output = child.lua([[
    vim.o.fileformats = "unix"
    _G.write_raw("local x = 1\r\nlocal y = 2\r\n")
    vim.cmd("edit ++ff=dos " .. vim.fn.fnameescape(_G.TEST_FILE))
    _G.write_raw("local x = 1\r\nlocal y = 2\nlocal z = 3\n")
    return _G.run_edit({ old_string = "local z = 3", new_string = "local z = 30" })
  ]])
  h.expect_contains("Edited", output)
  h.eq("local x = 1\r\nlocal y = 2\nlocal z = 30\n", child.lua_get("_G.read_raw()"))
  h.eq("unix", child.lua_get("vim.bo[vim.fn.bufnr(_G.TEST_FILE)].fileformat"))
end

T["Edit File"]["falls back from UTF-16LE when the changed bytes are invalid for it"] = function()
  local output = child.lua([[
    vim.o.fileencodings = "ucs-bom,utf-8,latin1"
    local function encode_ascii(text)
      local bytes = {}
      for index = 1, #text do
        bytes[#bytes + 1] = text:sub(index, index) .. "\0"
      end
      return table.concat(bytes)
    end
    _G.write_raw(encode_ascii("local x = 1\n"))
    vim.cmd("edit ++enc=utf-16le " .. vim.fn.fnameescape(_G.TEST_FILE))
    _G.write_raw("local x = 'é'\n")
    return _G.run_edit({ old_string = "local x = 'é'", new_string = "local x = 'ü'" })
  ]])
  h.expect_contains("Edited", output)
  h.eq("local x = '\195\188'\n", child.lua_get("_G.read_raw()"))
  h.eq("utf-8", child.lua_get("vim.bo[vim.fn.bufnr(_G.TEST_FILE)].fileencoding"))
end

T["Edit File"]["keeps a selected DOS file format when reloading a CRLF changed file"] = function()
  local output = child.lua([[
    vim.o.fileformats = "unix"
    _G.write_raw("local x = 1\r\nlocal y = 2\r\n")
    vim.cmd("edit ++ff=dos " .. vim.fn.fnameescape(_G.TEST_FILE))
    _G.write_raw("local x = 1\r\nlocal y = 2\r\nlocal z = 3\r\n")
    _G.reloads = 0
    vim.api.nvim_create_autocmd("BufReadPost", {
      callback = function()
        _G.reloads = _G.reloads + 1
      end,
    })
    return _G.run_edit({ old_string = "local y = 2\nlocal z = 3", new_string = "local y = 20\nlocal z = 30" })
  ]])
  h.expect_contains("Edited", output)
  h.eq(1, child.lua_get("_G.reloads"))
  h.eq("local x = 1\r\nlocal y = 20\r\nlocal z = 30\r\n", child.lua_get("_G.read_raw()"))
  h.eq("dos", child.lua_get("vim.bo[vim.fn.bufnr(_G.TEST_FILE)].fileformat"))
end

T["Edit File"]["keeps a UCS-2LE encoding when reloading a BOM-less changed file"] = function()
  local output = child.lua([[
    vim.o.fileencodings = "ucs-bom,utf-8,latin1"
    local function encode_ascii(text)
      local bytes = {}
      for index = 1, #text do
        bytes[#bytes + 1] = text:sub(index, index) .. "\0"
      end
      return table.concat(bytes)
    end
    _G.write_raw(encode_ascii("local x = 1\n"))
    vim.cmd("edit ++enc=ucs-2le " .. vim.fn.fnameescape(_G.TEST_FILE))
    _G.write_raw(encode_ascii("local x = 1\nlocal y = 2\n"))
    return _G.run_edit({ old_string = "local x = 1", new_string = "local x = 2" })
  ]])
  h.expect_contains("Edited", output)
  h.eq("local y = 2", child.lua_get("vim.api.nvim_buf_get_lines(vim.fn.bufnr(_G.TEST_FILE), 1, 2, false)[1]"))
  h.eq("ucs-2le", child.lua_get("vim.bo[vim.fn.bufnr(_G.TEST_FILE)].fileencoding"))
end

T["Edit File"]["keeps a UCS-4LE encoding when reloading a BOM-less changed file"] = function()
  local output = child.lua([[
    vim.o.fileencodings = "ucs-bom,utf-8,latin1"
    local function encode_ascii(text)
      local bytes = {}
      for index = 1, #text do
        bytes[#bytes + 1] = text:sub(index, index) .. "\0\0\0"
      end
      return table.concat(bytes)
    end
    _G.write_raw(encode_ascii("local x = 1\n"))
    vim.cmd("edit ++enc=ucs-4le " .. vim.fn.fnameescape(_G.TEST_FILE))
    _G.write_raw(encode_ascii("local x = 1\nlocal y = 2\n"))
    return _G.run_edit({ old_string = "local x = 1", new_string = "local x = 2" })
  ]])
  h.expect_contains("Edited", output)
  h.eq("local y = 2", child.lua_get("vim.api.nvim_buf_get_lines(vim.fn.bufnr(_G.TEST_FILE), 1, 2, false)[1]"))
  h.eq("ucs-4le", child.lua_get("vim.bo[vim.fn.bufnr(_G.TEST_FILE)].fileencoding"))
end

T["Edit File"]["reloads a cp1252 buffer converted to BOM-marked UTF-8"] = function()
  local output = child.lua([[
    vim.o.fileencodings = "ucs-bom,utf-8,latin1"
    _G.write_raw("local x = '" .. string.char(0x80) .. "'\n")
    vim.cmd("edit ++enc=cp1252 " .. vim.fn.fnameescape(_G.TEST_FILE))
    _G.write_raw("\239\187\191local x = '\195\169'\n")
    return _G.run_edit({ old_string = "local x = 'é'", new_string = "local x = 'ü'" })
  ]])
  h.expect_contains("Edited", output)
  h.eq("\239\187\191local x = '\195\188'\n", child.lua_get("_G.read_raw()"))
  h.eq("utf-8", child.lua_get("vim.bo[vim.fn.bufnr(_G.TEST_FILE)].fileencoding"))
end

T["Edit File"]["keeps a selected cp1252 buffer decoded after a rejected edit"] = function()
  local output = child.lua([[
    vim.o.fileencodings = "ucs-bom,utf-8,latin1"
    _G.write_raw("local x = '" .. string.char(0x80) .. "'\n")
    vim.cmd("edit ++enc=cp1252 " .. vim.fn.fnameescape(_G.TEST_FILE))
    _G.write_raw("local x = '" .. string.char(0x80) .. "'\nlocal y = 2\n")
    return _G.run_edit({ old_string = "missing", new_string = "other" })
  ]])
  h.expect_contains("old_string", output)
  h.eq("local x = '€'", child.lua_get("vim.api.nvim_buf_get_lines(vim.fn.bufnr(_G.TEST_FILE), 0, 1, false)[1]"))
end

T["Edit File"]["reloads a buffer when a UTF-16BE file on disk becomes UTF-16LE"] = function()
  child.lua([[
    _G.write_raw(
      "\254\255\000\108\000\111\000\099\000\097\000\108\000\032\000\120\000\032\000\061\000\032\000\049\000\010"
    )
    vim.cmd("edit " .. _G.TEST_FILE)
    _G.write_raw(
      "\255\254\108\000\111\000\099\000\097\000\108\000\032\000\120\000\032\000\061\000\032\000\049\000\010\000"
    )
    _G.reloads = 0
    vim.api.nvim_create_autocmd("BufReadPost", {
      callback = function()
        _G.reloads = _G.reloads + 1
      end,
    })
    _G.run_edit({ old_string = "local x = 1", new_string = "local x = 2" })
  ]])
  h.eq(1, child.lua_get("_G.reloads"))
  h.eq("fffe6c006f00630061006c002000780020003d00200032000a00", child.lua_get("_G.read_hex()"))
end

T["Edit File"]["reloads a buffer when the file on disk changed from CRLF to LF"] = function()
  child.lua([[
    _G.write_raw("local x = 1\r\n")
    vim.cmd("edit " .. _G.TEST_FILE)
    _G.write_raw("local x = 1\n")
    _G.reloads = 0
    vim.api.nvim_create_autocmd("BufReadPost", {
      callback = function()
        _G.reloads = _G.reloads + 1
      end,
    })
    _G.run_edit({ old_string = "local x = 1", new_string = "local x = 2" })
  ]])
  h.eq(1, child.lua_get("_G.reloads"))
  h.eq("local x = 2\n", child.lua_get("_G.read_raw()"))
end

T["Edit File"]["reloads a buffer whose file gained a line"] = function()
  child.lua([[
    _G.write_raw("local x = 1\n")
    vim.cmd("edit " .. _G.TEST_FILE)
    _G.write_raw("local x = 1\nlocal y = 2\n")
    _G.reloads = 0
    vim.api.nvim_create_autocmd("BufReadPost", {
      callback = function()
        _G.reloads = _G.reloads + 1
      end,
    })
    _G.run_edit({ old_string = "local y = 2", new_string = "local y = 3" })
  ]])
  h.eq(1, child.lua_get("_G.reloads"))
  h.eq("local x = 1\nlocal y = 3\n", child.lua_get("_G.read_raw()"))
end

T["Edit File"]["keeps CRLF line endings when the model sends LF"] = function()
  child.lua([[
    _G.write_raw("local function greet()\r\n  return 'Hello, '\r\nend\r\n")
    _G.run_edit({ old_string = "  return 'Hello, '\nend", new_string = "  return 'Hi, '\nend" })
  ]])
  h.eq("local function greet()\r\n  return 'Hi, '\r\nend\r\n", child.lua_get("_G.read_raw()"))
end

T["Edit File"]["keeps a selected Mac file format when reloading a CR-only changed file"] = function()
  local output = child.lua([[
    vim.o.fileformats = "unix,dos"
    _G.write_raw("local x = 1\rlocal y = 2\r")
    vim.cmd("edit ++ff=mac " .. vim.fn.fnameescape(_G.TEST_FILE))
    _G.write_raw("local x = 1\rlocal y = 2\rlocal z = 3\r")
    _G.reloads = 0
    vim.api.nvim_create_autocmd("BufReadPost", {
      callback = function()
        _G.reloads = _G.reloads + 1
      end,
    })
    return _G.run_edit({ old_string = "local y = 2\nlocal z = 3", new_string = "local y = 20\nlocal z = 30" })
  ]])
  h.expect_contains("Edited", output)
  h.eq(1, child.lua_get("_G.reloads"))
  h.eq("local x = 1\rlocal y = 20\rlocal z = 30\r", child.lua_get("_G.read_raw()"))
  h.eq("mac", child.lua_get("vim.bo[vim.fn.bufnr(_G.TEST_FILE)].fileformat"))
end

T["Edit File"]["DOES NOT change line endings OUTSIDE the edit in a mixed file"] = function()
  child.lua([[
    _G.write_raw("local a = 1\r\nlocal b = 2\nlocal c = 3\r\n")
    _G.run_edit({ old_string = "local b = 2", new_string = "local b = 20" })
  ]])
  h.eq("local a = 1\r\nlocal b = 20\nlocal c = 3\r\n", child.lua_get("_G.read_raw()"))
end

T["Edit File"]["edits a file already loaded in a buffer"] = function()
  child.lua([[
    _G.write_raw("local x = 1\nlocal y = 2\n")
    vim.cmd("edit " .. _G.TEST_FILE)
    _G.run_edit({ old_string = "local x = 1", new_string = "local x = 10" })
  ]])
  h.eq({ "local x = 10", "local y = 2" }, child.lua_get("vim.api.nvim_buf_get_lines(0, 0, -1, false)"))
  h.eq("local x = 10\nlocal y = 2\n", child.lua_get("_G.read_raw()"))
end

T["Edit File"]["reports a failed match back to the LLM"] = function()
  local output = child.lua([[
    _G.write_raw("local x = 1\n")
    return _G.run_edit({ old_string = "local y = 1", new_string = "local y = 2" })
  ]])
  h.expect_contains("`old_string` was not found", output)
  h.eq("local x = 1\n", child.lua_get("_G.read_raw()"))
end

T["Edit File"]["DOES NOT overwrite a FILE that changed during review"] = function()
  local output = child.lua([[
    local diff = require("codecompanion.interactions.chat.tools.builtin.helpers.diff")
    diff.review = function(opts) _G.pending_review = opts end

    _G.write_raw("local x = 1\n")
    _G.run_edit({ old_string = "local x = 1", new_string = "local x = 2" })
    _G.write_raw("local x = 99\n")
    _G.pending_review.apply()
    vim.wait(10)
    return chat.messages[#chat.messages].content
  ]])
  h.expect_contains("the file changed after the edit was proposed", output)
  h.eq("local x = 99\n", child.lua_get("_G.read_raw()"))
end

T["Edit File"]["DOES NOT overwrite a BUFFER that changed during review"] = function()
  local output = child.lua([[
    local diff = require("codecompanion.interactions.chat.tools.builtin.helpers.diff")
    diff.review = function(opts) _G.pending_review = opts end

    _G.write_raw("local x = 1\n")
    vim.cmd("edit " .. _G.TEST_FILE)
    _G.run_edit({ old_string = "local x = 1", new_string = "local x = 2" })
    vim.api.nvim_buf_set_lines(vim.fn.bufnr(_G.TEST_FILE), 0, -1, false, { "local x = 99" })
    _G.pending_review.apply()
    vim.wait(10)
    return chat.messages[#chat.messages].content
  ]])
  h.expect_contains("the buffer changed after the edit was proposed", output)
  h.eq({ "local x = 99" }, child.lua_get("vim.api.nvim_buf_get_lines(vim.fn.bufnr(_G.TEST_FILE), 0, -1, false)"))
end

T["Edit File"]["DOES NOT reload an open buffer whose file grew OVER the size limit"] = function()
  local output = child.lua([[
    _G.write_raw("local x = 1\n")
    vim.cmd("edit " .. _G.TEST_FILE)
    _G.write_raw(string.rep("x", 2 * 1024 * 1024) .. "\nlocal x = 1\n")
    return _G.run_edit({ old_string = "local x = 1", new_string = "local x = 2" })
  ]])
  h.expect_contains("larger than the 2 MB limit", output)
  h.eq({ "local x = 1" }, child.lua_get("vim.api.nvim_buf_get_lines(vim.fn.bufnr(_G.TEST_FILE), 0, -1, false)"))
end

T["Edit File"]["edits an unsaved named buffer whose file does not exist on disk"] = function()
  local output = child.lua([[
    vim.cmd("edit " .. _G.TEST_FILE)
    local bufnr = vim.fn.bufnr(_G.TEST_FILE)
    vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { "local x = 1" })
    return _G.run_edit({ old_string = "local x = 1", new_string = "local x = 2" })
  ]])
  h.expect_contains("Edited", output)
  h.eq("local x = 2\n", child.lua_get("_G.read_raw()"))
end

T["Edit File"]["DOES NOT edit a file OVER the size limit"] = function()
  local output = child.lua([[
    _G.write_raw(string.rep("x", 2 * 1024 * 1024) .. "\nlocal x = 1\n")
    return _G.run_edit({ old_string = "local x = 1", new_string = "local x = 2" })
  ]])
  h.expect_contains("larger than the 2 MB limit", output)
end

T["Edit File"]["reports a buffer that is not modifiable back to the LLM"] = function()
  local output = child.lua([[
    _G.write_raw("local x = 1\n")
    vim.cmd("edit " .. _G.TEST_FILE)
    vim.bo[vim.fn.bufnr(_G.TEST_FILE)].modifiable = false
    return _G.run_edit({ old_string = "local x = 1", new_string = "local x = 2" })
  ]])
  h.expect_contains("the buffer could not be changed", output)
  h.eq("local x = 1\n", child.lua_get("_G.read_raw()"))
end

T["Edit File"]["restores a buffer that could not be saved"] = function()
  local output = child.lua([[
    _G.write_raw("local x = 1\n")
    vim.uv.fs_chmod(_G.TEST_FILE, tonumber("444", 8))
    vim.cmd("edit " .. _G.TEST_FILE)
    return _G.run_edit({ old_string = "local x = 1", new_string = "local x = 2" })
  ]])
  h.expect_contains("the buffer could not be saved", output)
  h.eq({ "local x = 1" }, child.lua_get("vim.api.nvim_buf_get_lines(vim.fn.bufnr(_G.TEST_FILE), 0, -1, false)"))
  h.eq(false, child.lua_get("vim.bo[vim.fn.bufnr(_G.TEST_FILE)].modified"))
end

T["Edit File"]["fires FileEdited with the first changed line"] = function()
  child.lua([[
    _G.write_raw("before\ntarget\nafter\n")
    _G.file_edits = {}
    vim.api.nvim_create_autocmd("User", {
      pattern = "CodeCompanionFileEdited",
      callback = function(args)
        table.insert(_G.file_edits, args.data)
      end,
    })
    _G.run_edit({ old_string = "target", new_string = "replacement" })
  ]])
  local edits = child.lua_get("_G.file_edits")
  h.eq(1, #edits)
  h.eq("edit_file", edits[1].tool)
  h.eq(2, edits[1].line)
end

return T
