// One child per command. No extension code is evaluated during discovery.
const fs = require("node:fs");
const path = require("node:path");
const { registerHooks } = require("node:module");
const { pathToFileURL } = require("node:url");
const readline = require("node:readline");
const React = require("react");
const runtime = require("@openray/api-shim/runtime");
const api = require("@openray/api-shim");
const utils = require("@openray/api-shim/utils");
const { palette } = require("./palette.cjs");
const store = require("./store.cjs");

const stdout = process.stdout.write.bind(process.stdout);
const send = message => stdout(JSON.stringify(message) + "\n");
process.stdout.write = process.stderr.write.bind(process.stderr);
const view = palette(send);
const requestIcon = require("./images.cjs").iconQueue(send);
const pending = new Map();
let seq = 0, status = "", completed = false;
function finish(error) {
  if (completed) return;
  completed = true;
  const message = error ? String(error.message || error) : status;
  stdout(JSON.stringify({ event: "done", error: !!error, message }) + "\n", () => process.exit(error ? 1 : 0));
}
function native(method, params) {
  const id = ++seq;
  return new Promise((resolve, reject) => {
    pending.set(id, { resolve, reject });
    send({ event: "request", method, params, id });
  });
}

function modules() {
  // A single React instance is essential: hooks and the reconciler must agree.
  // Both CommonJS and native ESM imports resolve through Node's loader.
  const aliases = new Map(Object.entries({
    "@raycast/api": api, "@raycast/utils": utils, react: React,
    "react/jsx-runtime": require("react/jsx-runtime"),
    "react/jsx-dev-runtime": require("react/jsx-dev-runtime"),
  }));
  globalThis[Symbol.for("rayfast.modules")] = aliases;
  registerHooks({
    resolve(name, context, next) {
      if (name === "@raycast/utils") {
        try { return next(name, context); } catch (e) { if (e.code !== "MODULE_NOT_FOUND" && e.code !== "ERR_MODULE_NOT_FOUND") throw e; }
      }
      if (!aliases.has(name)) return next(name, context);
      return { url: "rayfast:" + name, shortCircuit: true };
    },
    load(url, context, next) {
      if (!url.startsWith("rayfast:")) return next(url, context);
      const name = url.slice(8);
      // Literal export assignments also expose named bindings to ESM clients.
      const keys = Object.keys(aliases.get(name)).filter(k => /^[A-Za-z_$][\w$]*$/.test(k));
      const source = 'const m = globalThis[Symbol.for("rayfast.modules")].get(' + JSON.stringify(name) + ');\n' +
        keys.map(k => 'exports.' + k + ' = m.' + k + ';').join('\n') + '\nmodule.exports = m;';
      return { format: "commonjs", source, shortCircuit: true };
    },
  });
}

function storage(support, filename) {
  let db;
  return (op, key, value) => {
    if (!db) {
      const { DatabaseSync } = require("node:sqlite");
      db = new DatabaseSync(path.join(support, filename));
      db.exec("PRAGMA busy_timeout=5000; CREATE TABLE IF NOT EXISTS items (key TEXT PRIMARY KEY, value TEXT NOT NULL)");
    }
    switch (op) {
      case "get": { const row = db.prepare("SELECT value FROM items WHERE key=?").get(key); return row && JSON.parse(row.value); }
      case "set": db.prepare("INSERT OR REPLACE INTO items VALUES (?,?)").run(key, JSON.stringify(value)); return;
      case "remove": db.prepare("DELETE FROM items WHERE key=?").run(key); return;
      case "clear": db.exec("DELETE FROM items"); return;
      case "all": return Object.fromEntries(db.prepare("SELECT * FROM items").all().map(r => [r.key, JSON.parse(r.value)]));
      default: throw Error("Unsupported storage operation " + op);
    }
  };
}

function ask(field, current) {
  let choices = field.data;
  if (field.type === "checkbox") choices = [{ title: "On", value: true }, { title: "Off", value: false }];
  return new Promise(resolve => {
    function answer(v) {
      if (field.required && (v == null || v === "")) { send({ event: "status", message: "A value is required" }); return; }
      resolve(v);
    }
    view.edit({ ...field, title: field.title || field.placeholder || field.name, data: choices }, current, answer, false);
  });
}

async function command(msg) {
  const { dir, support, name, configure } = msg;
  const manifest = JSON.parse(fs.readFileSync(path.join(dir, "package.json")));
  const cmd = manifest.commands.find(c => c.name === name);
  if (!cmd || !/^[\w-][\w.-]*$/.test(name)) throw Error("Unknown extension command.");
  fs.mkdirSync(support, { recursive: true, mode: 0o700 });
  const local = storage(support, "storage.sqlite");
  const preferences = storage(support, "preferences.sqlite");
  const definitions = new Map();
  for (const p of manifest.preferences || []) definitions.set(p.name, { p, scope: "extension" });
  for (const p of cmd.preferences || []) definitions.set(p.name, { p, scope: "command." + name });
  const prefs = Object.create(null);
  for (const { p, scope } of definitions.values()) {
    const key = scope + "/" + p.name;
    const def = p.default && typeof p.default === "object" ? p.default.macOS : p.default;
    const password = p.type === "password";
    if (configure && password) continue;
    let v = password ? undefined : preferences("get", key) ?? def;
    if (password || configure || (p.required && (v == null || v === ""))) {
      v = await ask(p, v);
      if (!password) preferences("set", key, v);
    }
    if (v != null) prefs[p.name] = v;
  }
  if (configure) { status = "Preferences saved"; finish(); return; }
  const args = {};
  for (const a of cmd.arguments || []) args[a.name] = await ask(a);
  const ctx = { extensionId: manifest.name, commandName: name, preferences: prefs,
    supportPath: support, assetsPath: path.join(dir, "assets"), isDevelopment: false,
    theme: msg.dark ? "dark" : "light", platform: { os: "macos", displayServer: null },
    capabilities: {}, raycastVersion: "1.0.0" };
  runtime.setCommandContext(ctx);
  api.environment.commandMode = cmd.mode;
  api.environment.canAccess = feature => ![api.AI, api.OAuth, api.BrowserExtension].includes(feature);
  for (const key of ["BrowserExtension", "Tool"]) {
    api[key] = new Proxy({}, { get(_target, prop) { throw Error(key + "." + String(prop) + " is unavailable in Rayfast."); } });
  }
  let toastId = 0;
  runtime.setHostBridge({ async call(method, params = {}) {
    if (method.startsWith("host.storage.")) return local(method.slice(13), params.key, params.value);
    if (method === "host.sql.query") {
      const { DatabaseSync } = require("node:sqlite");
      const db = new DatabaseSync(params.path, { readOnly: true });
      try { return db.prepare(params.query).all(); } finally { db.close(); }
    }
    if (method.startsWith("host.toast.") || method === "host.system.showHUD") {
      status = method === "host.toast.hide" ? "" : [params.title, params.message].filter(Boolean).join(" · ");
      send({ event: "status", message: status });
      return String(++toastId);
    }
    return native(method, params);
  } });
  modules();
  const entry = path.join(dir, name + ".js");
  process.chdir(dir);
  const imported = await import(pathToFileURL(entry).href);
  const fn = imported.default?.default ?? imported.default;
  if (typeof fn !== "function") throw Error("Command entry point must export a default function.");
  const props = { arguments: args, launchType: "userInitiated" };
  send({ event: "running", headless: cmd.mode === "no-view" });
  if (cmd.mode === "no-view") { await fn(props); finish(); return; }
  class Boundary extends React.Component {
    componentDidCatch(error) { finish(error); }
    render() { return this.state?.failed ? null : this.props.children; }
    static getDerivedStateFromError() { return { failed: true }; }
  }
  const handle = runtime.mount(React.createElement(Boundary, null, React.createElement(fn, props)), () => view.render());
  view.attach(handle);
}

function storeView(root) {
  let query = "", page = 1, entries = [], more = false, note = "Loading extensions…";
  let timer, request;
  const installed = e => fs.existsSync(path.join(root, e.id.split("/")[1], "package.json"));
  function review(e) {
    const exists = installed(e);
    view.show({ title: e.title, rows: () => [
      { icon: e.icon, title: exists ? "Installed in Rayfast" : "Install " + e.title,
        sub: exists ? e.id : "Runs with your macOS user permissions", verb: exists ? "Back" : "Install",
        run: async () => {
          if (exists) return view.back();
          view.show({ title: e.title, rows: () => [{ title: "Installing…" }] });
          send({ event: "running", headless: true });
          status = "Installed " + await store.install(e.id, root);
          finish();
        } },
      { title: e.description, sub: e.author },
      { title: "View on raycast.com", sub: e.id, verb: "Open",
        run: () => native("host.system.open", { target: "https://www.raycast.com/" + e.id }) },
      ...e.commands.map(c => ({ title: c.title || c.name, sub: c.mode, icon: (c.icons?.light || c.icons?.dark) ? c.icons : e.icon })),
    ] }, true);
  }
  async function load(append = false) {
    request?.abort();
    const req = request = new AbortController();
    try {
      const result = query.includes("/") ? { entries: [await store.detail(store.storeId(query), req.signal)], more: false }
        : await store.listings(query, append ? page + 1 : 1, req.signal);
      if (req.signal.aborted) return;
      page = append ? page + 1 : 1;
      entries = append ? [...entries, ...result.entries] : result.entries;
      more = result.more;
      note = entries.length ? "" : "No matching extensions";
    } catch (e) {
      if (req.signal.aborted) return;
      note = e.message;
    }
    view.draw();
  }
  function change(text) {
    text = text.trim();
    if (text === query) return;
    query = text; page = 1; entries = []; more = false; note = "Searching…";
    request?.abort(); clearTimeout(timer);
    timer = setTimeout(load, 200);
    view.draw();
  }
  view.show({ title: "Raycast Extension Store", placeholder: "Search extensions or paste a Store URL", live: true,
    search: change, rows: () => [
      ...entries.map(e => ({ title: e.title, icon: e.icon, sub: [e.author, installed(e) && "Installed"].filter(Boolean).join(" · "),
        verb: "View Extension", run: () => review(e) })),
      ...(note ? [{ title: note, verb: "Refresh", run: () => load() }] : []),
      ...(more ? [{ title: "More Extensions", verb: "Load More", run: () => load(true) }] : []),
    ] });
  load();
}

async function main() {
  if (process.argv[2] === "install") {
    const title = await store.install(process.argv[3], process.argv[4]);
    stdout("Installed " + title + "\n");
    return;
  }
  const input = readline.createInterface({ input: process.stdin });
  input.on("close", () => process.exit());
  input.on("line", line => {
    const m = JSON.parse(line);
    if (m.reply) {
      const waiter = pending.get(m.reply);
      pending.delete(m.reply);
      if (waiter) m.error ? waiter.reject(Error(m.error)) : waiter.resolve(m.value);
      return;
    }
    let work;
    switch (m.op) {
      case "command": work = command(m); break;
      case "icon": requestIcon(m.url); break;
      case "store": work = storeView(m.root); break;
      case "action": work = view.activate(m.id, m.query, m.more); break;
      case "menu": work = runtime.invokeCallback(m.callback, [{ type: "left-click" }]); break;
      case "search": work = view.search(m.query); break;
      case "back": view.back(); break;
    }
    Promise.resolve(work).catch(finish);
  });
}
process.on("uncaughtException", finish);
process.on("unhandledRejection", finish);
main().catch(e => { process.stderr.write(e.message + "\n"); process.exitCode = 1; });
