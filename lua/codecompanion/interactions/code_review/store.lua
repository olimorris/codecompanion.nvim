local baseline = require("codecompanion.interactions.code_review.baseline")
local config = require("codecompanion.config")
local files = require("codecompanion.utils.files")
local log = require("codecompanion.utils.log")
local markdown = require("codecompanion.utils.markdown")

local fmt = string.format

---@class CodeCompanion.CodeReview.Comment
---@field comment string
---@field code string
---@field filetype? string
---@field path string
---@field start_line number
---@field end_line number
---@field start_col? number
---@field end_col? number

local M = {}

---@param root string
---@return string
local function get_dir(root)
  return vim.fs.joinpath(config.interactions.code_review.opts.storage_dir, files.flatten_path(root))
end

---@param root string
---@return string
local function get_branch_dir(root)
  local branch = baseline.get_branch(root)
  if not branch then
    -- Detached HEAD, or no git at all; state lives at the repo level
    return get_dir(root)
  end

  return vim.fs.joinpath(get_dir(root), files.flatten_path(branch))
end

---@param name string The file's name within the branch directory
---@return fun(root: string): string
local function branch_file(name)
  return function(root)
    return vim.fs.joinpath(get_branch_dir(root), name)
  end
end

---@param path string
---@return nil
local function delete(path)
  if files.exists(path) then
    files.delete(path)
  end
end

---@param path string
---@return string[]
local function read_lines(path)
  if not files.exists(path) then
    return {}
  end
  return vim.tbl_filter(function(line)
    return line ~= ""
  end, files.read_lines(path))
end

---Read a file of lines into a set
---@param path string
---@return table<string, boolean>
local function read_set(path)
  local set = {}
  for _, line in ipairs(read_lines(path)) do
    set[line] = true
  end
  return set
end

---Append a line to a file, skipped when it's already present
---@param opts { path: string, value: string }
---@return nil
local function append(opts)
  local path = opts.path
  if read_set(path)[opts.value] then
    return
  end
  local existing = files.exists(path) and files.read(path) or ""
  files.write_to_path(path, existing .. opts.value .. "\n")
end

---The comment's location as `path:line-line`, or `path:line:col-line:col` when it's on part of a line
---@param comment CodeCompanion.CodeReview.Comment
---@return string
local function format_location(comment)
  if comment.start_col then
    return fmt("%s:%d:%d-%d:%d", comment.path, comment.start_line, comment.start_col, comment.end_line, comment.end_col)
  end
  return fmt("%s:%d-%d", comment.path, comment.start_line, comment.end_line)
end

---Format a comment as a markdown section
---@param comment CodeCompanion.CodeReview.Comment
---@return string
local function format(comment)
  return fmt(
    "## %s\n\n%s\n\n%s",
    format_location(comment),
    markdown.form_codeblock(comment.code, { ft = comment.filetype }),
    comment.comment
  )
end

---Read a section heading back into the comment it starts
---@param line string
---@return table|nil
local function parse_heading(line)
  local path, start_line, start_col, end_line, end_col = line:match("^## (.+):(%d+):(%d+)%-(%d+):(%d+)%s*$")
  if path then
    return {
      path = path,
      start_line = tonumber(start_line),
      start_col = tonumber(start_col),
      end_line = tonumber(end_line),
      end_col = tonumber(end_col),
    }
  end

  local whole_path, first_line, last_line = line:match("^## (.+):(%d+)%-(%d+)%s*$")
  if whole_path then
    return { path = whole_path, start_line = tonumber(first_line), end_line = tonumber(last_line) }
  end
end

---Close off a comment section being parsed, keeping it only if it has any text
---@param opts { comment?: table, comments: CodeCompanion.CodeReview.Comment[], prose: string[] }
---@return nil
local function finish(opts)
  local comment = opts.comment
  if not comment then
    return
  end
  comment.code = comment.code or ""
  comment.comment = vim.trim(table.concat(opts.prose, "\n"))
  if comment.comment == "" then
    return log:warn("[Code Review] Skipping a comment with no text (%s:%d)", comment.path, comment.start_line)
  end
  table.insert(opts.comments, comment)
end

---Parse the markdown comments file back into comments
---@param contents string
---@return CodeCompanion.CodeReview.Comment[]
local function parse(contents)
  local comments = {}
  local comment, prose, code
  local open_backticks

  for _, line in ipairs(vim.split(contents, "\n", { plain = true })) do
    local heading = not open_backticks and parse_heading(line)
    if heading then
      finish({ comment = comment, comments = comments, prose = prose or {} })
      comment = heading
      prose, code = {}, nil
    elseif comment then
      local backticks, ft = line:match("^(````+)(%S*)%s*$")
      if not open_backticks and not comment.code and backticks then
        open_backticks = backticks
        comment.filetype = ft ~= "" and ft or nil
        code = {}
      elseif open_backticks and line:match("^" .. open_backticks .. "%s*$") then
        open_backticks = nil
        comment.code = table.concat(code, "\n")
      elseif open_backticks then
        table.insert(code, line)
      else
        table.insert(prose, line)
      end
    end
  end
  finish({ comment = comment, comments = comments, prose = prose or {} })

  return comments
end

---The path of the comments file for a repo
---@param root string
---@return string
function M.comments_path(root)
  return vim.fs.joinpath(get_branch_dir(root), "comments.md")
end

---@param path string
---@return CodeCompanion.CodeReview.Comment[]
local function read_blocks(path)
  if not files.exists(path) then
    return {}
  end
  return parse(files.read(path))
end

---Write comments as markdown sections, or delete the file when there are none
---@param opts { path: string, comments: CodeCompanion.CodeReview.Comment[] }
---@return nil
local function write_blocks(opts)
  if #opts.comments == 0 then
    return delete(opts.path)
  end

  local blocks = {}
  for _, comment in ipairs(opts.comments) do
    table.insert(blocks, format(comment))
  end

  files.write_to_path(opts.path, table.concat(blocks, "\n") .. "\n")
end

---Return all pending comments for a repo
---@param root string
---@return CodeCompanion.CodeReview.Comment[]
function M.comments(root)
  return read_blocks(M.comments_path(root))
end

---@param opts { path: string, comment: CodeCompanion.CodeReview.Comment }
---@return nil
local function append_block(opts)
  local existing = files.exists(opts.path) and files.read(opts.path) or ""
  local separator = existing ~= "" and "\n" or ""

  files.write_to_path(opts.path, existing .. separator .. format(opts.comment) .. "\n")
end

---Append a comment to the store
---@param root string
---@param comment CodeCompanion.CodeReview.Comment
---@return nil
function M.add_comment(root, comment)
  append_block({ path = M.comments_path(root), comment = comment })
end

---Write the pending comments to disk, or, delete the file if there are none
---@param root string
---@param comments CodeCompanion.CodeReview.Comment[]
---@return nil
function M.write_comments(root, comments)
  write_blocks({ path = M.comments_path(root), comments = comments })
end

---Delete all pending comments for a repo
---@param root string
---@return nil
function M.clear_comments(root)
  delete(M.comments_path(root))
end

---The path of the last submitted review for a repo
---@param root string
---@return string
function M.review_path(root)
  -- Repo-level, not per-branch, so the path referenced in e.g. a CLAUDE.md stays static
  return vim.fs.joinpath(get_dir(root), "review.md")
end

---Move the pending comments to the submitted review file, returning its path
---@param root string
---@return string|nil
function M.submit(root)
  local ok, error = files.rename(M.comments_path(root), M.review_path(root))
  if not ok then
    log:error("[Code Review] Could not write the file: `%s`", error)
    return nil
  end

  return M.review_path(root)
end

---Move a submitted review back to the pending comments, when the round it belonged to could not be closed
---@param root string
---@return nil
function M.unsubmit(root)
  local ok, error = files.rename(M.review_path(root), M.comments_path(root))
  if not ok then
    log:error("[Code Review] Could not restore the pending comments: `%s`", error)
  end
end

local sent_path = branch_file("sent.md")

---The comments sent with the last review, kept so the agent's response can be read against them
---@param root string
---@return CodeCompanion.CodeReview.Comment[]
function M.sent(root)
  return read_blocks(sent_path(root))
end

---@param root string
---@param comments CodeCompanion.CodeReview.Comment[]
---@return nil
function M.write_sent(root, comments)
  -- Only the next review's markers depend on this file, so failing to write it must not stop the comments being sent
  local ok, error = pcall(write_blocks, { path = sent_path(root), comments = comments })
  if not ok then
    log:error("[Code Review] Could not record the sent comments: `%s`", error)
  end
end

---@param root string
---@return nil
function M.clear_sent(root)
  delete(sent_path(root))
end

local round_path = branch_file("round")

---Mark a round of agent work as begun, so the baseline holds until it's reviewed
---@param root string
---@return nil
function M.begin_round(root)
  files.write_to_path(round_path(root), "")
end

---Has a round of agent work begun since the baseline was last advanced?
---@param root string
---@return boolean
function M.round_open(root)
  return files.exists(round_path(root))
end

---Close the round, so the next submission re-baselines
---@param root string
---@return nil
function M.clear_round(root)
  delete(round_path(root))
end

local accepted_path = branch_file("accepted.txt")

---Return the ids of the hunks the user has accepted, as a set
---@param root string
---@return table<string, boolean>
function M.accepted(root)
  return read_set(accepted_path(root))
end

---Record a hunk the user has accepted
---@param root string
---@param id number
---@return nil
function M.accept(root, id)
  append({ path = accepted_path(root), value = tostring(id) })
end

---Take a hunk back out of the accepted set
---@param root string
---@param id number|string
---@return nil
function M.unaccept(root, id)
  local path = accepted_path(root)
  local kept = vim.tbl_filter(function(line)
    return line ~= tostring(id)
  end, read_lines(path))

  if #kept == 0 then
    return delete(path)
  end

  files.write_to_path(path, table.concat(kept, "\n") .. "\n")
end

---Forget the accepted hunks for a repo
---@param root string
---@return nil
function M.clear_accepted(root)
  delete(accepted_path(root))
end

return M
