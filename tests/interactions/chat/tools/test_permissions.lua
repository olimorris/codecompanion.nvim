local h = require("tests.helpers")

local new_set = MiniTest.new_set
local child = MiniTest.new_child_neovim()

local T = new_set({
  hooks = {
    pre_case = function()
      h.child_start(child)
      child.lua([[
        _G.TEST_CWD = vim.fn.tempname()
        _G.OUTSIDE = vim.fn.tempname()
        vim.fn.mkdir(_G.TEST_CWD, "p")
        vim.fn.mkdir(_G.OUTSIDE, "p")
        _G.TEST_CWD = vim.fs.normalize(vim.uv.fs_realpath(_G.TEST_CWD))
        _G.OUTSIDE = vim.fs.normalize(vim.uv.fs_realpath(_G.OUTSIDE))
        vim.uv.chdir(_G.TEST_CWD)

        package.loaded["codecompanion.config"] = {
          interactions = { chat = { tools = { opts = { permissions = {} } } } },
        }
        permissions = require("codecompanion.interactions.chat.tools.permissions")

        ---@param opts { target: table, tool_opts?: table, general?: table }
        function _G.check(opts)
          package.loaded["codecompanion.config"].interactions.chat.tools.opts.permissions = opts.general or {}
          local permission = permissions.check({ target = opts.target, tool_opts = opts.tool_opts })
          return permission and permission.decision or "none"
        end
      ]])
    end,
    post_case = function()
      child.lua([[
        pcall(vim.fn.delete, _G.TEST_CWD, "rf")
        pcall(vim.fn.delete, _G.OUTSIDE, "rf")
      ]])
    end,
    post_once = child.stop,
  },
})

---@param opts { target: table, tool_opts?: table, general?: table }
---@return string
local function check(opts)
  return child.lua_get("_G.check(...)", { opts })
end

T["Permissions"] = new_set()

T["Permissions"]["denies a path matching a general rule"] = function()
  h.eq("deny", check({ target = { path = "config/.env" }, general = { always_deny = { "**/.env" } } }))
end

T["Permissions"]["a general DENY beats the tool's own ALLOW"] = function()
  h.eq(
    "deny",
    check({
      target = { path = ".env" },
      general = { always_deny = { "**/.env" } },
      tool_opts = { permissions = { always_allow = { "**" } } },
    })
  )
end

T["Permissions"]["CONFIRM beats ALLOW"] = function()
  h.eq(
    "confirm",
    check({
      target = { path = "keys/server.pem" },
      general = { always_allow = { "keys/**" }, always_confirm = { "**/*.pem" } },
    })
  )
end

T["Permissions"]["anchors a relative rule to the cwd"] = function()
  local rules = { always_deny = { "secrets/*" } }
  h.eq("deny", check({ target = { path = "secrets/key" }, general = rules }))
  h.eq("none", check({ target = { path = "lib/secrets/key" }, general = rules }))
end

T["Permissions"]["asks for a path OUTSIDE the cwd"] = function()
  h.eq("confirm", child.lua_get([[_G.check({ target = { path = vim.fs.joinpath(_G.OUTSIDE, "notes.md") } })]]))
end

T["Permissions"]["DOES NOT ask for a path INSIDE the cwd"] = function()
  h.eq("none", check({ target = { path = "notes.md" } }))
end

T["Permissions"]["allows a path outside the cwd that matches an ALLOW rule"] = function()
  h.eq(
    "allow",
    child.lua_get([[_G.check({
      target = { path = vim.fs.joinpath(_G.OUTSIDE, "notes.md") },
      tool_opts = { permissions = { always_allow = { _G.OUTSIDE .. "/**" } } },
    })]])
  )
end

T["Permissions"]["denies a symlink whose TARGET matches a deny rule"] = function()
  h.eq(
    "deny",
    child.lua_get([[(function()
      local target = vim.fs.joinpath(_G.OUTSIDE, "id_rsa")
      vim.fn.writefile({ "key" }, target)
      assert(vim.uv.fs_symlink(target, vim.fs.joinpath(_G.TEST_CWD, "harmless.txt")))
      return _G.check({ target = { path = "harmless.txt" }, general = { always_deny = { _G.OUTSIDE .. "/id_rsa" } } })
    end)()]])
  )
end

T["Permissions"]["asks for an allowed symlink when an INVALID rule is checked against its target"] = function()
  h.eq(
    "confirm",
    child.lua_get([[(function()
      local target = vim.fs.joinpath(_G.OUTSIDE, "id_rsa")
      vim.fn.writefile({ "key" }, target)
      assert(vim.uv.fs_symlink(target, vim.fs.joinpath(_G.TEST_CWD, "link.txt")))
      return _G.check({ target = { path = "link.txt" }, general = { always_allow = { "link.txt", "{a" } } })
    end)()]])
  )
end

T["Permissions"]["asks for a symlink whose target is missing"] = function()
  h.eq(
    "confirm",
    child.lua_get([[(function()
      assert(vim.uv.fs_symlink(vim.fs.joinpath(_G.TEST_CWD, "missing.txt"), vim.fs.joinpath(_G.TEST_CWD, "broken.txt")))
      return _G.check({ target = { path = "broken.txt" }, general = { always_allow = { "**" } } })
    end)()]])
  )
end

T["Permissions"]["asks for a new file whose folder links OUTSIDE the cwd"] = function()
  h.eq(
    "confirm",
    child.lua_get([[(function()
      assert(vim.uv.fs_symlink(_G.OUTSIDE, vim.fs.joinpath(_G.TEST_CWD, "linked")))
      return _G.check({ target = { path = "linked/new/file.txt" } })
    end)()]])
  )
end

T["Permissions"]["asks when a rule is invalid"] = function()
  h.eq("confirm", check({ target = { path = "notes.md" }, general = { always_deny = { "{a" } } }))
end

T["Permissions"]["allows a command matching a wildcard rule"] = function()
  local tool_opts = { permissions = { always_allow = { "npm run *" } } }
  h.eq("allow", check({ target = { command = "npm run test:unit" }, tool_opts = tool_opts }))
  h.eq("none", check({ target = { command = "npm install" }, tool_opts = tool_opts }))
end

T["Permissions"]["denies a chained command when ANY part matches"] = function()
  h.eq(
    "deny",
    check({
      target = { command = "ls && git push origin main" },
      tool_opts = { permissions = { always_allow = { "ls" }, always_deny = { "git push" } } },
    })
  )
end

T["Permissions"]["DOES NOT apply path rules to commands"] = function()
  h.eq("none", check({ target = { command = "cat .env" }, general = { always_deny = { "**/.env" } } }))
end

T["Permissions"]["safe_commands still REPLACES the allow list"] = function()
  local tool_opts = { safe_commands = { "make test" }, permissions = { always_allow = { "ls" } } }
  h.eq("allow", check({ target = { command = "make test FILE=x" }, tool_opts = tool_opts }))
  h.eq("none", check({ target = { command = "ls" }, tool_opts = tool_opts }))
end

return T
