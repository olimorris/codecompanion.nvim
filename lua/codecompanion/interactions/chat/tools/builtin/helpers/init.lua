local files = require("codecompanion.utils.files")

local fmt = string.format

local M = {}

---Check the user's path permission rules against the file the tool works on
---@param self CodeCompanion.Tools.Tool
---@return { path: string }
M.get_filepath_target = function(self)
  -- Resolved as the file tools resolve it, so rules see the same file the tool opens
  return { path = files.validate_and_normalize_path(self.args.filepath) }
end

---Rejection message back to the LLM
---@param self CodeCompanion.Tools.Tool
---@param opts table
---@return nil
M.rejected = function(self, opts)
  opts = opts or {}

  local rejection = opts.message or "The user declined to execute the tool"
  if opts.opts and opts.opts.reason then
    rejection = fmt('%s, with the reason: "%s"', rejection, opts.opts.reason)
  end

  return opts.tools.chat:add_tool_output(self, { content = rejection })
end

return M
