# merma.nvim

Preview the mermaid diagrams in your markdown files without leaving Neovim.
Put the cursor in a ` ```mermaid ` block, press `<leader>mm`, and the diagram
opens in a floating window. Pan it with `h j k l` and zoom with `+ -`. The
float works in terminals with the kitty graphics protocol (kitty, ghostty) and
in terminals with sixel graphics (Windows Terminal, foot, WezTerm, iTerm2,
konsole, mlterm, tmux built with sixel). If your terminal can't show images,
it opens in zathura instead, and zathura follows your cursor from block to block.

```
 ┌───────────────────────── mermaid ─────────────────────────┐
 │                                                           │
 │                    ┌───────────────┐                      │
 │                    │ Open markdown │                      │
 │                    └───────┬───────┘                      │
 │                            ▼                              │
 │                     ◇ Mermaid block? ◇                    │
 │                         ...                               │
 └──────────────────────────────────── 100% · 1/5 · ? help ──┘
```

## Why it's fast

- **One warm renderer.** A small Node script keeps one headless Chromium running
  with mermaid already loaded. It talks to Chromium over `--remote-debugging-pipe`,
  so it needs no puppeteer and no `npm install`. On a typical machine the first
  preview takes about 0.5 s and each later one about 50 ms.
- **Every view change is a fresh vector render.** Panning or zooming takes a new
  screenshot of the SVG that is already laid out, at the exact pixel size of
  the window. Text stays sharp at 800 %, and each frame takes about 50 ms.
- **Fast key presses are merged.** Holding `l` or `+` never queues up stale
  frames: while one frame renders, only the newest view is kept.
- **The image is placed as text.** With the kitty graphics protocol, the float
  uses *Unicode placeholders*. The image lives in placeholder characters, so it
  moves, clips and hides with the window, and survives tmux pane and window
  switches.
- **No frame pacing.** Chromium runs with `--disable-frame-rate-limit` and
  writes lightly compressed PNGs, so a screenshot takes ~20 ms, not ~40 ms
  plus PNG time.
- **Sixel without dependencies.** On sixel terminals, the renderer turns each
  frame into sixel itself (PNG decode, a palette made once per diagram,
  run-length bands): a full-screen frame is ready about 50 ms after the key
  press. Neovim paints it over the float's blank cells after each redraw.

## Requirements

- Neovim ≥ 0.10 (0.12 recommended)
- Node.js ≥ 18
- A Chromium-based browser: chromium, google-chrome, brave or edge. It only
  runs headless.
- For the float, one of:
  - **kitty** or **ghostty** (kitty graphics protocol). Inside tmux you need
    `set -g allow-passthrough on`; merma turns it on for the current pane if
    it is off.
  - a **sixel** terminal: Windows Terminal ≥ 1.22, foot, WezTerm, iTerm2,
    konsole, mlterm, contour, `xterm -ti vt340`. Inside tmux you need
    tmux ≥ 3.4 built with `--enable-sixel` (`tmux display -p
    '#{client_termfeatures}'` lists `sixel`); no passthrough is needed.
- For the external viewer: **zathura** (with a PDF backend), or anything set
  in `external.cmd`.

`:checkhealth merma` checks all of these.

## Install

[lazy.nvim](https://github.com/folke/lazy.nvim):

```lua
{
  "goddamnparticle/merma.nvim",
  build = "./build.sh",           -- fetches mermaid.min.js (also done automatically on first use)
  ft = { "markdown", "mermaid" },
  opts = {},
}
```

For a local checkout:

```lua
{ dir = "~/merma.nvim", build = "./build.sh", ft = { "markdown", "mermaid" }, opts = {} }
```

`build.sh` downloads one file, `renderer/vendor/mermaid.min.js` (about 3.5 MB),
with `npm pack`, or with curl/wget from jsDelivr if npm is missing. To pin a
version, run `./build.sh 11.4.1`.

## Usage

| Where                                     | Action                                                   |
| ----------------------------------------- | -------------------------------------------------------- |
| `<leader>mm` (normal)                     | preview the block under the cursor, or the nearest block |
| `<leader>mm` (visual)                     | preview the selected lines                               |
| `:Merma`                                  | same as `<leader>mm`; takes a range                      |
| `:Merma float` / `:Merma external`        | force a viewer                                           |
| `:Merma export [file.svg\|png\|pdf]`      | write the diagram to a file                              |
| `:Merma close`                            | close the float and the external viewer                  |
| `:Merma build` / `:Merma restart`         | re-fetch mermaid / restart the renderer                  |
| `<Plug>(merma-preview)`                   | for your own mapping                                     |

Supported blocks: ` ```mermaid `, ` ~~~mermaid `, ` ```{mermaid} `,
` ```mermaid title="x" `, and fenced blocks indented under list items. In
`*.mmd`, `*.mermaid` and `ft=mermaid` buffers, the whole buffer is the diagram.

### Keys in the float

| Keys                                   | Action                                         |
| -------------------------------------- | ---------------------------------------------- |
| `h` `j` `k` `l` / arrows               | pan (takes a count: `5l`)                      |
| `H` `J` `K` `L` / `<C-u>` `<C-d>`      | pan by half a screen                           |
| `+` `=` `i` / scroll up                | zoom in                                        |
| `-` `_` `o` / scroll down              | zoom out                                       |
| `0` `f`                                | fit to window                                  |
| `w`                                    | fit width, jump to top                         |
| `gg` / `G`                             | top / bottom                                   |
| `n` `]]` `<Tab>` / `N` `p` `[[` `<S-Tab>` | next / previous diagram in the file (the cursor in your buffer follows) |
| `r`                                    | reload (re-read the block)                     |
| `x`                                    | open in the external viewer                    |
| `q` `<Esc>`                            | close                                          |
| `?`                                    | list keys                                      |

### External viewer (zathura)

`:Merma external`, or `viewer = "external"`, renders a vector PDF and opens it
in zathura. zathura already pans with `h j k l` and zooms with `+ -`. While
the viewer is open:

- moving the cursor into another mermaid block shows that block (`follow`)
- editing a block re-renders it as you type (`live`)

The file is replaced atomically, so zathura reloads it in place. Use `:Merma close`
or close the zathura window to stop.

## Configuration

These are the defaults:

```lua
require("merma").setup({
  viewer = "auto",            -- "auto" | "float" | "external"
  theme = "auto",             -- mermaid theme; auto = "dark"/"default" from 'background'
  background = "auto",        -- "auto" (Normal bg) | "#rrggbb" | "transparent"
  mermaid_config = {},        -- passed to mermaid.initialize(), e.g. { flowchart = { curve = "basis" } }
  keymap = "<leader>mm",      -- buffer-local in `filetypes`; false to disable
  filetypes = { "markdown", "markdown.mdx", "mdx", "quarto", "rmd", "vimwiki", "mermaid", "norg", "org" },

  renderer = {
    node = "node",
    browser = nil,            -- autodetect chromium / chrome / brave / edge
    prewarm = true,           -- start the renderer when a file with mermaid blocks is opened
    auto_build = true,        -- fetch mermaid.min.js on first use if missing
    idle_timeout = 600000,    -- ms without previews before the browser is stopped (0 = never)
  },

  float = {
    width = 0.9, height = 0.9, -- fraction of the editor, or absolute cells if > 1
    border = "rounded",
    pan_step = 0.1,            -- fraction of the view per h/j/k/l
    big_pan_step = 0.5,
    zoom_step = 1.25,
    max_fit_zoom = 2.0,        -- don't blow tiny diagrams up beyond 2x when fitting
    padding = 0.04,
    hide_cursor = true,
    protocol = "auto",         -- "auto" | "kitty" | "sixel"; auto prefers kitty, then sixel
    sixel_colors = 256,        -- colour registers per sixel frame
    cell_size = nil,           -- override the detected cell size in pixels, e.g. { 10, 22 }
    keys = { ... },            -- see "Keys in the float"; any action can be remapped or set to false
  },

  external = {
    cmd = { "zathura" },       -- the file path is appended; e.g. { "sioyek" }, { "imv" } with format = "png"
    format = "pdf",            -- "pdf" | "png" | "svg"
    follow = true,
    live = true,
    debounce = 150,
    png_scale = 2,
  },
})
```

The `keys` table you pass replaces the defaults one action at a time:

```lua
opts = { float = { keys = { close = { "q" }, external = false } } }
```

## How it works

```
Neovim ──JSON lines──▶ node renderer/server.mjs ──CDP over pipe──▶ headless Chromium
                                                                    (page with mermaid.js,
                                                                     one <div> per diagram)
  render(code)  → mermaid.render() → SVG stays in the page (LRU of 40)
  shot(view)    → CSS transform + Page.captureScreenshot → PNG of exactly the float's pixel size
  sixel(view)   → same screenshot → renderer/sixel.mjs → sixel DCS sequence
  pdf / svg     → Page.printToPDF / outerHTML (external viewer, :Merma export)
Neovim ──kitty graphics (a=T,U=1,t=f)──▶ terminal; float buffer holds U+10EEEE placeholders
Neovim ──save cursor, move to float, sixel, restore──▶ terminal; float buffer holds blank cells
```

A sixel image is not text, so the terminal forgets which window it belongs to.
merma paints it again whenever Neovim redraws the float or a window beside it,
and clears the screen (`:redraw!`) when the float closes or shows an error.

Memory: Chromium uses about 250 MB while it runs. It only starts when you open
a file that has mermaid blocks, or when you preview something, and it stops
after `idle_timeout` with nothing previewed.

## Troubleshooting

- **The float stays empty inside tmux.** Check that `tmux show -Ap allow-passthrough`
  prints `on`, and that the outer terminal is kitty or ghostty.
- **The image is offset or the wrong size.** Your terminal may not report its
  pixel size. Set `float.cell_size = { w, h }` to your terminal's cell size in
  pixels. This matters most with sixel, where the image is drawn at its own
  pixel size.
- **Sixel: a popup over the float hides the diagram inside tmux.** tmux drops a
  whole sixel image when any cell of it is drawn over. merma paints it again
  when the popup closes. Outside tmux, the popup just covers part of the image.
- **Sixel inside tmux is slower in some windows.** tmux reads a sixel with the
  pane's cell size and rescales it for your terminal. When the terminal does
  not report its pixel size through the pty (Windows Terminal), tmux asks it,
  but windows created or resized before the answer arrives keep tmux's 16x32
  placeholder. merma renders at the terminal's real size and resizes each
  frame so tmux's rescale gives back exactly those pixels; tmux still has to
  parse the bigger frame. `:checkhealth merma` says when this happens. A tmux
  window created afterwards has the right size.
- **Sixel: the float falls back to zathura inside tmux.** Your tmux was built
  without sixel, or the outer terminal doesn't support it. Check
  `tmux display -p '#{client_termfeatures}'` for `sixel`, or force
  `float.protocol = "sixel"`.
- **Wrong colors / no image without `termguicolors`.** In that mode, image ids
  use the 256-color palette. This works, but another program that shows kitty
  images could take the same id.
- **Labels like `<leader>` vanish from a diagram.** mermaid strips HTML-like
  text with `securityLevel = "strict"`, the same way it does in a browser.

## Tests

```sh
nvim --headless -u NONE -l tests/run.lua                         # integration test: real renderer, fake terminal
node tests/sixel_test.mjs                                        # PNG decoder + sixel encoder round trip
nvim -u tests/minimal_init.lua examples/demo.md                  # try it by hand
```

## License

MIT
