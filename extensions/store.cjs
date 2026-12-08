// The Store supplies prebuilt commands and any external dependencies in one archive.
const fs = require("node:fs/promises");
const path = require("node:path");
const { execFile } = require("node:child_process");
const exec = require("node:util").promisify(execFile);
const api = "https://backend.raycast.com/api/v1";
const slug = /^[\w-][\w.-]*$/;

function storeId(input) {
  const parts = input.trim().replace(/^https:\/\/(?:www\.)?raycast\.com\//, "").replace(/\/$/, "").split("/");
  if (parts.length !== 2 || !parts.every(s => slug.test(s))) throw Error("Enter a Raycast Store URL or owner/extension.");
  return parts.join("/");
}

async function request(url, signal) {
  const timeout = AbortSignal.timeout(60000);
  const response = await fetch(url, { signal: signal ? AbortSignal.any([signal, timeout]) : timeout });
  if (!response.ok) throw Error(`Raycast Store returned HTTP ${response.status}`);
  return response;
}

const pageSize = 30;
function summary(e) {
  const owner = e.owner?.handle || e.author?.handle;
  return {
    id: storeId(owner + "/" + e.name), title: e.title, icon: e.icons, author: e.owner?.name || e.author?.name || owner,
    description: e.description || "", commands: (e.commands || []).filter(c => !c.platforms || c.platforms.includes("macOS")),
  };
}
async function listings(query, page, signal) {
  const url = query ? "/store_listings/search?q=" + encodeURIComponent(query)
    : "/store_listings?page=" + page + "&per_page=" + pageSize;
  const { data } = await (await request(api + url, signal)).json();
  return { entries: data.filter(e => !e.kill_listed_at && (!e.platforms || e.platforms.includes("macOS"))).map(summary),
    more: !query && data.length === pageSize };
}
async function detail(id, signal) {
  return summary(await (await request(api + "/extensions/" + storeId(id), signal)).json());
}

async function install(input, root) {
  const id = storeId(input);
  const meta = await (await request(api + "/extensions/" + id)).json();
  if (meta.platforms && !meta.platforms.includes("macOS")) throw Error("This extension requires another platform.");
  if (meta.kill_listed_at || !meta.download_url) throw Error("The Store has withdrawn this extension.");
  if (new URL(meta.download_url).protocol !== "https:") throw Error("Expected an HTTPS bundle URL.");
  const name = id.split("/")[1];
  if (meta.name !== name) throw Error("Store manifest name mismatch.");
  await fs.mkdir(root, { recursive: true });
  const dest = path.join(root, name);
  if (await fs.stat(dest).catch(() => null)) throw Error(name + " is already installed.");
  const tmp = await fs.mkdtemp(path.join(root, ".install-"));
  try {
    const archive = path.join(tmp, "bundle.zip");
    const response = await request(meta.download_url);
    await fs.writeFile(archive, response.body);
    // macOS bsdtar's default secure extraction rejects traversal and symlink redirection.
    const unpack = path.join(tmp, "unpack");
    await fs.mkdir(unpack);
    await exec("/usr/bin/tar", ["-xf", archive, "--no-same-owner", "-C", unpack]);
    const folder = path.join(unpack, name);
    if (!(await fs.lstat(folder)).isDirectory()) throw Error("Invalid extension bundle directory.");
    const manifest = JSON.parse(await fs.readFile(path.join(folder, "package.json")));
    if (manifest.name !== name || !Array.isArray(manifest.commands)) throw Error("Invalid extension manifest.");
    await fs.rename(folder, dest);
    return manifest.title || name;
  } finally {
    await fs.rm(tmp, { recursive: true, force: true });
  }
}
module.exports = { listings, detail, install, storeId };
