// Project the reconciler's committed tree into Rayfast rows. Callbacks stay in
// the command process. A row from an older frame can never invoke a new action.
const { invokeCallback } = require("@openray/api-shim/runtime");
const label = value => String(value?.value ?? value ?? "");
const call = (ref, ...args) => ref?.__callback ? invokeCallback(ref.__callback, args) : undefined;

function palette(send) {
  let page, previous = [], actions = new Map(), serial = 0, frame = 0;
  let handle, rootId, fields = {}, searchChange;
  function draw() {
    if (!page) return;
    actions = new Map();
    frame++;
    const rows = page.rows().map(({ run, more, ...row }, index) => {
      const id = frame + ":" + index;
      if (run || more) actions.set(id, { run, more });
      return { ...row, id, more: !!more };
    });
    send({ event: "view", page: page.key, title: page.title, placeholder: page.placeholder,
      initial: page.query || "", secure: !!page.secure, filter: !!page.filter, live: !!page.live, rows });
  }
  function show(next, push = false) {
    if (push && page) previous.push(page);
    else if (!push) previous = [];
    page = { key: ++serial, ...next };
    draw();
  }
  function back() {
    if (previous.length) { page = previous.pop(); draw(); }
    else if (!handle?.popNavigation()) send({ event: "close" });
  }
  function edit(field, current, save, push = true) {
    const choices = field.data;
    show({ title: field.title || field.name || field.id, placeholder: field.placeholder || "Enter value",
      secure: field.type === "password", filter: !!choices, query: choices ? "" : String(current ?? ""),
      rows: () => choices ? choices.map(c => ({ title: c.title, icon: c.icon, run: () => save(c.value) })) :
        [{ title: "Use entered value",
          verb: "Continue", run: q => save(q) }] }, push);
  }
  function render() {
    const { snapshot } = handle.resync();
    const nodes = snapshot.nodes;
    const children = n => n.children.map(id => nodes[id]);
    const walk = function* (n) { yield n; for (const child of children(n)) yield* walk(child); };
    const root = children(nodes[snapshot.rootId])[0];
    if (!root) return;
    const p = root.props;
    if (root.type === "MenuBarExtra") {
      const menu = node => children(node).map(n => ({
        type: n.type, title: label(n.props.title), icon: n.props.icon, callback: n.props.onAction?.__callback, children: menu(n),
      }));
      send({ event: "menu", title: label(p.title), tooltip: label(p.tooltip), icon: p.icon, items: menu(root) });
      return;
    }
    const fresh = rootId !== root.id;
    if (fresh) { fields = {}; rootId = root.id; previous = []; }
    searchChange = p.onSearchTextChange;
    function collectActions(node) {
      const slot = children(node).find(n => n.type === "__actions");
      if (!slot) return [];
      return [...walk(slot)].filter(n => n.type === "Action").map(({ props }) => ({
        title: props.title || "Run Action", icon: props.icon,
        run: () => props.onSubmit ? call(props.onSubmit, { ...fields }) : call(props.onAction),
      }));
    }
    const rootActions = collectActions(root);
    function actionsRow(row, list) {
      if (!list.length) return row;
      return { ...row, verb: list[0].title, run: list[0].run,
        more: () => show({ title: "Actions", filter: true, rows: () => list.map(a => ({
          ...a, run: q => { back(); return a.run(q); },
        })) }, true) };
    }
    function fieldRow(n) {
      const f = n.props;
      const type = n.type.slice(5);
      if (type === "Description") return { title: f.title || f.text, sub: f.title && f.text };
      const choices = [...walk(n)].filter(c => c.type.endsWith(".Item")).map(c => c.props);
      const initial = f.defaultValue ?? (type === "Checkbox" ? false : type === "Dropdown" ? choices[0]?.value : "");
      fields[f.id] = f.value ?? fields[f.id] ?? initial;
      const value = fields[f.id];
      function change(v) { fields[f.id] = v; return call(f.onChange, v); }
      if (type === "Checkbox") return { title: f.label || f.title, sub: value ? "On" : "Off", run: async () => { await change(!value); draw(); } };
      if (!["Dropdown", "TextField", "PasswordField", "TextArea"].includes(type))
        return { title: f.title || type, sub: "Unsupported form field" };
      return { title: f.title || f.id, sub: f.error || (type === "PasswordField" ? (value ? "••••" : "") : label(value)),
        verb: "Edit", run: () => edit({ ...f, type: type === "PasswordField" ? "password" : type,
          data: type === "Dropdown" ? choices : undefined }, value, async v => { back(); await change(v); draw(); }) };
    }
    function rows() {
      const out = [];
      for (const n of walk(root)) {
        const f = n.props;
        if (["List.Item", "Grid.Item", "List.EmptyView", "Grid.EmptyView"].includes(n.type)) {
          const list = collectActions(n);
          const accessories = (f.accessories || []).map(a => label(a.text || a.tag)).filter(Boolean);
          out.push(actionsRow({ title: label(f.title), sub: label(f.subtitle || f.description) || accessories.join(" · "),
            icon: f.icon ?? f.content, keywords: (f.keywords || []).join(" ") }, [...list, ...rootActions]));
        } else if (n.type === "Detail" && root === n) {
          for (const line of String(f.markdown || "").split(/\r?\n/).filter(Boolean))
            out.push(actionsRow({ title: line }, rootActions));
        } else if (n.type === "MenuBarExtra.Item") {
          out.push({ title: f.title, sub: f.subtitle, run: () => call(f.onAction, { type: "left-click" }) });
        } else if (n.type.startsWith("Form.") && (f.id || n.type === "Form.Description")) {
          out.push(fieldRow(n));
        } else if (n.type === "List.Dropdown") {
          const options = [...walk(n)].filter(c => c.type === "List.Dropdown.Item").map(c => c.props);
          out.push({ title: f.tooltip || "Filter", sub: label(f.value || f.defaultValue),
            run: () => edit({ title: f.tooltip, data: options }, "", v => { back(); return call(f.onChange, v); }) });
        } else if (root.type === "Detail" && n.type.startsWith("Detail.Metadata.") && f.title) {
          out.push(actionsRow({ title: f.title, sub: label(f.text || f.value || f.target) }, rootActions));
        }
      }
      if (root.type === "Form" || !out.length) out.push(...rootActions);
      if (!out.length) out.push({ title: p.isLoading ? "Loading…" : "No results" });
      return out;
    }
    const next = { key: root.id, query: p.searchText ?? (fresh ? "" : page?.query || ""), title: p.navigationTitle || p.title || "", placeholder: p.searchBarPlaceholder,
      live: !!searchChange, filter: p.filtering?.keepSectionOrder || (p.filtering ?? !searchChange), rows };
    if (previous.length && !fresh) previous[0] = next;
    else page = next;
    draw();
  }
  return {
    show, back, edit, draw,
    attach(h) { handle = h; render(); },
    render() { if (handle) render(); },
    search(q) {
      if (!page?.live) return;
      page.query = q;
      return page.search ? page.search(q) : call(searchChange, q);
    },
    activate(id, q, more) { return actions.get(id)?.[more ? "more" : "run"]?.(q); },
  };
}
module.exports = { palette };
