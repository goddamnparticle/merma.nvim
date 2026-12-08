#!/usr/bin/env node
// merma.nvim renderer.
//
// Keeps one headless Chromium alive (spoken to over --remote-debugging-pipe, so
// no puppeteer and no websocket) with a page that already has mermaid loaded.
// Neovim talks to this process with newline-delimited JSON on stdin/stdout:
//
//   -> {"id":1,"cmd":"render","key":"k","code":"graph TD; A-->B","theme":"dark","bg":"#1e1e2e"}
//   <- {"id":1,"ok":true,"width":123,"height":456}
//   -> {"id":2,"cmd":"shot","key":"k","out":"/tmp/x.png","width":800,"height":600,"x":0,"y":0,"scale":2}
//   -> {"id":3,"cmd":"pdf","key":"k","out":"/tmp/x.pdf"}
//   -> {"id":4,"cmd":"svg","key":"k","out":"/tmp/x.svg"}
//   -> {"id":5,"cmd":"sixel", ...same as shot..., "colors":256,"bg":"#1e1e2e","out_width":1792,"out_height":1792}
//
// Rendered diagrams stay in the page (one <div> per key), so zooming and
// panning only costs a screenshot of an already laid-out SVG.

import { spawn } from "node:child_process";
import { existsSync, writeFileSync, renameSync, mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";
import { createInterface } from "node:readline";
import { pngToSixel } from "./sixel.mjs";

const here = dirname(fileURLToPath(import.meta.url));
const MERMAID_JS = resolve(
  process.env.MERMA_MERMAID_JS || join(here, "vendor", "mermaid.min.js"),
);
const PAGE_HTML = join(here, "page.html");

function findBrowser() {
  const env = process.env.MERMA_BROWSER;
  if (env) return env;
  const names = [
    "chromium",
    "chromium-browser",
    "google-chrome-stable",
    "google-chrome",
    "brave",
    "brave-browser",
    "microsoft-edge",
    "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
    "/Applications/Chromium.app/Contents/MacOS/Chromium",
  ];
  for (const n of names) {
    if (n.startsWith("/")) {
      if (existsSync(n)) return n;
      continue;
    }
    for (const dir of (process.env.PATH || "").split(":")) {
      const p = join(dir, n);
      if (dir && existsSync(p)) return p;
    }
  }
  return null;
}

// Viewers (zathura, kitty) watch/read these files: never expose a half-written one.
function writeAtomic(path, data) {
  const tmp = `${path}.${process.pid}.tmp`;
  writeFileSync(tmp, data);
  renameSync(tmp, path);
}

function out(obj) {
  process.stdout.write(JSON.stringify(obj) + "\n");
}

function fail(msg) {
  out({ id: 0, ok: false, fatal: true, error: msg });
  process.exit(1);
}

if (!existsSync(MERMAID_JS)) {
  fail(`mermaid.min.js not found at ${MERMAID_JS}. Run :MermaBuild (or ./build.sh).`);
}
const browserPath = findBrowser();
if (!browserPath) {
  fail("No Chromium/Chrome found. Install chromium or set renderer.browser in setup().");
}

// ---------------------------------------------------------------------------
// Chromium over a pipe (fd 3 = we write, fd 4 = we read, \0-terminated JSON)
// ---------------------------------------------------------------------------
const profile = mkdtempSync(join(tmpdir(), "merma-chromium-"));
const chrome = spawn(
  browserPath,
  [
    "--headless",
    "--remote-debugging-pipe",
    `--user-data-dir=${profile}`,
    "--no-first-run",
    "--no-default-browser-check",
    "--disable-gpu",
    "--disable-extensions",
    "--disable-background-networking",
    "--disable-component-update",
    "--disable-sync",
    "--disable-default-apps",
    "--mute-audio",
    "--hide-scrollbars",
    "--allow-file-access-from-files",
    "--font-render-hinting=none",
    // Screenshots wait for the next paced frame otherwise: ~40 ms each, even
    // for a tiny view. Costs about 1 % of a core while the browser idles.
    "--disable-frame-rate-limit",
    "about:blank",
  ],
  { stdio: ["ignore", "ignore", "pipe", "pipe", "pipe"] },
);

let chromeErr = "";
chrome.stdio[2].on("data", (d) => {
  chromeErr = (chromeErr + d.toString()).slice(-4000);
});

let shuttingDown = false;
function shutdown(code = 0) {
  if (shuttingDown) return;
  shuttingDown = true;
  try {
    chrome.kill("SIGKILL");
  } catch {}
  try {
    rmSync(profile, { recursive: true, force: true });
  } catch {}
  process.exit(code);
}
chrome.on("exit", (code) => {
  if (!shuttingDown) {
    out({ id: 0, ok: false, fatal: true, error: `chromium exited (${code}): ${chromeErr.trim().split("\n").slice(-3).join(" | ")}` });
    shutdown(1);
  }
});
chrome.on("error", (e) => fail(`failed to start chromium: ${e.message}`));
process.on("SIGTERM", () => shutdown(0));
process.on("SIGINT", () => shutdown(0));
process.on("SIGHUP", () => shutdown(0));

const toChrome = chrome.stdio[3];
const fromChrome = chrome.stdio[4];
// chromium dying shows up here first (EPIPE / ECONNRESET); report it via exit
for (const s of [toChrome, fromChrome, chrome.stdio[2]]) s.on("error", () => {});
process.stdout.on("error", () => shutdown(0)); // neovim went away
let msgId = 0;
const pending = new Map();
const eventWaiters = [];
let buf = Buffer.alloc(0);

fromChrome.on("data", (chunk) => {
  buf = Buffer.concat([buf, chunk]);
  let i;
  while ((i = buf.indexOf(0)) !== -1) {
    const raw = buf.subarray(0, i).toString("utf8");
    buf = buf.subarray(i + 1);
    let msg;
    try {
      msg = JSON.parse(raw);
    } catch {
      continue;
    }
    if (msg.id !== undefined && pending.has(msg.id)) {
      const { res, rej } = pending.get(msg.id);
      pending.delete(msg.id);
      if (msg.error) rej(new Error(msg.error.message || JSON.stringify(msg.error)));
      else res(msg.result);
    } else if (msg.method) {
      for (let k = eventWaiters.length - 1; k >= 0; k--) {
        const w = eventWaiters[k];
        if (w.method === msg.method && (!w.sessionId || w.sessionId === msg.sessionId)) {
          eventWaiters.splice(k, 1);
          w.res(msg.params);
        }
      }
    }
  }
});

function send(method, params = {}, sessionId) {
  const id = ++msgId;
  const msg = { id, method, params };
  if (sessionId) msg.sessionId = sessionId;
  return new Promise((res, rej) => {
    pending.set(id, { res, rej });
    toChrome.write(JSON.stringify(msg) + "\0");
  });
}

function waitEvent(method, sessionId) {
  return new Promise((res) => eventWaiters.push({ method, sessionId, res }));
}

let session;
const S = (method, params) => send(method, params, session);

async function evaluate(expression) {
  const r = await S("Runtime.evaluate", {
    expression,
    awaitPromise: true,
    returnByValue: true,
  });
  if (r.exceptionDetails) {
    const ex = r.exceptionDetails;
    throw new Error(ex.exception?.description || ex.exception?.value || ex.text || "evaluation failed");
  }
  return r.result.value;
}

async function boot() {
  const { targetId } = await send("Target.createTarget", { url: "about:blank" });
  ({ sessionId: session } = await send("Target.attachToTarget", { targetId, flatten: true }));
  await S("Page.enable");
  await S("Runtime.enable");
  const loaded = waitEvent("Page.loadEventFired", session);
  const url = pathToFileURL(PAGE_HTML).href + "?mermaid=" + encodeURIComponent(pathToFileURL(MERMAID_JS).href);
  await S("Page.navigate", { url });
  await loaded;
  const ok = await evaluate("typeof window.mermaid !== 'undefined' && typeof window.mermaRender === 'function'");
  if (!ok) throw new Error("page failed to load mermaid");
}

// ---------------------------------------------------------------------------
// Commands
// ---------------------------------------------------------------------------
async function cmdRender(req) {
  const args = JSON.stringify({
    key: req.key,
    code: req.code,
    theme: req.theme || "default",
    bg: req.bg || null,
    config: req.config || {},
  });
  return await evaluate(`window.mermaRender(${args})`);
}

let viewport = { w: 0, h: 0 };
async function setViewport(w, h) {
  if (viewport.w === w && viewport.h === h) return;
  await S("Emulation.setDeviceMetricsOverride", {
    width: w,
    height: h,
    deviceScaleFactor: 1,
    mobile: false,
  });
  viewport = { w, h };
}

// Screenshot a view of diagram `key`: output is exactly width x height px,
// showing diagram coordinates starting at (x, y), scaled by `scale`.
// optimizeForSpeed: Chromium compresses the PNG lightly (about 30 % faster on
// a full-screen float). Older versions reject the parameter: then do without.
let fastPng = true;
async function capture() {
  if (fastPng) {
    try {
      return await S("Page.captureScreenshot", { format: "png", fromSurface: true, optimizeForSpeed: true });
    } catch (e) {
      if (!/optimizeForSpeed|Invalid parameters/i.test(String(e.message))) throw e;
      fastPng = false;
    }
  }
  return await S("Page.captureScreenshot", { format: "png", fromSurface: true });
}

async function screenshot(req) {
  const w = Math.max(16, Math.min(8192, Math.round(req.width)));
  const h = Math.max(16, Math.min(8192, Math.round(req.height)));
  await setViewport(w, h);
  const args = [req.key, req.x ?? 0, req.y ?? 0, req.scale ?? 1].map((v) => JSON.stringify(v)).join(",");
  await evaluate(`window.mermaView(${args})`);
  const shot = await capture();
  return { png: Buffer.from(shot.data, "base64"), w, h };
}

async function cmdShot(req) {
  const { png, w, h } = await screenshot(req);
  writeAtomic(req.out, png);
  return { out: req.out, width: w, height: h };
}

// Same view as `shot`, written as a sixel DCS sequence for terminals without
// the kitty graphics protocol. out_width / out_height: resize the frame to
// this before encoding (tmux reads sixels with its pane cell size).
const palettes = new Map(); // diagram + style -> palette of its first frame
async function cmdSixel(req) {
  const t0 = performance.now();
  const { png } = await screenshot(req);
  const t1 = performance.now();
  const pkey = `${req.key}\0${req.bg || ""}\0${req.colors || 256}`;
  let cache = palettes.get(pkey);
  if (!cache) {
    cache = {};
    palettes.set(pkey, cache);
    while (palettes.size > 32) palettes.delete(palettes.keys().next().value);
  }
  const six = pngToSixel(png, {
    colors: req.colors,
    bg: req.bg,
    cache,
    outWidth: req.out_width && Math.round(req.out_width),
    outHeight: req.out_height && Math.round(req.out_height),
  });
  const t2 = performance.now();
  writeAtomic(req.out, six.data);
  const t3 = performance.now();
  const r = (v) => Math.round(v * 10) / 10;
  return {
    out: req.out,
    width: six.width,
    height: six.height,
    colors: six.colors,
    bytes: six.data.length,
    timing: {
      screenshot: r(t1 - t0),
      decode: r(six.timing.decode),
      quantize: r(six.timing.quantize),
      encode: r(six.timing.encode),
      write: r(t3 - t2),
    },
  };
}

async function cmdPdf(req) {
  const r = await evaluate(`window.mermaPrint(${JSON.stringify(req.key)})`);
  const pad = 16;
  const pdf = await S("Page.printToPDF", {
    printBackground: true,
    paperWidth: (r.width + pad * 2) / 96,
    paperHeight: (r.height + pad * 2) / 96 + 0.01,
    marginTop: 0,
    marginBottom: 0,
    marginLeft: 0,
    marginRight: 0,
    pageRanges: "1",
  });
  writeAtomic(req.out, Buffer.from(pdf.data, "base64"));
  return { out: req.out };
}

async function cmdSvg(req) {
  const svg = await evaluate(`window.mermaSvg(${JSON.stringify(req.key)})`);
  writeAtomic(req.out, svg);
  return { out: req.out };
}

async function cmdForget(req) {
  for (const k of palettes.keys()) if (k.startsWith(`${req.key}\0`)) palettes.delete(k);
  await evaluate(`window.mermaForget(${JSON.stringify(req.key)})`);
  return {};
}

const handlers = {
  render: cmdRender,
  shot: cmdShot,
  sixel: cmdSixel,
  pdf: cmdPdf,
  svg: cmdSvg,
  forget: cmdForget,
  ping: async () => ({ pong: true }),
};

// Requests are processed strictly in order: the page has one DOM.
let queue = Promise.resolve();
const ready = boot().then(
  () => out({ id: 0, ok: true, ready: true, browser: browserPath }),
  (e) => {
    out({ id: 0, ok: false, fatal: true, error: `renderer boot failed: ${e.message}` });
    shutdown(1);
  },
);

const rl = createInterface({ input: process.stdin });
rl.on("line", (line) => {
  if (!line.trim()) return;
  let req;
  try {
    req = JSON.parse(line);
  } catch {
    out({ id: 0, ok: false, error: "bad json" });
    return;
  }
  queue = queue.then(async () => {
    await ready;
    const h = handlers[req.cmd];
    if (!h) return out({ id: req.id, ok: false, error: `unknown cmd ${req.cmd}` });
    try {
      const t0 = Date.now();
      const res = await h(req);
      out({ id: req.id, ok: true, ms: Date.now() - t0, ...res });
    } catch (e) {
      out({ id: req.id, ok: false, error: String(e.message || e) });
    }
  });
});
rl.on("close", () => queue.finally(() => shutdown(0)));
