---@class CodeCompanion.Tools
---@field adapter CodeCompanion.HTTPAdapter The adapter in use for the chat
---@field bufnr number The buffer of the chat buffer
---@field constants table<string, string> The constants for the tool
---@field chat CodeCompanion.Chat The chat buffer that initiated the tool
---@field extracted table The extracted tools from the LLM's response
---@field messages table The messages in the chat buffer
---@field status string The status of the tool
---@field stdout table The stdout of the tool
---@field stderr table The stderr of the tool
---@field tool CodeCompanion.Tools.Tool The current tool that's being run
---@field tools_config table The available tools for the tool system

local Orchestrator = require("codecompanion.interactions.chat.tools.orchestrator")
local agent_loop = require("codecompanion.interactions.chat.agent_loop")
local config = require("codecompanion.config")
local tool_filter = require("codecompanion.interactions.chat.tools.filter")
local triggers = require("codecompanion.triggers")

local log = require("codecompanion.utils.log")
local regex = require("codecompanion.utils.regex")
local utils = require("codecompanion.utils")

local api = vim.api

-- Registry of tool factories that can be extended from by users
local FACTORIES = {
  cmd_tool = "codecompanion.interactions.chat.tools.builtin.cmd_tool",
}

local CONSTANTS = {
  PREFIX = triggers.mappings.tools,

  AUTOCMD_GROUP = "codecompanion.tools",

  STATUS_ERROR = "error",
  STATUS_SUCCESS = "success",
}

---Drop JSON nulls from tool arguments
---@param value any
---@return any
local function remove_nulls(value)
  if type(value) ~= "table" then
    return value
  end
  for key, argument_value in pairs(value) do
    -- Nulls inside arrays stay, as removing one leaves a hole that ends `ipairs` early
    if argument_value == vim.NIL and type(key) == "string" then
      value[key] = nil
    else
      remove_nulls(argument_value)
    end
  end
  return value
end

---@class CodeCompanion.Tools
local Tools = {}

-- Private helper methods

---Creates a regex pattern to match a tool name in a message
---@param tool string The tool name to create a pattern for
---@return string The compiled regex pattern
function Tools:_pattern(tool)
  return CONSTANTS.PREFIX .. "{" .. tool .. "}"
end

---Handle missing or invalid tool errors by reporting them to the LLM
---@param opts { tool: table, error_message: string }
---@return nil
function Tools:_handle_tool_error(opts)
  local tool = opts.tool
  local name = tool["function"].name
  local tool_call = vim.deepcopy(tool)
  tool_call.name = name
  tool_call.function_call = tool_call

  log:error(opts.error_message)

  local available_tools_msg = ""
  if self.chat and self.chat.tool_registry and self.chat.tool_registry.in_use then
    local available_tools = vim.tbl_keys(self.chat.tool_registry.in_use)
    if next(available_tools) then
      available_tools_msg = "The available tools are: "
        .. table.concat(
          vim.tbl_map(function(t)
            return "`" .. t .. "`"
          end, available_tools),
          ", "
        )
    else
      available_tools_msg = "No tools available"
    end
  else
    available_tools_msg = "No tools available"
  end

  self.status = CONSTANTS.STATUS_ERROR
  self.chat:add_tool_output(tool_call, {
    content = string.format("Tool `%s` not found. %s", name, available_tools_msg),
  })
end

---Resolve and prepare a tool for execution
---@param tool table The tool call from the LLM
---@return table|nil The resolved tool or nil if failed
---@return string|nil Error message if resolution failed
---@return boolean|nil Whether this is a JSON parsing error that needs special handling
function Tools:_resolve_and_prepare_tool(tool)
  local name = tool["function"].name
  local tool_config = self.tools_config[name]

  -- Allow for hybrid tools that use an adapter's tool alongside a CodeCompanion tool
  if tool_config and tool_config._adapter_tool == true and tool_config._has_client_tool then
    tool_config = utils.resolve_nested_value(config, tool_config.opts.client_tool)
  end

  if not tool_config then
    return nil, string.format("Couldn't find the tool `%s`", name), false
  end

  local ok, resolved_tool = pcall(function()
    return Tools.resolve(tool_config)
  end)

  if not ok or not resolved_tool then
    log:debug("Tool resolution failed for `%s`: %s", name, resolved_tool)
    return nil, string.format("Couldn't resolve the tool `%s`", name), false
  end

  -- NOTE: We deepcopy here to avoid mutating the original tool definition which
  -- has disastrous side effects.
  local prepared_tool = vim.deepcopy(resolved_tool)
  prepared_tool.name = name
  prepared_tool.function_call = tool

  -- Parse and set arguments - handle JSON errors specially like the original code
  if tool["function"].arguments then
    local args = tool["function"].arguments
    -- For some adapter's that aren't streaming, the args are strings rather than tables
    if type(args) == "string" then
      if args == "" then
        args = "{}"
      end
      local ok, decoded = pcall(vim.json.decode, args)
      if not ok then
        log:error("Couldn't decode the tool arguments: %s", args)
        self.chat:add_tool_output(prepared_tool, {
          content = string.format('You made an error in calling the %s tool: "%s"', name, decoded),
        })
        self.status = CONSTANTS.STATUS_ERROR
        return nil, "JSON parsing failed", true -- Special flag to indicate this was handled
      end

      args = decoded
    else
      args = vim.deepcopy(args)
    end
    -- `vim.NIL` is truthy, so a null would get past a tool's `or default` fallbacks
    prepared_tool.args = remove_nulls(args)
  end

  -- Merge options
  prepared_tool.opts = vim.tbl_extend("force", prepared_tool.opts or {}, tool_config.opts or {})

  -- Handle environment variables
  if prepared_tool.env then
    local env = type(prepared_tool.env) == "function" and prepared_tool.env(vim.deepcopy(prepared_tool)) or {}
    utils.replace_placeholders(prepared_tool.cmds, env)
  end

  return prepared_tool, nil, false
end

-- Public interface methods

---@param args table
function Tools.new(args)
  local self = setmetatable({
    adapter = args.adapter,
    bufnr = args.bufnr,
    chat = {},
    constants = CONSTANTS,
    extracted = {},
    messages = args.messages,
    stdout = {},
    stderr = {},
    tool = {},
    tools_config = tool_filter.filter_enabled_tools(config.interactions.chat.tools, { adapter = args.adapter }),
  }, { __index = Tools })

  -- Listen for any adapter and model changes on the chat buffer and update the available tools
  api.nvim_create_autocmd("User", {
    group = api.nvim_create_augroup(CONSTANTS.AUTOCMD_GROUP .. ".list:" .. args.bufnr, { clear = true }),
    pattern = "CodeCompanionChatModel",
    callback = function(autocmd_args)
      if autocmd_args.data.bufnr ~= self.bufnr then
        return
      end
      self.tools_config =
        tool_filter.filter_enabled_tools(config.interactions.chat.tools, { adapter = autocmd_args.data.adapter })
    end,
  })

  return self
end

---Refresh the tools configuration to pick up any dynamically added tools
---@param opts? table Options for refreshing the tools
---@return CodeCompanion.Tools
function Tools:refresh(opts)
  opts = opts or {}
  self.tools_config = tool_filter.filter_enabled_tools(config.interactions.chat.tools, opts)
  return self
end

---Execute the tool in the chat buffer based on the LLM's response
---@param chat CodeCompanion.Chat
---@param tools table The tools requested by the LLM
---@return nil
function Tools:execute(chat, tools)
  local id = math.random(10000000)
  self.chat = chat

  -- Wrap the entire tool execution in error handling
  local function safe_execute()
    local orchestrator = Orchestrator.new(self, id)

    for _, tool in ipairs(tools) do
      local resolved_tool, error_msg, is_json_error = self:_resolve_and_prepare_tool(tool)

      if not resolved_tool then
        -- NOTE: A JSON error has already been reported to the LLM
        if not is_json_error then
          self:_handle_tool_error({ tool = tool, error_message = error_msg or "Unknown Error occurred" })
        end
      else
        self.tool = resolved_tool --[[@as CodeCompanion.Tools.Tool]]
        orchestrator.queue:push(resolved_tool)
      end
    end

    -- If no tools were resolved, finalize with error status
    if orchestrator.queue:is_empty() then
      utils.fire("ToolsFinished", { id = id, bufnr = self.bufnr })
      return agent_loop.after_tools(self)
    end

    utils.fire("ToolsStarted", { id = id, bufnr = self.bufnr })
    chat.tool_orchestrator = orchestrator
    orchestrator:setup_next_tool()
  end

  local ok, err = pcall(safe_execute)
  if not ok then
    log:error("chat::tools::init::execute - Execution error %s", err)
    self.status = CONSTANTS.STATUS_ERROR
    vim.schedule(function()
      utils.fire("ToolsFinished", { id = id, bufnr = self.bufnr })
    end)
    agent_loop.after_tools(self)
  end
end

---Look for tools in a given message
---@param message table
---@return table?, table?
function Tools:find(message)
  if not message.content then
    return nil, nil
  end

  local groups = {}
  local tools = {}

  ---@param tool string The tool name to search for
  ---@return number?,number? The start position of the match, or nil if not found
  local function is_found(tool)
    local pattern = self:_pattern(tool)
    return regex.find(message.content, pattern)
  end

  -- Process groups
  vim.iter(self.tools_config.groups):each(function(tool)
    if is_found(tool) then
      table.insert(groups, tool)
    end
  end)

  -- Process tools
  vim
    .iter(self.tools_config)
    :filter(function(name)
      return name ~= "opts" and name ~= "groups"
    end)
    :each(function(tool)
      if is_found(tool) and not vim.tbl_contains(tools, tool) then
        table.insert(tools, tool)
      end
    end)

  if #tools == 0 and #groups == 0 then
    return nil, nil
  end

  return tools, groups
end

---Parse a user message looking for a tool
---@param chat CodeCompanion.Chat
---@param message table
---@return boolean
function Tools:parse(chat, message)
  local tools, groups = self:find(message)

  if tools or groups then
    if tools and not vim.tbl_isempty(tools) then
      for _, tool in ipairs(tools) do
        chat.tool_registry:add_single_tool(tool, { config = self.tools_config[tool] })
      end
    end

    if groups and not vim.tbl_isempty(groups) then
      for _, group in ipairs(groups) do
        chat.tool_registry:add_group(group, { config = self.tools_config })
      end
    end
    return true
  end

  return false
end

---Replace the tool tag in a given message
---@param message string
---@return string
function Tools:replace(message)
  for tool, _ in pairs(self.tools_config) do
    if tool ~= "opts" and tool ~= "groups" then
      local replacement = utils.replace_placeholders(self.tools_config.opts.tool_replacement_message, { tool = tool })
      message = vim.trim(regex.replace(message, self:_pattern(tool), replacement))
    end
  end

  for group, _ in pairs(self.tools_config.groups) do
    local replacement
    local group_config = self.tools_config.groups[group]
    local tools = table.concat(group_config.tools, ", ")

    if group_config.prompt then
      replacement = utils.replace_placeholders(group_config.prompt, { tools = tools .. " tools" })
    end

    message = vim.trim(regex.replace(message, self:_pattern(group), replacement or ""))
  end

  return message
end

---Reset the Tools class
---@param opts? table
---@return nil
function Tools:reset(opts)
  opts = opts or {}

  self.extracted = {}
  self.status = CONSTANTS.STATUS_SUCCESS
  self.stderr = {}
  self.stdout = {}

  self.chat:tools_done(opts)
  log:info("[Tools] Completed")
end

---Load a factory and pass the tool table through it
---@param tool table The tool table (factory picks what it needs)
---@return CodeCompanion.Tools.Tool|nil
local function resolve_factory(tool)
  local factory_path = FACTORIES[tool.extends]
  if not factory_path then
    return log:error("[Tools] Unknown factory: %s", tool.extends)
  end

  local ok, factory = pcall(require, factory_path)
  if not ok then
    return log:error("[Tools] Failed to load factory %s: %s", tool.extends, factory)
  end

  return factory(tool)
end

---Resolve a path string to a module or file
---@param path string The module path or file path
---@return CodeCompanion.Tools.Unresolved|nil
local function resolve_path(path)
  return utils.resolve({ value = path, source = "Tools" })
end

---Resolve a tool from the config
---@param tool table The tool from the config
---@return CodeCompanion.Tools.Tool|nil
function Tools.resolve(tool)
  -- 1. Factory extension (table in config)
  if tool.extends then
    return resolve_factory(tool)
  end

  -- 2. Path-based resolution (module path or file path)
  if type(tool.path) == "string" then
    local resolved = resolve_path(tool.path)
    if resolved and resolved.extends then
      return resolve_factory(resolved)
    end
    return resolved
  end

  -- 3. Function callback
  if type(tool.callback) == "function" then
    ---@type CodeCompanion.Tools.Unresolved
    local resolved = tool.callback()
    if resolved and resolved.extends then
      return resolve_factory(resolved)
    end
    return resolved
  end

  -- 4. Inline tool table (no path or callback)
  ---@type CodeCompanion.Tools.Tool
  return tool
end

return Tools
