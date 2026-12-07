local h = require("tests.helpers")

local new_set = MiniTest.new_set

local child = MiniTest.new_child_neovim()
T = new_set({
  hooks = {
    pre_case = function()
      h.child_start(child)
      child.lua([[
        h = require("tests.helpers")
        chat = h.setup_chat_buffer()

        _G.prompt_opts = nil
        _G.submit_opts = nil
        require("codecompanion.interactions.chat.helpers.approval_prompt").request = function(_, opts)
          _G.prompt_opts = opts
        end
        chat.submit = function(_, opts)
          _G.submit_opts = opts
        end

        function request_approval(overrides)
          return require("codecompanion.interactions.chat.helpers.remote_approval").handle_response(chat, {
            approvals = { vim.tbl_extend("force", {
              id = "call_send_email",
              name = "Send email",
              arguments = '{"to":"user@example.com"}',
              can_approve_for_session = false,
              url = "https://example.app.n8n.cloud/approvals/call_send_email",
            }, overrides or {}) },
          })
        end

        function choose(label)
          for _, choice in ipairs(_G.prompt_opts.choices) do
            if choice.label == label then
              return choice.callback()
            end
          end
        end

        function get_labels()
          return vim.tbl_map(function(choice)
            return choice.label
          end, _G.prompt_opts.choices)
        end
      ]])
    end,
    post_case = function()
      child.lua([[h.teardown_chat_buffer()]])
    end,
    post_once = child.stop,
  },
})

T["Remote approval"] = new_set()

T["Remote approval"]["sends the decision to the agent once accepted"] = function()
  child.lua([[
    request_approval()
    choose("Accept")
  ]])

  h.eq({ auto_submit = true }, child.lua_get([[_G.submit_opts]]))
  h.eq(
    { url = "https://example.app.n8n.cloud/approvals/call_send_email", approved = true, scope = "once" },
    child.lua_get([[chat.messages[#chat.messages]._meta.approval]])
  )
end

T["Remote approval"]["sends the reason with a rejection"] = function()
  child.lua([[
    require("codecompanion.utils.ui").input = function(_, callback)
      callback("wrong address")
    end
    request_approval()
    choose("Reject")
  ]])

  h.eq(
    { url = "https://example.app.n8n.cloud/approvals/call_send_email", approved = false, reason = "wrong address" },
    child.lua_get([[chat.messages[#chat.messages]._meta.approval]])
  )
  h.eq("Rejected `Send email`: wrong address", child.lua_get([[chat.messages[#chat.messages].content]]))
end

T["Remote approval"]["offers Always accept when the agent CAN approve for the session"] = function()
  child.lua([[
    request_approval({ can_approve_for_session = true })
    choose("Always accept")
  ]])

  h.eq({ "Always accept", "Accept", "Reject", "Cancel" }, child.lua_get([[get_labels()]]))
  h.eq("session", child.lua_get([[chat.messages[#chat.messages]._meta.approval.scope]]))
end

T["Remote approval"]["DOES NOT offer Always accept when the agent CANNOT approve for the session"] = function()
  child.lua([[request_approval()]])

  h.eq({ "Accept", "Reject", "Cancel" }, child.lua_get([[get_labels()]]))
end

T["Remote approval"]["asks about each request in a reply in turn, once each"] = function()
  child.lua([[
    local remote_approval = require("codecompanion.interactions.chat.helpers.remote_approval")
    local first = { id = "call_1", name = "Send email", can_approve_for_session = false, url = "https://example.com/1" }
    local second = { id = "call_2", name = "Post to Slack", can_approve_for_session = false, url = "https://example.com/2" }

    remote_approval.handle_response(chat, { approvals = { first, second } })
    _G.asked = { _G.prompt_opts.name }
    choose("Accept")

    -- The decision's reply lists the request that's still waiting
    remote_approval.handle_response(chat, { approvals = { second } })
    table.insert(_G.asked, _G.prompt_opts.name)
    choose("Accept")

    _G.is_asking = remote_approval.handle_response(chat, { approvals = {} })
  ]])

  h.eq({ "Send email", "Post to Slack" }, child.lua_get([[_G.asked]]))
  h.eq(false, child.lua_get([[_G.is_asking]]))
end

T["Remote approval"]["marks the approved action COMPLETED when the agent replies"] = function()
  child.lua([[
    local tool_calls = require("codecompanion.interactions.chat.ui.tool_calls")
    tool_calls.update = function(_, opts)
      _G.label_status = opts.status
    end
    request_approval()
    choose("Accept")
    require("codecompanion.interactions.chat.helpers.remote_approval").handle_response(chat, { approvals = {} })
  ]])

  h.eq("completed", child.lua_get([[_G.label_status]]))
end

T["Remote approval"]["marks the approved action FAILED when the agent's reply is an error"] = function()
  child.lua([[
    local tool_calls = require("codecompanion.interactions.chat.ui.tool_calls")
    tool_calls.update = function(_, opts)
      _G.label_status = opts.status
    end
    request_approval()
    choose("Accept")
    require("codecompanion.interactions.chat.helpers.remote_approval").handle_response(chat, {
      approvals = {},
      error = "approval_not_found",
    })
  ]])

  h.eq("failed", child.lua_get([[_G.label_status]]))
end

T["Remote approval"]["DOES NOT ask about the next request once the user stops"] = function()
  child.lua([[
    local remote_approval = require("codecompanion.interactions.chat.helpers.remote_approval")
    local tool_calls = require("codecompanion.interactions.chat.ui.tool_calls")
    tool_calls.update = function(_, opts)
      _G.label_status = opts.status
    end
    local first = { id = "call_1", name = "Send email", can_approve_for_session = false, url = "https://example.com/1" }
    local second = { id = "call_2", name = "Post to Slack", can_approve_for_session = false, url = "https://example.com/2" }

    remote_approval.handle_response(chat, { approvals = { first, second } })
    choose("Accept")
    _G.prompt_opts = nil

    _G.is_asking = remote_approval.handle_response(chat, { approvals = {}, is_stopped = true })
    _G.is_asking_later = remote_approval.handle_response(chat, { approvals = {} })
  ]])

  h.eq(false, child.lua_get([[_G.is_asking]]))
  h.eq(false, child.lua_get([[_G.is_asking_later]]))
  h.eq(vim.NIL, child.lua_get([[_G.prompt_opts]]))
  h.eq("failed", child.lua_get([[_G.label_status]]))
end

T["Remote approval"]["approves without asking in yolo mode"] = function()
  child.lua([[
    require("codecompanion.interactions.chat.tools.approvals"):set_mode(chat.bufnr, { mode = "yolo" })
    request_approval()
  ]])

  h.eq(vim.NIL, child.lua_get([[_G.prompt_opts]]))
  h.eq(true, child.lua_get([[chat.messages[#chat.messages]._meta.approval.approved]]))
end

return T
