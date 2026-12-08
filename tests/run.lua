-- Headless integration test: nvim --headless -u NONE -l tests/run.lua
vim.opt.rtp:prepend(vim.fn.getcwd())
vim.o.termguicolors = true
vim.cmd("filetype on")
local failures = 0
local function check(name, cond, extra)
  print((cond and "ok   " or "FAIL ") .. name .. (extra and ("  " .. extra) or ""))
  if not cond then
    failures = failures + 1
  end
end
local function wait(ms, pred)
  return vim.wait(ms, pred, 10)
end

local merma = require("merma")
merma.setup({ viewer = "float", float = { protocol = "kitty" }, renderer = { prewarm = false } })
local blocks = require("merma.block")

vim.cmd("edit examples/demo.md")
local buf = vim.api.nvim_get_current_buf()
local all = blocks.all(buf)
check("finds 5 mermaid blocks", #all == 5, "got " .. #all)
check("indented block dedented", all[3] and all[3].code:match("^pie title") ~= nil)
check("tilde fence", all[4] and all[4].code:match("^stateDiagram") ~= nil)
local b, exact = blocks.at(buf, all[2].start + 2)
check("block at cursor", exact and b.fence_start == all[2].fence_start)
local nb, nexact = blocks.at(buf, 1)
check("nearest block when outside", nb and not nexact and nb.fence_start == all[1].fence_start)
check("neighbour next", blocks.neighbour(all[1], 1).fence_start == all[2].fence_start)
check("neighbour prev of first is nil", blocks.neighbour(all[1], -1) == nil)
local r = blocks.range(buf, all[1].fence_start, all[1].fence_stop)
check("range strips fences", r and r.code == all[1].code)

-- float viewer: track frames
local kitty = require("merma.kitty")
local shown = {}
kitty.show = function(id, path, cols, rows)
  table.insert(shown, { id = id, path = path, cols = cols, rows = rows, size = vim.uv.fs_stat(path).size })
end
local deleted = 0
kitty.delete = function()
  deleted = deleted + 1
end

vim.api.nvim_win_set_cursor(0, { all[1].start + 1, 0 })
local t0 = vim.uv.hrtime()
merma.preview()
local float = require("merma.float")
check(
  "first frame",
  wait(10000, function()
    return #shown >= 1
  end),
  string.format("%.0f ms (cold start)", (vim.uv.hrtime() - t0) / 1e6)
)
local st = float._state()
check("float window", st and vim.api.nvim_win_is_valid(st.win))
check("placeholders drawn", st.showing_image and #vim.api.nvim_buf_get_lines(st.buf, 0, -1, false) == st.rows)
local fit = st.scale
local cx0 = st.cx

local function press(keys)
  local n = #shown
  local t = vim.uv.hrtime()
  vim.api.nvim_feedkeys(vim.keycode(keys), "x", false)
  local ok = wait(3000, function()
    return #shown > n and not float._state().busy
  end)
  return ok, (vim.uv.hrtime() - t) / 1e6
end

local ok, ms = press("+")
check("zoom in renders frame", ok, string.format("%.0f ms", ms))
check("zoom changed scale", math.abs(float._state().scale - fit * 1.25) < 1e-6)
ok, ms = press("3+")
check("count zoom", ok and math.abs(float._state().scale - fit * 1.25 ^ 4) < 1e-6, string.format("%.0f ms", ms))
ok, ms = press("l")
check("pan right", ok and float._state().cx > cx0, string.format("%.0f ms", ms))
ok = press("j")
check("pan down", ok)
ok = press("0")
check("fit resets", ok and math.abs(float._state().scale - fit) < 1e-6)

require("merma.renderer").stop()
ok, ms = press("+")
check("recovers after renderer restart", ok and float._state().showing_image, string.format("%.0f ms", ms))

-- burst: 20 keys -> coalesced into far fewer frames
local n = #shown
vim.api.nvim_feedkeys(string.rep("l", 10) .. string.rep("+", 10), "x", false)
wait(3000, function()
  return not float._state().busy and not float._state().dirty
end)
wait(300, function()
  return false
end)
check("burst coalesced", #shown - n < 20 and #shown - n >= 1, (#shown - n) .. " frames for 20 keys")

ok = press("n")
check("next diagram", ok and float._state().block.fence_start == all[2].fence_start)
check("source cursor follows", vim.api.nvim_win_get_cursor(float._state().src_win)[1] == all[2].fence_start)

-- error display
vim.api.nvim_buf_set_lines(buf, all[2].start, all[2].start + 1, false, { "    this is -> not valid ][" })
vim.api.nvim_feedkeys("r", "x", false)
wait(3000, function()
  return not float._state().showing_image
end)
local text = table.concat(vim.api.nvim_buf_get_lines(float._state().buf, 0, -1, false), "\n")
check("syntax error shown", text:find("Parse error") ~= nil or text:find("rror") ~= nil)
vim.cmd("silent! undo")

vim.api.nvim_feedkeys("q", "x", false)
wait(500, function()
  return not float.is_open()
end)
check("closed", not float.is_open() and deleted >= 1)

-- sixel float
local sixel = require("merma.sixel")
check("da1 with sixel", sixel.parse_da1("\27[?1;2;4c") == true)
check("da1 without sixel", sixel.parse_da1("\27[?62;22c") == false)
check("da1 ignores other replies", sixel.parse_da1("\27[6;20;10t") == nil)
local painted = {}
sixel.show = function(data, row, col)
  table.insert(painted, { data = data, row = row, col = col })
end
local wipes = 0
local real_wipe = float._wipe
float._wipe = function()
  wipes = wipes + 1
  real_wipe()
end
local kitty_frames = #shown
require("merma.config").options.float.protocol = "sixel"
check("protocol forced to sixel", float.protocol() == "sixel")
vim.api.nvim_win_set_cursor(0, { all[1].start + 1, 0 })
merma.preview()
check(
  "sixel first frame painted",
  wait(10000, function()
    return #painted >= 1
  end)
)
st = float._state()
check("sixel float uses sixel", st and st.proto == "sixel" and #shown == kitty_frames)
local p = painted[#painted]
local w, h = p.data:match('^\27P0;1;0q"1;1;(%d+);(%d+)')
check("sixel sequence", w ~= nil and p.data:sub(-2) == "\27\\", p.data:sub(1, 24):gsub("\27", "ESC"))
check(
  "sixel image fills the window",
  tonumber(w) == (st.OW or st.W) and tonumber(h) == (st.OH or st.H),
  string.format("%sx%s vs %dx%d", w, h, st.OW or st.W, st.OH or st.H)
)
local cfg = vim.api.nvim_win_get_config(st.win)
check("painted at the window's first content cell", p.row == cfg.row + 2 and p.col == cfg.col + 2, p.row .. "," .. p.col)
local blank = true
for _, l in ipairs(vim.api.nvim_buf_get_lines(st.buf, 0, -1, false)) do
  blank = blank and l == ""
end
check("buffer is blank cells under the image", blank and #vim.api.nvim_buf_get_lines(st.buf, 0, -1, false) == st.rows)

local function press_sixel(keys)
  local n = #painted
  vim.api.nvim_feedkeys(vim.keycode(keys), "x", false)
  return wait(3000, function()
    return #painted > n and not float._state().busy
  end)
end
check("sixel zoom paints a new frame", press_sixel("+") and painted[#painted].data ~= p.data)
n = #painted
vim.cmd("redraw!")
check(
  "repainted after a full redraw",
  wait(1000, function()
    return #painted > n
  end)
)
n = #painted
local other = vim.api.nvim_open_win(vim.api.nvim_create_buf(false, true), false, {
  relative = "editor",
  row = 2,
  col = 2,
  width = 10,
  height = 2,
  zindex = 100,
})
vim.cmd("redraw")
vim.api.nvim_win_close(other, true)
check(
  "repainted after a popup on top closes",
  wait(1000, function()
    return #painted > n
  end)
)
wait(100, function()
  return false
end)
n = #painted
wait(300, function()
  return false
end)
check("no repaint loop when idle", #painted == n, (#painted - n) .. " extra paints")

-- an error replaces the image: the painted sixel is wiped
local w0 = wipes
local saved = vim.api.nvim_buf_get_lines(buf, all[1].start, all[1].start + 1, false)
vim.api.nvim_buf_set_lines(buf, all[1].start, all[1].start + 1, false, { "    this is -> not valid ][" })
vim.api.nvim_feedkeys("r", "x", false)
wait(3000, function()
  return not float._state().showing_image
end)
check("error wipes the sixel", wipes > w0 and not float._state().showing_image)
vim.api.nvim_buf_set_lines(buf, all[1].start, all[1].start + 1, false, saved)
w0 = wipes
vim.api.nvim_feedkeys("q", "x", false)
wait(500, function()
  return not float.is_open()
end)
check("sixel float closed and wiped", not float.is_open() and wipes > w0)
float._wipe = real_wipe
require("merma.config").options.float.protocol = "kitty"

-- export
local out = vim.fn.tempname() .. ".svg"
vim.api.nvim_win_set_cursor(0, { all[4].start, 0 })
merma.export(out)
check(
  "export svg",
  wait(5000, function()
    local s = vim.uv.fs_stat(out)
    return s and s.size > 1000
  end)
)
local outpdf = vim.fn.tempname() .. ".pdf"
merma.export(outpdf)
check(
  "export pdf",
  wait(5000, function()
    local s = vim.uv.fs_stat(outpdf)
    return s and s.size > 1000
  end)
)

-- external viewer with a fake viewer command
local log = vim.fn.tempname()
require("merma.config").options.external.cmd = { "sh", "-c", 'echo "$0" >> ' .. log .. "; sleep 30" }
vim.api.nvim_win_set_cursor(0, { all[1].start, 0 })
merma.preview({ viewer = "external" })
local ext = require("merma.external")
check(
  "external viewer started",
  wait(5000, function()
    return ext.is_open()
  end)
)
local path = ext._state().path
local m1 = vim.uv.fs_stat(path).mtime
vim.api.nvim_win_set_cursor(0, { all[3].start + 1, 0 })
vim.api.nvim_exec_autocmds("CursorMoved", { buffer = buf })
check(
  "follow re-renders on cursor move",
  wait(3000, function()
    local s = vim.uv.fs_stat(path)
    return s
      and (s.mtime.sec ~= m1.sec or s.mtime.nsec ~= m1.nsec)
      and ext._state().shown.fence_start == all[3].fence_start
  end)
)
ext.close()
check("external closed", not ext.is_open())

-- idle shutdown
local renderer = require("merma.renderer")
require("merma.config").options.renderer.idle_timeout = 200
renderer.request({ cmd = "ping" }, function() end)
check("renderer running", renderer.running())
check(
  "idle shutdown",
  wait(3000, function()
    return not renderer.running()
  end)
)
local pong
renderer.request({ cmd = "ping" }, function(res)
  pong = res.ok
end)
check(
  "restarts on demand",
  wait(5000, function()
    return pong
  end)
)

renderer.stop()
print(failures == 0 and "ALL PASSED" or (failures .. " FAILED"))
vim.cmd(failures == 0 and "qa!" or "cq!")
