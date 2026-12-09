local openai = require("codecompanion.adapters.http.openai_legacy")

---@class CodeCompanion.HTTPAdapter.Malibu: CodeCompanion.HTTPAdapter
return {
  name = "malibu",
  formatted_name = "Malibu",
  roles = {
    llm = "assistant",
    user = "user",
  },
  opts = {
    stream = true,
    tools = true,
    vision = true,
  },
  features = {
    text = true,
    tokens = true,
  },
  url = "https://api.malibu.tech/v1/chat/completions",
  env = {
    api_key = "MALIBU_API_KEY",
  },
  headers = {
    Authorization = "Bearer ${api_key}",
    ["Content-Type"] = "application/json",
  },
  handlers = {
    ---Check for a token before starting the request
    ---@param self CodeCompanion.HTTPAdapter
    ---@return boolean
    setup = function(self)
      local model = self.schema.model.default
      local choices = self.schema.model.choices
      if type(model) == "function" then
        model = model(self)
      end
      if type(choices) == "function" then
        choices = choices(self)
      end
      local model_opts = choices and choices[model]

      if self.opts and self.opts.stream then
        self.parameters.stream = true
        self.parameters.stream_options = { include_usage = true }
      end
      if (self.opts and self.opts.tools) and (model_opts and model_opts.opts and not model_opts.opts.can_use_tools) then
        self.opts.tools = false
      end
      if (self.opts and self.opts.vision) and (model_opts and model_opts.opts and not model_opts.opts.has_vision) then
        self.opts.vision = false
      end
      return true
    end,

    tokens = function(self, data)
      return openai.handlers.tokens(self, data)
    end,
    form_parameters = function(self, params, messages)
      return openai.handlers.form_parameters(self, params, messages)
    end,
    form_tools = function(self, tools)
      return openai.handlers.form_tools(self, tools)
    end,
    form_messages = function(self, messages)
      return openai.handlers.form_messages(self, messages)
    end,
    chat_output = function(self, data, tools)
      return openai.handlers.chat_output(self, data, tools)
    end,
    tools = {
      format_tool_calls = function(self, tools)
        return openai.handlers.tools.format_tool_calls(self, tools)
      end,
      output_response = function(self, tool_call, output)
        return openai.handlers.tools.output_response(self, tool_call, output)
      end,
    },
    on_exit = function(self, data)
      return openai.handlers.on_exit(self, data)
    end,
  },
  schema = {
    ---@type CodeCompanion.Schema
    model = {
      order = 1,
      mapping = "parameters",
      type = "enum",
      desc = "Malibu model ID (get an API key at https://malibu.tech/console/keys/?ref=ghcodecompanion).",
      default = "deepseek/deepseek-v4.1-flash",
      choices = {
        ["deepseek/deepseek-v4.1-flash"] = { opts = { can_use_tools = true, can_reason = true } },
        ["deepseek/deepseek-v4.1-flash-uncensored"] = { opts = { can_use_tools = true, can_reason = true } },
        ["deepseek/deepseek-v4.1-flash-uncensored-tee"] = { opts = { can_use_tools = true, can_reason = true } },
        ["zai-org/glm-5.3-flash-uncensored"] = { opts = { can_use_tools = true, can_reason = true } },
        ["moonshotai/kimi-k3.1-pro-uncensored"] = { opts = { can_use_tools = true, can_reason = true } },
        ["qwen-4-35b-a3b-uncensored"] = { opts = { can_use_tools = true } },
        ["claude-sonnet-5-5"] = { opts = { can_use_tools = true, can_reason = true, has_vision = true } },
        ["gpt-6.2-astra"] = { opts = { can_use_tools = true, can_reason = true, has_vision = true } },
      },
    },
    temperature = {
      order = 2,
      mapping = "parameters",
      type = "number",
      optional = true,
      default = 0.7,
      desc = "Sampling temperature between 0 and 2.",
      validate = function(n)
        return n >= 0 and n <= 2, "Must be between 0 and 2"
      end,
    },
    max_tokens = {
      order = 3,
      mapping = "parameters",
      type = "integer",
      optional = true,
      default = nil,
      desc = "Maximum number of tokens to generate.",
      validate = function(n)
        return n > 0, "Must be greater than 0"
      end,
    },
    top_p = {
      order = 4,
      mapping = "parameters",
      type = "number",
      optional = true,
      default = 1,
      desc = "Nucleus sampling threshold between 0 and 1.",
      validate = function(n)
        return n >= 0 and n <= 1, "Must be between 0 and 1"
      end,
    },
  },
}
