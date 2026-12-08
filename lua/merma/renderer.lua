-- Client for renderer/server.mjs: one long-lived node + headless chromium.
local config = require("merma.config")

local M = {}

local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h:h")
M.root = root
M.server = root .. "/renderer/server.mjs"
M.bundle = root .. "/renderer/vendor/mermaid.min.js"

local job ---@type integer?
local ready = false
local waiting = {} ---@type string[] lines queued until the server is up
local callbacks = {} ---@type table<integer, fun(res: table)>
local next_id = 1
local partial = ""
local building = false
local after_build = {} ---@type fun(ok: boolean)[]

-- diagrams kept in the page, most recent last
local keys = {} ---@type string[]
local known = {} ---@type table<string, {width: number, height: number}>
local MAX_KEPT = 40

local dir
function M.tmpdir()
  if not dir then
    dir = vim.fn.tempname() .. "-merma"
    vim.fn.mkdir(dir, "p")
  end
  return dir
end

local function notify(msg, level)
  vim.notify("merma: " .. msg, level or vim.log.levels.ERROR)
end

local function fail_all(err)
  local cbs = callbacks
  callbacks = {}
  for _, cb in pairs(cbs) do
    cb({ ok = false, error = err })
  end
end

local function reset()
  job, ready, partial = nil, false, ""
  waiting = {}
  keys, known = {}, {}
end

local function on_line(line)
  if line == "" then
    return
  end
  local ok, msg = pcall(vim.json.decode, line)
  if not ok or type(msg) ~= "table" then
    return
  end
  if msg.id == 0 then
    if msg.ready then
      ready = true
      local q = waiting
      waiting = {}
      for _, l in ipairs(q) do
        vim.fn.chansend(job, l)
      end
    elseif msg.fatal then
      notify(msg.error or "renderer failed")
      fail_all(msg.error or "renderer failed")
    end
    return
  end
  local cb = callbacks[msg.id]
  callbacks[msg.id] = nil
  if cb then
    cb(msg)
  end
end

function M.build(cb)
  table.insert(after_build, cb or function() end)
  if building then
    return
  end
  building = true
  vim.notify("merma: fetching mermaid.min.js …", vim.log.levels.INFO)
  vim.system({ "sh", root .. "/build.sh" }, { text = true }, function(res)
    vim.schedule(function()
      building = false
      local ok = res.code == 0 and vim.uv.fs_stat(M.bundle) ~= nil
      if ok then
        vim.notify(vim.trim(res.stdout or "merma: mermaid installed"), vim.log.levels.INFO)
      else
        notify("build failed: " .. vim.trim((res.stderr or "") .. (res.stdout or "")))
      end
      local cbs = after_build
      after_build = {}
      for _, f in ipairs(cbs) do
        f(ok)
      end
    end)
  end)
end

-- Free the headless browser (~250 MB) after a while without previews.
local idle_timer
local function viewer_open()
  local f, e = package.loaded["merma.float"], package.loaded["merma.external"]
  return (f and f.is_open()) or (e and e.is_open())
end
local function touch()
  local ms = config.options.renderer.idle_timeout
  if not ms or ms <= 0 then
    return
  end
  idle_timer = idle_timer or vim.uv.new_timer()
  idle_timer:stop()
  idle_timer:start(
    ms,
    0,
    vim.schedule_wrap(function()
      if not job then
        return
      end
      if viewer_open() or next(callbacks) then
        return touch()
      end
      M.stop()
    end)
  )
end

function M.running()
  return job ~= nil
end

function M.start()
  if job then
    return true
  end
  touch()
  local opts = config.options.renderer
  if vim.fn.executable(opts.node) ~= 1 then
    notify("`" .. opts.node .. "` not found; merma needs Node.js to render")
    return false
  end
  if not vim.uv.fs_stat(M.bundle) then
    if opts.auto_build then
      M.build(function(ok)
        if ok then
          M.start()
        else
          fail_all("mermaid bundle missing")
        end
      end)
      return true
    end
    notify("mermaid.min.js missing; run :MermaBuild")
    return false
  end
  local env = nil
  if opts.browser then
    env = {}
    env.MERMA_BROWSER = vim.fn.exepath(opts.browser) ~= "" and vim.fn.exepath(opts.browser) or opts.browser
  end
  local stderr = {}
  local id = vim.fn.jobstart({ opts.node, M.server }, {
    env = env,
    stdin = "pipe",
    on_stdout = function(chan, data)
      if chan ~= job then
        return -- output of a renderer we already stopped
      end
      data[1] = partial .. data[1]
      partial = table.remove(data)
      for _, l in ipairs(data) do
        on_line(l)
      end
    end,
    on_stderr = function(_, data)
      for _, l in ipairs(data) do
        if l ~= "" then
          stderr[#stderr + 1] = l
        end
      end
    end,
    on_exit = function(chan, code)
      if chan ~= job then
        return -- stopped on purpose (M.stop already cleaned up)
      end
      reset()
      if code ~= 0 then
        local tail = table.concat(vim.list_slice(stderr, math.max(1, #stderr - 4)), "\n")
        fail_all("renderer exited with code " .. code .. (tail ~= "" and (": " .. tail) or ""))
      else
        fail_all("renderer stopped")
      end
    end,
  })
  if id <= 0 then
    notify("failed to start renderer")
    return false
  end
  job = id
  return true
end

function M.stop()
  local j = job
  reset()
  if j then
    pcall(vim.fn.jobstop, j)
  end
  fail_all("renderer stopped")
end

---@param req table
---@param cb fun(res: table)
function M.request(req, cb)
  touch()
  if not M.start() then
    cb({ ok = false, error = "renderer unavailable" })
    return
  end
  req.id = next_id
  next_id = next_id + 1
  callbacks[req.id] = cb
  local line = vim.json.encode(req) .. "\n"
  if ready and job then
    vim.fn.chansend(job, line)
  else
    table.insert(waiting, line)
  end
end

local function hex(n)
  return n and string.format("#%06x", n) or nil
end

--- Resolved theme / background for the current colorscheme.
function M.style()
  local o = config.options
  local theme = o.theme
  if theme == "auto" then
    theme = vim.o.background == "dark" and "dark" or "default"
  end
  local bg = o.background
  if bg == "auto" then
    local hl = vim.api.nvim_get_hl(0, { name = "NormalFloat", link = false })
    if not hl.bg then
      hl = vim.api.nvim_get_hl(0, { name = "Normal", link = false })
    end
    bg = hex(hl.bg) or (vim.o.background == "dark" and "#1e1e1e" or "#ffffff")
  elseif bg == "transparent" then
    bg = nil
  end
  return theme, bg
end

--- Render mermaid code into the page (cached by content + style).
---@param code string
---@param cb fun(err: string?, info: {key: string, width: number, height: number}?)
function M.render(code, cb)
  local theme, bg = M.style()
  local mcfg = config.options.mermaid_config or {}
  local key = vim.fn.sha256(table.concat({ code, theme, bg or "", vim.json.encode(mcfg) }, "\0")):sub(1, 16)
  if known[key] then
    -- bump LRU
    for i, k in ipairs(keys) do
      if k == key then
        table.remove(keys, i)
        break
      end
    end
    table.insert(keys, key)
    local k = known[key]
    return cb(nil, { key = key, width = k.width, height = k.height, bg = bg })
  end
  M.request({ cmd = "render", key = key, code = code, theme = theme, bg = bg, config = mcfg }, function(res)
    if not res.ok then
      return cb(res.error or "render failed")
    end
    known[key] = { width = res.width, height = res.height }
    table.insert(keys, key)
    while #keys > MAX_KEPT do
      local old = table.remove(keys, 1)
      known[old] = nil
      M.request({ cmd = "forget", key = old }, function() end)
    end
    cb(nil, { key = key, width = res.width, height = res.height, bg = bg })
  end)
end

return M
