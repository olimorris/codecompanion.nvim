# CodeCompanion.nvim

This is a Neovim plugin written in Lua, which allows developers to code with LLMs and agents from within Neovim. Tests use Mini.Test with child processes. Before considering work complete, follow `.codecompanion/skills/codecompanion-reviewing-changes/SKILL.md`, which ends with the full test suite passing. When opening a PR, use `.github/pull_request_template.md` as the description and keep every heading.

## Commands

- `make format` - StyLua (120 cols, 2 spaces). Run before committing.
- `make test` - full test suite (Mini.Test)
- `make test_file FILE=path` - targeted tests
- `make docs` - regenerate vimdoc. Run this after changing any docs pages. Read `.codecompanion/skills/codecompanion-writing-docs/SKILL.md` before editing anything in `doc/`

## Code conventions

The full style guide, with worked examples:

@STYLE.md

- **Naming:** snake_case for files/functions, PascalCase for classes, underscore prefix for internal functions on a module or class table (`M._diff`), never on a `local function`
- **Explicit names:** `pattern` not `pat`, `should_include` not `include_ok`
- **Readable code:** names, variables, and control flow should read like clean English. Avoid generic names like `ctx` - use domain-specific names (`permission`, `request`, `source`)
- **Plain language:** avoid jargon shortcuts in code, comments, commit messages, and chat. Don't say "no-op" - say what the code actually does ("returns unchanged", "does nothing", "skipped because already edited")
- **Comments earn their place:** don't restate what a readable line of code already says. If a guard like `if type(x) ~= "number" then return end` is self-evident, a comment explaining it is noise. Comment the *why* that isn't in the code (e.g. `-- NOTE: Not handling token tables yet`), not the *what*
- **Don't narrate every change:** the maintainer is an expert who knows this codebase. Do NOT add a comment to explain routine code (`-- Clear the modified flag`, `-- Loop over the messages`, `-- Return early`). Default to no comment. Reserve comments for genuinely non-obvious *why* - a subtle API quirk, a workaround, an ordering constraint - the kind of thing that would trip up even a reader who knows the codebase
- **Function params:** take an `opts` table, not a list of positional args - a new parameter then costs one edit instead of every call site. Default to `opts` alone. Only the object the function operates on may lead - `self`, `chat`, or a module's equivalent instance (`add_system_prompt(chat, opts)`, `ask_sync(background, opts)`). Data never leads, even when it's the subject - messages, content, a path, a buffer number all go in `opts`. A function with a single data parameter may take it positionally; once it needs a second, both go in `opts`. A trailing `callback` may stay positional. If you're weighing whether an argument qualifies, it doesn't. Normalise it on the first line with `opts = opts or {}` and annotate the shape inline: `---@param opts? { auto_submit?: boolean }`
- **Return values:** return a table, not multiple values - `return { target = target, full_target = full_target }`. Name the table for the whole result so the call site reads `found.target`, not `target.target`. The error pair `return nil, err` and `local ok, result = pcall(...)` are the exception
- **Error handling:** `pcall` + `log:error()`, return nil on failure
- **Type annotations:** LuaCATS for public APIs. Keep doc blocks concise - one description line, params should be self-explanatory without inline comments
- **Function descriptions:** exactly one line. No multi-paragraph rationale, no usage examples, no "why we cache this" essays - that belongs in commit messages or a single inline `--` comment at the relevant line. If you can't summarise the function in one line, the function is doing too much
- **Functions:** keep under 50 lines
- **Globals:** avoid; use module-local state
- **Code blocks:** use four backticks with language spec unless in a markdown file

## Architecture

Core: `lua/codecompanion/`

- **Interactions** (`interactions/`): `chat/`, `inline/`, `cmd.lua`, `init.lua` (workflows)
- **Adapters** (`adapters/`): `http/` (Anthropic, OpenAI, Copilot, Ollama, Gemini, etc.), `acp/` (Claude Code, Codex, etc.)
- **Harness:** for HTTP adapters, CodeCompanion is the harness - system prompt, tools, approvals, context management and the agent loop. ACP adapters bring their own harness, which is why the built-in tools are HTTP-only
- **Tool call parity:** in the chat buffer, HTTP and ACP tool calls look and behave identically: the summary line, `K` details and approval prompt. Build changes through the shared `interactions/chat/ui/tool_calls.lua` so both adapter types get them
- **Agent loop** (`interactions/chat/agent_loop.lua`): response → run tools (`tools/orchestrator.lua`) → send output back, repeating until the LLM responds without a tool call. Stop and Cancel end the loop; Reject sends the rejection to the LLM and the loop carries on
- **Tools** (`interactions/chat/tools/builtin/`): `ask_questions`, `run_command`, `read_file`, `create_file`, `delete_file`, `edit_file/`, `overwrite_file`, `grep_search`, `file_search`, `web_search`, `fetch_webpage`, `memory`, `get_changed_files`, `get_diagnostics`, `cmd_tool` (factory for custom command tools)
- **Slash Commands** (`interactions/chat/slash_commands/builtin/`): `/acp_session_options`, `/buffer`, `/command`, `/compact`, `/fetch`, `/file`, `/file-from-url`, `/fork`, `/help`, `/mcp`, `/mcp-prompts`, `/now`, `/rename`, `/resume`, `/rules`, `/save`, `/share`, `/skills`, `/skills-group`, `/symbols`, `/tools`
- **Editor Context** (`interactions/chat/editor_context/`): `buffer`, `buffers`, `diagnostics`, `diff`, `messages`, `quickfix`, `selection`, `terminal`, `viewport`
- **Config:** `config.lua` - tool groups (`agent`, `files`), adapter defaults, all settings
- **Entry point:** `plugin/codecompanion.lua` → `lua/codecompanion/init.lua`

## General rules

- Don't over-explore the codebase with excessive grep/read calls. If you haven't converged on an approach after 3-4 searches, pause and share what you've found so far rather than continuing to search.
- When the user asks to fix tests, fix the tests - not the source code - unless explicitly asked otherwise.
- If you're working with directories or files, utilise the functions in `codecompanion/utils/files.lua` ensuring you join paths with `vim.fs.joinpath`
- Never read `adapter.schema.model.default` directly - it holds a function on Ollama and any `openai_compatible` adapter. `adapter_utils.model(adapter)` gives the model as a string without ever calling that function; `adapter_utils.resolve_model(adapter)` calls it for the places that need the value and can afford the HTTP round-trip it may cost. Both return `string|nil`
- To change an adapter's model, `adapters.set_model({ adapter = adapter, model = "gpt-4o" })`, or `adapters.resolve(name, { model = "gpt-4o" })` when starting from an adapter name. Don't assign the schema yourself

### Testing

- `make test_file FILE=` takes a single file (`tests/interactions/code_review/test_ui.lua`), never a directory. Run one file per invocation
- When running `make test_file` tests, do not append `| tail -12` or similar to filter the output. This prevents the user's rules governing what can be auto-accepted, from applying
- Chat buffer cursor position, scrolling and folds are verified by hand in real use. Don't add test cases for them, even alongside a fix. Ask first
- Test the behaviour, not the obvious. A case that only proves a guard clause returns `false`, or that a value passes through a shared utility unchanged, earns nothing - cut it and keep the cases where the outcome could genuinely go either way
- Name a case for the behaviour it pins down, and lean on contrast so a pair reads as a pair: `DOES NOT truncate a tool that is INSIDE the limit` / `truncates a tool that is OUTSIDE the limit`

## Important instructions

- Do what has been asked; nothing more, nothing less.
- NEVER create files unless absolutely necessary
- ALWAYS prefer editing existing files
- NEVER proactively create documentation files
- ALWAYS keep memory in the current working directory and `memories/` folder

### Self-improvement loop

The user may have shared a `PERSONAL.md` file with specific instructions for how they like to work. If so, follow these instructions carefully:

- Review the `PERSONAL.md` at the start of every session
- After ANY correction from the user: update the `PERSONAL.md` with the pattern
- Write rules that prevent the same mistake from happening again

