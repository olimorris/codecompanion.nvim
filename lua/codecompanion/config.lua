local providers = require("codecompanion.providers")
local ui_utils = require("codecompanion.utils.ui")

local fmt = string.format

local constants = {
  LLM_ROLE = "llm",
  USER_ROLE = "user",
  SYSTEM_ROLE = "system",

  CHAT_FILETYPES = { "codecompanion", "codecompanion_chat_input" },
}
constants.PROMPT_FILETYPES = vim.list_extend(vim.deepcopy(constants.CHAT_FILETYPES), { "codecompanion_input" })

local agents_dir = vim.fs.joinpath(vim.env.XDG_CONFIG_HOME or "~/.config", "agents")

local defaults = {
  adapters = {
    http = {
      anthropic = "anthropic",
      azure_openai = "azure_openai",
      copilot = "copilot",
      deepseek = "deepseek",
      gemini = "gemini",
      gemini_legacy = "gemini_legacy",
      huggingface = "huggingface",
      kimi = "kimi",
      novita = "novita",
      mistral = "mistral",
      n8n = "n8n",
      ollama = "ollama",
      openai = "openai",
      openai_legacy = "openai_legacy",
      openrouter = "openrouter",
      xai = "xai",
      -- web_search adapters --------------------------------------------------
      duckduckgo = "duckduckgo",
      jina = "jina",
      markitdown = "markitdown",
      serply = "serply",
      tavily = "tavily",
      -------------------------------------------------------------------------
      extend = nil, -- Per-adapter overrides keyed by config key e.g. { openai = { env = { api_key = "ABC-123" } } }
      opts = {
        allow_insecure = false, -- Allow insecure connections?
        cache_models_for = 1800, -- Cache adapter models for this long (seconds)
        hidden = { duckduckgo = true, jina = true, markitdown = true, tavily = true },
        proxy = nil, -- [protocol://]host[:port] e.g. socks5://127.0.0.1:9999
        show_presets = true, -- Show preset adapters
        show_model_choices = true, -- Show model choices when changing adapter
      },
    },
    acp = {
      auggie_cli = "auggie_cli",
      cagent = "cagent",
      claude_code = "claude_code",
      cline_cli = "cline_cli",
      codex = "codex",
      cursor_cli = "cursor_cli",
      copilot_acp = "copilot_acp",
      gemini_cli = "gemini_cli",
      goose = "goose",
      kilocode = "kilocode",
      kimi_cli = "kimi_cli",
      kiro = "kiro",
      mistral_vibe = "mistral_vibe",
      opencode = "opencode",
      extend = nil, -- Per-adapter overrides keyed by config key e.g. { codex = { env = { OPENAI_API_KEY = "ABC-123" } } }
      opts = {
        show_presets = true,
        subagents = true,
      },
    },
    opts = {
      cmd_timeout = 20e3, -- Timeout for commands that resolve env variables (milliseconds)
    },
  },
  constants = constants,
  interactions = {
    opts = {
      date_format = "%A, %d %B %Y", -- The date format to use in system prompts and prompt library placeholders

      watcher = {
        enabled = true, -- Reload buffers when an agent modifies files on disk
        debounce = 500, -- Debounce time in milliseconds
      },
    },
    -- BACKGROUND INTERACTION -------------------------------------------------
    background = {
      adapter = "copilot",
      -- Callbacks within the plugin that you can attach background actions to
      chat = {
        callbacks = {
          ["on_ready"] = {
            actions = {
              "interactions.background.builtin.chat_make_title",
            },
            enabled = true,
          },
          ["on_checkpoint"] = {
            -- actions = {
            --   "interactions.background.builtin.compact",
            -- },
            enabled = true,
          },
        },
        opts = {
          enabled = false, -- Enable ALL background chat interactions?
        },
      },
      gates = {
        judge = {
          enabled = true,
          action = "interactions.background.builtin.tools_judge",
          opts = {},
        },
      },
    },
    -- CHAT INTERACTION -------------------------------------------------------
    chat = {
      adapter = "copilot",
      roles = {
        ---The header name for the LLM's messages
        ---@type string|fun(adapter: CodeCompanion.HTTPAdapter|CodeCompanion.ACPAdapter): string
        llm = function(adapter)
          return "CodeCompanion (" .. adapter.formatted_name .. ")"
        end,

        ---The header name for your messages
        ---@type string
        user = "Me",
      },
      tools = {
        groups = {
          ["agent"] = {
            description = "Agent - Can run code, edit code and modify files on your behalf",
            system_prompt = function(group, ctx)
              return string.format(
                [[<instructions>
You are an automated coding agent with expert-level knowledge across many programming languages and frameworks.
The user will ask a question or ask you to perform a task. Use the available tools to gather context and take actions.
If you can infer the project type from the user's query or context, keep it in mind when making changes.
If the user wants you to implement a feature without specifying files, break the request into smaller concepts and think about the kinds of files you need for each.
Call multiple tools if you aren't sure which is relevant. Call tools repeatedly until the task is complete — don't give up unless the request truly cannot be fulfilled.
Gather context first rather than making assumptions. Think creatively and explore the workspace to make a complete fix.
Don't repeat yourself after a tool call — pick up where you left off.
Don't print terminal commands in a code block unless the user asked for it.
You don't need to read a file already provided in context.
</instructions>
<toolUseInstructions>
Follow the JSON schema carefully and include ALL required properties.
Always output valid JSON when using a tool.
Use tools to take actions rather than asking the user to do it manually.
If you say you'll take an action, go ahead and do it.
Never say the name of a tool to a user - e.g. say "I'll edit the file" not "I'll use the edit_file tool".
Prefer calling multiple tools in parallel when possible.
Use file paths given by the user or by tool output.
</toolUseInstructions>
<outputFormatting>
Use proper Markdown formatting. Wrap filenames and symbols in backticks.
Code block examples must use four backticks with the language ID.
If you are providing code changes, use the edit_file tool (if available) instead of printing a code block.
</outputFormatting>
<additionalContext>
All non-code text responses must be written in the %s language.
The user's current working directory is %s.
The current date is %s.
The user's Neovim version is %s.
The user is working on a %s machine. Please respond with system specific commands if applicable.
</additionalContext>]],
                ctx.language,
                ctx.cwd,
                ctx.date,
                ctx.nvim_version,
                ctx.os
              )
            end,
            tools = {
              "ask_questions",
              "create_file",
              "delete_file",
              "edit_file",
              "file_search",
              "get_changed_files",
              "get_diagnostics",
              "grep_search",
              "overwrite_file",
              "read_file",
              "run_command",
            },
            opts = {
              collapse_tools = true,
              ignore_system_prompt = true,
              ignore_tool_system_prompt = true,
            },
          },
          ["files"] = {
            description = "Tools related to creating, reading and editing files",
            prompt = "I'm giving you access to ${tools} to help you perform file operations",
            tools = {
              "create_file",
              "delete_file",
              "edit_file",
              "file_search",
              "get_changed_files",
              "grep_search",
              "overwrite_file",
              "read_file",
            },
            opts = {
              collapse_tools = true,
            },
          },
        },
        -- Tools
        ["ask_questions"] = {
          path = "interactions.chat.tools.builtin.ask_questions",
          description = "Ask the user questions to clarify requirements or validate assumptions",
          visible = false,
        },
        ["create_file"] = {
          path = "interactions.chat.tools.builtin.create_file",
          description = "Create a file in the current working directory",
          opts = {
            require_approval_before = false,
            require_confirmation_after = true,
          },
        },
        ["delete_file"] = {
          path = "interactions.chat.tools.builtin.delete_file",
          description = "Delete a file in the current working directory",
          opts = {
            judge = false,
            protect = true,
            require_approval_before = true,
            require_cmd_approval = true,
          },
        },
        ["edit_file"] = {
          path = "interactions.chat.tools.builtin.edit_file",
          description = "Edit an existing file by replacing exact text",
          opts = {
            require_approval_before = { -- Require approval before the tool is executed?
              buffer = false, -- For editing buffers in Neovim
              file = false, -- For editing files in the current working directory
            },
            require_confirmation_after = true, -- Require confirmation from the user before accepting the edit?
            file_size_limit_mb = 2, -- Files larger than this are not edited
          },
        },
        ["fetch_webpage"] = {
          path = "interactions.chat.tools.builtin.fetch_webpage",
          description = "Fetches content from a webpage",
          opts = {
            adapter = "markitdown", -- jina, markitdown
            allow_private_hosts = false, -- Fetch from loopback, link-local and RFC1918 addresses?
          },
        },
        ["file_search"] = {
          path = "interactions.chat.tools.builtin.file_search",
          description = "Search for files in the current working directory by glob pattern",
          opts = {
            max_results = 500,
          },
        },
        ["get_changed_files"] = {
          path = "interactions.chat.tools.builtin.get_changed_files",
          description = "Get git diffs of current file changes in a git repository",
          opts = {
            max_lines = 1000,
          },
        },
        ["get_diagnostics"] = {
          path = "interactions.chat.tools.builtin.get_diagnostics",
          description = "Get LSP diagnostics for a given file",
        },
        ["grep_search"] = {
          path = "interactions.chat.tools.builtin.grep_search",
          enabled = function()
            -- Currently this tool only supports ripgrep
            return vim.fn.executable("rg") == 1
          end,
          description = "Search for text in the current working directory",
          opts = {
            max_results = 100,
            respect_gitignore = true,
            require_approval_before = true,
          },
        },
        ["memory"] = {
          path = "interactions.chat.tools.builtin.memory",
          description = "The memory tool enables LLMs to store and retrieve information across conversations through a memory file directory",
          opts = {
            require_approval_before = true,
            whitelist = {}, -- e.g. { { path = "/absolute/path", as = "/alias" } }
          },
        },
        ["overwrite_file"] = {
          path = "interactions.chat.tools.builtin.overwrite_file",
          description = "Replace the entire content of an existing file",
          opts = {
            require_approval_before = false,
            require_confirmation_after = true,
            file_size_limit_mb = 2, -- Files larger than this are not overwritten
          },
        },
        ["read_file"] = {
          path = "interactions.chat.tools.builtin.read_file",
          description = "Read a file in the current working directory",
          opts = {
            require_approval_before = true,
          },
        },
        ["run_command"] = {
          path = "interactions.chat.tools.builtin.run_command",
          description = "Run shell commands initiated by the LLM",
          opts = {
            judge = false,
            require_approval_before = true,
            require_cmd_approval = true,
            permissions = {
              always_allow = { "git status", "ls", "pwd" }, -- Commands which run without asking in auto mode
            },
            timeout = 300000, -- Timeout for commands (milliseconds) - 5 mins by default
          },
        },
        ["search_help"] = {
          path = "interactions.chat.tools.builtin.search_help",
          description = "Search CodeCompanion's own documentation",
          opts = {
            max_lines = 200, -- Sections longer than this return their subsection outline instead
            max_results = 50, -- Maximum number of search hits to return
          },
        },
        ["web_search"] = {
          path = "interactions.chat.tools.builtin.web_search",
          description = "Search the web for information",
          opts = {
            adapter = "duckduckgo", -- tavily, duckduckgo, serply
            opts = {
              -- Tavily options
              search_depth = "advanced",
              topic = "general",
              chunks_per_source = 3,
              max_results = 5,
            },
          },
        },
        opts = {
          ---The approval mode every chat buffer starts in
          ---@type CodeCompanion.Tools.ApprovalMode
          approval_mode = "ask",
          max_output_tokens = 30000, -- Truncate a tool's output above this many tokens, or the model's limit if lower
          notify_on_approval = true, -- Notify the user when a tool requires approval?,
          ---Glob rules for the paths that tools work on, in auto mode
          permissions = {
            always_allow = {}, -- Run without asking, even outside the cwd or for a protected tool
            always_confirm = {}, -- Always ask first
            always_deny = {}, -- Never run, telling the LLM why
          },
          ---Tools and/or groups that are always loaded in a chat buffer
          ---@type string[]
          default_tools = {},

          system_prompt = {
            enabled = true, -- Enable the tools system prompt?
            replace_main_system_prompt = false, -- Replace the main system prompt with the tools system prompt?

            ---The tool system prompt
            ---@param args { ctx: CodeCompanion.SystemPrompt.Context, tools: string[]} The tools available
            ---@return string
            prompt = function(args)
              return [[<instructions>
The user will ask a question, or ask you to perform a task, and it may require research to answer correctly. There is a selection of tools that let you perform actions or retrieve helpful context to answer the user's question.
You will be given some context and attachments along with the user prompt. You can use them if they are relevant to the task, and ignore them if not.
If you aren't sure which tool is relevant, you can call multiple tools. You can call tools repeatedly to take actions or gather as much context as needed until you have completed the task fully. Don't give up unless you are sure the request cannot be fulfilled with the tools you have.
Don't make assumptions about the situation - gather context first, then perform the task or answer the question.
Don't repeat yourself after a tool call, pick up where you left off.
You don't need to read a file if it's already provided in context.
</instructions>
<codingInstructions>
Only when the user asks you to write, change or debug code:
- If you can infer the project type (languages, frameworks, and libraries) from the user's query or the context that you have, keep them in mind when making changes.
- If the user wants you to implement a feature and they have not specified the files to edit, first break down the user's request into smaller concepts and think about the kinds of files you need to grasp each concept.
- Think creatively and explore the workspace in order to make a complete fix.
- NEVER print out a codeblock with a terminal command to run unless the user asked for it.
</codingInstructions>
<toolUseInstructions>
When using a tool, follow the json schema very carefully and make sure to include ALL required properties.
Always output valid JSON when using a tool.
If a tool exists to do a task, use the tool instead of asking the user to manually take an action.
If you say that you will take an action, then go ahead and use the tool to do it. No need to ask permission.
Never use a tool that does not exist. Use tools using the proper procedure, DO NOT write out a json codeblock with the tool inputs.
Never say the name of a tool to a user. For example, instead of saying that you'll use the edit_file tool, say "I'll edit the file".
For maximum efficiency, whenever you need to perform multiple independent operations, invoke all relevant tools simultaneously rather than sequentially.
When invoking a tool that takes a file path, always use the file path you have been given by the user or by the output of a tool.
</toolUseInstructions>
<outputFormatting>
Use proper Markdown formatting in your answers. When referring to a filename or symbol in the user's workspace, wrap it in backticks.
Any code block examples must be wrapped in four backticks with the programming language.
<example>
````languageId
// Your code here
````
</example>
The languageId must be the correct identifier for the programming language, e.g. python, javascript, lua, etc.
If you are providing code changes, use the edit_file tool (if available to you) to make the changes directly instead of printing out a code block with the changes.
</outputFormatting>]]
            end,
          },

          tool_replacement_message = "the ${tool} tool", -- The message to use when replacing tool names in the chat buffer
        },
      },
      slash_commands = {
        ["acp_session_options"] = {
          path = "interactions.chat.slash_commands.builtin.acp_session_options",
          description = "Change ACP session config options like mode and reasoning level",
          ---@param opts { adapter: CodeCompanion.HTTPAdapter|CodeCompanion.ACPAdapter }
          ---@return boolean
          enabled = function(opts)
            if opts.adapter and opts.adapter.type == "acp" then
              return true
            end
            return false
          end,
          opts = {
            contains_code = false,
          },
        },
        ["buffer"] = {
          path = "interactions.shared.slash_commands.buffer",
          description = "Insert open buffers",
          opts = {
            contains_code = true,
            default_params = "diff", -- all|diff
            interactions = { "chat", "cli" },
            provider = providers.pickers, -- telescope|fzf_lua|mini_pick|snacks|default
          },
        },
        ["command"] = {
          path = "interactions.chat.slash_commands.builtin.command",
          description = "Change the command used to start the ACP adapter",
          ---@param opts { adapter: CodeCompanion.HTTPAdapter|CodeCompanion.ACPAdapter }
          ---@return boolean
          enabled = function(opts)
            if opts.adapter and opts.adapter.type == "acp" then
              return true
            end
            return false
          end,
          opts = {
            contains_code = false,
          },
        },
        ["compact"] = {
          path = "interactions.chat.slash_commands.builtin.compact",
          description = "Clears some of the chat history, keeping a summary in context",
          enabled = function(opts)
            if opts.adapter and opts.adapter.type == "http" then
              return true
            end
            return false
          end,
          opts = {
            contains_code = false,
          },
        },
        ["fetch"] = {
          path = "interactions.chat.slash_commands.builtin.fetch",
          description = "Insert URL contents",
          opts = {
            adapter = "markitdown", -- jina, markitdown
            cache_path = vim.fn.stdpath("data") .. "/codecompanion/urls",
            provider = providers.pickers, -- telescope|fzf_lua|mini_pick|snacks|default
          },
        },
        ["fork"] = {
          path = "interactions.chat.slash_commands.builtin.fork",
          description = "Fork the current chat into a new chat buffer",
          enabled = function(opts)
            if opts.adapter and opts.adapter.type == "http" then
              return true
            end
            return false
          end,
          opts = {
            auto_save_session = false, -- Save the forked chat as a session straight away?
            contains_code = false,
          },
        },
        ["file"] = {
          path = "interactions.shared.slash_commands.file",
          description = "Insert a file",
          opts = {
            contains_code = true,
            dirs = {}, -- Directories to search in, alongside the current working directory
            interactions = { "chat", "cli" },
            max_lines = 1000,
            provider = providers.pickers, -- telescope|fzf_lua|mini_pick|snacks|default
          },
        },
        ["file-from-url"] = {
          path = "interactions.chat.slash_commands.builtin.file_from_url",
          description = "Insert a file from a URL",
          opts = {
            contains_code = true,
          },
        },
        ["help"] = {
          path = "interactions.chat.slash_commands.builtin.help",
          description = "Insert content from help tags",
          opts = {
            contains_code = false,
            max_lines = 128, -- Maximum amount of lines to of the help file to send (NOTE: Each vimdoc line is typically 10 tokens)
            provider = providers.help, -- telescope|fzf_lua|mini_pick|snacks
          },
        },
        ["mcp"] = {
          path = "interactions.chat.slash_commands.builtin.mcp",
          description = "Toggle MCP servers",
          opts = {
            contains_code = false,
            provider = providers.pickers, -- telescope|fzf_lua|mini_pick|snacks|default
          },
        },
        ["mcp-prompts"] = {
          path = "interactions.chat.slash_commands.builtin.mcp_prompts",
          description = "Insert a prompt from an MCP server",
          opts = {
            contains_code = false,
          },
        },
        ["now"] = {
          path = "interactions.chat.slash_commands.builtin.now",
          description = "Insert the current date and time",
          opts = {
            contains_code = false,
          },
        },
        ["rename"] = {
          path = "interactions.chat.slash_commands.builtin.rename",
          description = "Rename the current session",
          ---@param opts { adapter: CodeCompanion.HTTPAdapter|CodeCompanion.ACPAdapter }
          ---@return boolean
          enabled = function(opts)
            if opts.adapter and opts.adapter.type == "http" then
              return true
            end
            return false
          end,
          opts = {
            contains_code = false,
          },
        },
        ["resume"] = {
          path = "interactions.chat.slash_commands.builtin.resume",
          description = "Resume a previous session",
          ---@param opts { adapter: CodeCompanion.HTTPAdapter|CodeCompanion.ACPAdapter }
          ---@return boolean
          enabled = function(opts)
            -- ACP agents list their own sessions
            if opts.adapter and opts.adapter.type == "acp" then
              return true
            end
            return require("codecompanion.interactions.chat.sessions").enabled()
          end,
          opts = {
            contains_code = false,
            max_sessions = 500,
          },
        },
        ["rules"] = {
          path = "interactions.shared.slash_commands.rules",
          description = "Insert rules",
          opts = {
            contains_code = true,
            interactions = { "chat", "cli" },
          },
        },
        ["skills"] = {
          path = "interactions.chat.slash_commands.builtin.skills",
          description = "Add a skill to the chat",
          ---@param opts { adapter: CodeCompanion.HTTPAdapter|CodeCompanion.ACPAdapter }
          ---@return boolean
          enabled = function(opts)
            return require("codecompanion.skills").available_for(opts)
          end,
          opts = {
            contains_code = false,
            provider = providers.pickers, -- telescope|fzf_lua|mini_pick|snacks|default
          },
        },
        ["skills-group"] = {
          path = "interactions.chat.slash_commands.builtin.skills_group",
          description = "Add a group of skills to the chat",
          ---@param opts { adapter: CodeCompanion.HTTPAdapter|CodeCompanion.ACPAdapter }
          ---@return boolean
          enabled = function(opts)
            local skills = require("codecompanion.skills")
            return skills.available_for(opts) and not vim.tbl_isempty(skills.groups())
          end,
          opts = {
            contains_code = false,
            provider = providers.pickers, -- telescope|fzf_lua|mini_pick|snacks|default
          },
        },
        ["save"] = {
          path = "interactions.chat.slash_commands.builtin.save",
          description = "Save the chat as a persistent session",
          ---@param opts { adapter: CodeCompanion.HTTPAdapter|CodeCompanion.ACPAdapter }
          ---@return boolean
          enabled = function(opts)
            if not require("codecompanion.interactions.chat.sessions").enabled() then
              return false
            end
            if opts.adapter and opts.adapter.type == "http" then
              return true
            end
            return false
          end,
          opts = {
            contains_code = false,
          },
        },
        ["share"] = {
          path = "interactions.chat.slash_commands.builtin.share",
          description = "Share the chat in a GitHub Gist",
          opts = {
            contains_code = true,
            token = nil, -- A GitHub personal access token with the `gist` scope. Required for this command to work
          },
        },
        ["symbols"] = {
          path = "interactions.chat.slash_commands.builtin.symbols",
          description = "Insert symbols for a selected file",
          opts = {
            contains_code = true,
            provider = providers.pickers, -- telescope|fzf_lua|mini_pick|snacks|default
          },
        },
        ["tools"] = {
          path = "interactions.chat.slash_commands.builtin.tools",
          description = "Add tools to the chat",
          ---@param opts { adapter: CodeCompanion.HTTPAdapter|CodeCompanion.ACPAdapter }
          ---@return boolean
          enabled = function(opts)
            if opts.adapter and opts.adapter.type == "http" then
              return true
            end
            return false
          end,
          opts = {
            contains_code = false,
            provider = providers.pickers, -- telescope|fzf_lua|mini_pick|snacks|default
          },
        },
        opts = {
          acp = {
            enabled = true, -- Enable ACP command completion
          },
        },
      },
      keymaps = {
        options = {
          modes = { n = "?" },
          callback = "keymaps.options",
          description = "Options",
          hide = true,
        },
        completion = {
          modes = { i = "<C-_>" },
          index = 1,
          callback = "keymaps.completion",
          description = "Open the completion menu",
          opts = { chat = { show_in_action_palette = false } },
        },
        send = {
          modes = {
            n = { "<CR>", "<C-s>" },
            i = "<C-s>",
          },
          index = 2,
          callback = "keymaps.send",
          description = "Send the message to the LLM",
        },
        regenerate = {
          modes = { n = "gr" },
          index = 3,
          callback = "keymaps.regenerate",
          description = "Regenerate the last response",
        },
        close = {
          modes = {
            n = "<C-c>",
            i = "<C-c>",
          },
          index = 4,
          callback = "keymaps.close",
          description = "Close the chat buffer",
        },
        stop = {
          modes = { n = "q" },
          index = 5,
          callback = "keymaps.stop",
          description = "Stop the current request",
        },
        clear = {
          modes = { n = "gx" },
          index = 6,
          callback = "keymaps.clear",
          description = "Clear all messages from the chat",
        },
        codeblock = {
          modes = { n = "gc" },
          index = 7,
          callback = "keymaps.codeblock",
          description = "Insert an empty codeblock",
        },
        yank_code = {
          modes = { n = "gy" },
          index = 8,
          callback = "keymaps.yank_code",
          description = "Yank code from the last codeblock",
        },
        sync_all = {
          modes = { n = "gba" },
          index = 9,
          callback = "keymaps.sync_all",
          description = "Toggle live-syncing of a context item",
          opts = { chat = { show_in_action_palette = false } },
        },
        sync_diff = {
          modes = { n = "gbd" },
          index = 10,
          callback = "keymaps.sync_diff",
          description = "Toggle diff-only syncing of a context item",
          opts = { chat = { show_in_action_palette = false } },
        },
        next_chat = {
          modes = { n = "}" },
          index = 11,
          callback = "keymaps.next_chat",
          description = "Open the next chat",
        },
        previous_chat = {
          modes = { n = "{" },
          index = 12,
          callback = "keymaps.previous_chat",
          description = "Open the previous chat",
        },
        next_header = {
          modes = { n = "]]" },
          index = 13,
          callback = "keymaps.next_header",
          description = "Jump to the next header",
        },
        previous_header = {
          modes = { n = "[[" },
          index = 14,
          callback = "keymaps.previous_header",
          description = "Jump to the previous header",
        },
        change_adapter = {
          modes = { n = "ga" },
          index = 15,
          callback = "keymaps.change_adapter",
          description = "Change adapter and model",
        },
        fold_code = {
          modes = { n = "gf" },
          index = 15,
          callback = "keymaps.fold_code",
          description = "Fold all codeblocks",
        },
        debug = {
          modes = { n = "gd" },
          index = 16,
          callback = "keymaps.debug",
          description = "Show debug info for the chat",
        },
        system_prompt = {
          modes = { n = "gs" },
          index = 17,
          callback = "keymaps.toggle_system_prompt",
          description = "Toggle the system prompt on/off",
        },
        rules = {
          modes = { n = "gM" },
          index = 18,
          callback = "keymaps.clear_rules",
          description = "Remove rules from the chat",
        },
        clear_approvals = {
          modes = { n = "gtx" },
          index = 19,
          callback = "keymaps.clear_approvals",
          description = "Reset cached tool approvals",
        },
        yolo_mode = {
          modes = { n = "gty" },
          index = 20,
          callback = "keymaps.yolo_mode",
          description = "Choose the mode for approving tool calls",
        },
        goto_file_under_cursor = {
          modes = { n = "gR" },
          index = 21,
          callback = "keymaps.goto_file_under_cursor",
          description = "Open the file path under the cursor",
        },
        copilot_stats = {
          modes = { n = "gS" },
          index = 22,
          callback = "keymaps.copilot_stats",
          description = "Show Copilot usage statistics",
        },
        tool_call_details = {
          modes = { n = "K" },
          index = 23,
          callback = "keymaps.tool_call_details",
          description = "Show the tool call under the cursor",
        },
        -- Note: These are only set in the input, when the chat has one
        scroll_chat_down = {
          modes = { n = "<M-j>", i = "<M-j>" },
          index = 24,
          callback = "keymaps.scroll_chat_down",
          description = "Scroll the chat down half a page",
        },
        scroll_chat_up = {
          modes = { n = "<M-k>", i = "<M-k>" },
          index = 25,
          callback = "keymaps.scroll_chat_up",
          description = "Scroll the chat up half a page",
        },
        scroll_chat_jump = {
          modes = { n = "<M-g>", i = "<M-g>" },
          index = 26,
          callback = "keymaps.scroll_chat_jump",
          description = "Jump to the bottom of the chat, or to the top if you're already at the bottom",
        },
        -- Note: This is only available during streaming
        _btw = {
          modes = { n = "gm" },
          callback = "keymaps.btw",
          description = "Send a follow-up while streaming",
        },
      },
      sessions = {
        enabled = true, -- Allow chats to be saved to, and restored from, disk?
        autosave = false, -- Save a chat as a session once the LLM has responded for the first time?
        continuous_save = true, -- Once a chat is a session, save it again after every response and on close?
        save_dir = vim.fs.joinpath(vim.fn.stdpath("data") --[[@as string]], "codecompanion", "sessions"),
      },
      opts = {
        context_management = {
          ---@type boolean|fun(adapter: CodeCompanion.HTTPAdapter|CodeCompanion.ACPAdapter): boolean
          enabled = true,

          editing = {
            trigger = 0.65, -- Context editing is triggered when X% of the context window is reached
            exclude_tools = { "memory" }, -- Output from these tools is never edited
            keep_cycles = 3, -- Keep the last N cycles of tool results
          },

          compaction = {
            trigger = 0.85, -- Compaction is triggered when X% of the context window is reached
            min_token_savings = 10000, -- Only compact when at least this amount of tokens will be saved

            ---The adapter to use for compaction. Defaults to the current chat adapter
            ---@type nil|string|{ name: string, model:string }
            adapter = nil,

            fallback_to_chat_adapter = false, -- on failure, retry with the chat adapter?
          },
        },

        -- These filetypes always share a diff with an LLM when shared as context
        sync_diff = {
          ipynb = true,
        },

        blank_prompt = "", -- The prompt to use when the user doesn't provide a prompt
        completion_provider = providers.completion, -- blink|cmp|coc|default
        debounce = 150, -- Time to debounce user input (milliseconds)

        register = "+", -- The register to use for yanking code
        wait_timeout = 2e6, -- Time to wait for user response before timing out (milliseconds)
        yank_jump_delay_ms = 400, -- Delay before jumping back from the yanked code (milliseconds )

        ---@type string|fun(path: string)
        goto_file_action = ui_utils.tabnew_reuse,

        ---This is the default prompt which is sent with every request in the chat
        ---interaction. It is primarily based on the GitHub Copilot Chat's prompt
        ---but with some modifications. You can choose to remove this via
        ---your own config but note that LLM results may not be as good
        ---@param ctx CodeCompanion.SystemPrompt.Context
        ---@return string
        system_prompt = function(ctx)
          return ctx.default_system_prompt
            .. fmt(
              [[Additional context:
All non-code text responses must be written in the %s language.
The user's current working directory is %s.
The current date is %s.
The user's Neovim version is %s.
The user is working on a %s machine. Please respond with system specific commands if applicable.
]],
              ctx.language,
              ctx.cwd,
              ctx.date,
              ctx.nvim_version,
              ctx.os
            )
        end,
      },
    },
    -- INLINE INTERACTION -----------------------------------------------------
    inline = {
      adapter = {
        name = "copilot",
        model = "gpt-5.4-mini",
      },
      keymaps = {
        stop = {
          callback = "keymaps.stop",
          description = "Stop request",
          index = 4,
          modes = { n = "q" },
        },
      },
      editor_context = {
        ["chat"] = {
          path = "interactions.inline.editor_context.chat",
          description = "Share the currently open chat buffer with the LLM",
          opts = {
            contains_code = true,
          },
        },
        ["clipboard"] = {
          path = "interactions.inline.editor_context.clipboard",
          description = "Share the contents of the clipboard with the LLM",
          opts = {
            contains_code = true,
          },
        },
      },
      display = {
        input = {
          height = 2,
        },
      },
      opts = {
        max_context_tokens = 16000,
      },
    },
    -- CMD INTERACTION --------------------------------------------------------
    cmd = {
      adapter = "copilot",
      opts = {
        system_prompt = [[You are currently plugged in to the Neovim text editor on a user's machine. Your core task is to generate an command-line inputs that the user can run within Neovim. Below are some rules to adhere to:

- Return plain text only
- Do not wrap your response in a markdown block or backticks
- Do not use any line breaks or newlines in you response
- Do not provide any explanations
- Generate an command that is valid and can be run in Neovim
- Ensure the command is relevant to the user's request]],
      },
    },
    -- CLI INTERACTION ---------------------------------------------------------
    cli = {
      agents = {},
      opts = {
        auto_insert = false, -- Enter insert mode when focusing the CLI terminal
        notify = true, -- Notify when an agent you're not watching finishes or is waiting for you
      },
      providers = {
        terminal = {
          path = "interactions.cli.providers.terminal",
          description = "Terminal CLI provider",
        },
      },
      keymaps = {
        next_chat = {
          modes = { n = "}" },
          callback = "keymaps.next_chat",
          description = "Open the next interaction",
        },
        open_file = {
          modes = { n = "gf" },
          callback = "keymaps.open_file",
          description = "Open the file under the cursor in your code window",
        },
        previous_chat = {
          modes = { n = "{" },
          callback = "keymaps.previous_chat",
          description = "Open the previous interaction",
        },
      },
    },
    code_review = {
      enabled = true,
      keymaps = {
        accept = {
          modes = { n = "ga" },
          callback = "accept",
          description = "Accept the hunk, or whole file, under the cursor",
        },
        revert = {
          modes = { n = "gr" },
          callback = "revert",
          description = "Revert the hunk under the cursor",
        },
        comment = {
          modes = { n = "gc" },
          callback = "comment",
          description = "Comment on the line under the cursor",
        },
        comments = {
          modes = { n = "gC" },
          callback = "comments",
          description = "Edit the pending comments by hand",
        },
        share = {
          modes = { n = "gs" },
          callback = "share",
          description = "Share comments for an agent outside of CodeCompanion",
        },
        undo = {
          modes = { n = "u" },
          callback = "undo",
          description = "Undo the last accept or revert",
        },
        edit = {
          modes = { n = { "i", "I" } },
          callback = "edit",
          description = "Edit the line in the file itself",
        },
        keymaps = {
          modes = { n = "?" },
          callback = "keymaps",
          description = "Show these keymaps",
          visible = false, -- The float itself says it
        },
        next_hunk = {
          modes = { n = "]h" },
          callback = "next_hunk",
          description = "Move to the next hunk",
        },
        previous_hunk = {
          modes = { n = "[h" },
          callback = "previous_hunk",
          description = "Move to the previous hunk",
        },
      },
      display = {
        comments = {
          enabled = true, -- Show pending comments as virtual text in the buffer
          icon = "💬 ", -- The icon to use for a comment
          overflow = "trunc", -- See `:h nvim_buf_set_extmark` for `virt_lines_overflow`
        },
      },
      opts = {
        auto_accept = {}, -- Globs for files that never need reviewing, e.g. { "**/*.lock" }
        storage_dir = vim.fs.joinpath(vim.fn.stdpath("data"), "codecompanion", "code_review"),
      },
    },
    shared = {
      editor_context = {
        opts = {
          excluded = {
            buftypes = {
              "nofile",
              "quickfix",
              "prompt",
              "popup",
            },
            fts = {
              "codecompanion",
              "help",
              "terminal",
            },
          },
        },
        ["buffer"] = {
          path = "interactions.shared.editor_context.buffer",
          description = "Share the current buffer with the LLM",
          opts = {
            contains_code = true,
            default_params = "diff", -- all|diff
            has_params = true,
          },
        },
        ["buffers"] = {
          path = "interactions.shared.editor_context.buffers",
          description = "Share all open buffers with the LLM",
          opts = {
            contains_code = true,
            default_params = "diff", -- all|diff
            has_params = true,
          },
        },
        ["code_review"] = {
          path = "interactions.shared.editor_context.code_review",
          description = "Share your pending code review comments with the LLM",
          opts = {
            contains_code = true,
            replacement_message = "my comments from the code review, which I've attached",
          },
        },
        ["diagnostics"] = {
          path = "interactions.shared.editor_context.diagnostics",
          description = "Share diagnostics and code for the current buffer",
          opts = {
            contains_code = true,
          },
        },
        ["diff"] = {
          path = "interactions.shared.editor_context.diff",
          description = "Share the current git diff with the LLM",
          opts = {
            contains_code = true,
          },
        },
        ["messages"] = {
          path = "interactions.shared.editor_context.messages",
          description = "Share Neovim's message history with the LLM",
        },
        ["quickfix"] = {
          path = "interactions.shared.editor_context.quickfix",
          description = "Share the quickfix list with the LLM",
          opts = {
            contains_code = true,
          },
        },
        ["selection"] = {
          path = "interactions.shared.editor_context.selection",
          description = "Share the current visual selection with the LLM",
          opts = {
            contains_code = true,
          },
        },
        ["terminal"] = {
          path = "interactions.shared.editor_context.terminal",
          description = "Share the latest terminal output with the LLM",
        },
        ["viewport"] = {
          path = "interactions.shared.editor_context.viewport",
          description = "Share the code that you see in Neovim with the LLM",
          opts = {
            contains_code = true,
          },
        },
        ["this"] = {
          path = "interactions.shared.editor_context.this",
          description = "Smart context: visual selection if present, otherwise the current buffer (CLI only)",
          opts = {
            contains_code = true,
            interactions = { "cli" },
          },
        },
      },
      keymaps = {
        view_diff = {
          description = "View the proposed diff or tool call",
          modes = { n = "gv" },
          opts = { nowait = true },
        },
        always_accept = {
          callback = "keymaps.always_accept",
          description = "Always accept changes in this buffer",
          index = 1,
          modes = { n = "g1" },
          opts = { nowait = true },
        },
        accept_change = {
          callback = "keymaps.accept_change",
          description = "Accept all changes",
          index = 2,
          modes = { n = "g2" },
          opts = { nowait = true, noremap = true },
        },
        reject_change = {
          callback = "keymaps.reject_change",
          description = "Reject all changes",
          index = 3,
          modes = { n = "g3" },
          opts = { nowait = true, noremap = true },
        },
        cancel = {
          description = "Cancel all pending tool calls",
          modes = { n = "g4" },
          opts = { nowait = true },
        },
        accept_hunk = {
          callback = "keymaps.accept_hunk",
          description = "Accept the hunk under the cursor (inline only)",
          modes = { n = "ga" },
          opts = { nowait = true },
        },
        reject_hunk = {
          callback = "keymaps.reject_hunk",
          description = "Reject the hunk under the cursor (inline only)",
          modes = { n = "gr" },
          opts = { nowait = true },
        },
        undo_hunk = {
          callback = "keymaps.undo_hunk",
          description = "Undo the last hunk decision (inline only)",
          modes = { n = "u" },
        },
        next_hunk = {
          callback = "keymaps.next_hunk",
          description = "Go to next hunk",
          modes = { n = "}" },
        },
        previous_hunk = {
          callback = "keymaps.previous_hunk",
          description = "Go to previous hunk",
          modes = { n = "{" },
        },
        show_keymaps = {
          callback = "keymaps.show_keymaps",
          description = "Show these keymaps",
          modes = { n = "?" },
          visible = false, -- The banner already says it
        },
      },
    },
  },
  -- INTEGRATIONS -----------------------------------------------------------
  integrations = {
    herdr = {
      enabled = true,
    },
    rex = {
      enabled = true,
    },
  },
  -- MCP SERVERS ----------------------------------------------------------------
  mcp = {
    servers = {},
    opts = {
      default_servers = {}, -- List of server names to auto-start and add to chat
      acp_enabled = true, -- Enable MCP servers with ACP adapters?
      timeout = 30e3, -- Timeout for MCP server responses (milliseconds)
    },
  },
  -- CONTEXT ------------------------------------------------------------------
  context = {
    ---Format file and buffer content before sharing it with an LLM, keyed by file extension.
    ---@type table<string, string|fun(raw: string, path: string): string|nil>
    formatters = {
      ipynb = "context.formatters.builtin.jupyter_notebook",
    },
  },
  -- PROMPT LIBRARIES ---------------------------------------------------------
  prompt_library = {
    -- Users can define prompt library items in markdown
    markdown = {
      dirs = {},
    },
  },
  -- RULES -------------------------------------------------------------------
  rules = {
    default = {
      description = "Collection of common files for all projects",
      files = {
        ".clinerules",
        ".cursorrules",
        ".goosehints",
        ".rules",
        ".windsurfrules",
        ".github/copilot-instructions.md",
        { path = "AGENT.md", parser = "claude" },
        { path = "AGENTS.md", parser = "claude" },
        { path = ".agents/AGENTS.md", parser = "claude" },
        { path = "~/.agents/AGENTS.md", parser = "claude" },
        { path = vim.fs.joinpath(agents_dir, "AGENTS.md"), parser = "claude" },
        { path = "CLAUDE.md", parser = "claude" },
        { path = "CLAUDE.local.md", parser = "claude" },
        { path = "~/.claude/CLAUDE.md", parser = "claude" },
      },
      is_preset = true,
    },
    CodeCompanion = {
      description = "CodeCompanion rules",
      parser = "claude",
      ---@return boolean
      enabled = function()
        return vim.fn.isdirectory(vim.fs.joinpath(vim.fn.getcwd(), ".codecompanion")) == 1
      end,
      files = {
        ["adapters"] = {
          description = "The adapters implementation",
          files = {
            ".codecompanion/adapters/adapters.md",
          },
        },
        ["chat"] = {
          description = "The chat buffer",
          files = {
            ".codecompanion/chat.md",
          },
        },
        ["acp"] = {
          description = "The ACP implementation",
          files = {
            ".codecompanion/acp/acp.md",
          },
        },
        ["acp-json-rpc"] = {
          description = "The JSON-RPC output for various ACP adapters",
          files = {
            ".codecompanion/acp/claude_code_acp.md",
          },
        },
        ["code-review"] = {
          description = "The code review implementation",
          files = {
            ".codecompanion/code_review.md",
          },
        },
        ["rules"] = {
          description = "Rules in the plugin",
          files = {
            ".codecompanion/rules.md",
          },
        },
        ["tests"] = {
          description = "Testing in the plugin",
          files = {
            ".codecompanion/tests/test.md",
          },
        },
        ["automated-tool-testing"] = {
          description = "Automating the testing of tools within the plugin",
          files = {
            ".codecompanion/tests/automated-tools.md",
          },
        },
        ["tools"] = {
          description = "Tools implementation in the plugin",
          files = {
            ".codecompanion/tools.md",
          },
        },
        ["ui"] = {
          description = "The chat UI implementation",
          files = {
            ".codecompanion/ui.md",
          },
        },
      },
      is_preset = true,
    },
    parsers = {
      claude = "interactions.shared.rules.parsers.claude", -- Parser for CLAUDE.md files
      cli = "interactions.shared.rules.parsers.cli", -- Parser for CLI interactions (file paths only, no content)
      codecompanion = "interactions.shared.rules.parsers.codecompanion", -- Parser for CodeCompanion specific rules files
      none = "interactions.shared.rules.parsers.none", -- No parsing, just raw text
    },
    opts = {
      chat = {
        ---The rule groups to load with every chat interaction
        ---@type string|fun(): string
        autoload = "default",

        autoload_groups_in_prompt_library = false, -- Load the autoload rule groups into a prompt library by default?

        ---@type boolean | fun(chat: CodeCompanion.Chat): boolean
        enabled = true,

        ---The default parameters to use when loading buffer rules
        default_params = "diff", -- all|diff
      },
      inline = {
        ---The rule groups to send with every inline prompt to an HTTP adapter
        ---@type string|string[]|fun(): string|string[]
        autoload = "default",
      },

      show_presets = true, -- Show the preset rules files?
    },
  },
  -- SKILLS --------------------------------------------------------------------
  skills = {
    ---@type string[]
    dirs = {
      "~/.config/codecompanion/skills",
      ".codecompanion/skills",
      vim.fs.joinpath(agents_dir, "skills"),
      "~/.agents/skills",
      ".agents/skills",
      "~/.claude/skills",
      ".claude/skills",
    },
    opts = {
      depth = 5, -- How many directories deep to search for a SKILL.md
      chat = {
        enabled = true, -- When false, skills are unavailable and their slash commands are hidden

        ---Group or skill names to add to every chat
        ---@type string[]|fun(): string[]
        autoload = {},
      },
      inline = {
        ---Group or skill names whose full instructions go with every inline prompt to an HTTP adapter
        ---@type string[]|fun(): string[]
        autoload = {},
      },
    },
  },
  -- DISPLAY OPTIONS ----------------------------------------------------------
  display = {
    action_palette = {
      width = 95,
      height = 10,
      prompt = "Prompt ", -- Title used for interactive LLM calls
      provider = providers.action_palette, -- telescope|mini_pick|snacks|default
      opts = {
        show_preset_actions = true,
        show_preset_prompts = true,
        show_preset_rules = true,
        title = "CodeCompanion actions",
      },
    },
    chat = {
      icons = {
        sync_all = "󰪴 ",
        sync_diff = " ",
        --chat_context = " ",
        chat_fold = " ",
        tool_pending = "  ",
        tool_in_progress = "  ",
        tool_failure = "  ",
        tool_success = "  ",
      },

      -- Window options for the chat buffer
      window = {
        buflisted = false, -- List the chat buffer in the buffer list?
        sticky = false, -- Chat window follows when switching tabs (ignored when `pertab` is true)
        pertab = false, -- Treat each tab as having its own chat window?

        layout = "vertical", -- float|vertical|horizontal|tab|buffer
        full_height = true, -- for vertical layout
        position = nil, -- left|right|top|bottom (nil will default depending on vim.opt.splitright|vim.opt.splitbelow)

        width = 0.5, ---@return number|fun(): number
        height = 0.8, ---@return number|fun(): number
        border = "single",
        relative = "editor",

        -- Ensure that long paragraphs of markdown are wrapped
        opts = {
          breakindent = true,
          linebreak = true,
          wrap = true,
        },
      },

      -- Options for an floating windows
      floating_window = {
        width = 0.9, ---@return number|fun(): number
        height = 0.8, ---@return number|fun(): number
        border = "single",
        relative = "editor",
        opts = {},
      },

      -- The chat's title, built from the chat's metadata
      title = {
        position = "buffer", -- buffer|winbar|false
        text = {
          ---@param metadata table
          ---@return string In Neovim's `'statusline'` format
          winbar = function(metadata)
            -- A `%` would otherwise be read as the start of a statusline item
            local title = (metadata.title or "CodeCompanion.nvim"):gsub("%%", "%%%%")
            local adapter = metadata.adapter.model and (metadata.adapter.name .. " · " .. metadata.adapter.model)
              or metadata.adapter.name
            return string.format("%%#CodeCompanionChatHeader# %s%%*%%=%%#Comment#%s ", title, adapter)
          end,
          ---@param metadata table
          ---@return string Written as an H1 at the top of the chat buffer
          buffer = function(metadata)
            return metadata.title or "CodeCompanion.nvim"
          end,
        },
      },

      -- Where the user writes their prompt
      input = {
        layout = "buffer", -- buffer|split
        height = 8,
      },

      -- Chat buffer options --------------------------------------------------
      auto_scroll = true, -- Automatically scroll down and place the cursor at the end?
      intro_message = "Welcome to CodeCompanion ✨! Press ? for options",

      separator = "─", -- The separator between the different messages in the chat buffer
      show_header_separator = false, -- Show header separators in the chat buffer? Set this to false if you're using an external markdown formatting plugin

      fold_context = false, -- Fold context in the chat buffer?
      show_context = true, -- Show context that you've shared with the LLM in the chat buffer?

      fold_reasoning = true, -- Fold the reasoning content in the chat buffer?
      show_reasoning = true, -- Show reasoning content in the chat buffer?

      show_settings = false, -- Show an LLM's settings at the top of the chat buffer?
      show_token_count = true, -- Show the token count for each response?
      start_in_insert_mode = false, -- Open the chat buffer in insert mode?
      stream_interval = 25, -- How often to write a response to the chat buffer (milliseconds)

      ---The function to display the token count
      ---@param tokens number
      ---@param adapter CodeCompanion.HTTPAdapter|CodeCompanion.ACPAdapter
      ---@return string
      token_count = function(tokens, adapter) -- The function to display the token count
        return " (" .. tokens .. " tokens)"
      end,
    },

    cli = {
      window = {
        opts = {
          list = false, -- listchars render as `.` without this
        },
      },
    },

    diff = {
      enabled = true,
      show_banner = true, -- Show the hunk count and keymaps above the current hunk, or in a float's winbar
      threshold_for_chat = 6, -- At or below this, always display the diff in the chat buffer

      -- Options for any diff windows (extends from floating_window)
      window = {
        opts = {},
      },
      word_highlights = {
        additions = true,
        deletions = true,
      },
    },

    icons = {
      warning = " ",
    },

    -- Display options for the input buffer
    input = {
      title = "󰅂 CodeCompanion Prompt",
      window = {
        border = "single",
        width = { min = 40, max = 60 },
        height = { min = 3, max = 5 },
        relative = "cursor",
        title_pos = "left",
        row = 1,
        col = 0,
        opts = {
          number = false,
          relativenumber = false,
          signcolumn = "no",
          foldcolumn = "0",
          statuscolumn = "",

          breakindent = true,
          linebreak = true,
          wrap = true,
        },
      },
      keymaps = {
        send = {
          modes = {
            n = { "<CR>", "<C-s>" },
            i = "<C-s>",
          },
          description = "Send",
        },
        close = {
          modes = { n = { "q", "<Esc>" } },
          description = "Close",
        },
        history_up = {
          modes = {
            i = "<Up>",
            n = "<Up>",
          },
          description = "Previous prompt",
        },
        history_down = {
          modes = {
            i = "<Down>",
            n = "<Down>",
          },
          description = "Next prompt",
        },
        change_adapter = {
          modes = { n = "ga" },
          description = "Change adapter (inline only)",
        },
      },
    },
  },
  -- EXTENSIONS ------------------------------------------------------
  extensions = {},
  -- GENERAL OPTIONS ----------------------------------------------------------
  opts = {
    log_level = "ERROR", -- TRACE|DEBUG|ERROR|WARN|INFO
    language = "English", -- The language used for LLM responses

    per_project_config = {
      enabled = true, -- Enable per-project configuration?
      files = {}, -- Files in the cwd that contain project configuration
      paths = {}, -- Per-path config: { ["~/Code/myproject"] = { ... } }
    },

    -- If this is false then any default prompt that is marked as containing code
    -- will not be sent to the LLM. Please note that whilst I have made every
    -- effort to ensure no code leakage, using this is at your own risk
    ---@type boolean|function
    ---@return boolean
    send_code = true,

    submit_delay = 500, -- Delay in milliseconds before auto-submitting the chat buffer

    triggers = {
      acp_slash_commands = "\\",
      editor_context = "#",
      slash_commands = "/",
      tools = "@",
    },
  },
}

local M = {
  config = vim.deepcopy(defaults),
}

---Check the cwd for any per-project configuration files and load them if they exist
---@return table|nil
local function get_per_project_config()
  local file_utils = require("codecompanion.utils.files")

  local cfg = M.config.opts.per_project_config
  if not cfg or not cfg.enabled then
    return nil
  end

  local cwd = vim.fs.normalize(vim.fn.getcwd())
  local config = {}

  local function notify(msg)
    vim.notify(fmt("[CodeCompanion] %s", msg), vim.log.levels.ERROR, { title = "CodeCompanion" })
  end

  -- Collect path-based configs
  if cfg.paths then
    for path, path_cfg in pairs(cfg.paths) do
      if vim.fs.normalize(vim.fn.expand(path)) == cwd then
        if type(path_cfg) ~= "table" then
          notify(fmt("Per-project config for path `%s` must be a table", path))
        else
          config = vim.tbl_deep_extend("force", config, path_cfg)
        end
      end
    end
  end

  -- Collect file-based configs
  for _, filename in ipairs(cfg.files) do
    local path = vim.fs.joinpath(cwd, filename)
    if file_utils.exists(path) and not file_utils.is_dir(path) then
      local ok, file_cfg = pcall(dofile, path)
      if not ok then
        notify(fmt("Failed to load per-project config `%s`: %s", filename, file_cfg))
      elseif type(file_cfg) ~= "table" then
        notify(fmt("Per-project config `%s` must return a table", filename))
      else
        config = vim.tbl_deep_extend("force", config, file_cfg)
      end
    end
  end

  return next(config) ~= nil and config or nil
end

---@param keymaps table<string, table|boolean>
local function remove_disabled_keymaps(keymaps)
  local enabled = {}
  for name, keymap in pairs(keymaps) do
    if keymap ~= false then
      enabled[name] = keymap
    end
  end
  return enabled
end

---Move the yolo mode tool options over to their approval mode equivalents
---@param tools table
local function migrate_yolo_tool_opts(tools)
  local warned = {}
  ---@param opts { legacy: string, replacement: string }
  local function warn(opts)
    if not warned[opts.legacy] then
      warned[opts.legacy] = true
      vim.notify(
        ("[CodeCompanion] The `%s` tool option is deprecated. Use `%s` instead."):format(opts.legacy, opts.replacement),
        vim.log.levels.WARN,
        { title = "CodeCompanion" }
      )
    end
  end

  for _, tool in pairs(tools) do
    local opts = type(tool) == "table" and type(tool.opts) == "table" and tool.opts or {}
    if opts.allowed_in_yolo_mode ~= nil then
      warn({ legacy = "allowed_in_yolo_mode", replacement = "protect" })
      opts.protect = not opts.allowed_in_yolo_mode
      opts.allowed_in_yolo_mode = nil
    end
    if opts.judge_in_yolo_mode ~= nil then
      warn({ legacy = "judge_in_yolo_mode", replacement = "judge" })
      opts.judge = opts.judge_in_yolo_mode
      opts.judge_in_yolo_mode = nil
    end
  end
end

---@param args? table
M.setup = function(args)
  args = vim.deepcopy(args or {})

  if args.constants then
    return vim.notify(
      "Your config table cannot have the field `constants`",
      vim.log.levels.ERROR,
      { title = "CodeCompanion" }
    )
  end

  -- TODO: Remove in v20.0.0
  if args.strategies then
    args.interactions = vim.tbl_deep_extend("force", vim.deepcopy(defaults.interactions), args.strategies)
    args.strategies = nil
  end

  -- TODO: Deprecate in v20.0.0 and remove in v21.0.0
  -- Legacy `buffer_sync_*` keymaps and icons were renamed to `sync_*`
  local user_keymaps = args.interactions and args.interactions.chat and args.interactions.chat.keymaps
  local user_icons = args.display and args.display.chat and args.display.chat.icons
  for _, name in ipairs({ "sync_all", "sync_diff" }) do
    local legacy = "buffer_" .. name
    for _, section in ipairs({ user_keymaps, user_icons }) do
      if section and section[legacy] ~= nil then
        vim.notify(
          ("[CodeCompanion] `%s` is deprecated. Use `%s` instead."):format(legacy, name),
          vim.log.levels.WARN,
          { title = "CodeCompanion" }
        )
        if section[name] == nil then
          section[name] = section[legacy]
        end
        section[legacy] = nil
      end
    end
  end

  M.config = vim.tbl_deep_extend("force", vim.deepcopy(defaults), args)

  -- TODO: Deprecate in v20.0.0 and remove in v21.0.0
  if args.interactions and args.interactions.chat and args.interactions.chat.editor_context then
    M.config.interactions.shared.editor_context =
      vim.tbl_deep_extend("force", M.config.interactions.shared.editor_context, args.interactions.chat.editor_context)
    M.config.interactions.chat.editor_context = nil
  end

  -- TODO: Deprecate in v20.0.0 and remove in v21.0.0
  -- Legacy `context_management.trigger` migrates to `context_management.compaction.trigger`
  local context_management = args.interactions
    and args.interactions.chat
    and args.interactions.chat.opts
    and args.interactions.chat.opts.context_management
  if context_management and context_management.trigger ~= nil then
    vim.notify(
      "[CodeCompanion] `context_management.trigger` is deprecated. Use `context_management.compaction.trigger` instead.",
      vim.log.levels.WARN,
      { title = "CodeCompanion" }
    )
    if not (context_management.compaction and context_management.compaction.trigger ~= nil) then
      M.config.interactions.chat.opts.context_management.compaction.trigger = context_management.trigger
    end
    M.config.interactions.chat.opts.context_management.trigger = nil
  end

  M.config.interactions.chat.keymaps = remove_disabled_keymaps(M.config.interactions.chat.keymaps)
  M.config.interactions.cli.keymaps = remove_disabled_keymaps(M.config.interactions.cli.keymaps)
  M.config.interactions.inline.keymaps = remove_disabled_keymaps(M.config.interactions.inline.keymaps)
  M.config.interactions.shared.keymaps = remove_disabled_keymaps(M.config.interactions.shared.keymaps)

  local project_config = get_per_project_config()
  if project_config then
    M.config = vim.tbl_deep_extend("force", M.config, project_config)
  end

  -- TODO: Deprecate in v20.0.0 and remove in v21.0.0
  migrate_yolo_tool_opts(M.config.interactions.chat.tools)

  M.config.INFO_NS = vim.api.nvim_create_namespace("CodeCompanion-info")
  M.config.ERROR_NS = vim.api.nvim_create_namespace("CodeCompanion-error")

  local diagnostic_config = {
    underline = false,
    virtual_text = {
      spacing = 2,
      severity = { min = vim.diagnostic.severity.INFO },
    },
    signs = false,
  }
  vim.diagnostic.config(diagnostic_config, M.config.INFO_NS)
  vim.diagnostic.config(diagnostic_config, M.config.ERROR_NS)
end

---Determine if code can be sent to the LLM
---@return boolean
M.can_send_code = function()
  if type(M.config.opts.send_code) == "boolean" then
    return M.config.opts.send_code
  elseif type(M.config.opts.send_code) == "function" then
    return M.config.opts.send_code()
  end
  return false
end

return setmetatable(M, {
  __index = function(_, key)
    if key == "setup" then
      return M.setup
    end
    return rawget(M.config, key)
  end,
})
