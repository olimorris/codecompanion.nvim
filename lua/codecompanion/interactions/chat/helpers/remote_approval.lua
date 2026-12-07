local approvals = require("codecompanion.interactions.chat.tools.approvals")
local config = require("codecompanion.config")
local labels = require("codecompanion.interactions.chat.tools.labels")
local log = require("codecompanion.utils.log")
local tool_calls = require("codecompanion.interactions.chat.ui.tool_calls")
local ui_utils = require("codecompanion.utils.ui")

local fmt = string.format

---@class CodeCompanion.HTTPAdapter.RemoteApproval
---@field id string
---@field name string
---@field arguments? string
---@field detail? string What the summary line shows, when it differs from the arguments
---@field can_approve_for_session boolean
---@field url string

local M = {}

---@type table<number, CodeCompanion.HTTPAdapter.RemoteApproval[]>
local queues = {}

---The summary line of each approved action the agent is still carrying out, by chat buffer
---@type table<number, { line_number: number, icon_id?: number, summary: string }>
local summary_lines = {}

---@param approval CodeCompanion.HTTPAdapter.RemoteApproval
---@return { text: string, is_truncated: boolean, detail?: string }
local function format_summary(approval)
  local detail = approval.detail or approval.arguments
  local summary = tool_calls.format_summary({ kind = approval.name, detail = detail })
  return { text = summary.text, is_truncated = summary.is_truncated, detail = detail }
end

---@param chat CodeCompanion.Chat
---@param opts { approval: CodeCompanion.HTTPAdapter.RemoteApproval }
---@return nil
local function write_summary_line(chat, opts)
  local summary = format_summary(opts.approval).text
  local written = tool_calls.write(chat, { call_id = opts.approval.id, status = "in_progress", summary = summary })
  if written.line_number then
    summary_lines[chat.bufnr] = { line_number = written.line_number, icon_id = written.icon_id, summary = summary }
  end
end

---@param chat CodeCompanion.Chat
---@param opts { status: "completed"|"failed" }
---@return nil
local function update_summary_line(chat, opts)
  local summary_line = summary_lines[chat.bufnr]
  summary_lines[chat.bufnr] = nil
  if summary_line then
    tool_calls.update(chat, {
      line_number = summary_line.line_number,
      icon_id = summary_line.icon_id,
      summary = summary_line.summary,
      status = opts.status,
    })
  end
end

---Send the user's decision to the agent, which carries on its run
---@param chat CodeCompanion.Chat
---@param opts { approval: CodeCompanion.HTTPAdapter.RemoteApproval, approved: boolean, scope?: "once"|"session", reason?: string }
---@return nil
local function send_decision(chat, opts)
  local approval = opts.approval
  local content = opts.approved and fmt("Approved `%s`", approval.name) or fmt("Rejected `%s`", approval.name)
  if opts.reason and opts.reason ~= "" then
    content = fmt("%s: %s", content, opts.reason)
  end
  if opts.approved then
    write_summary_line(chat, { approval = approval })
  end

  chat:add_message({ role = config.constants.USER_ROLE, content = content }, {
    visible = false,
    _meta = {
      approval = { url = approval.url, approved = opts.approved, scope = opts.scope, reason = opts.reason },
    },
  })
  chat:submit({ auto_submit = true })
end

---@param chat CodeCompanion.Chat
---@param opts { approval: CodeCompanion.HTTPAdapter.RemoteApproval }
---@return CodeCompanion.Chat.ApprovalChoice[]
local function build_choices(chat, opts)
  local approval = opts.approval
  local choices = {}

  if approval.can_approve_for_session then
    table.insert(
      choices,
      labels.build_choice("always_accept", function()
        send_decision(chat, { approval = approval, approved = true, scope = "session" })
      end)
    )
  end

  return vim.list_extend(choices, {
    labels.build_choice("accept", function()
      send_decision(chat, { approval = approval, approved = true, scope = "once" })
    end),
    labels.build_choice("reject", function()
      ui_utils.input({ prompt = fmt("Reason for rejecting `%s`: ", approval.name) }, function(reason)
        send_decision(chat, { approval = approval, approved = false, reason = reason })
      end)
    end),
    labels.build_choice("cancel", function()
      -- The agent's run stays paused, and the next message the user sends cancels the action
      queues[chat.bufnr] = nil
      chat:dispatch("on_cancelled")
      chat:finish()
    end),
  })
end

---Ask the user to approve an action that an agent wants to run on its own server
---@param chat CodeCompanion.Chat
---@param opts { approval: CodeCompanion.HTTPAdapter.RemoteApproval }
---@return nil
local function ask(chat, opts)
  local approval = opts.approval
  chat.tool_calls.http[approval.id] = {
    call = { id = approval.id, ["function"] = { name = approval.name, arguments = approval.arguments } },
  }

  if approvals:get_mode(chat.bufnr) == "yolo" then
    log:debug("[remote_approval] Approved `%s` by the chat's approval mode", approval.name)
    return send_decision(chat, { approval = approval, approved = true, scope = "once" })
  end

  local summary = format_summary(approval)

  require("codecompanion.interactions.chat.helpers.approval_prompt").request(chat, {
    call_id = approval.id,
    id = approval.id,
    name = approval.name,
    prompt = tool_calls.format_approval({
      summary = summary.text,
      full_detail = summary.is_truncated and summary.detail or nil,
    }),
    choices = build_choices(chat, { approval = approval }),
  })
end

---Finish the action the agent ran, then ask about the next approval request from its reply
---@param chat CodeCompanion.Chat
---@param opts { approvals: CodeCompanion.HTTPAdapter.RemoteApproval[], error?: string, is_stopped?: boolean }
---@return boolean is_asking
function M.handle_response(chat, opts)
  local has_failed = opts.error ~= nil or opts.is_stopped == true
  update_summary_line(chat, { status = has_failed and "failed" or "completed" })

  if opts.is_stopped then
    queues[chat.bufnr] = nil
    return false
  end

  local queue = queues[chat.bufnr] or {}
  -- A decision's reply can list the requests that are still waiting, which are already queued
  for _, approval in ipairs(opts.approvals) do
    local is_queued = vim.iter(queue):any(function(queued)
      return queued.id == approval.id
    end)
    if not is_queued then
      table.insert(queue, approval)
    end
  end

  local approval = table.remove(queue, 1)
  queues[chat.bufnr] = #queue > 0 and queue or nil
  if not approval then
    return false
  end

  ask(chat, { approval = approval })
  return true
end

return M
