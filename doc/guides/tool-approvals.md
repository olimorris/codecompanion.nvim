---
description: "Decide which tools an LLM can run in CodeCompanion without asking, and which need your approval first."
---

# Controlling Tool Approvals

Once an LLM has [tools](/usage/chat-buffer/agents-tools), it can read files, edit code and run shell commands in your project. CodeCompanion lets you choose which of those it does freely and which it has to ask you about, per tool, per command and per chat buffer.

This page is organised around what you want to allow. For every option, see the [approvals reference](/usage/chat-buffer/agents-tools#approvals) and [tool configuration](/configuration/tools#approvals).

## What Asks by Default

Out of the box, every chat buffer starts in _Ask_ mode and the built-in tools behave like this:

| Tool | Before it runs | After it runs |
|---|---|---|
| `read_file`, `grep_search`, `memory` | Asks | - |
| `run_command` | Asks, for each command | - |
| `delete_file` | Asks, for each file | - |
| `create_file`, `edit_file`, `overwrite_file` | Runs | Asks you to confirm the change |
| `file_search`, `get_changed_files`, `get_diagnostics`, `fetch_webpage`, `search_help`, `web_search` | Runs | - |

Approvals are remembered per chat buffer. Approving a tool in one chat doesn't approve it anywhere else.

## Answering a Prompt

When a tool needs approval, the chat buffer lists your options:

| Keymap | Option | What happens |
|---|---|---|
| `g1` | Always accept | Runs the tool, and doesn't ask again in this chat |
| `g2` | Accept | Runs the tool this once |
| `g3` | Reject | Skips the tool and asks you for a reason to send to the LLM |
| `g4` | Cancel | Skips this tool and every other pending tool call |

For `run_command` and `delete_file`, **Always accept only covers that exact command or file**. Approving `make format` doesn't approve `make test`.

<img src="https://github.com/user-attachments/assets/c5bcd1e9-f243-4282-8bcb-fcc180d339b6" alt="Approval for run_command tool" />

After `create_file`, `edit_file` or `overwrite_file` produces a change, you're asked to confirm it. Small diffs are shown in the chat buffer and larger ones open in a floating window, which `gv` opens on demand. The same `g1` to `g4` keymaps apply, except that Cancel only discards this change. Always accept here means later edits from that tool in this chat are written without a diff.

These keymaps are shared across CodeCompanion and can be changed under `interactions.shared.keymaps`. See [Keymaps](/keymaps).

## Approval Modes

Press `gty` in the chat buffer to choose a mode for that chat:

| Mode | What runs without asking |
|---|---|
| Ask | Only the tools that don't require approval, as in the table above |
| Auto | Everything except protected tools such as `delete_file`, `run_command` unless the command is on its allow list, and files outside the current working directory |
| YOLO | Everything |

Auto mode also skips the confirmation after an edit, so changes are written straight to disk. Use [Code Review](/usage/code-review) to check them afterwards.

<img src="https://github.com/user-attachments/assets/d43aedaa-797e-4e45-928b-6dd44063a8a5" alt="Approval modes" />

To start every chat buffer in a different mode:

```lua
require("codecompanion").setup({
  interactions = {
    chat = {
      tools = {
        opts = {
          approval_mode = "auto", -- Can be "ask", "auto" or "yolo"
        },
      },
    },
  },
})
```

> [!WARNING]
> YOLO runs every tool without asking, including `delete_file` and any shell command. Only use it where you can recover from lost data

## Permission Rules

In Auto mode, _permission rules_ decide what happens to a tool call before anything else. There are three lists:

| List | What happens |
|---|---|
| `always_deny` | The tool doesn't run, and the LLM is told which rule blocked it |
| `always_confirm` | You're asked every time, without the option to always accept |
| `always_allow` | The tool runs without asking, even if it's protected |

**Rules only apply in Auto mode.** Ask and YOLO ignore them. In Auto mode, a tool call is checked in this order, and the first match decides:

1. `always_deny` blocks it
2. `always_confirm` asks, even if you've pressed Always accept for that tool before
3. `always_allow` runs it, skipping `protect` and the [judge](#letting-an-llm-judge-commands)
4. A file outside the current working directory asks
5. The usual approval options decide

A rule that isn't a valid glob asks, and so does a symlink whose target is missing.

### Paths

Rules in `tools.opts.permissions` apply to every tool that works on a file: `read_file`, `create_file`, `edit_file`, `overwrite_file` and `delete_file`. A tool's own `opts.permissions` adds rules for that tool alone. To block every `.env` file, and ask before any edit to a lock file:

```lua
require("codecompanion").setup({
  interactions = {
    chat = {
      tools = {
        ["edit_file"] = {
          opts = {
            permissions = {
              always_confirm = { "**/*.lock" },
            },
          },
        },
        opts = {
          permissions = {
            always_deny = { "**/.env", "~/.ssh/**" },
          },
        },
      },
    },
  },
})
```

Both sets of rules are checked, so a tool's `always_allow` can't override a general `always_deny`. Rules are globs:

- `*` matches within a folder and `**` matches any number of folders
- A rule starting with `/` or `~` is an absolute path
- A rule starting with `**` matches anywhere on your machine
- Any other rule is relative to the current working directory, so `secrets/*` only covers the project's own `secrets` folder

A file outside the current working directory asks first, unless an `always_allow` rule matches it. A symlink is checked as both the link and the file it points to: deny and confirm apply if either matches, and allow only if both do. A symlink whose target is missing always asks.

### Commands

`run_command` checks its own `opts.permissions` against the command instead, and path rules don't apply to it. By default, `always_allow` holds `git status`, `ls` and `pwd`, and your list replaces it:

```lua
require("codecompanion").setup({
  interactions = {
    chat = {
      tools = {
        ["run_command"] = {
          opts = {
            permissions = {
              always_allow = { "git status", "git diff", "ls", "npm run *" },
              always_confirm = { "git push" },
              always_deny = { "rm -rf *" },
            },
          },
        },
      },
    },
  },
})
```

An entry covers any arguments after it, so `git push` also covers `git push origin main`, and `*` matches any text. A command that chains, nests or redirects, with `;`, `&`, `|`, `<`, `>`, `$(`, a backtick or a new line, is never allowed. Every command in the chain is still checked against `always_deny` and `always_confirm`, so `ls && git push` asks.

> [!NOTE]
> `safe_commands` is the old name for `always_allow`. It still works, and replaces `always_allow` when set

## Scenarios

### Editing Freely, Asking Before Commands

Auto mode already does this, and asks before deletions too. Emptying the allow list makes every shell command ask. Alternatively, stay in Ask mode and remove the prompts you don't want:

::: code-group

```lua [Auto Mode]
require("codecompanion").setup({
  interactions = {
    chat = {
      tools = {
        ["run_command"] = {
          opts = {
            permissions = {
              always_allow = {},
            },
          },
        },
        opts = {
          approval_mode = "auto",
        },
      },
    },
  },
})
```

```lua [Ask Mode]
require("codecompanion").setup({
  interactions = {
    chat = {
      tools = {
        ["edit_file"] = {
          opts = {
            require_confirmation_after = false,
          },
        },
        ["read_file"] = {
          opts = {
            require_approval_before = false,
          },
        },
      },
    },
  },
})
```

:::

`edit_file` treats files that are open in Neovim differently from those that aren't. To be asked before the LLM edits a file you don't have open, but not a buffer you do:

```lua
require("codecompanion").setup({
  interactions = {
    chat = {
      tools = {
        ["edit_file"] = {
          opts = {
            require_approval_before = {
              buffer = false,
              file = true,
            },
          },
        },
      },
    },
  },
})
```

### Never Asking for Certain Commands

In Auto mode, a command on the `run_command` allow list runs without asking. The default list is `git status`, `ls` and `pwd`, and your list replaces it:

```lua
require("codecompanion").setup({
  interactions = {
    chat = {
      tools = {
        ["run_command"] = {
          opts = {
            permissions = {
              always_allow = { "git status", "git diff", "ls", "make test" },
            },
          },
        },
      },
    },
  },
})
```

An entry covers any arguments after it, so `make test` also covers `make test FILE=tests/test_chat.lua`. See [Commands](#commands) for wildcards and chained commands.

> [!IMPORTANT]
> Only add commands whose flags can't write files or run other programs - `git diff --output=notes.txt` writes a file

The allow list is ignored in Ask mode. There, press `g1` the first time a command is proposed and it won't be asked about again in that chat.

### Keeping the LLM Away From Secrets

Add the files to the general `always_deny` list, so no file tool touches them in Auto mode:

```lua
require("codecompanion").setup({
  interactions = {
    chat = {
      tools = {
        opts = {
          permissions = {
            always_deny = { "**/.env", "**/*.pem", "~/.ssh/**", "~/.aws/**" },
          },
        },
      },
    },
  },
})
```

The LLM is told which rule blocked the call. A shell command such as `cat .env` isn't a file tool, so add it to `run_command`'s own `always_deny` list or leave `run_command` asking.

### Reading Files Outside the Project

In Auto mode, a file tool asks before touching a file outside the current working directory. To let the LLM read your notes without asking, but not edit them:

```lua
require("codecompanion").setup({
  interactions = {
    chat = {
      tools = {
        ["read_file"] = {
          opts = {
            permissions = {
              always_allow = { "~/notes/**" },
            },
          },
        },
      },
    },
  },
})
```

### Always Asking Before Deleting

`delete_file` is _protected_ by default, so it asks in both Ask and Auto mode. A protected tool behaves in Auto mode as it does in Ask, unless an `always_allow` rule matches the call. To protect another tool, such as `read_file` so that every read asks:

```lua
require("codecompanion").setup({
  interactions = {
    chat = {
      tools = {
        ["read_file"] = {
          opts = {
            protect = true,
          },
        },
      },
    },
  },
})
```

**YOLO mode ignores `protect`.**

### Letting an LLM Judge Commands

In Auto mode, a command that isn't on the allow list asks you. The _judge_ sends it to a background LLM first, which runs it if it's judged safe and only asks you if it isn't. The judge's reason is shown in the prompt. To turn it on for `run_command`:

```lua
require("codecompanion").setup({
  interactions = {
    chat = {
      tools = {
        ["run_command"] = {
          opts = {
            judge = true,
          },
        },
      },
    },
  },
})
```

A command judged safe is remembered for the rest of the chat, as if you'd pressed `g1`. The judge only runs in Auto mode, and never for a protected tool. Use it when you want Auto mode for long tasks but can't predict which commands the LLM needs. See [LLM Judge](/configuration/tools#llm-judge) to choose its adapter and system prompt, and [Background Model](/guides/background-model) for the background interaction it uses.

### Running a Prompt Unattended

A [prompt library](/configuration/prompt-library#options) item can start its chat buffer in any mode with `approval_mode`, leaving your other chats in Ask:

::: code-group

```markdown [Markdown]
---
name: Fix Failing Tests
interaction: chat
description: Run the tests and fix whatever fails
opts:
  alias: fixtests
  approval_mode: yolo
tools:
  - agent
---

## user

Run `make test` and fix every failing test.
```

```lua [Lua]
require("codecompanion").setup({
  prompt_library = {
    ["Fix Failing Tests"] = {
      interaction = "chat",
      description = "Run the tests and fix whatever fails",
      opts = {
        alias = "fixtests",
        approval_mode = "yolo", -- Can be "ask", "auto" or "yolo"
      },
      tools = { "agent" },
      prompts = {
        {
          role = "user",
          content = "Run `make test` and fix every failing test.",
        },
      },
    },
  },
})
```

:::

> [!NOTE]
> The older `yolo_mode = true` option still works but starts the chat in Auto, not YOLO

### Resetting a Chat

Press `gtx` in the chat buffer to forget everything you've approved in it. This also returns the chat to the default mode in `interactions.chat.tools.opts.approval_mode`.

## Notifications

When a tool needs approval and you're in a different buffer, CodeCompanion sends a "Tool approval required" notification. To turn it off:

```lua
require("codecompanion").setup({
  interactions = {
    chat = {
      tools = {
        opts = {
          notify_on_approval = false,
        },
      },
    },
  },
})
```

## Agents

Agents such as Claude Code and Codex run their own tools and have their own permission systems, so the per-tool options above don't apply to them. Their permission requests appear in the chat buffer, and the approval mode still answers them for you: Auto allows reads, searches, edits and fetches, and checks shell commands against the `run_command` allow list, whilst YOLO allows everything. See [Coding with an Agent](/guides/coding-with-an-agent).

**[Permission rules](#permission-rules) don't apply to agents.** The `run_command` allow list is the one exception, as it takes over from `safe_commands`.

## Limitations

- Approvals and the mode are cleared when you close the chat buffer
- An allow list entry trusts every flag of that command, so it's only as safe as the commands you add
- Permission rules aren't a security boundary. An LLM that can run shell commands can read a denied file another way, such as `cat`
- Path rules don't cover `grep_search`, `file_search` or `memory`, so a search can still return lines from a denied file
