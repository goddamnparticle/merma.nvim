// PNG -> sixel, without dependencies.
//
// Chromium only screenshots to PNG/JPEG/WebP, so the float's sixel frames are
// made here: decode the PNG (node's zlib does the inflating), pick an adaptive
// palette (median cut over a 15-bit histogram), then emit run-length encoded
// sixel bands. Diagrams are mostly flat colour, so this stays small and fast.

import { inflateSync } from "node:zlib";

// Frames are big (a full-screen float is ~10 MB of pixels) and come in quick
// succession: reuse the work buffers instead of feeding the garbage collector.
const scratch = new Map();
function buffer(name, Type, n) {
  let b = scratch.get(name);
  if (!b || b.length < n) {
    b = new Type(n);
    scratch.set(name, b);
  }
  return b.length === n ? b : b.subarray(0, n);
}

// ---------------------------------------------------------------------------
// PNG decoding (8-bit, non-interlaced: what Chromium writes)
// ---------------------------------------------------------------------------

/**
 * @param {Buffer} buf
 * @returns {{width: number, height: number, channels: 3|4, data: Uint8Array}}
 *   RGB or RGBA pixels; `data` is reused by the next call.
 */
export function decodePNG(buf) {
  if (buf.readUInt32BE(0) !== 0x89504e47 || buf.readUInt32BE(4) !== 0x0d0a1a0a) {
    throw new Error("not a PNG");
  }
  let pos = 8;
  let width = 0;
  let height = 0;
  let depth = 0;
  let ctype = 0;
  let interlace = 0;
  let palette = null;
  let trns = null;
  const idat = [];
  while (pos < buf.length) {
    const len = buf.readUInt32BE(pos);
    const type = buf.toString("latin1", pos + 4, pos + 8);
    const body = buf.subarray(pos + 8, pos + 8 + len);
    pos += 12 + len;
    if (type === "IHDR") {
      width = body.readUInt32BE(0);
      height = body.readUInt32BE(4);
      depth = body[8];
      ctype = body[9];
      interlace = body[12];
    } else if (type === "PLTE") {
      palette = body;
    } else if (type === "tRNS") {
      trns = body;
    } else if (type === "IDAT") {
      idat.push(body);
    } else if (type === "IEND") {
      break;
    }
  }
  if (depth !== 8 || interlace !== 0) {
    throw new Error(`unsupported PNG (bit depth ${depth}, interlace ${interlace})`);
  }
  const channels = { 0: 1, 2: 3, 3: 1, 4: 2, 6: 4 }[ctype];
  if (!channels) throw new Error(`unsupported PNG colour type ${ctype}`);
  const raw = inflateSync(Buffer.concat(idat));
  const stride = width * channels;
  if (raw.length < (stride + 1) * height) throw new Error("truncated PNG");

  // undo the per-row filters into `px` (one tight loop per filter type)
  const px = buffer("png", Uint8Array, stride * height);
  const bpp = channels;
  for (let y = 0; y < height; y++) {
    const filter = raw[y * (stride + 1)];
    const src = y * (stride + 1) + 1;
    const dst = y * stride;
    const up = dst - stride;
    const first = y === 0;
    let i = 0;
    switch (filter) {
      case 0:
        px.set(raw.subarray(src, src + stride), dst);
        break;
      case 1:
        for (; i < bpp; i++) px[dst + i] = raw[src + i];
        for (; i < stride; i++) px[dst + i] = raw[src + i] + px[dst + i - bpp];
        break;
      case 2:
        if (first) px.set(raw.subarray(src, src + stride), dst);
        else for (; i < stride; i++) px[dst + i] = raw[src + i] + px[up + i];
        break;
      case 3:
        if (first) {
          for (; i < bpp; i++) px[dst + i] = raw[src + i];
          for (; i < stride; i++) px[dst + i] = raw[src + i] + (px[dst + i - bpp] >> 1);
        } else {
          for (; i < bpp; i++) px[dst + i] = raw[src + i] + (px[up + i] >> 1);
          for (; i < stride; i++) px[dst + i] = raw[src + i] + ((px[dst + i - bpp] + px[up + i]) >> 1);
        }
        break;
      case 4:
        if (first) {
          // Paeth with no row above is the Sub filter
          for (; i < bpp; i++) px[dst + i] = raw[src + i];
          for (; i < stride; i++) px[dst + i] = raw[src + i] + px[dst + i - bpp];
        } else {
          for (; i < bpp; i++) px[dst + i] = raw[src + i] + px[up + i];
          for (; i < stride; i++) {
            const a = px[dst + i - bpp];
            const b = px[up + i];
            const c = px[up + i - bpp];
            const pa = b > c ? b - c : c - b; // |p - a| where p = a + b - c
            const pb = a > c ? a - c : c - a;
            const pc = a + b > c + c ? a + b - c - c : c + c - a - b;
            px[dst + i] = raw[src + i] + (pa <= pb && pa <= pc ? a : pb <= pc ? b : c);
          }
        }
        break;
      default:
        throw new Error(`bad PNG filter ${filter}`);
    }
  }

  if (ctype === 6 || ctype === 2) return { width, height, channels: channels, data: px };
  const data = buffer("rgba", Uint8Array, width * height * 4);
  for (let i = 0, j = 0; i < width * height; i++, j += channels) {
    const o = i * 4;
    if (ctype === 0 || ctype === 4) {
      data[o] = data[o + 1] = data[o + 2] = px[j];
      data[o + 3] = ctype === 4 ? px[j + 1] : 255;
    } else {
      const k = px[j];
      data[o] = palette[k * 3];
      data[o + 1] = palette[k * 3 + 1];
      data[o + 2] = palette[k * 3 + 2];
      data[o + 3] = trns && k < trns.length ? trns[k] : 255;
    }
  }
  return { width, height, channels: 4, data };
}

// ---------------------------------------------------------------------------
// Palette: median cut over 5-bit-per-channel bins
// ---------------------------------------------------------------------------

const TRANSPARENT = 0xffff;

function parseHex(hex) {
  const m = /^#?([0-9a-f]{6})$/i.exec(hex || "");
  if (!m) return null;
  const n = parseInt(m[1], 16);
  return [(n >> 16) & 0xff, (n >> 8) & 0xff, n & 0xff];
}

/**
 * Reduce RGB(A) pixels to at most `maxColors` palette entries.
 * Fully transparent pixels get index TRANSPARENT; partly transparent ones are
 * blended onto `bg` (if given).
 *
 * `cache` (optional, one per diagram view) keeps the palette of the first
 * frame: later frames of the same diagram (pan / zoom) only map pixels
 * through it, skipping the histogram and the median cut.
 */
export function quantize(px, width, height, maxColors = 256, bg = null, channels = 4, cache = null) {
  if (cache && cache.palette) return mapToPalette(px, width, height, bg, channels, cache);
  const n = width * height;
  const keys = buffer("keys", Uint16Array, n);
  const count = new Uint32Array(32768);
  const sum = new Float64Array(32768 * 3);
  const back = parseHex(bg);
  const alpha = channels === 4;
  // Diagrams are mostly long runs of one colour: histogram a run at a time.
  let prev = -1;
  let prevKey = 0;
  let run = 0;
  let pr = 0;
  let pg = 0;
  let pb = 0;
  const flush = () => {
    if (run > 0 && prevKey !== TRANSPARENT) {
      count[prevKey] += run;
      sum[prevKey * 3] += pr * run;
      sum[prevKey * 3 + 1] += pg * run;
      sum[prevKey * 3 + 2] += pb * run;
    }
    run = 0;
  };
  for (let i = 0, o = 0; i < n; i++, o += channels) {
    let r = px[o];
    let g = px[o + 1];
    let b = px[o + 2];
    const a = alpha ? px[o + 3] : 255;
    const packed = ((a << 24) | (r << 16) | (g << 8) | b) >>> 0;
    if (packed === prev) {
      keys[i] = prevKey;
      run++;
      continue;
    }
    flush();
    prev = packed;
    run = 1;
    if (a === 0) {
      keys[i] = prevKey = TRANSPARENT;
      continue;
    }
    if (a < 255 && back) {
      // Chromium screenshots are not premultiplied: blend onto the background
      r = (r * a + back[0] * (255 - a)) / 255;
      g = (g * a + back[1] * (255 - a)) / 255;
      b = (b * a + back[2] * (255 - a)) / 255;
    }
    pr = r;
    pg = g;
    pb = b;
    keys[i] = prevKey = ((r >> 3) << 10) | ((g >> 3) << 5) | (b >> 3);
  }
  flush();

  const bins = [];
  for (let k = 0; k < 32768; k++) if (count[k]) bins.push(k);

  let boxes;
  if (bins.length <= maxColors) {
    boxes = bins.map((k) => [k]);
  } else {
    boxes = medianCut(bins, count, maxColors);
  }

  const lut = new Uint16Array(32768).fill(UNMAPPED);
  const palette = [];
  boxes.forEach((box, idx) => {
    let c = 0;
    let r = 0;
    let g = 0;
    let b = 0;
    for (const k of box) {
      lut[k] = idx;
      c += count[k];
      r += sum[k * 3];
      g += sum[k * 3 + 1];
      b += sum[k * 3 + 2];
    }
    palette.push([Math.round(r / c), Math.round(g / c), Math.round(b / c)]);
  });

  const indexed = buffer("indexed", Uint16Array, n);
  for (let i = 0; i < n; i++) {
    const k = keys[i];
    indexed[i] = k === TRANSPARENT ? TRANSPARENT : lut[k];
  }
  if (cache) {
    cache.palette = palette;
    cache.lut = lut;
  }
  return { palette, indexed };
}

const UNMAPPED = 0xfffe;

function nearest(palette, r, g, b) {
  let best = 0;
  let bestD = Infinity;
  for (let i = 0; i < palette.length; i++) {
    const p = palette[i];
    const d = (p[0] - r) ** 2 + (p[1] - g) ** 2 + (p[2] - b) ** 2;
    if (d < bestD) {
      bestD = d;
      best = i;
    }
  }
  return best;
}

// Map pixels through a cached palette; colours it has not seen yet get the
// nearest entry (and are remembered).
function mapToPalette(px, width, height, bg, channels, cache) {
  const { palette, lut } = cache;
  const n = width * height;
  const indexed = buffer("indexed", Uint16Array, n);
  const back = parseHex(bg);
  const alpha = channels === 4;
  let prev = -1;
  let prevIdx = 0;
  for (let i = 0, o = 0; i < n; i++, o += channels) {
    let r = px[o];
    let g = px[o + 1];
    let b = px[o + 2];
    const a = alpha ? px[o + 3] : 255;
    const packed = ((a << 24) | (r << 16) | (g << 8) | b) >>> 0;
    if (packed !== prev) {
      prev = packed;
      if (a === 0) {
        prevIdx = TRANSPARENT;
      } else {
        if (a < 255 && back) {
          r = (r * a + back[0] * (255 - a)) / 255;
          g = (g * a + back[1] * (255 - a)) / 255;
          b = (b * a + back[2] * (255 - a)) / 255;
        }
        const k = ((r >> 3) << 10) | ((g >> 3) << 5) | (b >> 3);
        prevIdx = lut[k];
        if (prevIdx === UNMAPPED) prevIdx = lut[k] = nearest(palette, r, g, b);
      }
    }
    indexed[i] = prevIdx;
  }
  return { palette, indexed };
}

/**
 * Nearest-neighbour resize of indexed pixels from w x h to ow x oh.
 *
 * Used inside tmux when its pane cell size (what it reads a sixel with) is
 * bigger than the terminal's: tmux shrinks every image by that ratio, taking
 * output pixel x from source pixel floor(x * ow / w). Picking source pixel
 * floor((X + 0.999) * w / ow) for output pixel X makes that round trip give
 * back exactly the pixels that were rendered.
 */
export function resample(indexed, w, h, ow, oh) {
  if (ow === w && oh === h) return indexed;
  const out = new Uint16Array(ow * oh);
  const xmap = sourceMap(w, ow);
  const ymap = sourceMap(h, oh);
  let prevSy = -1;
  for (let y = 0; y < oh; y++) {
    const sy = ymap[y];
    const dst = y * ow;
    if (sy === prevSy) {
      out.copyWithin(dst, dst - ow, dst);
      continue;
    }
    prevSy = sy;
    const src = sy * w;
    for (let x = 0; x < ow; x++) out[dst + x] = indexed[src + xmap[x]];
  }
  return out;
}

function medianCut(bins, count, maxColors) {
  const ch = (k, c) => (c === 0 ? k >> 10 : c === 1 ? (k >> 5) & 31 : k & 31);
  const describe = (box) => {
    let best = -1;
    let bestRange = -1;
    let weight = 0;
    for (let c = 0; c < 3; c++) {
      let lo = 31;
      let hi = 0;
      for (const k of box) {
        const v = ch(k, c);
        if (v < lo) lo = v;
        if (v > hi) hi = v;
      }
      if (hi - lo > bestRange) {
        bestRange = hi - lo;
        best = c;
      }
    }
    for (const k of box) weight += count[k];
    return { box, channel: best, range: bestRange, weight };
  };
  const boxes = [describe(bins)];
  while (boxes.length < maxColors) {
    // split the box with the most pixels spread over the widest range
    let pick = -1;
    let score = 0;
    for (let i = 0; i < boxes.length; i++) {
      const b = boxes[i];
      if (b.box.length < 2 || b.range === 0) continue;
      const s = b.weight * b.range;
      if (s > score) {
        score = s;
        pick = i;
      }
    }
    if (pick < 0) break;
    const { box, channel, weight } = boxes[pick];
    box.sort((a, b) => ch(a, channel) - ch(b, channel));
    let acc = 0;
    let cut = 1;
    for (let i = 0; i < box.length - 1; i++) {
      acc += count[box[i]];
      cut = i + 1;
      if (acc >= weight / 2) break;
    }
    boxes.splice(pick, 1, describe(box.slice(0, cut)), describe(box.slice(cut)));
  }
  return boxes.map((b) => b.box);
}

// ---------------------------------------------------------------------------
// Sixel encoding
// ---------------------------------------------------------------------------

class Writer {
  constructor(size = 1 << 16) {
    this.buf = Buffer.allocUnsafe(size);
    this.len = 0;
  }
  ensure(n) {
    if (this.len + n <= this.buf.length) return;
    let size = this.buf.length * 2;
    while (size < this.len + n) size *= 2;
    const next = Buffer.allocUnsafe(size);
    this.buf.copy(next, 0, 0, this.len);
    this.buf = next;
  }
  byte(b) {
    this.ensure(1);
    this.buf[this.len++] = b;
  }
  str(s) {
    this.ensure(s.length);
    this.len += this.buf.write(s, this.len, "latin1");
  }
  run(ch, n) {
    if (n <= 0) return;
    if (n > 3) {
      this.str(`!${n}`);
      this.byte(ch);
    } else {
      this.ensure(n);
      for (let i = 0; i < n; i++) this.buf[this.len++] = ch;
    }
  }
  done() {
    return this.buf.subarray(0, this.len);
  }
}

// Output pixel X of a resize from w to ow takes source pixel
// floor((X + 0.999) * w / ow); see resample().
function sourceMap(w, ow) {
  const map = new Int32Array(ow);
  for (let x = 0; x < ow; x++) map[x] = Math.min(w - 1, Math.floor(((x + 0.999) * w) / ow));
  return map;
}

/**
 * Encode indexed pixels as a sixel DCS sequence, resized from width x height
 * to ow x oh on the way (nearest neighbour, as resample() does) without
 * building the resized image: rows are read through a row map, and a source
 * column that covers k output columns simply adds k to the run length.
 * P2 = 1: pixels that no sixel sets (transparent ones) keep what is on screen.
 */
export function encodeSixel(indexed, palette, width, height, ow = width, oh = height) {
  const w = new Writer(Math.max(1 << 16, width * 8));
  w.str(`\x1bP0;1;0q"1;1;${ow};${oh}`);
  palette.forEach(([r, g, b], i) => {
    w.str(`#${i};2;${Math.round((r * 100) / 255)};${Math.round((g * 100) / 255)};${Math.round((b * 100) / 255)}`);
  });

  const rowOf = sourceMap(height, oh);
  // how many output columns each source column becomes (0 when shrinking past it)
  const rep = new Int32Array(width);
  if (ow === width) rep.fill(1);
  else for (const sx of sourceMap(width, ow)) rep[sx]++;

  const ncolors = palette.length;
  const bits = new Uint8Array(ncolors * width); // per-colour sixel column bits of one band
  const seen = new Int32Array(ncolors).fill(-1);
  const last = new Int32Array(ncolors); // rightmost column that has bits
  const used = [];
  for (let y0 = 0, band = 0; y0 < oh; y0 += 6, band++) {
    used.length = 0;
    const rows = Math.min(6, oh - y0);
    for (let dy = 0; dy < rows; dy++) {
      const bit = 1 << dy;
      let i = rowOf[y0 + dy] * width;
      for (let x = 0; x < width; x++, i++) {
        if (rep[x] === 0) continue;
        const c = indexed[i];
        if (c === TRANSPARENT) continue;
        if (seen[c] !== band) {
          seen[c] = band;
          bits.fill(0, c * width, (c + 1) * width);
          last[c] = 0;
          used.push(c);
        }
        bits[c * width + x] |= bit;
        if (x > last[c]) last[c] = x;
      }
    }
    for (let u = 0; u < used.length; u++) {
      const c = used[u];
      if (u > 0) w.byte(0x24); // $ : back to the start of the band
      w.str(`#${c}`);
      const base = c * width;
      const end = last[c];
      let prev = -1;
      let n = 0;
      for (let x = 0; x <= end; x++) {
        const k = rep[x];
        if (k === 0) continue;
        const v = bits[base + x];
        if (v === prev) {
          n += k;
        } else {
          if (n > 0) w.run(63 + prev, n);
          prev = v;
          n = k;
        }
      }
      if (n > 0) w.run(63 + prev, n);
    }
    w.byte(0x2d); // - : next band
  }
  w.str("\x1b\\");
  return w.done();
}

/**
 * PNG bytes -> sixel bytes.
 * @param {Buffer} png
 * @param {{colors?: number, bg?: string, cache?: object, outWidth?: number, outHeight?: number}} opts
 *   cache: palette cache for this diagram (see quantize);
 *   outWidth/outHeight: resize to this before encoding (see resample).
 */
export function pngToSixel(png, opts = {}) {
  const t0 = performance.now();
  const img = decodePNG(png);
  const t1 = performance.now();
  const colors = Math.max(2, Math.min(1024, opts.colors || 256));
  const { palette, indexed } = quantize(img.data, img.width, img.height, colors, opts.bg, img.channels, opts.cache);
  const ow = opts.outWidth || img.width;
  const oh = opts.outHeight || img.height;
  const t2 = performance.now();
  const data = encodeSixel(indexed, palette, img.width, img.height, ow, oh);
  const t3 = performance.now();
  return {
    data,
    width: ow,
    height: oh,
    colors: palette.length,
    timing: { decode: t1 - t0, quantize: t2 - t1, encode: t3 - t2 },
  };
}
