local config = require("merma.config")

local M = {}

local did_setup = false

local function attach(buf)
  local o = config.options
  if vim.b[buf].merma_attached then
    return
  end
  vim.b[buf].merma_attached = true
  if o.renderer.prewarm then
    vim.schedule(function()
      if not vim.api.nvim_buf_is_valid(buf) then
        return
      end
      local blocks = require("merma.block")
      if blocks.is_mermaid_buffer(buf) or #blocks.all(buf) > 0 then
        require("merma.renderer").start()
      end
    end)
  end
  if o.keymap then
    vim.keymap.set("n", o.keymap, function()
      M.preview()
    end, { buffer = buf, silent = true, desc = "Preview mermaid diagram" })
    vim.keymap.set("x", o.keymap, function()
      local l1, l2 = vim.fn.line("v"), vim.fn.line(".")
      vim.api.nvim_feedkeys(vim.keycode("<Esc>"), "nx", false)
      M.preview({ line1 = math.min(l1, l2), line2 = math.max(l1, l2) })
    end, { buffer = buf, silent = true, desc = "Preview selected mermaid code" })
  end
end

---@param opts merma.Config?
function M.setup(opts)
  config.setup(opts)
  did_setup = true
  local group = vim.api.nvim_create_augroup("merma", { clear = true })
  vim.api.nvim_create_autocmd("FileType", {
    group = group,
    pattern = config.options.filetypes,
    callback = function(ev)
      attach(ev.buf)
    end,
  })
  vim.api.nvim_create_autocmd("VimLeavePre", {
    group = group,
    callback = function()
      require("merma.renderer").stop()
    end,
  })
  -- outside tmux, ask the terminal whether it draws sixel (answered asynchronously)
  local o = config.options
  if o.viewer ~= "external" and o.float.protocol ~= "kitty" and not require("merma.term").in_tmux then
    require("merma.sixel").listen()
  end
  -- buffers opened before setup() ran (lazy loading on ft)
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(buf) and vim.tbl_contains(config.options.filetypes, vim.bo[buf].filetype) then
      attach(buf)
    end
  end
end

function M.setup_once()
  if not did_setup then
    M.setup({})
  end
end
local ensure_setup = M.setup_once

local function pick_viewer(name)
  name = name or config.options.viewer
  if name == "auto" then
    return require("merma.float").protocol() and "float" or "external"
  end
  return name
end

--- Find the mermaid source to preview.
---@param opts {line1?: integer, line2?: integer, bufnr?: integer}?
---@return merma.Block?
function M.current_block(opts)
  opts = opts or {}
  local blocks = require("merma.block")
  local buf = opts.bufnr or vim.api.nvim_get_current_buf()
  if opts.line1 and opts.line2 and opts.line1 ~= opts.line2 then
    return blocks.range(buf, opts.line1, opts.line2)
  end
  local line = opts.line1 or vim.api.nvim_win_get_cursor(0)[1]
  local b = blocks.at(buf, line)
  return b
end

--- Preview the mermaid block under the cursor (or the given line range).
---@param opts {viewer?: "float"|"external"|"auto", line1?: integer, line2?: integer}?
function M.preview(opts)
  ensure_setup()
  opts = opts or {}
  local b = M.current_block(opts)
  if not b then
    vim.notify("merma: no mermaid code block found", vim.log.levels.WARN)
    return
  end
  if pick_viewer(opts.viewer) == "float" then
    require("merma.float").open(b)
  else
    require("merma.external").open(b)
  end
end

--- Export the block under the cursor to a file (.svg, .png or .pdf).
function M.export(path, opts)
  ensure_setup()
  local b = M.current_block(opts)
  if not b then
    vim.notify("merma: no mermaid code block found", vim.log.levels.WARN)
    return
  end
  if not path or path == "" then
    local name = vim.api.nvim_buf_get_name(b.bufnr)
    local base = name ~= "" and vim.fn.fnamemodify(name, ":r") or "diagram"
    path = string.format("%s-%d.svg", base, b.start)
  end
  path = vim.fn.fnamemodify(vim.fn.expand(path), ":p")
  local ext = path:match("%.(%w+)$")
  ext = ext and ext:lower()
  if not vim.tbl_contains({ "svg", "png", "pdf" }, ext or "") then
    vim.notify("merma: export path must end in .svg, .png or .pdf", vim.log.levels.ERROR)
    return
  end
  local renderer = require("merma.renderer")
  renderer.render(b.code, function(err, info)
    if err then
      return vim.notify("merma: " .. err, vim.log.levels.ERROR)
    end
    local req = { cmd = ext, key = info.key, out = path }
    if ext == "png" then
      req = {
        cmd = "shot",
        key = info.key,
        out = path,
        width = info.width * 2 + 32,
        height = info.height * 2 + 32,
        x = -8,
        y = -8,
        scale = 2,
      }
    end
    renderer.request(req, function(res)
      if res.ok then
        vim.notify("merma: wrote " .. vim.fn.fnamemodify(path, ":~:."), vim.log.levels.INFO)
      else
        vim.notify("merma: " .. tostring(res.error), vim.log.levels.ERROR)
      end
    end)
  end)
end

function M.close()
  require("merma.float").close()
  require("merma.external").close()
end

local subcommands = {
  float = function(args)
    M.preview(vim.tbl_extend("force", args, { viewer = "float" }))
  end,
  external = function(args)
    M.preview(vim.tbl_extend("force", args, { viewer = "external" }))
  end,
  close = function()
    M.close()
  end,
  export = function(args)
    M.export(args.rest, args)
  end,
  build = function()
    require("merma.renderer").build()
  end,
  restart = function()
    M.close()
    require("merma.renderer").stop()
    require("merma.renderer").start()
  end,
}

function M.command(cmd)
  local sub, rest = (cmd.args or ""):match("^%s*(%S*)%s*(.-)%s*$")
  local args = { rest = rest }
  if cmd.range == 2 then
    args.line1, args.line2 = cmd.line1, cmd.line2
  end
  if sub == "" then
    return M.preview(args)
  end
  local f = subcommands[sub]
  if not f then
    vim.notify("merma: unknown subcommand " .. sub, vim.log.levels.ERROR)
    return
  end
  f(args)
end

function M.complete(arglead, line)
  if line:match("^%S+%s+%S+%s") then
    return {}
  end
  return vim.tbl_filter(function(s)
    return s:find(arglead, 1, true) == 1
  end, vim.tbl_keys(subcommands))
end

return M
