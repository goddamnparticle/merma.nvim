local M = {}

function M.check()
  local h = vim.health
  local config = require("merma.config").options
  local renderer = require("merma.renderer")
  local kitty = require("merma.kitty")

  h.start("merma: renderer")
  if vim.fn.executable(config.renderer.node) == 1 then
    local v = vim.trim(vim.fn.system({ config.renderer.node, "--version" }))
    h.ok("node " .. v)
  else
    h.error("`" .. config.renderer.node .. "` not found", "Install Node.js (>= 18)")
  end
  if vim.uv.fs_stat(renderer.bundle) then
    h.ok("mermaid bundle: " .. renderer.bundle)
  else
    h.warn("mermaid.min.js missing", "Run :Merma build (it is also fetched automatically on first use)")
  end
  local browser = config.renderer.browser
  if browser then
    if vim.fn.executable(browser) == 1 or vim.uv.fs_stat(browser) then
      h.ok("browser: " .. browser)
    else
      h.error("configured browser not found: " .. browser)
    end
  else
    local found
    for _, b in ipairs({
      "chromium",
      "chromium-browser",
      "google-chrome-stable",
      "google-chrome",
      "brave",
      "brave-browser",
      "microsoft-edge",
    }) do
      if vim.fn.executable(b) == 1 then
        found = vim.fn.exepath(b)
        break
      end
    end
    if found then
      h.ok("browser: " .. found)
    else
      h.error("no Chromium-based browser found", "Install chromium or set renderer.browser")
    end
  end

  h.start("merma: float viewer (kitty graphics)")
  if kitty.supported() then
    h.ok("terminal supports kitty graphics unicode placeholders")
  else
    h.info("terminal not detected as kitty/ghostty: viewer=auto will use the external viewer")
  end
  if kitty.in_tmux then
    if kitty.tmux_passthrough_ok() then
      h.ok("tmux allow-passthrough is on")
    else
      h.warn(
        "tmux allow-passthrough is off (merma turns it on for the pane when opening the float)",
        "Add `set -g allow-passthrough on` to tmux.conf"
      )
    end
  end
  local cell = config.float.cell_size or kitty.cell_size()
  h.info(string.format("cell size: %sx%s px", cell[1], cell[2]))
  if not vim.o.termguicolors then
    h.info("'termguicolors' is off: image ids use the 256-colour palette (works, ids <= 255)")
  end

  h.start("merma: external viewer")
  local cmd = config.external.cmd
  cmd = type(cmd) == "string" and vim.split(cmd, "%s+")[1] or cmd[1]
  if vim.fn.executable(cmd) == 1 then
    h.ok(cmd .. " (" .. config.external.format .. ")")
  else
    h.warn("`" .. cmd .. "` not found", "Install zathura (with zathura-pdf-mupdf / -poppler) or set external.cmd")
  end
end

return M
