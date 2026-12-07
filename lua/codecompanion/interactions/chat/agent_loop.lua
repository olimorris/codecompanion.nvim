local M = {}

---The steps taken after an LLM's response is in the chat buffer
---@param chat CodeCompanion.Chat
---@param opts? { tool_calls?: table, error?: string, approvals?: CodeCompanion.HTTPAdapter.RemoteApproval[], is_stopped?: boolean }
---@return nil
function M.after_response(chat, opts)
  opts = opts or {}

  if opts.tool_calls then
    return chat.tools:execute(chat, opts.tool_calls)
  end

  local remote_approval = require("codecompanion.interactions.chat.helpers.remote_approval")
  if
    remote_approval.handle_response(chat, {
      approvals = opts.approvals or {},
      error = opts.error,
      is_stopped = opts.is_stopped,
    })
  then
    return
  end

  chat:checkpoint()

  if chat._btw then
    return chat:submit({ auto_submit = true })
  end

  if require("codecompanion.interactions.chat.context_management").apply(chat) then
    return
  end

  chat:finish({ error = opts.error })
end

---Send the tools' output back to the LLM
---@param tools CodeCompanion.Tools
---@return nil
function M.after_tools(tools)
  vim.schedule(function()
    tools.chat:submit({
      auto_submit = true,
      callback = function()
        tools:reset({ auto_submit = true })
      end,
    })
  end)
end

return M
