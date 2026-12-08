-- Sixel output, for terminals without the kitty graphics protocol (Windows
-- Terminal, foot, WezTerm, iTerm2, mlterm, konsole, xterm -ti vt340, tmux
-- built with sixel support, ...).
--
-- A sixel image is not text: it is painted onto the screen at the cursor and
-- the terminal forgets where it came from. So the float fills its buffer with
-- blank cells, the image is painted over them at the window's screen position,
-- and it is painted again whenever Neovim redraws that part of the screen.
-- Inside tmux the sequence is sent as is: tmux (>= 3.4, built with sixel)
-- keeps the image in the pane and redraws it itself.
local term = require("merma.term")

local M = {}

-- true / false once the terminal answered our primary device attributes query
local da1_sixel = nil ---@type boolean?
local listening = false

--- Parse a DA1 reply (CSI ? Ps ; ... c); attribute 4 means sixel graphics.
---@param seq string
---@return boolean? nil when `seq` is not a DA1 reply
function M.parse_da1(seq)
  local params = seq:match("^\27%[%?([%d;]*)c$")
  if not params then
    return nil
  end
  return (";" .. params .. ";"):find(";4;", 1, true) ~= nil
end

--- Ask the terminal what it can do; the answer arrives as a TermResponse.
function M.listen()
  if listening then
    return
  end
  listening = true
  local group = vim.api.nvim_create_augroup("merma.sixel", { clear = true })
  vim.api.nvim_create_autocmd("TermResponse", {
    group = group,
    callback = function(ev)
      local seq = (type(ev.data) == "table" and ev.data.sequence) or ev.data or vim.v.termresponse
      if type(seq) ~= "string" then
        return
      end
      local r = M.parse_da1(seq)
      if r ~= nil then
        da1_sixel = r
      end
    end,
  })
  local function query()
    for _, ui in ipairs(vim.api.nvim_list_uis()) do
      if ui.stdout_tty then
        term.raw_send("\27[c")
        return
      end
    end
  end
  if #vim.api.nvim_list_uis() > 0 then
    query()
  else
    -- setup() ran before the TUI attached (e.g. from init.lua)
    vim.api.nvim_create_autocmd("UIEnter", { group = group, once = true, callback = query })
  end
end

-- Terminals known to draw sixel, by their environment.
local function env_says_sixel()
  local env = vim.env
  if env.WT_SESSION and env.WT_SESSION ~= "" then
    return true -- Windows Terminal (1.22+)
  end
  local prog = (env.TERM_PROGRAM or ""):lower()
  for _, p in ipairs({ "wezterm", "iterm.app", "mintty", "contour", "rio" }) do
    if prog == p then
      return true
    end
  end
  local t = (env.TERM or ""):lower()
  for _, p in ipairs({ "foot", "mlterm", "contour", "yaft", "wezterm" }) do
    if t:find(p, 1, true) then
      return true
    end
  end
  return env.KONSOLE_VERSION ~= nil and env.KONSOLE_VERSION ~= ""
end

--- Can sixel images be shown here?
function M.supported()
  if term.in_tmux then
    -- tmux only draws sixel when it was built with it and the attached
    -- client's terminal has it; it lists that as the `sixel` feature.
    local feats = term.tmux({ "display", "-p", "#{client_termfeatures}" }) or ""
    return (("," .. feats .. ","):find(",sixel,", 1, true)) ~= nil
  end
  if da1_sixel ~= nil then
    return da1_sixel
  end
  return env_says_sixel()
end

--- Paint sixel `data` with its top-left corner at screen cell (row, col), both
--- 1-based. The cursor is saved and restored, so Neovim never notices.
---@param data string a complete sixel DCS sequence
function M.show(data, row, col)
  term.raw_send(string.format("\0277\27[%d;%dH%s\0278", row, col, data))
end

-- for tests
function M._set_da1(v)
  da1_sixel = v
end

return M
