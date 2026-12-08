-- Preview in a separate program (zathura by default).
--
-- One file is rendered to and the viewer is started once; afterwards the file
-- is replaced atomically and the viewer reloads it. While the viewer runs, the
-- block under the cursor follows you around (and re-renders as you type).
local config = require("merma.config")
local renderer = require("merma.renderer")
local blocks = require("merma.block")

local M = {}

local state = {
  proc = nil, ---@type vim.SystemObj?
  path = nil,
  shown = nil, -- { bufnr, fence_start, code }
  timer = nil,
  gen = 0,
}

local function opts()
  return config.options.external
end

local function echo(msg, hl)
  vim.api.nvim_echo({ { "merma: " .. msg, hl or "WarningMsg" } }, false, {})
end

local function write_file(info, cb)
  local fmt = opts().format
  if fmt == "pdf" then
    renderer.request({ cmd = "pdf", key = info.key, out = state.path }, cb)
  elseif fmt == "svg" then
    renderer.request({ cmd = "svg", key = info.key, out = state.path }, cb)
  else
    local s = opts().png_scale or 2
    renderer.request({
      cmd = "shot",
      key = info.key,
      out = state.path,
      width = math.ceil(info.width * s) + 32,
      height = math.ceil(info.height * s) + 32,
      x = -16 / s,
      y = -16 / s,
      scale = s,
    }, cb)
  end
end

local function viewer_alive()
  return state.proc ~= nil
end

local function spawn()
  local cmd = vim.deepcopy(opts().cmd)
  if type(cmd) == "string" then
    cmd = vim.split(cmd, "%s+", { trimempty = true })
  end
  if vim.fn.executable(cmd[1]) ~= 1 then
    echo("viewer `" .. cmd[1] .. "` not found (set external.cmd)", "ErrorMsg")
    return
  end
  table.insert(cmd, state.path)
  local ok, proc = pcall(vim.system, cmd, { detach = false }, function()
    vim.schedule(function()
      state.proc = nil
      M.stop_follow()
    end)
  end)
  if not ok then
    echo("failed to start viewer: " .. tostring(proc), "ErrorMsg")
    return
  end
  state.proc = proc
  M.start_follow()
end

---@param block merma.Block
---@param quiet boolean? errors go to the echo area instead of a notification
function M.show(block, quiet)
  state.gen = state.gen + 1
  local gen = state.gen
  if not state.path then
    state.path = renderer.tmpdir() .. "/preview." .. opts().format
  end
  state.shown = { bufnr = block.bufnr, fence_start = block.fence_start, code = block.code }
  renderer.render(block.code, function(err, info)
    if gen ~= state.gen then
      return
    end
    if err then
      if quiet then
        echo((err:gsub("\n.*", "")))
      else
        vim.notify("merma: " .. err, vim.log.levels.ERROR)
      end
      return
    end
    write_file(info, function(res)
      if gen ~= state.gen then
        return
      end
      if not res.ok then
        echo(res.error or "write failed", "ErrorMsg")
        return
      end
      if quiet then
        vim.api.nvim_echo({}, false, {})
      end
      if not viewer_alive() then
        spawn()
      end
    end)
  end)
end

---@param block merma.Block
function M.open(block)
  M.show(block, false)
end

-- Follow the cursor / live edits -------------------------------------------

local function check()
  if not viewer_alive() then
    return
  end
  local buf = vim.api.nvim_get_current_buf()
  if vim.bo[buf].buftype ~= "" then
    return
  end
  local line = vim.api.nvim_win_get_cursor(0)[1]
  local b, exact = blocks.at(buf, line)
  if not b or not exact then
    return
  end
  local cur = state.shown
  local same = cur and cur.bufnr == b.bufnr and cur.fence_start == b.fence_start
  if same and cur.code == b.code then
    return
  end
  if same and not opts().live then
    return
  end
  if not same and not opts().follow then
    return
  end
  M.show(b, true)
end

local function schedule_check()
  state.timer = state.timer or vim.uv.new_timer()
  state.timer:stop()
  state.timer:start(opts().debounce or 150, 0, vim.schedule_wrap(check))
end

function M.start_follow()
  if not (opts().follow or opts().live) then
    return
  end
  local group = vim.api.nvim_create_augroup("merma.external", { clear = true })
  local fts = config.options.filetypes
  vim.api.nvim_create_autocmd({ "CursorMoved", "CursorMovedI", "TextChanged", "TextChangedI", "BufEnter" }, {
    group = group,
    callback = function(ev)
      local ft = vim.bo[ev.buf].filetype
      if vim.tbl_contains(fts, ft) or blocks.is_mermaid_buffer(ev.buf) then
        schedule_check()
      end
    end,
  })
  vim.api.nvim_create_autocmd("VimLeavePre", {
    group = group,
    callback = function()
      M.close()
    end,
  })
end

function M.stop_follow()
  pcall(vim.api.nvim_del_augroup_by_name, "merma.external")
  if state.timer then
    state.timer:stop()
  end
end

function M.is_open()
  return viewer_alive()
end

function M.close()
  M.stop_follow()
  if state.proc then
    pcall(state.proc.kill, state.proc, 15)
    state.proc = nil
  end
end

function M._state()
  return state
end

return M
