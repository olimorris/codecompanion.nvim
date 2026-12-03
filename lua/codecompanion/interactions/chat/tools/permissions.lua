local config = require("codecompanion.config")
local files = require("codecompanion.utils.files")
local log = require("codecompanion.utils.log")

local fmt = string.format

---Characters which end one shell command and start another, or nest one inside another
local COMMAND_SEPARATORS = "[;&|<>`\n\r()]"

---@alias CodeCompanion.Tools.PermissionDecision "allow"|"confirm"|"deny"

---@class CodeCompanion.Tools.Permission
---@field decision CodeCompanion.Tools.PermissionDecision
---@field reason? string

---@class CodeCompanion.Tools.PermissionRules
---@field always_allow? string[]
---@field always_confirm? string[]
---@field always_deny? string[]

local M = {}

---Resolve symlinks in a path that may not exist yet, through its nearest existing ancestor
---@param path string
---@return string|nil
local function resolve_path(path)
  local real = vim.uv.fs_realpath(path)
  if real then
    return vim.fs.normalize(real)
  end
  -- The path exists but can't be resolved, so it's a symlink whose target is missing
  if vim.uv.fs_lstat(path) then
    return nil
  end

  local parent = vim.fs.dirname(path)
  if parent == path then
    return path
  end
  local resolved_parent = resolve_path(parent)
  return resolved_parent and vim.fs.joinpath(resolved_parent, vim.fs.basename(path))
end

---Turn a rule into the absolute globs it stands for
---@param rule string
---@return string[]
local function expand_rule(rule)
  if vim.startswith(rule, "~") then
    return { vim.fs.normalize(rule) }
  end
  if vim.fn.isabsolutepath(rule) == 1 or vim.startswith(rule, "**") then
    return { rule }
  end

  -- Paths are compared both as given and resolved, so a relative rule is anchored to both forms of the cwd
  local cwd = vim.fs.normalize(vim.uv.cwd())
  local real_cwd = resolve_path(cwd) or cwd
  return vim.fn.uniq({ vim.fs.joinpath(cwd, rule), vim.fs.joinpath(real_cwd, rule) })
end

---@param opts { rule: string, value: string }
---@return boolean
local function matches_path(opts)
  for _, glob in ipairs(expand_rule(opts.rule)) do
    if vim.glob.to_lpeg(glob):match(opts.value) then
      return true
    end
  end
  return false
end

---@param opts { rule: string, value: string }
---@return boolean
local function matches_command(opts)
  local pattern = "^" .. vim.pesc(vim.trim(opts.rule)):gsub("%%%*", ".*")
  return opts.value:find(pattern .. "$") ~= nil or opts.value:find(pattern .. "%s") ~= nil
end

---Find the first rule in a list which matches any of the values
---@param opts { rules?: string[], values: string[], matches: fun(opts: { rule: string, value: string }): boolean }
---@return { rule?: string, invalid?: boolean }|nil
local function find_rule(opts)
  for _, rule in ipairs(opts.rules or {}) do
    for _, value in ipairs(opts.values) do
      local ok, matched = pcall(opts.matches, { rule = rule, value = value })
      if not ok then
        log:error("[Permissions] Invalid rule `%s`: %s", rule, matched)
        return { rule = rule, invalid = true }
      end
      if matched then
        return { rule = rule }
      end
    end
  end
end

---@param opts { rules: CodeCompanion.Tools.PermissionRules, list: string, subject: string, values: string[], matches: function }
---@return CodeCompanion.Tools.Permission|nil
local function match_list(opts)
  local found = find_rule({ rules = opts.rules[opts.list], values = opts.values, matches = opts.matches })
  if not found then
    return nil
  end
  if found.invalid then
    return { decision = "confirm", reason = fmt("The permission rule `%s` is invalid", found.rule) }
  end
  local decision = (opts.list:gsub("^always_", ""))
  return { decision = decision, reason = fmt("%s matches the `%s` rule `%s`", opts.subject, opts.list, found.rule) }
end

---Merge the rules for every tool with the tool's own
---@param tool_opts? table
---@return CodeCompanion.Tools.PermissionRules
local function get_path_rules(tool_opts)
  local general = config.interactions.chat.tools.opts.permissions or {}
  local tool = (tool_opts and tool_opts.permissions) or {}
  local rules = {}
  for _, list in ipairs({ "always_allow", "always_confirm", "always_deny" }) do
    rules[list] = vim.list_extend(vim.deepcopy(general[list] or {}), tool[list] or {})
  end
  return rules
end

---@param opts { path: string, rules: CodeCompanion.Tools.PermissionRules }
---@return CodeCompanion.Tools.Permission|nil
local function check_path(opts)
  local path = vim.fs.normalize(vim.fs.abspath(opts.path))
  local subject = fmt("`%s`", vim.fn.fnamemodify(path, ":~:."))
  local resolved = resolve_path(path)
  if not resolved then
    return { decision = "confirm", reason = fmt("%s is a symlink whose target can't be found", subject) }
  end

  local forms = vim.fn.uniq({ path, resolved })
  ---@param match_opts { list: string, values: string[] }
  local function match(match_opts)
    return match_list({
      rules = opts.rules,
      list = match_opts.list,
      subject = subject,
      values = match_opts.values,
      matches = matches_path,
    })
  end

  local permission = match({ list = "always_deny", values = forms })
    or match({ list = "always_confirm", values = forms })
  if permission then
    return permission
  end

  local allowed = match({ list = "always_allow", values = { path } })
  if allowed and allowed.decision == "allow" and resolved ~= path then
    -- A symlink is only allowed when its target is too
    allowed = match({ list = "always_allow", values = { resolved } })
  end
  if allowed then
    return allowed
  end

  if not files.is_path_within_cwd(resolved) then
    return { decision = "confirm", reason = fmt("%s is outside the current working directory", subject) }
  end
end

---@param tool_opts? table
---@return CodeCompanion.Tools.PermissionRules
local function get_command_rules(tool_opts)
  tool_opts = tool_opts or {}
  local rules = vim.deepcopy(tool_opts.permissions or {})
  -- NOTE: `safe_commands` is the deprecated name for `always_allow`, and still replaces it when set
  if tool_opts.safe_commands then
    rules.always_allow = tool_opts.safe_commands
  end
  return rules
end

---@param command string
---@return boolean
local function is_chained(command)
  return command:find("[;&|<>`\n\r]") ~= nil or command:find("$(", 1, true) ~= nil
end

---@param opts { command: string, tool_opts?: table }
---@return CodeCompanion.Tools.Permission|nil
local function check_command(opts)
  local command = vim.trim(opts.command)
  local rules = get_command_rules(opts.tool_opts)
  local subject = fmt("`%s`", command)

  -- Every command in a chain is checked, so `ls; git push` can't slip past a rule for `git push`
  local commands = vim.tbl_map(vim.trim, vim.split(command, COMMAND_SEPARATORS))
  ---@param match_opts { list: string, values: string[] }
  local function match(match_opts)
    return match_list({
      rules = rules,
      list = match_opts.list,
      subject = subject,
      values = match_opts.values,
      matches = matches_command,
    })
  end

  local permission = match({ list = "always_deny", values = commands })
    or match({ list = "always_confirm", values = commands })
  if permission then
    return permission
  end
  if command ~= "" and not is_chained(command) then
    return match({ list = "always_allow", values = { command } })
  end
end

---Decide what Auto mode does with a tool call, from the user's permission rules
---@param opts { target: { path?: string, command?: string }, tool_opts?: table }
---@return CodeCompanion.Tools.Permission|nil
function M.check(opts)
  local target = opts.target
  if type(target.command) == "string" then
    return check_command({ command = target.command, tool_opts = opts.tool_opts })
  end
  if type(target.path) == "string" and target.path ~= "" then
    return check_path({ path = target.path, rules = get_path_rules(opts.tool_opts) })
  end
end

---Is a shell command on the tool's allow list, without chaining into another command?
---@param opts { command?: string, tool_opts?: table }
---@return boolean
function M.is_allowed_command(opts)
  if type(opts.command) ~= "string" then
    return false
  end
  local command = vim.trim(opts.command)
  if command == "" or is_chained(command) then
    return false
  end
  local rules = get_command_rules(opts.tool_opts)
  return find_rule({ rules = rules.always_allow, values = { command }, matches = matches_command }) ~= nil
end

return M
