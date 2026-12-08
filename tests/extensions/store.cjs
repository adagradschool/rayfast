// Run the Store client against recorded response shapes, including a real ZIP,
// without requiring a live listing or downloading third-party code.
const assert = require("node:assert/strict");
const test = require("node:test");
const fs = require("node:fs/promises");
const path = require("node:path");
const os = require("node:os");
const { execFileSync } = require("node:child_process");
const store = require("../../extensions/store.cjs");

test("browse, search, inspect, and atomically install the selected Store extension", async t => {
  const tmp = await fs.mkdtemp(path.join(os.tmpdir(), "rayfast-store-"));
  t.after(() => fs.rm(tmp, { recursive: true, force: true }));
  const root = path.join(tmp, "installed");
  const source = path.join(tmp, "sample");
  await fs.mkdir(source);
  const entry = { author: { handle: "alice", name: "Alice" }, owner: { handle: "org", name: "Org" },
    name: "sample", title: "Sample", icons: { light: "https://files.raycast.com/sample", dark: null }, commands: [{ name: "index", title: "Go", mode: "view" }],
    download_url: "https://download.example/bundle", platforms: ["macOS"] };
  await fs.writeFile(path.join(source, "package.json"), JSON.stringify(entry));
  const zip = execFileSync("/usr/bin/tar", ["--format", "zip", "-cf", "-", "-C", tmp, "sample"]);
  const urls = [];
  let broken = false;
  t.mock.method(global, "fetch", async url => {
    urls.push(url);
    if (url === entry.download_url) return new Response(broken ? "Incomplete archive" : zip);
    if (url.includes("/extensions/")) return Response.json(entry);
    return Response.json({ data: [entry, { ...entry, platforms: ["Windows"] }, { ...entry, kill_listed_at: 1 }] });
  });
  assert.equal(store.storeId("https://www.raycast.com/org/sample/"), "org/sample");
  assert.throws(() => store.storeId("../sample"));
  const browse = await store.listings("", 2);
  assert.match(urls.at(-1), /page=2/);
  assert.deepEqual(browse.entries.map(e => e.id), ["org/sample"]);
  const result = await store.listings("a & b", 1);
  assert.match(urls.at(-1), /q=a%20%26%20b$/);
  assert.equal(result.entries[0].author, "Org");
  assert.deepEqual(result.entries[0].icon, entry.icons);
  assert.equal((await store.detail("org/sample")).commands[0].name, "index");
  broken = true;
  await assert.rejects(store.install("org/sample", root));
  assert.deepEqual(await fs.readdir(root), []);
  broken = false;
  assert.equal(await store.install("org/sample", root), "Sample");
  assert.deepEqual(JSON.parse(await fs.readFile(path.join(root, "sample/package.json"))), entry);
  await assert.rejects(store.install("org/sample", root), /already installed/);
});
