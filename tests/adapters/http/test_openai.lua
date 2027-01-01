local h = require("tests.helpers")
local tags = require("codecompanion.interactions.shared.tags")
local adapter

local new_set = MiniTest.new_set
T = new_set()

T["Responses"] = new_set({
  hooks = {
    pre_case = function()
      adapter = require("codecompanion.adapters").resolve("openai")
    end,
  },
})

T["Responses"]["can form reasoning output"] = function()
  local input = {
    {
      content = "Ruby ",
    },
    {
      content = "is a ",
    },
    {
      content = "dynamic, expressive programming language",
    },
    {
      id = "rs_123",
      encrypted_content = "somefakebase64encoding",
    },
  }

  local expected = {
    content = "Ruby is a dynamic, expressive programming language",
    id = "rs_123",
    encrypted_content = "somefakebase64encoding",
  }

  h.eq(expected, adapter.handlers.request.build_reasoning(adapter, { data = input }))
end

T["Responses"]["can output tool calls"] = function()
  local output = "The weather in London is 15 degrees"
  local tool_call = {
    ["function"] = {
      arguments = '{"location": "London", "units": "celsius"}',
      name = "weather",
    },
    id = "fc_0cf9af0f913994140068e27139a1948193bbf214a9664ec92c",
    call_id = "call_a9oyUMlFhnX8HvqzlfIx5Uek",
    type = "function",
  }

  h.eq({
    content = output,
    opts = {
      visible = false,
    },
    role = "tool",
    tools = {
      call_id = "call_a9oyUMlFhnX8HvqzlfIx5Uek",
      id = "fc_0cf9af0f913994140068e27139a1948193bbf214a9664ec92c",
      name = "weather",
    },
  }, adapter.handlers.tools.format_response(adapter, { tool_call = tool_call, output = output }))
end

T["Responses"]["build_messages"] = new_set()

T["Responses"]["build_messages"]["messages only"] = function()
  local messages = {
    {
      content = "You are a helpful assistant.",
      role = "system",
    },
    {
      content = "Who knows about Ruby",
      role = "system",
    },
    {
      content = "Explain Ruby in two words",
      role = "user",
    },
  }

  h.eq({
    instructions = messages[1].content .. "\n" .. messages[2].content,
    input = {
      {
        role = messages[3].role,
        content = messages[3].content,
      },
    },
  }, adapter.handlers.request.build_messages(adapter, { messages = messages }))
end

T["Responses"]["build_messages"]["images"] = function()
  local messages = {
    {
      _meta = { sent = true },
      content = "How are you?",
      role = "user",
    },
    {
      _meta = { sent = true },
      content = "I am fine, thanks. How can I help?",
      role = "assistant",
    },
    {
      content = "somefakebase64encoding",
      role = "user",
      opts = {
        visible = false,
      },
      context = {
        id = "<image>https://upload.wikimedia.org/wikipedia/commons/thumb/d/dd/Gfp-wisconsin-madison-the-nature-boardwalk.jpg/2560px-Gfp-wisconsin-madison-the-nature-boardwalk.jpg</image>",
        mimetype = "image/jpg",
      },
      _meta = {
        tag = tags.IMAGE,
      },
    },
    {
      content = "What is this an image of?",
      role = "user",
    },
  }

  local expected = {
    input = {
      {
        content = "How are you?",
        role = "user",
      },
      {
        content = "I am fine, thanks. How can I help?",
        role = "assistant",
      },
      {
        content = {
          {
            type = "input_image",
            image_url = "data:image/jpg;base64,somefakebase64encoding",
          },
          {
            type = "input_text",
            text = "What is this an image of?",
          },
        },
        role = "user",
      },
    },
  }

  h.eq(expected, adapter.handlers.request.build_messages(adapter, { messages = messages }))
end

T["Responses"]["build_messages"]["multiple consecutive images are not merged as text"] = function()
  local messages = {
    {
      content = "img1_base64",
      role = "user",
      opts = { visible = false },
      context = { mimetype = "image/png" },
      _meta = { tag = tags.IMAGE },
    },
    {
      content = "img2_base64",
      role = "user",
      opts = { visible = false },
      context = { mimetype = "image/png" },
      _meta = { tag = tags.IMAGE },
    },
    {
      content = "img3_base64",
      role = "user",
      opts = { visible = false },
      context = { mimetype = "image/png" },
      _meta = { tag = tags.IMAGE },
    },
    {
      content = "How many images do you see?",
      role = "user",
    },
  }

  local expected = {
    input = {
      {
        role = "user",
        content = {
          {
            type = "input_image",
            image_url = "data:image/png;base64,img1_base64",
          },
        },
      },
      {
        role = "user",
        content = {
          {
            type = "input_image",
            image_url = "data:image/png;base64,img2_base64",
          },
        },
      },
      {
        role = "user",
        content = {
          {
            type = "input_image",
            image_url = "data:image/png;base64,img3_base64",
          },
          {
            type = "input_text",
            text = "How many images do you see?",
          },
        },
      },
    },
  }

  h.eq(expected, adapter.handlers.request.build_messages(adapter, { messages = messages }))
end

T["Responses"]["build_messages"]["documents"] = function()
  local messages = {
    {
      content = "somefakebase64encoding",
      role = "user",
      opts = {
        visible = false,
      },
      context = {
        id = "<file>report.pdf</file>",
        mimetype = "application/pdf",
        path = "report.pdf",
      },
      _meta = {
        tag = tags.DOCUMENT,
        filetype = "pdf",
      },
    },
    {
      content = "What does this PDF say?",
      role = "user",
    },
  }

  local expected = {
    input = {
      {
        content = {
          {
            type = "input_file",
            filename = "report.pdf",
            file_data = "data:application/pdf;base64,somefakebase64encoding",
          },
          {
            type = "input_text",
            text = "What does this PDF say?",
          },
        },
        role = "user",
      },
    },
  }

  h.eq(expected, adapter.handlers.request.build_messages(adapter, { messages = messages }))
end

T["Responses"]["build_messages"]["only PDFs are converted into document blocks"] = function()
  local messages = {
    {
      content = "somefakebase64encoding",
      role = "user",
      opts = {
        visible = false,
      },
      context = {
        id = "<file>report.docx</file>",
        mimetype = "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
        path = "report.docx",
      },
      _meta = {
        tag = tags.DOCUMENT,
        filetype = "docx",
      },
    },
  }

  local result = adapter.handlers.request.build_messages(adapter, { messages = messages })

  h.eq("somefakebase64encoding", result.input[1].content)
end

T["Responses"]["build_messages"]["drops documents without dropping the other messages"] = function()
  adapter.opts.documents = false

  local messages = {
    {
      content = "Summarise this report",
      role = "user",
    },
    {
      content = "somefakebase64encoding",
      role = "user",
      context = {
        id = "<file>report.pdf</file>",
        mimetype = "application/pdf",
        path = "report.pdf",
      },
      _meta = {
        tag = tags.DOCUMENT,
        filetype = "pdf",
      },
    },
    {
      content = "Focus on the conclusion",
      role = "user",
    },
  }

  local expected = {
    input = {
      {
        content = "Summarise this report",
        role = "user",
      },
      {
        content = "Focus on the conclusion",
        role = "user",
      },
    },
  }

  h.eq(expected, adapter.handlers.request.build_messages(adapter, { messages = messages }))
end

T["Responses"]["build_messages"]["format tool calls"] = function()
  local messages = {
    {
      role = "assistant",
      tools = {
        calls = {
          {
            _index = 0,
            id = "fc_0cf9af0f913994140068e2713964448193a723d7191832a56f",
            call_id = "call_RJU6xfk0OzQF3Gg9cOFS5RY7",
            ["function"] = {
              name = "weather",
              arguments = '{"location": "London", "units": "celsius"}',
            },
          },
          {
            _index = 1,
            id = "fc_0cf9af0f913994140068e27139a1948193bbf214a9664ec92c",
            call_id = "call_a9oyUMlFhnX8HvqzlfIx5Uek",
            ["function"] = {
              name = "weather",
              arguments = '{"location": "Paris", "units": "celsius"}',
            },
          },
        },
      },
    },
  }

  local expected = {
    {
      type = "function_call",
      id = "fc_0cf9af0f913994140068e2713964448193a723d7191832a56f",
      call_id = "call_RJU6xfk0OzQF3Gg9cOFS5RY7",
      name = "weather",
      arguments = '{"location": "London", "units": "celsius"}',
    },
    {
      type = "function_call",
      id = "fc_0cf9af0f913994140068e27139a1948193bbf214a9664ec92c",
      call_id = "call_a9oyUMlFhnX8HvqzlfIx5Uek",
      name = "weather",
      arguments = '{"location": "Paris", "units": "celsius"}',
    },
  }

  h.eq({ input = expected }, adapter.handlers.request.build_messages(adapter, { messages = messages }))
end

T["Responses"]["build_messages"]["pairs a tool call recorded by another endpoint on its own id"] = function()
  local messages = {
    {
      role = "assistant",
      tools = {
        calls = {
          {
            _index = 0,
            id = "toolu_01QaKj2erSQMiJHXP5h7V6H9",
            type = "function",
            ["function"] = {
              name = "weather",
              arguments = '{"location": "London", "units": "celsius"}',
            },
          },
        },
      },
    },
  }

  local expected = {
    {
      type = "function_call",
      call_id = "toolu_01QaKj2erSQMiJHXP5h7V6H9",
      name = "weather",
      arguments = '{"location": "London", "units": "celsius"}',
    },
  }

  h.eq({ input = expected }, adapter.handlers.request.build_messages(adapter, { messages = messages }))
end

T["Responses"]["build_messages"]["drops reasoning recorded by another endpoint"] = function()
  local messages = {
    {
      role = "assistant",
      content = "Sorted",
      reasoning = { content = "Thinking about it", opaque = "znZxYvkXY73ngc8" },
    },
  }

  h.eq({
    input = { { role = "assistant", content = "Sorted" } },
  }, adapter.handlers.request.build_messages(adapter, { messages = messages }))
end

T["Responses"]["build_messages"]["format tool output"] = function()
  local messages = {
    {
      role = "tool",
      content = "The weather in London is 15 degrees",
      tools = {
        call_id = "call_RJU6xfk0OzQF3Gg9cOFS5RY7",
        id = "fc_0cf9af0f913994140068e2713964448193a723d7191832a56f",
      },
    },
    {
      role = "tool",
      content = "The weather in Paris is 15 degrees",
      tools = {
        call_id = "call_a9oyUMlFhnX8HvqzlfIx5Uek",
        id = "fc_0cf9af0f913994140068e27139a1948193bbf214a9664ec92c",
      },
    },
  }

  local expected = {
    {
      type = "function_call_output",
      call_id = "call_RJU6xfk0OzQF3Gg9cOFS5RY7",
      output = "The weather in London is 15 degrees",
    },
    {
      type = "function_call_output",
      call_id = "call_a9oyUMlFhnX8HvqzlfIx5Uek",
      output = "The weather in Paris is 15 degrees",
    },
  }

  h.eq({ input = expected }, adapter.handlers.request.build_messages(adapter, { messages = messages }))
end

T["Responses"]["build_messages"]["can handle reasoning"] = function()
  local messages = {
    {
      _meta = {
        sent = true,
        cycle = 1,
      },
      content = "Can you tell me what the the weather tool is for London and Paris?",
      id = 449094129,
      opts = {
        visible = true,
      },
      role = "user",
    },
    {
      _meta = { cycle = 1 },
      id = 486936684,
      opts = {
        visible = false,
      },
      reasoning = {
        encrypted_content = "somefakebase64encoding",
        reasoning_id = "rs_123",
        content = "I need to workout the weather",
      },
      role = "llm",
      tools = {
        calls = {
          {
            call_id = "call_balVirseGsQYwrVoigfUfF5G",
            ["function"] = {
              arguments = '{"location":"London, United Kingdom","units":"celsius"}',
              name = "weather",
            },
            id = "fc_08b1c96172854ff00168e8340c67c8819387d953e1ce970203",
            type = "function",
          },
          {
            call_id = "call_zktz1zuc65awPKojbwCKMLOD",
            ["function"] = {
              arguments = '{"location":"Paris, France","units":"celsius"}',
              name = "weather",
            },
            id = "fc_08b1c96172854ff00168e8340c7dec8193a11f0eedd9a85af5",
            type = "function",
          },
        },
      },
    },
    {
      content = "Ran the weather tool The weather in London, United Kingdom is 15° celsius",
      _meta = { cycle = 1 },
      id = 1997051449,
      opts = {
        visible = true,
      },
      role = "tool",
      tools = {
        call_id = "call_balVirseGsQYwrVoigfUfF5G",
        id = "fc_08b1c96172854ff00168e8340c67c8819387d953e1ce970203",
      },
    },
    {
      content = "Ran the weather tool The weather in Paris, France is 15° celsius",
      _meta = {
        cycle = 1,
      },
      id = 210818266,
      opts = {
        visible = true,
      },
      role = "tool",
      tools = {
        call_id = "call_zktz1zuc65awPKojbwCKMLOD",
        id = "fc_08b1c96172854ff00168e8340c7dec8193a11f0eedd9a85af5",
      },
    },
    {
      _meta = {
        response_id = "resp_123",
        cycle = 1,
      },
      content = "- London: 15°C\n- Paris: 15°C\n\nNeed anything else, like Fahrenheit or a weekly forecast?",
      id = 933614700,
      opts = {
        visible = true,
      },
      role = "llm",
    },
  }

  local result = adapter.handlers.request.build_messages(adapter, { messages = messages })

  h.eq({
    summary = { {
      text = "I need to workout the weather",
      type = "summary_text",
    } },
    encrypted_content = "somefakebase64encoding",
    type = "reasoning",
  }, result.input[2])
end

T["Responses"]["build_tools"] = new_set()

T["Responses"]["build_tools"]["format available tools to call"] = function()
  local weather = require("tests.interactions.chat.tools.builtin.stubs.weather").schema
  local tools = { weather = { weather } }

  local expected = {
    description = "Retrieves current weather for the given location.",
    name = "weather",
    parameters = {
      additionalProperties = false,
      properties = {
        location = {
          description = "City and country e.g. Bogotá, Colombia",
          type = "string",
        },
        units = {
          description = "Units the temperature will be returned in.",
          enum = { "celsius", "fahrenheit" },
          type = "string",
        },
      },
      required = { "location", "units" },
      type = "object",
    },
    strict = true,
    type = "function",
  }

  -- We need to adjust the tools format slightly with Responses
  -- https://platform.openai.com/docs/api-reference/responses
  h.eq({ tools = { expected } }, adapter.handlers.request.build_tools(adapter, { tools = tools }))
end

T["Responses"]["build_tools"]["can format for an adapter's remote tools"] = function()
  local tools = {
    {
      ["<tool>web_search</tool>"] = {
        _meta = {
          adapter_tool = true,
        },
        description = "Allow models to search the web for the latest information before generating a response.",
        name = "web_search",
      },
    },
  }

  h.eq({ tools = { { type = "web_search" } } }, adapter.handlers.request.build_tools(adapter, { tools = tools }))
end

T["Responses"]["No Streaming"] = new_set({
  hooks = {
    pre_case = function()
      adapter = require("codecompanion.adapters").extend("openai", {
        opts = {
          stream = false,
        },
      })
    end,
  },
})

T["Responses"]["No Streaming"]["chat_output"] = function()
  local data = vim.fn.readfile("tests/adapters/http/stubs/openai_responses_no_streaming.txt")
  data = table.concat(data, "\n")

  -- Match the format of the actual request
  local json = { body = data }

  h.eq("Dynamic, expressive", adapter.handlers.response.parse_chat(adapter, { data = json }).output.content)
end

T["Responses"]["No Streaming"]["returns the response id"] = function()
  local data = vim.fn.readfile("tests/adapters/http/stubs/openai_responses_no_streaming.txt")
  local json = { body = table.concat(data, "\n") }

  h.eq(
    "resp_01a1d13de05d29790068e2e3706ac8819788b138ffa5996f92",
    adapter.handlers.response.parse_chat(adapter, { data = json }).output.meta.response_id
  )
end

T["Responses"]["No Streaming"]["can process tools"] = function()
  local data = vim.fn.readfile("tests/adapters/http/stubs/openai_responses_tools_no_streaming.txt")
  data = table.concat(data, "\n")

  local tools = {}

  -- Match the format of the actual request
  local json = { body = data }
  adapter.handlers.response.parse_chat(adapter, { data = json, tools = tools })

  local tool_output = {
    {
      _index = 1,
      ["function"] = {
        arguments = '{"location":"London, UK","units":"celsius"}',
        name = "weather",
      },
      call_id = "call_tgWgQU4IzqjLCPTdsbODFoOh",
      id = "fc_07f118f077c91f1a0068e4319f231481969324b4a9180f3bda",
      type = "function",
    },
    {
      _index = 2,
      ["function"] = {
        arguments = '{"location":"Paris, France","units":"celsius"}',
        name = "weather",
      },
      call_id = "call_kGgpknBihLExIymnhL9421wC",
      id = "fc_07f118f077c91f1a0068e4319f6ac481969fde8ab4fb4e0f50",
      type = "function",
    },
  }
  h.eq(tool_output, tools)
end

T["Responses"]["No Streaming"]["can process reasoning output"] = function()
  local data = vim.fn.readfile("tests/adapters/http/stubs/openai_responses_reasoning_no_streaming.txt")
  data = table.concat(data, "\n")

  -- Match the format of the actual request
  local json = { body = data }

  h.expect_contains(
    "**Choosing descriptive terms**",
    adapter.handlers.response.parse_chat(adapter, { data = json }).output.reasoning.content
  )

  h.eq(
    "rs_0a10a8c968d594670168e91d0204ac8195b26b3e4de997f65c",
    adapter.handlers.response.parse_chat(adapter, { data = json }).output.reasoning.id
  )
  h.eq("gAAAAABo6", adapter.handlers.response.parse_chat(adapter, { data = json }).output.reasoning.encrypted_content)
end

T["Responses"]["Streaming"] = new_set()

T["Responses"]["Streaming"]["can output streamed data into the chat buffer"] = function()
  local output = ""
  local lines = vim.fn.readfile("tests/adapters/http/stubs/openai_responses_streaming.txt")
  for _, line in ipairs(lines) do
    local chat_output = adapter.handlers.response.parse_chat(adapter, { data = line })
    if chat_output and chat_output.output.content then
      output = output .. chat_output.output.content
    end
  end

  h.expect_starts_with("Elegant language", output)
end

T["Responses"]["Streaming"]["can process reasoning output"] = function()
  local output = ""
  local lines = vim.fn.readfile("tests/adapters/http/stubs/openai_responses_reasoning_streaming.txt")
  for _, line in ipairs(lines) do
    local chat_output = adapter.handlers.response.parse_chat(adapter, { data = line })
    if chat_output and chat_output.output and chat_output.output.reasoning and chat_output.output.reasoning.content then
      output = output .. chat_output.output.reasoning.content
    end
  end

  h.expect_starts_with("**Deciding on Ruby's description**", output)
end

T["Responses"]["Streaming"]["can process tools"] = function()
  -- Adds tool calls to the tools table
  local tools = {}
  local lines = vim.fn.readfile("tests/adapters/http/stubs/openai_responses_tools_streaming.txt")
  for _, line in ipairs(lines) do
    adapter.handlers.response.parse_chat(adapter, { data = line, tools = tools })
  end

  local expected = {
    {
      call_id = "call_hvKk3FjuupQx8xeHeVbQNZkM",
      ["function"] = {
        arguments = '{"units":"celsius","location":"London, United Kingdom"}',
        name = "weather",
      },
      id = "fc_0cebe04c7f5006bd0068e827962aa8819592a7e51f7fa0d0b3",
      type = "function",
    },
    {
      call_id = "call_lzBOVwzUEAuTss7Gifvp1Rwi",
      ["function"] = {
        arguments = '{"units":"celsius","location":"Paris, France"}',
        name = "weather",
      },
      id = "fc_0cebe04c7f5006bd0068e827963dfc81958741d3a9f70c8a94",
      type = "function",
    },
  }

  h.eq(expected, tools)
end

T["Responses"]["Compaction"] = new_set()

T["Responses"]["Compaction"]["build_messages includes context_management when enabled"] = function()
  adapter.opts.can_manage_context = true

  local messages = {
    { role = "system", content = "You are helpful" },
    { role = "user", content = "Hello" },
  }

  local result = adapter.handlers.request.build_messages(adapter, { messages = messages })

  h.not_eq(nil, result.context_management)
  h.eq("compaction", result.context_management[1].type)
  h.eq(true, result.context_management[1].compact_threshold >= 50000)

  adapter.opts.can_manage_context = nil
end

T["Responses"]["Compaction"]["build_messages omits context_management when disabled"] = function()
  adapter.opts.can_manage_context = false

  local messages = {
    { role = "user", content = "Hello" },
  }

  local result = adapter.handlers.request.build_messages(adapter, { messages = messages })

  h.eq(nil, result.context_management)

  adapter.opts.can_manage_context = nil
end

T["Responses"]["Compaction"]["build_messages replays compaction items from _meta"] = function()
  local compaction_item = {
    encrypted_content = "gAAAABopaqueblobencrypted",
    id = "compaction_001",
    type = "compaction",
  }

  local messages = {
    {
      role = "user",
      content = "Hello",
    },
    {
      role = "assistant",
      content = "Hi there!",
      _meta = {
        compaction = compaction_item,
      },
    },
    {
      role = "user",
      content = "Tell me more",
    },
  }

  local result = adapter.handlers.request.build_messages(adapter, { messages = messages })

  -- The compaction item should appear before the assistant message
  h.eq(compaction_item, result.input[2])
  h.eq({ role = "assistant", content = "Hi there!" }, result.input[3])
  h.eq({ role = "user", content = "Tell me more" }, result.input[4])
end

T["Responses"]["Compaction"]["No Streaming"] = new_set({
  hooks = {
    pre_case = function()
      adapter = require("codecompanion.adapters").extend("openai", {
        opts = {
          stream = false,
        },
      })
    end,
  },
})

T["Responses"]["Compaction"]["No Streaming"]["extracts compaction items from response"] = function()
  local data = vim.fn.readfile("tests/adapters/http/stubs/openai_responses_compaction_no_streaming.txt")
  data = table.concat(data, "\n")

  local json = { body = data }
  local result = adapter.handlers.response.parse_chat(adapter, { data = json })

  h.eq("Here is the compacted response", result.output.content)
  h.not_eq(nil, result.output.meta.compaction)
  h.eq("compaction", result.output.meta.compaction.type)
  h.eq("compaction_001", result.output.meta.compaction.id)
  h.eq("gAAAABcompactiontestdataopaqueblobencrypted", result.output.meta.compaction.encrypted_content)
end

T["Responses"]["Compaction"]["Streaming"] = new_set()

T["Responses"]["Compaction"]["Streaming"]["extracts compaction items from response.completed"] = function()
  local compaction_items = nil
  local output = ""
  local lines = vim.fn.readfile("tests/adapters/http/stubs/openai_responses_compaction_streaming.txt")
  for _, line in ipairs(lines) do
    local chat_output = adapter.handlers.response.parse_chat(adapter, { data = line })
    if chat_output and chat_output.output then
      if chat_output.output.content then
        output = output .. chat_output.output.content
      end
      if chat_output.output.meta and chat_output.output.meta.compaction then
        compaction_items = chat_output.output.meta.compaction
      end
    end
  end

  h.expect_starts_with("Compacted response", output)
  h.not_eq(nil, compaction_items)
  h.eq("compaction", compaction_items.type)
  h.eq("compaction_stream_001", compaction_items.id)
end

T["Responses"]["Compaction"]["Streaming"]["captures compaction from output_item.added without response.completed"] = function()
  local compaction_items = nil
  local lines = vim.fn.readfile("tests/adapters/http/stubs/openai_responses_compaction_cancelled_streaming.txt")
  for _, line in ipairs(lines) do
    local chat_output = adapter.handlers.response.parse_chat(adapter, { data = line })
    if chat_output and chat_output.output then
      if chat_output.output.meta and chat_output.output.meta.compaction then
        compaction_items = chat_output.output.meta.compaction
      end
    end
  end

  h.not_eq(nil, compaction_items)
  h.eq("compaction", compaction_items.type)
  h.eq("compaction_cancelled_001", compaction_items.id)
  h.eq("gAAAABcancelledcompactiondata", compaction_items.encrypted_content)
end

T["Responses"]["resolves model capabilities on the first request"] = function()
  local adapters = require("codecompanion.adapters")

  adapter.schema.model.default = "gpt-5.4"
  adapter.schema.model.choices = function(_, opts)
    if not (opts and opts.async == false) then
      return {}
    end
    return { ["gpt-5.4"] = { opts = { can_form_structured_outputs = true, can_use_tools = true } } }
  end

  adapter.parameters = {}
  adapters.call_handler(adapter, "setup")

  h.eq(true, adapter.opts.can_form_structured_outputs)
  h.not_eq(
    nil,
    adapters.call_handler(adapter, "build_structured_output", { schema = { name = "verdict", schema = {} } })
  )
end

return T
