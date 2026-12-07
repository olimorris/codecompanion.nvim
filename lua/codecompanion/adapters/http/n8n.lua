local log = require("codecompanion.utils.log")
local tags = require("codecompanion.interactions.shared.tags")

---Get the messages the agent hasn't seen, as n8n keeps the conversation itself
---@param self CodeCompanion.HTTPAdapter
---@param messages table
---@return { unsent: table[], conversation_id?: string }
local function get_unsent_messages(self, messages)
  local unsent = {}
  for i = #messages, 1, -1 do
    local message = messages[i]
    if message.role == self.roles.llm then
      return { unsent = unsent, conversation_id = message._meta and message._meta.conversation_id }
    end
    if message.role == self.roles.user then
      table.insert(unsent, 1, message)
    end
  end
  return { unsent = unsent }
end

---@param messages table[]
---@return string
local function build_input(messages)
  local contents = {}
  for _, message in ipairs(messages) do
    local is_image = message._meta and message._meta.tag == tags.IMAGE
    if is_image then
      log:warn("The n8n adapter does not support images")
    elseif message.content ~= "" then
      table.insert(contents, message.content)
    end
  end
  return table.concat(contents, "\n\n")
end

---Get the values the agent chose for a tool, without the tool's node config that n8n sends alongside them
---@param arguments string
---@return string|nil
local function get_input_values(arguments)
  local ok, decoded = pcall(vim.json.decode, arguments)
  if not ok or type(decoded) ~= "table" or type(decoded.input) ~= "table" then
    return nil
  end

  local keys = vim.tbl_keys(decoded.input)
  table.sort(keys)
  return table.concat(
    vim.tbl_map(function(key)
      local value = decoded.input[key]
      return type(value) == "table" and vim.json.encode(value) or tostring(value)
    end, keys),
    ", "
  )
end

---@param approval_request table
---@return CodeCompanion.HTTPAdapter.RemoteApproval
local function format_approval(approval_request)
  return {
    id = approval_request.id,
    name = approval_request.display_name or approval_request.name,
    arguments = approval_request.arguments,
    detail = get_input_values(approval_request.arguments),
    can_approve_for_session = approval_request.supports_session_approval == true,
    url = approval_request.url,
  }
end

---@class CodeCompanion.HTTPAdapter.N8n: CodeCompanion.HTTPAdapter
return {
  name = "n8n",
  formatted_name = "n8n",
  roles = {
    llm = "assistant",
    user = "user",
  },
  opts = {
    stream = false,
    tools = false,
    vision = false,
  },
  features = {
    text = true,
    tokens = false,
  },
  url = "${url}",
  env = {
    url = "N8N_AGENT_URL",
    api_key = "N8N_AGENT_API_KEY",
  },
  headers = {
    ["Content-Type"] = "application/json",
  },
  handlers = {
    lifecycle = {
      ---@param self CodeCompanion.HTTPAdapter
      ---@return boolean
      setup = function(self)
        -- The header's name is whatever the user chose in their n8n Header Auth credential
        if self.opts.api_key_header then
          self.headers[self.opts.api_key_header] = "${api_key}"
        end
        return true
      end,
    },

    request = {
      ---@param self CodeCompanion.HTTPAdapter
      ---@param args { messages: table }
      ---@return table
      build_messages = function(self, args)
        local found = get_unsent_messages(self, args.messages)

        local last = found.unsent[#found.unsent]
        local decision = last and last._meta and last._meta.approval
        if decision then
          -- Read after the body is built, so the decision goes to the approval's own URL
          self.url = decision.url
          return { approved = decision.approved, scope = decision.scope, reason = decision.reason }
        end

        return { input = build_input(found.unsent), conversation = found.conversation_id }
      end,
    },

    response = {
      ---@param self CodeCompanion.HTTPAdapter
      ---@param args { data: { body: string } }
      ---@return table|nil
      parse_chat = function(self, args)
        local ok, json = pcall(vim.json.decode, args.data.body, { luanil = { object = true } })
        if not ok then
          return log:error("[n8n] Could not parse the agent's reply: %s", args.data.body)
        end
        if not json.output then
          return nil
        end

        local texts = {}
        local approvals = {}
        for _, item in ipairs(json.output) do
          if item.type == "message" then
            for _, content in ipairs(item.content or {}) do
              if content.type == "output_text" and content.text ~= "" then
                table.insert(texts, content.text)
              end
            end
          elseif item.type == "approval_request" then
            table.insert(approvals, format_approval(item))
          end
        end

        return {
          status = "success",
          output = {
            role = self.roles.llm,
            content = #texts > 0 and table.concat(texts, "\n\n") or nil,
            approvals = #approvals > 0 and approvals or nil,
            meta = { conversation_id = json.conversation and json.conversation.id },
          },
        }
      end,
    },
  },
  schema = {
    model = {
      order = 1,
      mapping = "parameters",
      type = "enum",
      desc = "n8n agents use the model set in n8n",
      default = "n8n-agent",
      choices = {
        ["n8n-agent"] = { formatted_name = "n8n Agent" },
      },
    },
  },
}
