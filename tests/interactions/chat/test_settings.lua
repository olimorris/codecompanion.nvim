local h = require("tests.helpers")

local new_set = MiniTest.new_set
local T = new_set()

local child = MiniTest.new_child_neovim()
T = new_set({
  hooks = {
    pre_case = function()
      h.child_start(child)
      child.lua([[
        _G.h = require('tests.helpers')
        _G.chat, _ = h.setup_chat_buffer({
          display = {
            chat = {
              show_settings = true,
            },
          },
        })
        ]])
    end,
    post_case = function()
      child.lua([[h.teardown_chat_buffer()]])
    end,
    post_once = child.stop,
  },
})

T["Settings"] = new_set()

T["Settings"]["opens the chat with list and map settings and reads them back"] = function()
  local settings = child.lua([[
    h.teardown_chat_buffer()
    _G.chat, _ = h.setup_chat_buffer({
      display = { chat = { show_settings = true } },
      adapters = {
        http = {
          test_adapter = {
            schema = {
              stop_sequences = { type = "list", subtype = { type = "string" }, default = { "END", "STOP" } },
              provider = { type = "map", default = { order = { "anthropic" } } },
            },
          },
        },
      },
    })
    local parser = require("codecompanion.interactions.chat.parser")
    return parser.settings(_G.chat.bufnr, _G.chat.parsers.yaml, _G.chat.adapter)
  ]])

  h.eq({ "END", "STOP" }, settings.stop_sequences)
  h.eq({ order = { "anthropic" } }, settings.provider)
end

T["Settings"]["Are rendered correctly"] = function()
  -- TODO: Workout why this is failing on nightly in GitHub
  -- h.expect_screenshot(child.get_screenshot())
  return
end

return T
