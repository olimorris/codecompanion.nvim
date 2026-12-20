local baseline = require("codecompanion.interactions.code_review.baseline")
local config = require("codecompanion.config")
local store = require("codecompanion.interactions.code_review.store")

local api = vim.api

local CONSTANTS = {
  COMMENTS_FILE_GROUP = "codecompanion.code_review.comments_file",
  FILES_GROUP = "codecompanion.code_review.files",
  HL_GROUP = "CodeCompanionCodeReviewComment",
  HL_GROUP_COMMENTED_TEXT = "CodeCompanionCodeReviewCommentedText",
  NAMESPACE = api.nvim_create_namespace("codecompanion.code_review"),
}

local M = {}

---Where a rendered comment sits in the store and the extmark marking its words, keyed by buffer then extmark
---@type table<number, table<number, { index: number, span_id?: number }>>
local anchors = {}

---@return table
local function display()
  return config.interactions.code_review.display.comments
end

---Watch for files being opened, for only as long as there are comments to draw into them
---@param pending boolean
---@return nil
local function watch(pending)
  if not pending then
    pcall(api.nvim_del_augroup_by_name, CONSTANTS.FILES_GROUP)
    pcall(api.nvim_del_augroup_by_name, CONSTANTS.COMMENTS_FILE_GROUP)
    return
  end

  api.nvim_create_autocmd("BufReadPost", {
    desc = "Show the pending review comments in the file they were written against",
    group = api.nvim_create_augroup(CONSTANTS.FILES_GROUP, { clear = true }),
    callback = function(args)
      M.render(args.buf)
    end,
  })
end

---Redraw the comments whenever the buffer holding the comments file is written
---@param bufnr number
---@return nil
function M.watch_for_comments(bufnr)
  api.nvim_create_autocmd("BufWritePost", {
    desc = "Redraw the review comments after they've been edited by hand",
    buffer = bufnr,
    group = api.nvim_create_augroup(CONSTANTS.COMMENTS_FILE_GROUP, { clear = true }),
    callback = function()
      M.refresh()
    end,
  })
end

---@class CodeCompanion.CodeReview.Pending
---@field comments CodeCompanion.CodeReview.Comment[]
---@field root string

---Read the pending comments, resolved once per redraw and shared by every buffer drawn from it
---@return CodeCompanion.CodeReview.Pending
local function pending_comments()
  local root = baseline.storage_root()
  return { comments = store.comments(root), root = root }
end

---The comments written against the file a buffer is showing, paired with their store index
---@param opts { bufnr: number, review: CodeCompanion.CodeReview.Pending }
---@return { comment: CodeCompanion.CodeReview.Comment, index: number }[]
local function comments_in(opts)
  local name = api.nvim_buf_get_name(opts.bufnr)
  if name == "" then
    return {}
  end

  local path = vim.fs.relpath(opts.review.root, name)
  if not path then
    return {}
  end

  local found = {}
  for index, comment in ipairs(opts.review.comments) do
    if comment.path == path then
      table.insert(found, { comment = comment, index = index })
    end
  end

  return found
end

---Convert a byte offset into lines joined by newlines to a 0-indexed row and column
---@param opts { lines: string[], first_row: number, offset: number }
---@return { row: number, col: number }
local function to_position(opts)
  local remaining = opts.offset
  for index, line in ipairs(opts.lines) do
    if remaining <= #line then
      return { row = opts.first_row + index - 1, col = remaining }
    end
    remaining = remaining - #line - 1
  end
  return { row = opts.first_row + #opts.lines - 1, col = #opts.lines[#opts.lines] }
end

---The words a comment covers when it was left on part of a line, or nil for whole lines
---@param opts { bufnr: number, comment: CodeCompanion.CodeReview.Comment }
---@return { start_row: number, start_col: number, end_row: number, end_col: number }|nil
local function find_span(opts)
  local comment = opts.comment
  local lines = api.nvim_buf_get_lines(opts.bufnr, comment.start_line - 1, comment.end_line, false)
  local text = table.concat(lines, "\n")
  if comment.code == "" or text == comment.code then
    return nil
  end

  local start = text:find(comment.code, 1, true)
  if not start then
    return nil
  end

  local first_row = comment.start_line - 1
  local from = to_position({ lines = lines, first_row = first_row, offset = start - 1 })
  local to = to_position({ lines = lines, first_row = first_row, offset = start - 1 + #comment.code })
  return { start_row = from.row, start_col = from.col, end_row = to.row, end_col = to.col }
end

---@param opts { bufnr: number, row: number, comment: string, index: number, span?: table }
---@return nil
function M.place_comment(opts)
  if not display().enabled then
    return
  end

  local virt_lines = {}
  for _, line in ipairs(vim.split(opts.comment, "\n", { plain = true })) do
    table.insert(virt_lines, { { display().icon .. line, CONSTANTS.HL_GROUP } })
  end

  -- Row is 0-indexed
  local id = api.nvim_buf_set_extmark(opts.bufnr, CONSTANTS.NAMESPACE, opts.row, 0, {
    virt_lines = virt_lines,
    virt_lines_above = true,
    virt_lines_overflow = display().overflow,
  })

  local span_id
  if opts.span then
    span_id = api.nvim_buf_set_extmark(opts.bufnr, CONSTANTS.NAMESPACE, opts.span.start_row, opts.span.start_col, {
      end_row = opts.span.end_row,
      end_col = opts.span.end_col,
      hl_group = CONSTANTS.HL_GROUP_COMMENTED_TEXT,
    })
  end

  anchors[opts.bufnr] = anchors[opts.bufnr] or {}
  anchors[opts.bufnr][id] = { index = opts.index, span_id = span_id }
end

---Draw the comments a review holds into a buffer
---@param opts { bufnr: number, review: CodeCompanion.CodeReview.Pending }
---@return nil
local function draw(opts)
  local bufnr = opts.bufnr
  M.clear(bufnr)
  if not display().enabled or not api.nvim_buf_is_loaded(bufnr) then
    return
  end

  local last_line = api.nvim_buf_line_count(bufnr)

  for _, entry in ipairs(comments_in(opts)) do
    M.place_comment({
      bufnr = bufnr,
      comment = entry.comment.comment,
      index = entry.index,
      row = math.min(entry.comment.start_line, last_line) - 1,
      span = find_span({ bufnr = bufnr, comment = entry.comment }),
    })
  end
end

---Remove the rendered comments from a buffer
---@param bufnr number
---@return nil
function M.clear(bufnr)
  if api.nvim_buf_is_valid(bufnr) then
    api.nvim_buf_clear_namespace(bufnr, CONSTANTS.NAMESPACE, 0, -1)
  end
  anchors[bufnr] = nil
end

---Draw the pending comments above the lines they were written against
---@param bufnr number
---@return nil
function M.render(bufnr)
  draw({ bufnr = bufnr, review = pending_comments() })
end

---Redraw every loaded buffer, so a change to the store is reflected everywhere
---@return nil
function M.refresh()
  local review = pending_comments()
  watch(#review.comments > 0)

  for bufnr, _ in pairs(anchors) do
    if not api.nvim_buf_is_valid(bufnr) then
      anchors[bufnr] = nil
    end
  end

  for _, bufnr in ipairs(api.nvim_list_bufs()) do
    if api.nvim_buf_is_loaded(bufnr) then
      draw({ bufnr = bufnr, review = review })
    end
  end
end

---Remove the rendered comments from every buffer
---@return nil
function M.clear_all()
  watch(false)

  for bufnr, _ in pairs(anchors) do
    M.clear(bufnr)
  end
  anchors = {}
end

---@param opts { bufnr: number, span_id?: number, line: number, col?: number }
---@return boolean
local function is_inside_span(opts)
  if not (opts.span_id and opts.col) then
    return false
  end

  local mark = api.nvim_buf_get_extmark_by_id(opts.bufnr, CONSTANTS.NAMESPACE, opts.span_id, { details = true })
  if not mark[1] then
    return false
  end

  -- Rows are 0-indexed and the end column is exclusive, as `nvim_buf_set_extmark` stores them
  local row = opts.line - 1
  local is_after_start = row > mark[1] or (row == mark[1] and opts.col >= mark[2])
  local is_before_end = row < mark[3].end_row or (row == mark[3].end_row and opts.col < mark[3].end_col)
  return is_after_start and is_before_end
end

---The pending comment on a line, preferring the one whose words hold the column, tracked as the line moves
---@param opts { bufnr: number, line: number, col?: number }
---@return { comment: CodeCompanion.CodeReview.Comment, index: number }|nil
function M.comment_at(opts)
  local placed = anchors[opts.bufnr]
  if not placed then
    return
  end

  local review = pending_comments()
  local first
  for id, anchor in pairs(placed) do
    local position = api.nvim_buf_get_extmark_by_id(opts.bufnr, CONSTANTS.NAMESPACE, id, {})
    if position[1] and position[1] + 1 == opts.line and review.comments[anchor.index] then
      local found = { comment = review.comments[anchor.index], index = anchor.index }
      if is_inside_span({ bufnr = opts.bufnr, span_id = anchor.span_id, line = opts.line, col = opts.col }) then
        return found
      end
      if not first or found.index < first.index then
        first = found
      end
    end
  end

  return first
end

return M
