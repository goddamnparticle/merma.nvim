-- Finding mermaid code in a buffer.
local M = {}

---@class merma.Block
---@field code string
---@field bufnr integer
---@field start integer 1-based line of the first code line
---@field stop integer 1-based line of the last code line

local function is_mermaid_info(info)
  -- ```mermaid   ```mermaid title   ```{mermaid}   ``` mermaid   ```{.mermaid}
  local s = info:lower():gsub("^%s*{?%s*%.?", "")
  return s == "mermaid" or s:match("^mermaid[%s},]") ~= nil
end

local function dedent(lines)
  local min
  for _, l in ipairs(lines) do
    if l:match("%S") then
      local ind = #l:match("^%s*")
      if not min or ind < min then
        min = ind
      end
    end
  end
  if not min or min == 0 then
    return lines
  end
  local res = {}
  for i, l in ipairs(lines) do
    res[i] = l:sub(min + 1)
  end
  return res
end

--- All fenced mermaid blocks in the buffer, in order.
---@return merma.Block[]
function M.all(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  local blocks = {}
  local open -- { char, len, start, mermaid }
  for i, line in ipairs(lines) do
    local _, fence, info = line:match("^(%s*)(`+)(.*)$")
    if not fence or #fence < 3 then
      _, fence, info = line:match("^(%s*)(~+)(.*)$")
      if fence and #fence < 3 then
        fence = nil
      end
    end
    if open then
      if fence and fence:sub(1, 1) == open.char and #fence >= open.len and not info:match("%S") then
        if open.mermaid then
          local body = {}
          for j = open.start + 1, i - 1 do
            body[#body + 1] = lines[j]
          end
          blocks[#blocks + 1] = {
            bufnr = bufnr,
            start = open.start + 1,
            stop = i - 1,
            fence_start = open.start,
            fence_stop = i,
            code = table.concat(dedent(body), "\n"),
          }
        end
        open = nil
      end
    elseif fence then -- any indent: fences nested in lists are common
      if not (fence:sub(1, 1) == "`" and info:find("`", 1, true)) then
        open = { char = fence:sub(1, 1), len = #fence, start = i, mermaid = is_mermaid_info(info) }
      end
    end
  end
  return blocks
end

local function whole_buffer(bufnr)
  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  return { bufnr = bufnr, start = 1, stop = #lines, code = table.concat(lines, "\n"), whole = true }
end

function M.is_mermaid_buffer(bufnr)
  local ft = vim.bo[bufnr].filetype
  local name = vim.api.nvim_buf_get_name(bufnr)
  return ft == "mermaid" or name:match("%.mmd$") ~= nil or name:match("%.mermaid$") ~= nil
end

--- Block containing `line`, else the nearest one.
---@return merma.Block?, boolean? exact
function M.at(bufnr, line)
  if M.is_mermaid_buffer(bufnr) then
    return whole_buffer(bufnr), true
  end
  local blocks = M.all(bufnr)
  local best, bestd
  for idx, b in ipairs(blocks) do
    b.index = idx
    b.count = #blocks
    if line >= b.fence_start and line <= b.fence_stop then
      return b, true
    end
    local d = line < b.fence_start and b.fence_start - line or line - b.fence_stop
    if not bestd or d < bestd then
      best, bestd = b, d
    end
  end
  return best, false
end

--- Lines selected in visual mode (fences, if selected, are dropped).
---@return merma.Block?
function M.range(bufnr, l1, l2)
  local lines = vim.api.nvim_buf_get_lines(bufnr, l1 - 1, l2, false)
  if #lines > 0 and lines[1]:match("^%s*[`~][`~][`~]") then
    table.remove(lines, 1)
    l1 = l1 + 1
  end
  if #lines > 0 and lines[#lines]:match("^%s*[`~][`~][`~]%s*$") then
    table.remove(lines)
    l2 = l2 - 1
  end
  local code = table.concat(dedent(lines), "\n")
  if not code:match("%S") then
    return nil
  end
  return { bufnr = bufnr, start = l1, stop = l2, code = code, selection = true }
end

--- Neighbour of block `b` in its buffer (dir = 1 next, -1 previous).
function M.neighbour(b, dir)
  if b.whole or b.selection then
    return nil
  end
  local blocks = M.all(b.bufnr)
  for idx, o in ipairs(blocks) do
    o.index = idx
    o.count = #blocks
  end
  if dir > 0 then
    for _, o in ipairs(blocks) do
      if o.fence_start > b.fence_start then
        return o
      end
    end
  else
    for i = #blocks, 1, -1 do
      if blocks[i].fence_start < b.fence_start then
        return blocks[i]
      end
    end
  end
end

--- Re-read a block after edits (by line position), keeping identity.
function M.refresh(b)
  if not vim.api.nvim_buf_is_valid(b.bufnr) then
    return b
  end
  if b.whole then
    return whole_buffer(b.bufnr)
  end
  if b.selection then
    return b
  end
  local nb = M.at(b.bufnr, b.fence_start)
  return nb or b
end

return M
