-- What the kitty and sixel backends share: talking to the outer terminal,
-- asking tmux about it, and the size of a cell in pixels.
local M = {}

M.in_tmux = vim.env.TMUX ~= nil and vim.env.TMUX ~= ""

---@param args string[]
---@return string? stdout, nil when tmux fails
function M.tmux(args)
  local ok, r = pcall(function()
    return vim.system(vim.list_extend({ "tmux" }, args), { text = true }):wait(1000)
  end)
  return ok and r and r.code == 0 and vim.trim(r.stdout or "") or nil
end

--- Write bytes straight to the terminal Neovim runs in.
function M.raw_send(data)
  if vim.api.nvim_ui_send then
    vim.api.nvim_ui_send(data)
  else
    vim.fn.chansend(vim.v.stderr, data)
  end
end

-- What tmux measured for the attached client's terminal (0 when it never
-- found out). A pane's own pixel size comes from its window instead, and
-- windows created before tmux learned the client's size (Windows Terminal
-- reports it only when asked) keep tmux's 16x32 placeholder for good.
local function tmux_cell_size()
  local s = M.tmux({ "display", "-p", "#{client_cell_width} #{client_cell_height}" })
  local w, h = (s or ""):match("^(%d+) (%d+)$")
  if w and tonumber(w) > 0 and tonumber(h) > 0 then
    return { tonumber(w), tonumber(h) }
  end
end

--- Cell size in pixels of the pty Neovim runs in: { width, height }.
--- Inside tmux this is the pane's, which is what tmux reads sixels with.
local ffi_ok, ffi = pcall(require, "ffi")
local ffi_defined = false
function M.cell_size()
  if ffi_ok then
    if not ffi_defined then
      pcall(
        ffi.cdef,
        [[
        typedef struct { unsigned short row, col, xpixel, ypixel; } merma_winsize;
        int ioctl(int fd, unsigned long request, ...);
      ]]
      )
      ffi_defined = true
    end
    local TIOCGWINSZ = vim.uv.os_uname().sysname == "Linux" and 0x5413 or 0x40087468
    local ws = ffi.new("merma_winsize")
    for _, fd in ipairs({ 2, 1, 0 }) do
      if ffi.C.ioctl(fd, TIOCGWINSZ, ws) == 0 and ws.xpixel > 0 and ws.col > 0 then
        return { ws.xpixel / ws.col, ws.ypixel / ws.row }
      end
    end
  end
  if M.in_tmux then
    local size = tmux_cell_size()
    if size then
      return size
    end
  end
  return { 10, 20 }
end

--- Cell size in pixels of the terminal the user looks at. Outside tmux this
--- is cell_size(); inside, the attached client's, when tmux knows it.
function M.terminal_cell_size()
  if M.in_tmux then
    local size = tmux_cell_size()
    if size then
      return size
    end
  end
  return M.cell_size()
end

return M
