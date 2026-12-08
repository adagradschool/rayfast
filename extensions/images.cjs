// Fetch only thumbnails which the native renderer asks to display. Keep private
// extension images in memory. The Store CDN uses content-addressed public URLs.
const fs = require("node:fs/promises");
const os = require("node:os");
const path = require("node:path");
const { createHash, randomUUID } = require("node:crypto");
const maxBytes = 2 * 1024 * 1024;
const cache = path.join(process.env.RF_DATA_DIR || path.join(os.homedir(), "Library/Caches"), "rayfast-store-icons");

async function download(url) {
  const res = await fetch(url, { signal: AbortSignal.timeout(10000) });
  if (!res.ok || Number(res.headers.get("content-length")) > maxBytes) {
    await res.body?.cancel();
    throw Error("Icon unavailable");
  }
  const chunks = [];
  let size = 0;
  for await (const chunk of res.body) {
    size += chunk.length;
    if (size > maxBytes) throw Error("Icon too large");
    chunks.push(chunk);
  }
  return Buffer.concat(chunks, size);
}

let cacheAccesses = 0;
async function storeFile(url) {
  await fs.mkdir(cache, { recursive: true, mode: 0o700 });
  if (cacheAccesses++ % 64 === 0) {
    const names = await fs.readdir(cache);
    if (names.length > 256) {
      const entries = await Promise.all(names.map(async name => {
        const file = path.join(cache, name);
        const stat = await fs.stat(file).catch(() => null);
        return { file, time: stat?.mtimeMs || 0 };
      }));
      entries.sort((a, b) => a.time - b.time);
      await Promise.all(entries.slice(0, -192).map(e => fs.unlink(e.file).catch(() => {})));
    }
  }
  return path.join(cache, createHash("sha256").update(url).digest("hex"));
}

async function imageData(url) {
  const source = new URL(url);
  if (!["https:", "http:", "data:"].includes(source.protocol)) throw Error("Unsupported icon URL");
  if (source.protocol !== "https:" || source.hostname !== "files.raycast.com" || source.search) return { data: (await download(url)).toString("base64") };
  const file = await storeFile(url).catch(() => null);
  if (file) {
    const hit = await fs.stat(file).catch(() => null);
    if (hit?.isFile() && hit.size > 0 && hit.size <= maxBytes) return { file };
  }
  const bytes = await download(url);
  if (file) {
    const tmp = file + "." + randomUUID();
    try { await fs.writeFile(tmp, bytes, { mode: 0o600 }); await fs.rename(tmp, file); return { file }; }
    catch { await fs.unlink(tmp).catch(() => {}); }
  }
  return { data: bytes.toString("base64") };
}

function iconQueue(send) {
  let active = 0;
  const queue = [];
  function pump() {
    while (active < 4 && queue.length) {
      const url = queue.shift();
      active++;
      imageData(url).then(result => send({ event: "icon", url, ...result }),
        () => send({ event: "icon", url })).finally(() => { active--; pump(); });
    }
  }
  return url => { queue.push(url); pump(); };
}
module.exports = { iconQueue };
