// node tests/sixel_test.mjs — round-trips the PNG decoder and the sixel encoder.
import { deflateSync } from "node:zlib";
import { decodePNG, pngToSixel, resample, quantize, encodeSixel } from "../renderer/sixel.mjs";

let failures = 0;
function check(name, cond, extra = "") {
  console.log(`${cond ? "ok  " : "FAIL"} ${name}${extra ? "  " + extra : ""}`);
  if (!cond) failures++;
}

// --- a PNG writer that cycles through all five row filters -----------------
function crc32(buf) {
  let c;
  let crc = 0xffffffff;
  for (let n = 0; n < buf.length; n++) {
    c = (crc ^ buf[n]) & 0xff;
    for (let k = 0; k < 8; k++) c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1;
    crc = (crc >>> 8) ^ c;
  }
  return (crc ^ 0xffffffff) >>> 0;
}
function chunk(type, body) {
  const len = Buffer.alloc(4);
  len.writeUInt32BE(body.length);
  const tb = Buffer.concat([Buffer.from(type, "latin1"), body]);
  const crc = Buffer.alloc(4);
  crc.writeUInt32BE(crc32(tb));
  return Buffer.concat([len, tb, crc]);
}
function encodePNG(rgba, w, h, channels = 4) {
  const stride = w * channels;
  const px = new Uint8Array(stride * h);
  for (let i = 0; i < w * h; i++) for (let c = 0; c < channels; c++) px[i * channels + c] = rgba[i * 4 + c];
  const raw = Buffer.alloc((stride + 1) * h);
  for (let y = 0; y < h; y++) {
    const f = y % 5;
    raw[y * (stride + 1)] = f;
    for (let i = 0; i < stride; i++) {
      const x = px[y * stride + i];
      const a = i >= channels ? px[y * stride + i - channels] : 0;
      const b = y > 0 ? px[(y - 1) * stride + i] : 0;
      const c = i >= channels && y > 0 ? px[(y - 1) * stride + i - channels] : 0;
      let pred = 0;
      if (f === 1) pred = a;
      else if (f === 2) pred = b;
      else if (f === 3) pred = (a + b) >> 1;
      else if (f === 4) {
        const p = a + b - c;
        const pa = Math.abs(p - a);
        const pb = Math.abs(p - b);
        const pc = Math.abs(p - c);
        pred = pa <= pb && pa <= pc ? a : pb <= pc ? b : c;
      }
      raw[y * (stride + 1) + 1 + i] = (x - pred) & 0xff;
    }
  }
  const ihdr = Buffer.alloc(13);
  ihdr.writeUInt32BE(w, 0);
  ihdr.writeUInt32BE(h, 4);
  ihdr[8] = 8;
  ihdr[9] = channels === 4 ? 6 : 2;
  const sig = Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]);
  const z = deflateSync(raw);
  // split IDAT in two to exercise multi-chunk input
  const mid = z.length >> 1;
  return Buffer.concat([
    sig,
    chunk("IHDR", ihdr),
    chunk("IDAT", z.subarray(0, mid)),
    chunk("IDAT", z.subarray(mid)),
    chunk("IEND", Buffer.alloc(0)),
  ]);
}

// --- an independent sixel decoder ------------------------------------------
function decodeSixel(buf) {
  const s = buf.toString("latin1");
  if (!s.startsWith("\x1bP")) throw new Error("no DCS");
  const q = s.indexOf("q");
  const end = s.lastIndexOf("\x1b\\");
  let i = q + 1;
  let width = 0;
  let height = 0;
  const m = /^"(\d+);(\d+);(\d+);(\d+)/.exec(s.slice(i));
  if (m) {
    width = +m[3];
    height = +m[4];
    i += m[0].length;
  }
  const regs = {};
  const out = new Int32Array(width * height).fill(-1); // -1 = never set
  let color = 0;
  let x = 0;
  let y = 0;
  const num = () => {
    let v = "";
    while (i < end && s[i] >= "0" && s[i] <= "9") v += s[i++];
    return +v;
  };
  const put = (ch, n) => {
    const bitsv = ch.charCodeAt(0) - 63;
    for (let k = 0; k < n; k++, x++) {
      for (let b = 0; b < 6; b++) {
        if (bitsv & (1 << b) && x < width && y + b < height) out[(y + b) * width + x] = regs[color];
      }
    }
  };
  while (i < end) {
    const ch = s[i];
    if (ch === "#") {
      i++;
      const c = num();
      if (s[i] === ";") {
        i++;
        const parts = [num()];
        while (s[i] === ";") {
          i++;
          parts.push(num());
        }
        const [, r, g, b] = parts;
        regs[c] = (Math.round((r * 255) / 100) << 16) | (Math.round((g * 255) / 100) << 8) | Math.round((b * 255) / 100);
      }
      color = c;
    } else if (ch === "!") {
      i++;
      const n = num();
      put(s[i++], n);
    } else if (ch === "$") {
      x = 0;
      i++;
    } else if (ch === "-") {
      x = 0;
      y += 6;
      i++;
    } else if (ch >= "?" && ch <= "~") {
      put(ch, 1);
      i++;
    } else {
      throw new Error(`unexpected ${JSON.stringify(ch)} at ${i}`);
    }
  }
  return { width, height, pixels: out };
}

function image(w, h, fn) {
  const rgba = new Uint8Array(w * h * 4);
  for (let y = 0; y < h; y++)
    for (let x = 0; x < w; x++) {
      const [r, g, b, a = 255] = fn(x, y);
      rgba.set([r, g, b, a], (y * w + x) * 4);
    }
  return rgba;
}

function compare(rgba, dec, w, h) {
  let err = 0;
  let max = 0;
  let unset = 0;
  for (let i = 0; i < w * h; i++) {
    const p = dec.pixels[i];
    if (p < 0) {
      unset++;
      continue;
    }
    const d = [(p >> 16) & 255, (p >> 8) & 255, p & 255].map((v, c) => Math.abs(v - rgba[i * 4 + c]));
    for (const v of d) {
      err += v;
      if (v > max) max = v;
    }
  }
  return { mean: err / (w * h * 3), max, unset };
}

// 1. PNG decoder, RGBA and RGB, all filters
{
  const w = 37;
  const h = 23;
  const src = image(w, h, (x, y) => [(x * 7) & 255, (y * 11) & 255, (x * y) & 255, (x + y) % 3 ? 255 : 128]);
  const png = decodePNG(encodePNG(src, w, h, 4));
  check("png rgba decode", png.width === w && png.height === h && Buffer.compare(Buffer.from(png.data), Buffer.from(src)) === 0);
  check("png rgba channels", png.channels === 4);
  const rgb = decodePNG(encodePNG(src, w, h, 3));
  let same = rgb.channels === 3;
  for (let i = 0; i < w * h; i++) {
    for (let c = 0; c < 3; c++) if (rgb.data[i * 3 + c] !== src[i * 4 + c]) same = false;
  }
  check("png rgb decode", same);
}

// 2. flat-colour diagram-like image: exact round trip, height not a multiple of 6
{
  const w = 120;
  const h = 47;
  const cols = [
    [30, 30, 46],
    [205, 214, 244],
    [137, 180, 250],
    [243, 139, 168],
  ];
  const src = image(w, h, (x, y) => cols[(Math.floor(x / 13) + Math.floor(y / 7)) % 4]);
  const six = pngToSixel(encodePNG(src, w, h, 3)); // Chromium writes RGB
  const dec = decodeSixel(six.data);
  const cmp = compare(src, dec, w, h);
  check("raster size", dec.width === w && dec.height === h, `${dec.width}x${dec.height}`);
  check("flat colours exact", cmp.max <= 1 && cmp.unset === 0, `max ${cmp.max}, unset ${cmp.unset}, ${six.colors} colours`);
  check("run-length encoded", six.data.length < w * h / 2, `${six.data.length} bytes`);
}

// 3. smooth gradient: more colours than the palette, median cut keeps error low
{
  const w = 256;
  const h = 96;
  const src = image(w, h, (x, y) => [x, (y * 255) / (h - 1), 255 - x]);
  for (const colors of [256, 16]) {
    const dec = decodeSixel(pngToSixel(encodePNG(src, w, h), { colors }).data);
    const cmp = compare(src, dec, w, h);
    const limit = colors === 256 ? 6 : 24;
    check(`gradient ${colors} colours`, cmp.mean < limit && cmp.unset === 0, `mean error ${cmp.mean.toFixed(2)}`);
  }
}

// 4. transparency: alpha 0 stays unset, partial alpha blends onto bg
{
  const w = 30;
  const h = 12;
  const src = image(w, h, (x) => (x < 10 ? [255, 0, 0, 0] : x < 20 ? [255, 255, 255, 128] : [0, 0, 255, 255]));
  const dec = decodeSixel(pngToSixel(encodePNG(src, w, h), { bg: "#000000" }).data);
  const at = (x, y) => dec.pixels[y * w + x];
  check("transparent pixels unset", at(0, 0) === -1 && at(9, 11) === -1);
  const g = (at(15, 5) >> 8) & 255;
  check("partial alpha blended onto bg", Math.abs(g - 128) <= 8, `got ${g}`);
  check("opaque pixels kept", at(25, 5) === 0x0000ff);
}

// 5. palette cache: the second frame reuses the first frame's palette
{
  const w = 64;
  const h = 30;
  const cols = [
    [20, 22, 27],
    [205, 214, 244],
    [137, 180, 250],
  ];
  const a = image(w, h, (x, y) => cols[(x >> 3) % 3]);
  const b = image(w, h, (x, y) => (y < 15 ? cols[(y >> 2) % 3] : [140, 182, 248])); // one unseen shade
  const cache = {};
  const s1 = pngToSixel(encodePNG(a, w, h, 3), { cache });
  check("cache filled by first frame", cache.palette && cache.palette.length === 3);
  const s2 = pngToSixel(encodePNG(b, w, h, 3), { cache });
  const cmp = compare(b, decodeSixel(s2.data), w, h);
  check("cached palette reused", s2.colors === 3 && s1.colors === 3);
  check("unseen colour mapped to nearest", cmp.max <= 8 && cmp.unset === 0, `max ${cmp.max}`);
}

// 6. resample for tmux: upscale, then tmux's own shrink gives back every pixel
{
  const tmuxShrink = (src, sw, sh, tw, th) => {
    const out = new Uint16Array(tw * th);
    for (let y = 0; y < th; y++) {
      const py = Math.floor((y * sh) / th);
      for (let x = 0; x < tw; x++) out[y * tw + x] = src[py * sw + Math.floor((x * sw) / tw)];
    }
    return out;
  };
  let exact = true;
  for (const [cw, ch, pw, ph, cols, rows] of [
    [10, 20, 16, 32, 112, 56],
    [9, 19, 16, 32, 80, 40],
    [10, 20, 10, 20, 50, 20],
    [8, 17, 10, 21, 33, 11],
  ]) {
    const w = cols * cw;
    const h = rows * ch;
    const src = new Uint16Array(w * h);
    for (let i = 0; i < src.length; i++) src[i] = (i * 2654435761) % 251;
    const up = resample(src, w, h, cols * pw, rows * ph);
    const back = tmuxShrink(up, cols * pw, rows * ph, w, h);
    for (let i = 0; i < src.length; i++) if (back[i] !== src[i]) exact = false;
  }
  check("resample survives tmux's shrink exactly", exact);
}

// 7. encoding with a resize equals encoding the resampled image
{
  const w = 150;
  const h = 61;
  const src = image(w, h, (x, y) => [(x * 5) & 255, (y * 9) & 255, ((x ^ y) * 3) & 255]);
  const q = quantize(src, w, h, 64, null, 4);
  let same = true;
  for (const [ow, oh] of [
    [240, 98],
    [150, 61],
    [100, 40],
  ]) {
    const direct = encodeSixel(q.indexed, q.palette, w, h, ow, oh);
    const viaResample = encodeSixel(resample(q.indexed, w, h, ow, oh), q.palette, ow, oh);
    if (Buffer.compare(direct, viaResample) !== 0) same = false;
  }
  check("resize while encoding == resample then encode", same);
  const dec = decodeSixel(pngToSixel(encodePNG(src, w, h), { outWidth: 240, outHeight: 98 }).data);
  check("resized raster size", dec.width === 240 && dec.height === 98);
}

console.log(failures === 0 ? "ALL PASSED" : `${failures} FAILED`);
process.exit(failures === 0 ? 0 : 1);
