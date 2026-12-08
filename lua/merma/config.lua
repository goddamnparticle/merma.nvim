local M = {}

---@class merma.Config
M.defaults = {
  -- Where to show diagrams:
  --   "auto"     float if the terminal can show images (kitty graphics or sixel), else external
  --   "float"    floating window inside Neovim (see float.protocol)
  --   "external" separate viewer program (zathura by default)
  viewer = "auto",

  -- Mermaid theme: "auto" picks "dark" or "default" from 'background'.
  -- Any mermaid theme works: "default", "dark", "forest", "neutral", "base".
  theme = "auto",
  -- Diagram background: "auto" uses the Normal highlight's background,
  -- or a color like "#ffffff", or "transparent".
  background = "auto",
  -- Extra options passed to mermaid.initialize(), e.g. { flowchart = { curve = "basis" } }
  mermaid_config = {},

  -- Buffer-local mapping (normal + visual) in `filetypes` that previews the
  -- block under the cursor / the selection. false to disable.
  keymap = "<leader>mm",
  filetypes = { "markdown", "markdown.mdx", "mdx", "quarto", "rmd", "vimwiki", "mermaid", "norg", "org" },

  renderer = {
    node = "node",
    -- Chromium-family browser used headless. nil = autodetect (chromium, google-chrome, brave, edge)
    browser = nil,
    -- Start the renderer when a matching filetype is opened so the first
    -- preview is instant (costs one idle headless chromium).
    prewarm = true,
    -- Fetch mermaid.min.js automatically if it is missing.
    auto_build = true,
    -- Stop the renderer after this many ms without previews (frees the
    -- headless browser's memory; the next preview restarts it in ~0.5 s).
    -- 0 / false keeps it running for the whole session.
    idle_timeout = 10 * 60 * 1000,
  },

  float = {
    width = 0.9, -- fraction of the editor (or columns if > 1)
    height = 0.9, -- fraction of the editor (or lines if > 1)
    border = "rounded",
    pan_step = 0.1, -- fraction of the view moved by h/j/k/l
    big_pan_step = 0.5, -- H/J/K/L, <C-d>/<C-u>
    zoom_step = 1.25,
    max_fit_zoom = 2.0, -- never blow small diagrams up beyond this when fitting
    padding = 0.04, -- empty margin around the diagram when fitting
    hide_cursor = true,
    -- How the image reaches the terminal:
    --   "auto"  kitty graphics if the terminal has it, else sixel if it has that
    --   "kitty" kitty graphics protocol with unicode placeholders (kitty, ghostty)
    --   "sixel" sixel graphics (Windows Terminal, foot, WezTerm, iTerm2, konsole,
    --           mlterm, tmux >= 3.4 built with sixel, ...)
    protocol = "auto",
    -- Colour registers used per sixel frame (most terminals allow 256).
    sixel_colors = 256,
    -- Override the detected terminal cell size in pixels, e.g. { 10, 20 }.
    cell_size = nil,
    -- Remap or disable (false) keys inside the preview window.
    keys = {
      left = { "h", "<Left>" },
      down = { "j", "<Down>" },
      up = { "k", "<Up>" },
      right = { "l", "<Right>" },
      big_left = { "H", "<S-Left>" },
      big_down = { "J", "<C-d>", "<S-Down>" },
      big_up = { "K", "<C-u>", "<S-Up>" },
      big_right = { "L", "<S-Right>" },
      zoom_in = { "+", "=", "i", "<ScrollWheelUp>" },
      zoom_out = { "-", "_", "o", "<ScrollWheelDown>" },
      fit = { "0", "f" },
      fit_width = { "w" },
      top = { "gg" },
      bottom = { "G" },
      next = { "n", "]]", "<Tab>" },
      prev = { "N", "p", "[[", "<S-Tab>" },
      external = { "x" },
      reload = { "r" },
      close = { "q", "<Esc>" },
      help = { "?", "g?" },
    },
  },

  external = {
    -- Command; the file path is appended. zathura reloads changed files on
    -- its own and already pans with h/j/k/l and zooms with +/-.
    cmd = { "zathura" },
    -- "pdf" (vector, best with zathura / sioyek / mupdf), "png" or "svg"
    format = "pdf",
    -- While the viewer is open, show whichever mermaid block the cursor moves into.
    follow = true,
    -- While the viewer is open, re-render as you edit the block.
    live = true,
    debounce = 150,
    png_scale = 2,
  },
}

---@type merma.Config
M.options = vim.deepcopy(M.defaults)

function M.setup(opts)
  opts = opts or {}
  -- keys tables are replaced, not merged, so users can drop default keys
  local keys = opts.float and opts.float.keys
  M.options = vim.tbl_deep_extend("force", vim.deepcopy(M.defaults), opts)
  if keys then
    for action, lhs in pairs(keys) do
      M.options.float.keys[action] = lhs
    end
  end
  return M.options
end

return M
