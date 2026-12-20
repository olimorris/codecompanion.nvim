local new_set = MiniTest.new_set
local h = require("tests.helpers")

local child = MiniTest.new_child_neovim()

local T = new_set({
  hooks = {
    pre_once = function()
      h.child_start(child)
      child.lua([[
        h = require("tests.helpers")
        local config = require("codecompanion.config")
        config.interactions.cli.agents = {
          test_agent_a = { cmd = "cat", args = {}, description = "Agent A" },
          test_agent_b = { cmd = "cat", args = {}, description = "Agent B" },
        }
        config.interactions.cli.agent = "test_agent_a"
        h.setup_plugin(config)
      ]])
    end,
    pre_case = function()
      -- Clean up any CLI instances between tests
      child.lua([[
        local cli = require("codecompanion.interactions.cli")
        -- Close all instances by toggling/finding visible ones
        for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
          local name = vim.api.nvim_buf_get_name(bufnr)
          if name:find("%[CodeCompanion CLI%]") then
            pcall(vim.api.nvim_buf_delete, bufnr, { force = true })
          end
        end
        -- Close any extra windows (leave only the first one)
        for _, win in ipairs(vim.api.nvim_list_wins()) do
          if win ~= vim.api.nvim_list_wins()[1] then
            pcall(vim.api.nvim_win_close, win, true)
          end
        end
        -- Reset module state by re-requiring
        package.loaded["codecompanion.interactions.cli"] = nil
        package.loaded["codecompanion"] = nil
      ]])
    end,
    post_once = child.stop,
  },
})

T["CLI"] = new_set()

T["CLI"]["create() returns a CLI instance"] = function()
  local result = child.lua([[
    local cli = require("codecompanion.interactions.cli")
    local instance = cli.create()
    return {
      created = instance ~= nil,
      agent_name = instance and instance.agent_name,
      bufnr_type = instance and type(instance.bufnr),
    }
  ]])

  h.eq(true, result.created)
  h.eq("test_agent_a", result.agent_name)
  h.eq("number", result.bufnr_type)
end

T["CLI"]["create() makes distinct instances for different agents"] = function()
  local result = child.lua([[
    local cli = require("codecompanion.interactions.cli")
    local a = cli.create({ agent = "test_agent_a" })
    local b = cli.create({ agent = "test_agent_b" })
    return {
      both_created = a ~= nil and b ~= nil,
      different_bufnr = a.bufnr ~= b.bufnr,
      a_agent = a.agent_name,
      b_agent = b.agent_name,
    }
  ]])

  h.eq(true, result.both_created)
  h.eq(true, result.different_bufnr)
  h.eq("test_agent_a", result.a_agent)
  h.eq("test_agent_b", result.b_agent)
end

T["CLI"]["create() allows multiple instances of the same agent"] = function()
  local result = child.lua([[
    local cli = require("codecompanion.interactions.cli")
    local a1 = cli.create({ agent = "test_agent_a" })
    local a2 = cli.create({ agent = "test_agent_a" })
    return {
      both_created = a1 ~= nil and a2 ~= nil,
      different_bufnr = a1.bufnr ~= a2.bufnr,
    }
  ]])

  h.eq(true, result.both_created)
  h.eq(true, result.different_bufnr)
end

T["CLI"]["last_cli() returns the most recently created instance"] = function()
  local result = child.lua([[
    local cli = require("codecompanion.interactions.cli")
    local a = cli.create({ agent = "test_agent_a" })
    local b = cli.create({ agent = "test_agent_b" })
    local last = cli.last_cli()
    return {
      last_bufnr = last and last.bufnr,
      b_bufnr = b.bufnr,
    }
  ]])

  h.eq(result.b_bufnr, result.last_bufnr)
end

T["CLI"]["find_by_agent() returns the correct instance"] = function()
  local result = child.lua([[
    local cli = require("codecompanion.interactions.cli")
    local a = cli.create({ agent = "test_agent_a" })
    local b = cli.create({ agent = "test_agent_b" })
    local found = cli.find_by_agent("test_agent_a")
    return {
      found_bufnr = found and found.bufnr,
      a_bufnr = a.bufnr,
    }
  ]])

  h.eq(result.a_bufnr, result.found_bufnr)
end

T["CLI"]["find_by_agent() returns nil for unknown agent"] = function()
  local result = child.lua([[
    local cli = require("codecompanion.interactions.cli")
    cli.create({ agent = "test_agent_a" })
    local found = cli.find_by_agent("nonexistent")
    return found == nil
  ]])

  h.eq(true, result)
end

T["CLI"]["close() removes instance and clears last_cli"] = function()
  local result = child.lua([[
    local cli = require("codecompanion.interactions.cli")
    local instance = cli.create({ agent = "test_agent_a" })
    instance:close()
    return {
      last_is_nil = cli.last_cli() == nil,
      find_is_nil = cli.find_by_agent("test_agent_a") == nil,
    }
  ]])

  h.eq(true, result.last_is_nil)
  h.eq(true, result.find_is_nil)
end

T["CLI"]["close() preserves other instances"] = function()
  local result = child.lua([[
    local cli = require("codecompanion.interactions.cli")
    local a = cli.create({ agent = "test_agent_a" })
    local b = cli.create({ agent = "test_agent_b" })
    b:close()
    return {
      a_still_findable = cli.find_by_agent("test_agent_a") ~= nil,
      b_gone = cli.find_by_agent("test_agent_b") == nil,
    }
  ]])

  h.eq(true, result.a_still_findable)
  h.eq(true, result.b_gone)
end

T["CLI"]["create() returns nil for unknown agent"] = function()
  local result = child.lua([[
    local cli = require("codecompanion.interactions.cli")
    local instance = cli.create({ agent = "nonexistent_agent" })
    return instance == nil
  ]])

  h.eq(true, result)
end

T["CLI"]["focus() switches to the CLI window"] = function()
  local result = child.lua([[
    local cli = require("codecompanion.interactions.cli")
    local instance = cli.create({ agent = "test_agent_a" })

    instance.ui:open()
    local cli_winnr = instance.ui.winnr

    -- Move away to a different window
    vim.cmd("vsplit")
    local other_winnr = vim.api.nvim_get_current_win()

    instance:focus()

    -- Wait for defer_fn + schedule to complete (window switch + startinsert)
    vim.wait(200, function()
      return vim.api.nvim_get_current_win() == cli_winnr
        and vim.api.nvim_get_mode().mode == "t"
    end)

    local mode = vim.api.nvim_get_mode().mode
    return {
      cli_win = cli_winnr,
      current_win = vim.api.nvim_get_current_win(),
      in_terminal_mode = mode == "t" or mode == "nt", -- "t" in real session, "nt" in headless
      was_different = other_winnr ~= cli_winnr,
    }
  ]])

  h.eq(true, result.was_different)
  h.eq(result.cli_win, result.current_win)
  h.eq(true, result.in_terminal_mode)
end

T["CLI"]["notifies when a HIDDEN agent finishes"] = function()
  local notifications = child.lua([[
    local notifications = {}
    require("codecompanion.utils").notify = function(message)
      table.insert(notifications, message)
    end

    local cli = require("codecompanion.interactions.cli")
    local instance = cli.create({ agent = "test_agent_a" })
    cli.hook({ bufnr = instance.bufnr, event = "done" })
    vim.wait(100, function() return #notifications > 0 end)
    return notifications
  ]])

  h.eq({ "Agent A finished" }, notifications)
end

T["CLI"]["DOES NOT notify when the user watched the agent finish"] = function()
  local notifications = child.lua([[
    local notifications = {}
    require("codecompanion.utils").notify = function(message)
      table.insert(notifications, message)
    end

    local cli = require("codecompanion.interactions.cli")
    local instance = cli.create({ agent = "test_agent_a" })
    instance.ui:open()
    vim.api.nvim_set_current_win(instance.ui.winnr)
    cli.hook({ bufnr = instance.bufnr, event = "done" })
    vim.wait(100)
    return notifications
  ]])

  h.eq({}, notifications)
end

T["CLI"]["notifies with the agent's message when a HIDDEN agent waits for the user"] = function()
  local notifications = child.lua([[
    local notifications = {}
    require("codecompanion.utils").notify = function(message)
      table.insert(notifications, message)
    end

    local payload_path = vim.fn.tempname()
    vim.fn.writefile({ vim.json.encode({ message = "Claude needs your permission to use Bash" }) }, payload_path)

    local cli = require("codecompanion.interactions.cli")
    local instance = cli.create({ agent = "test_agent_a" })
    cli.hook({ bufnr = instance.bufnr, event = "submitted" })
    cli.hook({ bufnr = instance.bufnr, event = "approval_requested", payload_path = payload_path })
    vim.wait(100, function() return #notifications > 0 end)
    return notifications
  ]])

  h.eq({ "Agent A: Claude needs your permission to use Bash" }, notifications)
end

T["CLI"]["a prompt sent mid-turn reuses the open request"] = function()
  local events = child.lua([[
    local events = {}
    vim.api.nvim_create_autocmd("User", {
      pattern = { "CodeCompanionRequestStarted", "CodeCompanionRequestFinished" },
      callback = function(args)
        table.insert(events, { name = args.match, id = args.data.id })
      end,
    })

    local cli = require("codecompanion.interactions.cli")
    local instance = cli.create({ agent = "test_agent_a" })
    cli.hook({ bufnr = instance.bufnr, event = "submitted" })
    cli.hook({ bufnr = instance.bufnr, event = "submitted" })
    cli.hook({ bufnr = instance.bufnr, event = "done" })
    vim.wait(100, function() return #events >= 2 end)
    return events
  ]])

  h.eq({ "CodeCompanionRequestStarted", "CodeCompanionRequestFinished" }, { events[1].name, events[2].name })
  h.eq(2, #events)
  h.eq(events[1].id, events[2].id)
end

T["CLI"]["create() resumes with the agent's resume_args after its args"] = function()
  local args = child.lua([[
    local config = require("codecompanion.config")
    config.interactions.cli.agents.test_agent_a.args = { "--model", "opus" }
    config.interactions.cli.agents.test_agent_a.resume_args = { "--continue" }

    local instance = require("codecompanion.interactions.cli").create({ agent = "test_agent_a", resume = true })
    local resumed = instance.provider.agent.args

    config.interactions.cli.agents.test_agent_a.args = {}
    config.interactions.cli.agents.test_agent_a.resume_args = nil
    return resumed
  ]])

  h.eq({ "--model", "opus", "--continue" }, args)
end

---@param opts { keys: string, setup?: string, replace_window?: boolean }
local function type_into_cli(opts)
  child.lua([[
    vim.cmd.edit("lua/codecompanion/init.lua")
  ]] .. (opts.setup or "") .. [[
    local instance = require("codecompanion.interactions.cli").create({ agent = "test_agent_a" })
    if ...
      then vim.api.nvim_win_set_buf(0, instance.bufnr)
    else
      instance.ui:open()
      vim.api.nvim_set_current_win(instance.ui.winnr)
    end
  ]], { opts.replace_window == true })
  child.cmd("startinsert")
  child.type_keys(opts.keys)
  return child.lua([[
    local bufnr = vim.api.nvim_get_current_buf()
    local line = ""
    vim.wait(500, function()
      line = vim.trim(table.concat(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), ""))
      return line:find("done$") ~= nil
    end)
    return line
  ]])
end

T["CLI"]["expands #buffer into a mention of the code buffer"] = function()
  h.eq("explain @lua/codecompanion/init.lua done", type_into_cli({ keys = "explain #buffer done" }))
end

T["CLI"]["expands #{buffer} on its closing brace"] = function()
  h.eq("explain @lua/codecompanion/init.lua done", type_into_cli({ keys = "explain #{buffer}done" }))
end

T["CLI"]["expands #line when the agent has REPLACED the file in its window"] = function()
  h.eq(
    "explain @lua/codecompanion/init.lua (line 5) done",
    type_into_cli({
      keys = "explain #line done",
      setup = [[vim.api.nvim_win_set_cursor(0, { 5, 0 })]],
      replace_window = true,
    })
  )
end

T["CLI"]["DOES NOT expand #buffer when code CANNOT be sent"] = function()
  local line = type_into_cli({
    keys = "explain #buffer done",
    setup = [[require("codecompanion.config").opts.send_code = false]],
  })
  child.lua([[require("codecompanion.config").opts.send_code = true]])

  h.eq("explain #buffer done", line)
end

T["CLI"]["DOES NOT expand #buffer INSIDE a word"] = function()
  h.eq("explain a#buffer done", type_into_cli({ keys = "explain a#buffer done" }))
end

T["CLI"]["expands #buffers into a mention of every open file"] = function()
  h.eq(
    "explain @lua/codecompanion/init.lua @lua/codecompanion/config.lua done",
    type_into_cli({ keys = "explain #buffers done", setup = [[vim.cmd.badd("lua/codecompanion/config.lua")]] })
  )
end

T["CLI"]["expands #selection into the lines last selected"] = function()
  h.eq(
    "explain @lua/codecompanion/init.lua (lines 2-4) done",
    type_into_cli({ keys = "explain #selection done", setup = [[vim.cmd("normal! 2GV2j\27")]] })
  )
end

T["CLI"]["expands #line into the cursor's line"] = function()
  h.eq(
    "explain @lua/codecompanion/init.lua (line 5) done",
    type_into_cli({ keys = "explain #line done", setup = [[vim.api.nvim_win_set_cursor(0, { 5, 0 })]] })
  )
end

T["CLI"]["expands #diagnostics into a file holding them"] = function()
  local line = type_into_cli({
    keys = "explain #diagnostics done",
    setup = [[
      vim.diagnostic.set(vim.api.nvim_create_namespace("test"), 0, {
        { lnum = 0, col = 0, message = "Undefined global", severity = vim.diagnostic.severity.ERROR },
      })
    ]],
  })

  local path = line:match("^explain @(%S+_diagnostics%.md) done$")
  h.expect_truthy(path)
  h.expect_contains("Undefined global", child.lua_get("table.concat(vim.fn.readfile(...), '\\n')", { path }))
end

T["CLI"]["expands #quickfix into a file holding the list"] = function()
  local line = type_into_cli({
    keys = "explain #quickfix done",
    setup = [[
      vim.fn.setqflist({ { filename = "lua/codecompanion/init.lua", lnum = 3, text = "Expected 2, got 3" } })
    ]],
  })

  local path = line:match("^explain @(%S+_quickfix%.md) done$")
  h.expect_truthy(path)
  h.expect_contains("Expected 2, got 3", child.lua_get("table.concat(vim.fn.readfile(...), '\\n')", { path }))
end

-- Stubbed, as closing a real round would snapshot this repository
local STUB_COMMENTS = [[
  local code_review = require("codecompanion.interactions.code_review")
  code_review.pending = function()
    return {
      { comment = "Why 100?", code = "local a = 100", filetype = "lua", path = "a.lua", start_line = 1, end_line = 1 },
    }
  end
  consumed = false
  code_review.consume = function()
    consumed = true
    return code_review.pending()
  end
]]

T["CLI"]["expands #codereview into a file holding the code review comments"] = function()
  local line = type_into_cli({
    keys = "action #codereview done",
    setup = STUB_COMMENTS,
  })

  local path = line:match("^action @(%S+_comments%.md) done$")
  h.expect_truthy(path)
  h.expect_contains("Why 100?", child.lua_get("table.concat(vim.fn.readfile(...), '\\n')", { path }))
end

T["CLI"]["DOES NOT close the review when the comments file CANNOT be written"] = function()
  local line = type_into_cli({
    keys = "action #codereview done",
    setup = STUB_COMMENTS .. [[
      files = require("codecompanion.utils.files")
      write_to_path = files.write_to_path
      files.write_to_path = function()
        error("disk full")
      end
      log = require("codecompanion.utils.log")
      log_error = log.error
      log.error = function() end
    ]],
  })
  child.lua([[
    files.write_to_path = write_to_path
    log.error = log_error
  ]])

  h.eq("action #codereview done", line)
  h.is_false(child.lua_get("consumed"))
end

return T
