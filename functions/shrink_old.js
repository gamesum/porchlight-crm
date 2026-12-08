// Makes photos uploaded before 2026-11-15 (when the app started shrinking
// every upload, lib/ui/shrink.dart) as light as new ones. The owner runs it
// from Settings; it goes folder by folder, a page at a time, and the app
// calls again with `next` until it comes back null.
//
// Each photo is replaced in place: same path, and the same download token,
// so every link already saved in Firestore keeps working. Only photos over
// 300 KB, and only when the new one is at least 20% smaller. Not touched:
// receipts (the paper trail), the logo (keeps transparency), GIFs and
// videos, anything that isn't a photo.

/** Folder under orgs/{org}/ → longest side in pixels (matches PhotoSize in the app). */
export const SHRINK_FOLDERS = { inventory: 1000, training: 1000, customerPhotos: 1600, quotePhotos: 1600, chat: 1600 };
const MIN_BYTES = 300 * 1024;
const PAGE = 60;
const STILL = /^image\/(jpe?g|png|webp|heic|heif|bmp|tiff)$/i;

export function makeShrinkOld({ bucket, sharp, logger = console }) {
  /** A smaller JPEG of [buf], or null when it isn't worth it. Pure, for tests. */
  async function shrink(buf, maxSide) {
    const out = await sharp(buf, { failOn: 'none' })
      .rotate() // bake in the camera's rotation flag
      .resize({ width: maxSide, height: maxSide, fit: 'inside', withoutEnlargement: true })
      .flatten({ background: '#ffffff' }) // JPEG has no transparency
      .jpeg({ quality: 80, mozjpeg: true })
      .toBuffer();
    return out.length <= buf.length * 0.8 ? out : null;
  }

  /**
   * One page of work for [org]. [next] = { folder, token } from the last call.
   * Returns { checked, shrunk, before, after, next } (next null when done).
   */
  async function page(org, next) {
    const folders = Object.keys(SHRINK_FOLDERS);
    const folder = folders.includes(next?.folder) ? next.folder : folders[0];
    const [files, nq] = await bucket.getFiles({ prefix: `orgs/${org}/${folder}/`, maxResults: PAGE, autoPaginate: false, pageToken: next?.token || undefined });
    let checked = 0, shrunk = 0, before = 0, after = 0;
    for (const f of files) {
      checked++;
      const md = f.metadata || {};
      const size = Number(md.size) || 0;
      if (size < MIN_BYTES || !STILL.test(md.contentType || '')) continue;
      try {
        const [buf] = await f.download();
        const out = await shrink(buf, SHRINK_FOLDERS[folder]);
        if (!out) continue;
        // Keep the custom metadata: firebaseStorageDownloadTokens is what
        // makes the old download URLs keep working.
        await f.save(out, {
          resumable: false,
          metadata: {
            contentType: 'image/jpeg',
            cacheControl: md.cacheControl || 'public, max-age=31536000',
            metadata: { ...(md.metadata || {}), shrunkAt: new Date().toISOString(), originalBytes: String(size) },
          },
        });
        shrunk++;
        before += size;
        after += out.length;
      } catch (e) {
        logger.warn?.('shrinkOldPhotos: skipped', f.name, String(e?.message || e));
      }
    }
    const token = nq?.pageToken || '';
    const i = folders.indexOf(folder);
    const done = !token && i === folders.length - 1;
    return {
      checked, shrunk, before, after, folder,
      next: done ? null : token ? { folder, token } : { folder: folders[i + 1], token: '' },
    };
  }

  return { shrink, page };
}
