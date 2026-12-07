local h = require("tests.helpers")
local adapter

local new_set = MiniTest.new_set
T = new_set()

---@param path string
---@return { body: string, status: number }
local function read_stub(path)
  return { body = table.concat(vim.fn.readfile(path), "\n"), status = 200 }
end

T["n8n adapter"] = new_set({
  hooks = {
    pre_case = function()
      adapter = require("codecompanion.adapters").resolve("n8n")
    end,
  },
})

T["n8n adapter"]["sends the user's messages as one input, WITHOUT the system prompt"] = function()
  local messages = {
    { role = "system", content = "You are a coding assistant" },
    { role = "user", content = "Sharing my buffer", _meta = { tag = "buffer" } },
    { role = "user", content = "What is the weather in Madrid?" },
  }

  h.eq(
    { input = "Sharing my buffer\n\nWhat is the weather in Madrid?" },
    adapter.handlers.request.build_messages(adapter, { messages = messages })
  )
end

T["n8n adapter"]["sends ONLY the messages since the last reply, in the same conversation"] = function()
  local messages = {
    { role = "system", content = "You are a coding assistant" },
    { role = "user", content = "What is the weather in Madrid?" },
    { role = "assistant", content = "Clear and 5°C", _meta = { conversation_id = "conversation-1" } },
    { role = "user", content = "And in London?" },
  }

  h.eq(
    { input = "And in London?", conversation = "conversation-1" },
    adapter.handlers.request.build_messages(adapter, { messages = messages })
  )
end

T["n8n adapter"]["sends an approval decision to the approval's URL"] = function()
  local url = "https://example.app.n8n.cloud/agent-webhook/agent-id/approvals/conversation-1/run-1/call-1"
  local messages = {
    { role = "user", content = "Email me the forecast" },
    { role = "assistant", content = "Approve the email?", _meta = { conversation_id = "conversation-1" } },
    {
      role = "user",
      content = "Rejected `Send email`: wrong address",
      _meta = { approval = { url = url, approved = false, reason = "wrong address" } },
    },
  }

  h.eq(
    { approved = false, reason = "wrong address" },
    adapter.handlers.request.build_messages(adapter, { messages = messages })
  )
  h.eq(url, adapter.url)
end

T["n8n adapter"]["sends the API key in the header named by the credential"] = function()
  local adapter_utils = require("codecompanion.adapters.utils")
  adapter.opts.api_key_header = "X-Agent-Key"
  adapter.env.api_key = "my-secret"

  adapter.handlers.lifecycle.setup(adapter)
  adapter_utils.get_env_vars(adapter)

  h.eq("my-secret", adapter_utils.set_env_vars(adapter, adapter.headers)["X-Agent-Key"])
end

T["n8n adapter"]["can output for the chat buffer"] = function()
  local result = adapter.handlers.response.parse_chat(adapter, {
    data = read_stub("tests/adapters/http/stubs/n8n_no_streaming.txt"),
  })

  h.eq(
    "Madrid is clear and 5°C today, feeling like 3°C. Wear a warm coat; you probably won’t need an umbrella.",
    result.output.content
  )
  h.eq("fec31c9c-aac0-4da4-9bd5-aff9183c6a5f", result.output.meta.conversation_id)
  h.eq(nil, result.output.approvals)
end

T["n8n adapter"]["can output approval requests, showing ONLY the tool's input"] = function()
  local result = adapter.handlers.response.parse_chat(adapter, {
    data = read_stub("tests/adapters/http/stubs/n8n_approval_no_streaming.txt"),
  })
  local approval = result.output.approvals[1]

  h.eq(nil, result.output.content)
  h.eq("getWeather", approval.name)
  h.eq("paris", approval.detail)
  h.eq(true, approval.can_approve_for_session)
  h.eq(
    "https://example.app.n8n.cloud/agent-webhook/AGENT_ID/approvals/277e9fe5-56e7-4bd8-8eff-2749009df965/run_5623a28a-bb9d-407e-a2f9-ab746e1cee50/call_49d27fa7ee1b488296673ce6fbb03b0b",
    approval.url
  )
end

T["n8n adapter"]["shows a tool's nested input as JSON"] = function()
  local body = vim.json.encode({
    output = {
      {
        type = "approval_request",
        id = "call_1",
        name = "sendEmail",
        arguments = vim.json.encode({ input = { to = { "a@example.com" }, subject = "Forecast" } }),
        url = "https://example.app.n8n.cloud/approvals/call_1",
      },
    },
  })
  local result = adapter.handlers.response.parse_chat(adapter, { data = { body = body, status = 200 } })

  h.eq('Forecast, ["a@example.com"]', result.output.approvals[1].detail)
end

return T
