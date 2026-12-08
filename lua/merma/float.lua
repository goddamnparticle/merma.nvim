-- Floating preview window, drawn with the kitty graphics protocol or sixel.
--
-- Every view change (pan / zoom / resize) asks the renderer for a fresh
-- screenshot of exactly the window's pixel size, so text stays crisp at any
-- zoom. Requests are coalesced: while one frame is in flight, further key
-- presses only update the target view and a single follow-up frame is drawn.
local config = require("merma.config")
local renderer = require("merma.renderer")
local kitty = require("merma.kitty")
local sixel = require("merma.sixel")
local term = require("merma.term")
local blocks = require("merma.block")

local M = {}

local ns = vim.api.nvim_create_namespace("merma.float")
local paint_ns = vim.api.nvim_create_namespace("merma.float.paint")
local image_id = math.random(32, 250)
local ZINDEX = 60

---@class merma.FloatState
local S = nil

local function opts()
  return config.options.float
end

local function has_border()
  local b = opts().border
  return b ~= nil and b ~= "none" and b ~= ""
end

local function size_of(v, total)
  if v <= 1 then
    return math.floor(total * v)
  end
  return math.min(math.floor(v), total)
end

--- Which image protocol the float will use, or nil if the terminal has none.
---@return "kitty"|"sixel"|nil
function M.protocol()
  local p = opts().protocol
  if p == "kitty" or p == "sixel" then
    return p
  end
  if kitty.supported() then
    return "kitty"
  end
  if sixel.supported() then
    return "sixel"
  end
  return nil
end

local function layout(proto)
  local o = opts()
  local border = has_border() and 2 or 0
  local ew, eh = vim.o.columns, vim.o.lines - vim.o.cmdheight - (vim.o.laststatus > 0 and 1 or 0)
  -- kitty placeholders can only address as many rows/columns as there are diacritics
  local max = proto == "kitty" and kitty.max_cells or math.huge
  local cols = math.min(size_of(o.width, ew) - border, max)
  local rows = math.min(size_of(o.height, eh) - border, max)
  cols, rows = math.max(cols, 10), math.max(rows, 4)
  local row = math.floor((eh - rows - border) / 2)
  if proto == "sixel" then
    -- a sixel that touches the last screen line makes the terminal scroll
    local last = row + border / 2 + rows -- 1-based screen line of the last content row
    if last >= vim.o.lines then
      rows = math.max(1, rows - (last - vim.o.lines + 1))
    end
  end
  return {
    relative = "editor",
    width = cols,
    height = rows,
    col = math.floor((ew - cols - border) / 2),
    row = row,
  }
end

-- 1-based screen cell of the window's top-left content cell
local function screen_origin(cfg)
  local b = has_border() and 1 or 0
  return cfg.row + b + 1, cfg.col + b + 1
end

-- S.W x S.H: the window's size in the terminal's pixels; frames are rendered
-- at this size. S.OW x S.OH (sixel inside tmux only): the size tmux expects,
-- because it reads a sixel with the pane's cell size and rescales it for the
-- terminal. They differ when the pane kept tmux's 16x32 placeholder; the
-- renderer then resizes each frame so that tmux's rescale is lossless.
local function pixel_size()
  local cell = opts().cell_size or term.terminal_cell_size()
  S.W, S.H = math.floor(S.cols * cell[1] + 0.5), math.floor(S.rows * cell[2] + 0.5)
  S.OW, S.OH = nil, nil
  if S.proto == "sixel" and term.in_tmux then
    local pane = term.cell_size()
    if pane[1] ~= cell[1] or pane[2] ~= cell[2] then
      S.OW, S.OH = math.floor(S.cols * pane[1] + 0.5), math.floor(S.rows * pane[2] + 0.5)
    end
  end
end

local function fit_scale()
  local pad = 1 - 2 * opts().padding
  local s = math.min(S.W / S.dw, S.H / S.dh) * pad
  return math.min(s, opts().max_fit_zoom)
end

local function clamp_view()
  local margin = opts().padding
  local hw, hh = S.W / (2 * S.scale), S.H / (2 * S.scale)
  local mx, my = margin * S.W / S.scale, margin * S.H / S.scale
  if S.dw * S.scale + 2 * mx * S.scale <= S.W then
    S.cx = S.dw / 2
  else
    S.cx = math.max(hw - mx, math.min(S.dw - hw + mx, S.cx))
  end
  if S.dh * S.scale + 2 * my * S.scale <= S.H then
    S.cy = S.dh / 2
  else
    S.cy = math.max(hh - my, math.min(S.dh - hh + my, S.cy))
  end
end

local function footer()
  if not (S and has_border() and vim.api.nvim_win_is_valid(S.win)) then
    return
  end
  local parts = {}
  if S.dw then
    parts[#parts + 1] = string.format(" %d%% ", math.floor(S.scale / S.fit * 100 + 0.5))
  end
  local b = S.block
  if b and b.index and b.count and b.count > 1 then
    parts[#parts + 1] = string.format(" %d/%d ", b.index, b.count)
  end
  parts[#parts + 1] = " ? help "
  pcall(vim.api.nvim_win_set_config, S.win, {
    title = " mermaid ",
    title_pos = "center",
    footer = table.concat(parts, "·"),
    footer_pos = "right",
  })
end

local function set_lines(lines, hl)
  if not (S and vim.api.nvim_buf_is_valid(S.buf)) then
    return
  end
  vim.bo[S.buf].modifiable = true
  vim.api.nvim_buf_set_lines(S.buf, 0, -1, false, lines)
  vim.bo[S.buf].modifiable = false
  vim.api.nvim_buf_clear_namespace(S.buf, ns, 0, -1)
  if hl then
    for i = 0, #lines - 1 do
      vim.api.nvim_buf_set_extmark(S.buf, ns, i, 0, { end_row = i + 1, hl_group = hl, hl_eol = true })
    end
  end
  pcall(vim.api.nvim_win_set_cursor, S.win, { 1, 0 })
end

local function message(text, hl)
  local lines = {}
  local msg = vim.split(text, "\n")
  local top = math.max(0, math.floor((S.rows - #msg) / 2))
  for _ = 1, top do
    lines[#lines + 1] = ""
  end
  for _, l in ipairs(msg) do
    local pad = math.max(0, math.floor((S.cols - vim.fn.strdisplaywidth(l)) / 2))
    lines[#lines + 1] = (hl == "ErrorMsg" and "  " or string.rep(" ", pad)) .. l
  end
  local had_sixel = S.proto == "sixel" and S.showing_image
  S.showing_image = false
  set_lines(lines, hl)
  if had_sixel then
    M._wipe()
  end
end

-- The buffer text under the image: kitty placeholders, or blank cells that a
-- sixel is painted over.
local function show_image_cells()
  if S.showing_image and S.placeholder_size == S.cols .. "x" .. S.rows then
    return
  end
  S.showing_image = true
  S.placeholder_size = S.cols .. "x" .. S.rows
  if S.proto == "sixel" then
    local lines = {}
    for i = 1, S.rows do
      lines[i] = ""
    end
    set_lines(lines, nil)
  else
    set_lines(kitty.placeholder_lines(S.cols, S.rows), nil)
  end
end

-- Sixel painting -------------------------------------------------------------
--
-- The terminal has no idea the image belongs to the float, so paint it after
-- Neovim has flushed its own drawing, and again whenever Neovim redraws the
-- window (which writes blank cells over it).

local function paint()
  if not S then
    return
  end
  S.paint_pending = false
  if S.proto ~= "sixel" or not S.showing_image or not S.sixel or not vim.api.nvim_win_is_valid(S.win) then
    return
  end
  -- flush pending screen updates first, so none of them lands on the image
  S.painting = true
  pcall(vim.cmd.redraw)
  S.painting = false
  sixel.show(S.sixel, S.screen_row, S.screen_col)
  S.paints = (S.paints or 0) + 1
end

local function schedule_paint()
  if not S or S.paint_pending then
    return
  end
  S.paint_pending = true
  vim.schedule(paint)
end

-- Does window `win` share screen lines with the image? tmux drops a whole
-- image when a line it covers is cleared or edited (not just the cells), so a
-- redraw of the source window beside the float can take the image with it.
local function shares_lines(win)
  if win == S.win then
    return true
  end
  local ok, pos = pcall(vim.api.nvim_win_get_position, win)
  if not ok then
    return false
  end
  local cfg = vim.api.nvim_win_get_config(win)
  if cfg.relative ~= "" and (cfg.zindex or 50) > ZINDEX then
    return false -- a popup above the preview: let it show
  end
  local top = pos[1] + 1 -- 1-based screen line
  local bottom = top + vim.api.nvim_win_get_height(win) -- one extra for border / statusline
  return top <= S.screen_row + S.rows - 1 and bottom >= S.screen_row
end

vim.api.nvim_set_decoration_provider(paint_ns, {
  on_win = function(_, win)
    if S and S.proto == "sixel" and S.showing_image and not S.painting and not S.paint_pending and shares_lines(win) then
      schedule_paint()
    end
    return false
  end,
})

--- Remove a painted sixel from the screen: clear and redraw everything.
function M._wipe()
  vim.schedule(function()
    pcall(vim.cmd, "redraw!")
  end)
end

local draw
local load

local function frame_done(res, path, gen)
  if not S or S.gen ~= gen then
    return
  end
  S.busy = false
  if not res.ok then
    if tostring(res.error):find("unknown diagram", 1, true) and not S.retried then
      -- renderer was restarted (idle timeout / crash): render again
      S.retried = true
      return load(S.block)
    end
    message("render failed:\n" .. tostring(res.error), "ErrorMsg")
    return
  end
  S.retried = false
  if S.proto == "sixel" then
    local f = io.open(path, "rb")
    local data = f and f:read("*a")
    if f then
      f:close()
    end
    if not data or data == "" then
      message("render failed:\ncould not read " .. path, "ErrorMsg")
      return
    end
    S.sixel = data
    show_image_cells()
    schedule_paint()
  else
    kitty.show(image_id, path, S.cols, S.rows)
    show_image_cells()
  end
  footer()
  if S.dirty then
    S.dirty = false
    draw()
  end
end

draw = function()
  if not S or not S.key then
    return
  end
  if S.busy then
    S.dirty = true
    return
  end
  S.busy = true
  S.frame = (S.frame + 1) % 2
  local six = S.proto == "sixel"
  local path = string.format("%s/float-%d-%d.%s", renderer.tmpdir(), image_id, S.frame, six and "six" or "png")
  local gen = S.gen
  renderer.request({
    cmd = six and "sixel" or "shot",
    key = S.key,
    out = path,
    width = S.W,
    height = S.H,
    x = S.cx - S.W / (2 * S.scale),
    y = S.cy - S.H / (2 * S.scale),
    scale = S.scale,
    colors = six and opts().sixel_colors or nil,
    bg = six and S.bg or nil,
    out_width = six and S.OW or nil,
    out_height = six and S.OH or nil,
  }, function(res)
    frame_done(res, path, gen)
  end)
end

local function reset_view()
  S.fit = fit_scale()
  S.scale = S.fit
  S.cx, S.cy = S.dw / 2, S.dh / 2
  clamp_view()
end

load = function(block)
  S.gen = S.gen + 1
  S.block = block
  S.key, S.dw = nil, nil
  S.busy, S.dirty = false, false
  local gen = S.gen
  if not S.showing_image then
    message("rendering…", "Comment")
  end
  footer()
  renderer.render(block.code, function(err, info)
    if not S or S.gen ~= gen then
      return
    end
    if err then
      message(err, "ErrorMsg")
      footer()
      return
    end
    S.key, S.dw, S.dh = info.key, math.max(1, info.width), math.max(1, info.height)
    S.bg = info.bg
    local bg = info.bg and tonumber(info.bg:sub(2), 16) or nil
    vim.api.nvim_set_hl(0, "MermaFloat", { fg = string.format("#%06x", image_id), ctermfg = image_id, bg = bg })
    vim.wo[S.win].winhighlight = "Normal:MermaFloat,NormalNC:MermaFloat"
    reset_view()
    draw()
  end)
end

-- Actions -------------------------------------------------------------------

local function pan(dx, dy)
  if not S.key then
    return
  end
  local n = vim.v.count1
  S.cx = S.cx + dx * n * S.W / S.scale
  S.cy = S.cy + dy * n * S.H / S.scale
  clamp_view()
  draw()
end

local function zoom(f)
  if not S.key then
    return
  end
  f = f ^ vim.v.count1
  S.scale = math.max(S.fit / 8, math.min(S.fit * 64, S.scale * f, 64))
  clamp_view()
  draw()
end

local function goto_block(b)
  if not b then
    vim.api.nvim_echo({ { "merma: no more mermaid blocks", "WarningMsg" } }, false, {})
    return
  end
  if S.src_win and vim.api.nvim_win_is_valid(S.src_win) and vim.api.nvim_win_get_buf(S.src_win) == b.bufnr then
    pcall(vim.api.nvim_win_set_cursor, S.src_win, { b.fence_start, 0 })
  end
  load(b)
end

M.actions = {
  left = function()
    pan(-opts().pan_step, 0)
  end,
  right = function()
    pan(opts().pan_step, 0)
  end,
  up = function()
    pan(0, -opts().pan_step)
  end,
  down = function()
    pan(0, opts().pan_step)
  end,
  big_left = function()
    pan(-opts().big_pan_step, 0)
  end,
  big_right = function()
    pan(opts().big_pan_step, 0)
  end,
  big_up = function()
    pan(0, -opts().big_pan_step)
  end,
  big_down = function()
    pan(0, opts().big_pan_step)
  end,
  zoom_in = function()
    zoom(opts().zoom_step)
  end,
  zoom_out = function()
    zoom(1 / opts().zoom_step)
  end,
  fit = function()
    if S.key then
      reset_view()
      draw()
    end
  end,
  fit_width = function()
    if not S.key then
      return
    end
    S.scale = S.W / S.dw * (1 - 2 * opts().padding)
    S.cy = 0
    clamp_view()
    draw()
  end,
  top = function()
    if S.key then
      S.cy = -math.huge
      clamp_view()
      draw()
    end
  end,
  bottom = function()
    if S.key then
      S.cy = math.huge
      clamp_view()
      draw()
    end
  end,
  next = function()
    goto_block(blocks.neighbour(S.block, 1))
  end,
  prev = function()
    goto_block(blocks.neighbour(S.block, -1))
  end,
  reload = function()
    load(blocks.refresh(S.block))
  end,
  external = function()
    local b = S.block
    M.close()
    require("merma.external").open(b)
  end,
  close = function()
    M.close()
  end,
  help = function()
    local lines = { "merma keys:" }
    local names = vim.tbl_keys(opts().keys)
    table.sort(names)
    for _, name in ipairs(names) do
      local lhs = opts().keys[name]
      if lhs then
        lhs = type(lhs) == "table" and table.concat(lhs, " ") or lhs
        lines[#lines + 1] = string.format("  %-10s %s", name, lhs)
      end
    end
    vim.api.nvim_echo({ { table.concat(lines, "\n") } }, false, {})
  end,
}

local saved_guicursor
local function hide_cursor(hide)
  if not opts().hide_cursor then
    return
  end
  if hide then
    if saved_guicursor == nil then
      saved_guicursor = vim.o.guicursor
      vim.api.nvim_set_hl(0, "MermaHiddenCursor", { blend = 100, nocombine = true })
      vim.o.guicursor = "a:MermaHiddenCursor/MermaHiddenCursor"
    end
  elseif saved_guicursor ~= nil then
    vim.o.guicursor = saved_guicursor
    saved_guicursor = nil
  end
end

local function map_keys(buf)
  for action, lhs in pairs(opts().keys) do
    local fn = M.actions[action]
    if fn and lhs then
      for _, l in ipairs(type(lhs) == "table" and lhs or { lhs }) do
        vim.keymap.set("n", l, fn, { buffer = buf, nowait = true, silent = true, desc = "merma: " .. action })
      end
    end
  end
end

local function relayout()
  if not S or not vim.api.nvim_win_is_valid(S.win) then
    return
  end
  local cfg = layout(S.proto)
  vim.api.nvim_win_set_config(S.win, vim.tbl_extend("force", cfg, { border = opts().border }))
  S.cols, S.rows = cfg.width, cfg.height
  S.screen_row, S.screen_col = screen_origin(cfg)
  pixel_size()
  if S.proto == "sixel" and S.showing_image then
    M._wipe() -- the old image stays where the window used to be
  end
  S.showing_image = false
  if S.key then
    local rel = S.scale / S.fit
    S.fit = fit_scale()
    S.scale = S.fit * rel
    clamp_view()
    draw()
  end
  footer()
end

---@param block merma.Block
function M.open(block)
  if S and vim.api.nvim_win_is_valid(S.win) then
    vim.api.nvim_set_current_win(S.win)
    load(block)
    return
  end
  local proto = M.protocol() or "kitty"
  if proto == "kitty" then
    kitty.enable_tmux_passthrough()
  end
  local src_win = vim.api.nvim_get_current_win()
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].filetype = "merma"
  local cfg = layout(proto)
  local win = vim.api.nvim_open_win(
    buf,
    true,
    vim.tbl_extend("force", cfg, {
      style = "minimal",
      border = opts().border,
      noautocmd = false,
      zindex = ZINDEX,
    })
  )
  for k, v in pairs({
    wrap = false,
    list = false,
    cursorline = false,
    cursorcolumn = false,
    spell = false,
    number = false,
    relativenumber = false,
    signcolumn = "no",
    foldcolumn = "0",
    colorcolumn = "",
    statuscolumn = "",
    sidescrolloff = 0,
    scrolloff = 0,
    conceallevel = 0,
  }) do
    vim.wo[win][k] = v
  end
  S = {
    buf = buf,
    win = win,
    src_win = src_win,
    proto = proto,
    cols = cfg.width,
    rows = cfg.height,
    gen = 0,
    frame = 0,
  }
  S.screen_row, S.screen_col = screen_origin(cfg)
  pixel_size()
  map_keys(buf)
  hide_cursor(true)

  local group = vim.api.nvim_create_augroup("merma.float", { clear = true })
  vim.api.nvim_create_autocmd("WinLeave", {
    group = group,
    buffer = buf,
    callback = function()
      vim.schedule(M.close)
    end,
  })
  vim.api.nvim_create_autocmd({ "BufWipeout", "WinClosed" }, {
    group = group,
    buffer = buf,
    callback = function()
      vim.schedule(M.close)
    end,
  })
  vim.api.nvim_create_autocmd("VimResized", { group = group, callback = relayout })
  if proto == "sixel" then
    -- the compositor re-sends the cells under a closing popup without
    -- redrawing our window: paint again
    vim.api.nvim_create_autocmd({ "WinClosed", "WinResized", "CmdlineLeave", "FocusGained", "TabEnter" }, {
      group = group,
      callback = function()
        if S and S.showing_image then
          schedule_paint()
        end
      end,
    })
  else
    vim.api.nvim_create_autocmd("VimLeavePre", {
      group = group,
      callback = function()
        kitty.delete(image_id)
      end,
    })
  end
  load(block)
end

function M.is_open()
  return S ~= nil
end

function M.close()
  if not S then
    return
  end
  local st = S
  S = nil
  pcall(vim.api.nvim_del_augroup_by_name, "merma.float")
  hide_cursor(false)
  if st.proto == "kitty" then
    kitty.delete(image_id)
  end
  if vim.api.nvim_win_is_valid(st.win) then
    pcall(vim.api.nvim_win_close, st.win, true)
  end
  if st.proto == "sixel" then
    -- cells that were blank before and after keep the painted image: repaint all
    M._wipe()
  end
  if st.src_win and vim.api.nvim_win_is_valid(st.src_win) then
    pcall(vim.api.nvim_set_current_win, st.src_win)
  end
end

-- for tests
function M._state()
  return S
end

return M
