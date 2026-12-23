local h = require("tests.helpers")
local new_set = MiniTest.new_set

local child = MiniTest.new_child_neovim()

---Set up the chat buffer and point the fetch_webpage tool at a mock adapter
local function install_adapter_mocks()
  child.lua([[
    h = require('tests.helpers')
    chat, tools = h.setup_chat_buffer()

    -- Store originals for restoration
    _G.original_http = package.loaded["codecompanion.http"]
    _G.original_adapters = package.loaded["codecompanion.adapters"]
    _G.original_getaddrinfo = vim.uv.getaddrinfo
    _G.original_curl_get = package.loaded["codecompanion.utils.curl"].get

    -- Minimal mock adapter - just enough to not crash
    _G.mock_adapter = {
      methods = {
        tools = {
          fetch_webpage = {
            setup = function(self, data)
              self.env = self.env or {}
              self.env.url = data.url
              _G.converted_url = data.url
            end,
            callback = function(adapter, data)
              -- Let the real tool handle the formatting
              return { status = "success", content = data.html or "mock content" }
            end
          }
        }
      }
    }

    package.loaded["codecompanion.adapters"] = {
      resolve = function() return _G.mock_adapter end
    }

    -- Minimal config
    local config = require("codecompanion.config")
    config.interactions.chat.tools.fetch_webpage = {
      path = "interactions.chat.tools.builtin.fetch_webpage",
      opts = { adapter = "test_adapter" }
    }
    config.adapters.test_adapter = {}
  ]])
end

---Install an http client that counts its requests, and a resolver that answers publicly
local function install_client_mocks()
  child.lua([[
    -- Minimal HTTP mock - just return some data, counting the requests
    -- the tool makes so tests can assert none left the chat buffer.
    -- Calling tempname first mirrors the real client, which cannot run
    -- from a fast event context
    _G.http_calls = 0
    package.loaded["codecompanion.http"] = {
      new = function()
        return {
          request = function(client, _, handlers)
            _G.http_calls = _G.http_calls + 1
            local tempname = vim.fn.tempname()
            local converted = io.open(client.adapter.env.url, "r")
            local content = converted and converted:read("*a") or "Hello World content"
            if converted then converted:close() end
            vim.schedule(function()
              handlers.callback(nil, { html = content, tempname = tempname })
            end)
          end
        }
      end
    }

    -- Resolve every host to a public address; tests that need a private
    -- or failing resolution override this
    vim.uv.getaddrinfo = function(host, service, hints, callback)
      callback(nil, { { family = "inet", addr = "93.184.216.34" } })
    end
  ]])
end

local T = new_set({
  hooks = {
    pre_case = function()
      h.child_start(child)
      install_adapter_mocks()
      install_client_mocks()
    end,
    post_case = function()
      child.lua([[
        -- Restore original modules
        package.loaded["codecompanion.http"] = _G.original_http
        package.loaded["codecompanion.adapters"] = _G.original_adapters
        vim.uv.getaddrinfo = _G.original_getaddrinfo
        package.loaded["codecompanion.utils.curl"].get = _G.original_curl_get
        h.teardown_chat_buffer()
      ]])
    end,
    post_once = child.stop,
  },
})

---Execute the tool against a URL and return the tool message it adds to the chat
---@param url string
---@return table
local function execute_tool(url)
  child.lua(
    [[
    local tool_call = {
      ["function"] = {
        name = "fetch_webpage",
        arguments = string.format('{"url": "%s"}', ...)
      },
      id = "test_call_id",
      type = "function"
    }

    -- Execute with real tool
    tools:execute(chat, { tool_call })
    vim.wait(200) -- Give time for async operations
  ]],
    { url }
  )

  local messages = child.lua_get("chat.messages")
  return vim.tbl_filter(function(msg)
    return msg.role == "tool"
  end, messages)[1]
end

---Stub the curl layer to answer each request in turn with a scripted response
---@param responses table
---@return nil
local function stub_curl_responses(responses)
  child.lua(
    [[
    local responses = ...
    local curl = package.loaded["codecompanion.utils.curl"]
    _G.curl_requests = {}
    curl.get = function(request)
      table.insert(_G.curl_requests, request)
      local response = responses[math.min(#_G.curl_requests, #responses)]
      local body = io.open(request.output, "w")
      if body then
        body:write("<html>Hello World content</html>")
        body:close()
      end
      if response.err then
        return request.on_error(response.err)
      end
      request.callback(response)
    end
  ]],
    { responses }
  )
end

T["fetch_webpage"] = new_set()

T["fetch_webpage"]["fetches webpage content successfully"] = function()
  local tool_message = execute_tool("https://example.com")

  -- Match the actual output format
  h.expect_contains('<attachment url="https://example.com">', tool_message.content)
  h.expect_contains("Hello World content", tool_message.content)
  h.expect_contains("</attachment>", tool_message.content)
  h.eq(1, child.lua_get("_G.http_calls"))
end

T["fetch_webpage"]["refuses a private IPv4 address"] = function()
  local tool_message = execute_tool("http://192.168.0.1/admin")

  h.expect_contains("Refusing to fetch `http://192.168.0.1/admin`", tool_message.content)
  h.expect_contains("192.168.0.1 is a private address", tool_message.content)
  h.eq(0, child.lua_get("_G.http_calls"))
end

T["fetch_webpage"]["refuses a hostname that resolves to a private address"] = function()
  child.lua([[
    vim.uv.getaddrinfo = function(host, service, hints, callback)
      callback(nil, { { family = "inet", addr = "10.0.0.5" } })
    end
  ]])

  local tool_message = execute_tool("https://internal.example/")

  h.expect_contains("internal.example resolves to the private address 10.0.0.5", tool_message.content)
  h.eq(0, child.lua_get("_G.http_calls"))
end

T["fetch_webpage"]["fetches from a private address when allow_private_hosts is set"] = function()
  child.lua([[
    local config = require("codecompanion.config")
    config.interactions.chat.tools.fetch_webpage.opts.allow_private_hosts = true
    tools:refresh()
  ]])

  local tool_message = execute_tool("http://127.0.0.1/internal")

  h.expect_contains('<attachment url="http://127.0.0.1/internal">', tool_message.content)
  h.expect_contains("Hello World content", tool_message.content)
  h.eq(1, child.lua_get("_G.http_calls"))
end

T["fetch_webpage"]["fetches through a remote adapter from a fast event context"] = function()
  child.lua([[
    local uv = vim.uv
    vim.uv.getaddrinfo = function(_, _, _, callback)
      local timer = assert(uv.new_timer())
      timer:start(5, 0, function()
        timer:close()
        callback(nil, { { family = "inet", addr = "93.184.216.34" } })
      end)
    end
  ]])

  local tool_message = execute_tool("https://example.com")

  h.expect_contains("Hello World content", tool_message.content)
  h.eq(1, child.lua_get("_G.http_calls"))
end

T["fetch_webpage"]["converts the downloaded page when the adapter takes a local file"] = function()
  child.lua([[_G.mock_adapter.methods.tools.fetch_webpage.converts_local_file = true]])
  stub_curl_responses({ { status = 200, headers = { "Content-Type: text/html" } } })

  local tool_message = execute_tool("https://example.com")

  h.expect_contains('<attachment url="https://example.com">', tool_message.content)
  h.expect_contains("Hello World content", tool_message.content)
  h.eq(1, child.lua_get("_G.http_calls"))
  h.eq(true, child.lua_get("_G.converted_url"):find("%.html$") ~= nil)
  h.eq(false, child.lua_get("_G.curl_requests[1].location"))
  h.eq(true, vim.tbl_contains(child.lua_get("_G.curl_requests[1].raw"), "example.com:443:93.184.216.34"))
end

T["fetch_webpage"]["refuses a redirect to a private address"] = function()
  child.lua([[_G.mock_adapter.methods.tools.fetch_webpage.converts_local_file = true]])
  stub_curl_responses({ { status = 302, headers = { "Location: http://192.168.0.1/secret" } } })

  local tool_message = execute_tool("https://public.example/")

  h.expect_contains("Refusing to fetch `https://public.example/`", tool_message.content)
  h.expect_contains("192.168.0.1 is a private address", tool_message.content)
  h.eq(1, #child.lua_get("_G.curl_requests"))
  h.eq(0, child.lua_get("_G.http_calls"))
end

T["fetch_webpage"]["follows a redirect to another public host before converting"] = function()
  child.lua([[_G.mock_adapter.methods.tools.fetch_webpage.converts_local_file = true]])
  stub_curl_responses({
    { status = 302, headers = { "Location: https://other.example/page" } },
    { status = 200, headers = { "Content-Type: text/html" } },
  })

  local tool_message = execute_tool("https://example.com")

  h.expect_contains("Hello World content", tool_message.content)
  h.eq(2, #child.lua_get("_G.curl_requests"))
  h.eq("https://other.example/page", child.lua_get("_G.curl_requests[2].url"))
  h.eq(true, vim.tbl_contains(child.lua_get("_G.curl_requests[2].raw"), "other.example:443:93.184.216.34"))
  h.eq(1, child.lua_get("_G.http_calls"))
end

T["fetch_webpage"]["stops a redirect chain at the hop limit"] = function()
  child.lua([[_G.mock_adapter.methods.tools.fetch_webpage.converts_local_file = true]])
  stub_curl_responses({ { status = 302, headers = { "Location: /loop" } } })

  local tool_message = execute_tool("https://example.com")

  h.expect_contains("Error fetching `https://example.com`", tool_message.content)
  h.expect_contains("more than 5 redirects", tool_message.content)
  h.eq(6, #child.lua_get("_G.curl_requests"))
  h.eq(0, child.lua_get("_G.http_calls"))
end

return T
