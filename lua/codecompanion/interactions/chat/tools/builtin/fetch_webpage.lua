local adapters = require("codecompanion.adapters")
local client = require("codecompanion.http")
local config = require("codecompanion.config")
local files = require("codecompanion.utils.files")
local log = require("codecompanion.utils.log")
local markdown = require("codecompanion.utils.markdown")
local net = require("codecompanion.utils.net")

local fmt = string.format

---Send the fetch_webpage request through the tool's adapter
---@param opts { adapter: CodeCompanion.HTTPAdapter, url: string }
---@param cb fun(msg: table)
---@return nil
local function fetch_via_adapter(opts, cb)
  client
    .new({
      adapter = opts.adapter,
    })
    :request({ messages = {}, tools = nil }, {
      callback = function(err, data)
        if err then
          log:error("[Fetch Webpage Tool] Error fetching `%s`: %s", opts.url, err)
          return cb({ status = "error", data = fmt("Error fetching `%s`\n%s", opts.url, err) })
        end

        if data then
          local output = opts.adapter.methods.tools.fetch_webpage.callback(opts.adapter, data)
          if output.status == "error" then
            log:error("[Fetch Webpage Tool] Error processing data for `%s`: %s", opts.url, output.content)
            return cb({ status = "error", data = fmt("Error processing `%s`\n%s", opts.url, output.content) })
          end

          return cb({ status = "success", data = output.content })
        end
      end,
    })
end

---Reject a URL, telling the user how to fetch from it anyway
---@param opts { url: string, reason: string }
---@param cb fun(msg: table)
---@return nil
local function refuse(opts, cb)
  log:error("[Fetch Webpage Tool] Refusing to fetch `%s`: %s", opts.url, opts.reason)
  return cb({
    status = "error",
    data = fmt(
      "Refusing to fetch `%s`: %s. Set `allow_private_hosts` in the tool opts to fetch from it anyway",
      opts.url,
      opts.reason
    ),
  })
end

---Download the page on vetted, pinned connections, then have the adapter convert the file
---@param opts { adapter: CodeCompanion.HTTPAdapter, methods: table, url: string }
---@param cb fun(msg: table)
---@return nil
local function fetch_pinned(opts, cb)
  net.fetch({ url = opts.url }, function(result)
    if result.status == "refused" then
      return refuse({ url = opts.url, reason = result.reason }, cb)
    end
    if result.status ~= "success" then
      log:error("[Fetch Webpage Tool] Error fetching `%s`: %s", opts.url, result.reason)
      return cb({ status = "error", data = fmt("Error fetching `%s`\n%s", opts.url, result.reason) })
    end

    opts.methods.setup(opts.adapter, { url = result.path })
    return fetch_via_adapter({ adapter = opts.adapter, url = opts.url }, function(msg)
      files.delete(result.path)
      cb(msg)
    end)
  end)
end

---@class CodeCompanion.Tool.FetchWebpage: CodeCompanion.Tools.Tool
return {
  name = "fetch_webpage",
  kind = "fetch",
  cmds = {
    ---Execute the fetch_webpage tool
    ---@param self CodeCompanion.Tools
    ---@param args table The arguments from the LLM's tool call
    ---@param opts {input: any, output_cb: fun(msg: table)}
    ---@return nil
    function(self, args, opts)
      local cb = opts.output_cb
      local tool_opts = self.tool.opts
      local url = args.url

      if not tool_opts or not tool_opts.adapter then
        log:error("[Fetch Webpage Tool] No adapter set for `fetch_webpage`")
        return cb({ status = "error", data = "No adapter for `fetch_webpage`" })
      end
      if not args then
        log:error("[Fetch Webpage Tool] No args for `fetch_webpage`")
        return cb({ status = "error", data = "No args for `fetch_webpage`" })
      end

      if not url or type(url) ~= "string" or url == "" then
        return cb({ status = "error", data = fmt("No URL for `fetch_webpage`") })
      end

      local tool_adapter = config.interactions.chat.tools.fetch_webpage.opts.adapter
      local adapter = vim.deepcopy(adapters.resolve(tool_adapter))
      local tool_methods = adapter.methods.tools.fetch_webpage

      local host = net.extract_host(url)
      if not host then
        log:error("[Fetch Webpage Tool] Invalid URL: `%s`", url)
        return cb({ status = "error", data = fmt("Invalid URL: `%s`", url) })
      end

      if tool_opts.allow_private_hosts then
        tool_methods.setup(adapter, args)
        return fetch_via_adapter({ adapter = adapter, url = url }, cb)
      end

      if tool_methods.converts_local_file then
        return fetch_pinned({ adapter = adapter, methods = tool_methods, url = url }, cb)
      end

      -- Remote adapters like jina fetch on their own servers, so only the URL as given is checked
      net.check_host(host, function(result)
        if not result.allowed then
          return refuse({ url = url, reason = result.reason }, cb)
        end

        tool_methods.setup(adapter, args)
        return fetch_via_adapter({ adapter = adapter, url = url }, cb)
      end)
    end,
  },
  schema = {
    type = "function",
    ["function"] = {
      name = "fetch_webpage",
      description = "Fetches the main content from a web page. You should use this tool when you think the user is looking for information from a specific webpage.",
      parameters = {
        type = "object",
        properties = {
          url = {
            type = "string",
            description = "The URL of the webpage to fetch content from",
          },
        },
        required = { "url" },
      },
    },
  },
  output = {
    ---@param self CodeCompanion.Tool.FetchWebpage
    ---@param stdout table The output from the command
    ---@param meta { tools: CodeCompanion.Tools, cmd: table }
    success = function(self, stdout, meta)
      local args = self.args
      local chat = meta.tools.chat

      local content
      if type(stdout) == "table" then
        if #stdout == 1 and type(stdout[1]) == "string" then
          content = stdout[1]
        elseif #stdout == 1 and type(stdout[1]) == "table" then
          -- If stdout[1] is a table, try to extract content
          local first_item = stdout[1]
          if type(first_item) == "table" and first_item.content then
            content = first_item.content
          else
            -- Fallback: convert to string representation
            content = vim.inspect(first_item)
          end
        else
          -- Multiple items or other structure
          content = vim
            .iter(stdout)
            :map(function(item)
              if type(item) == "string" then
                return item
              elseif type(item) == "table" and item.content then
                return item.content
              else
                return vim.inspect(item)
              end
            end)
            :join("\n")
        end
      else
        content = tostring(stdout)
      end

      local llm_output = fmt([[<attachment url="%s">%s</attachment>]], args.url, content)

      chat:add_tool_output(self, { content = llm_output })
    end,

    ---@param self CodeCompanion.Tool.FetchWebpage
    ---@param stderr table The error output from the command
    ---@param meta { tools: CodeCompanion.Tools, cmd: table }
    error = function(self, stderr, meta)
      local args = self.args
      local chat = meta.tools.chat
      local errors = vim.iter(stderr):flatten():join("\n")
      log:debug("[Fetch Webpage Tool] Error output: %s", stderr)

      local error_output =
        fmt("Error fetching content from `%s`:\n%s", args.url, markdown.form_codeblock(errors, { ft = "txt" }))
      chat:add_tool_output(self, { content = error_output })
    end,
  },
}
