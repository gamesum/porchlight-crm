// Checks functions/shrink_old.js without Firebase: a fake bucket in memory.
// Run from functions/:  node smoke-shrink.mjs
import assert from 'node:assert/strict';
import sharp from 'sharp';
import { makeShrinkOld, SHRINK_FOLDERS } from './shrink_old.js';

// A noisy 4000x3000 PNG with a transparent strip, like a big screenshot.
const w = 4000, h = 3000, raw = Buffer.alloc(w * h * 4);
for (let i = 0; i < raw.length; i += 4) {
  const x = (i / 4) % w, y = Math.floor(i / 4 / w);
  raw[i] = (x * 3 + y) % 256; raw[i + 1] = (y * 5) % 256; raw[i + 2] = (x * y) % 256; raw[i + 3] = x < 100 ? 0 : 255;
}
const png = await sharp(raw, { raw: { width: w, height: h, channels: 4 } }).png().toBuffer();
const small = await sharp({ create: { width: 300, height: 300, channels: 3, background: '#777' } }).jpeg({ quality: 60 }).toBuffer();

// Fake bucket: two pages of inventory, then nothing elsewhere.
const store = new Map();
const file = (name, buf, type, extra = {}) => store.set(name, { buf, md: { size: String(buf.length), contentType: type, metadata: { firebaseStorageDownloadTokens: `tok-${name}` }, ...extra } });
file('orgs/o1/inventory/a.png', png, 'image/png');
file('orgs/o1/inventory/b.jpg', small, 'image/jpeg');
file('orgs/o1/inventory/c.gif', png, 'image/gif');
file('orgs/o1/customerPhotos/c1/d.png', png, 'image/png');
const bucket = {
  async getFiles({ prefix, pageToken }) {
    const names = [...store.keys()].filter((n) => n.startsWith(prefix)).sort();
    const start = Number(pageToken || 0), page = names.slice(start, start + 2);
    const files = page.map((name) => ({
      name,
      get metadata() { return store.get(name).md; },
      download: async () => [store.get(name).buf],
      save: async (buf, { metadata }) => {
        const old = store.get(name);
        store.set(name, { buf, md: { ...old.md, size: String(buf.length), contentType: metadata.contentType, cacheControl: metadata.cacheControl, metadata: metadata.metadata } });
      },
    }));
    return [files, start + 2 < names.length ? { pageToken: String(start + 2) } : null];
  },
};
const s = makeShrinkOld({ bucket, sharp, logger: { warn() {} } });

const out = await s.shrink(png, 1600);
const meta = await sharp(out).metadata();
assert.equal(meta.format, 'jpeg');
assert.equal(Math.max(meta.width, meta.height), 1600);
assert.ok(out.length < png.length / 5, `${png.length} -> ${out.length}`);
const px = await sharp(out).extract({ left: 5, top: 5, width: 1, height: 1 }).raw().toBuffer();
assert.ok(px[0] > 240 && px[1] > 240, 'transparent parts turn white');

// Walk every folder, page by page.
let next = null, pages = 0, shrunk = 0;
do {
  const r = await s.page('o1', next);
  shrunk += r.shrunk;
  next = r.next;
  pages++;
} while (next && pages < 50);
assert.equal(next, null, 'finishes');
assert.equal(shrunk, 2, 'the two big PNGs');
const a = store.get('orgs/o1/inventory/a.png');
assert.equal(a.md.contentType, 'image/jpeg');
assert.equal(a.md.metadata.firebaseStorageDownloadTokens, 'tok-orgs/o1/inventory/a.png', 'old links keep working');
assert.equal(Math.max((await sharp(a.buf).metadata()).width, (await sharp(a.buf).metadata()).height), SHRINK_FOLDERS.inventory);
assert.equal(store.get('orgs/o1/inventory/c.gif').md.contentType, 'image/gif', 'GIFs untouched');
assert.equal(store.get('orgs/o1/inventory/b.jpg').buf, small, 'small photos untouched');
console.log('smoke-shrink: all good');
