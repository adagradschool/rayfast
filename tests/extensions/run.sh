#!/bin/zsh
# Exercise the built bundle, native launcher, and the child's IPC using a private clipboard.
set -e
source ${0:A:h}/../mod.sh
rf_dirs
trap 'if [[ -n ${RF_PID:-} ]]; then rf_stop; fi' EXIT
folder=$RF_T/cfg/extensions/demo
mkdir -p $folder/assets
clang -fobjc-arc -O1 ${0:A:h}/../scripts/px.m -o $RF_T/px -framework Cocoa
$RF_T/px make $folder/assets/package.png 64 0 230 230
$RF_T/px make $folder/assets/command.png 64 240 20 100
# Use the build machine's Node for the offline suite. The live Store benchmark exercises the download.
cache=$RF_T/data/extension-runtime/node-v22.23.5-darwin-$(uname -m)
[[ $(uname -m) == x86_64 ]] && cache=$RF_T/data/extension-runtime/node-v22.23.5-darwin-x64
mkdir -p "$cache"
ln -s "$(command -v node)" "$cache/node"
cat > $folder/package.json <<'JSON'
{"name":"demo","title":"Demo Package","icon":"package.png","commands":[
  {"name":"list","title":"Fixture List","icon":"command.png","mode":"view","keywords":["bluesky"]},
  {"name":"art","title":"Fixture Artwork","mode":"view"},
  {"name":"input","title":"Fixture Input","mode":"no-view","arguments":[{"name":"word","type":"password","required":true}]},
  {"name":"menu","title":"Fixture Menu","mode":"menu-bar"},
  {"name":"form","title":"Fixture Form","mode":"view"},
  {"name":"bad","title":"Fixture Failure","mode":"no-view"},
  {"name":"missing","title":"Fixture Missing","mode":"view"},
  {"name":"windows","title":"Fixture Windows","platforms":["Windows"],"mode":"view"},
  {"name":"disabled","title":"Fixture Disabled","disabledByDefault":true,"mode":"view"}]}
JSON
cat > $folder/list.js <<'JS'
const React = require("react");
const { List, Detail, Action, ActionPanel, LocalStorage } = require("@raycast/api");
const h = React.createElement;
exports.default = function Command() {
  const [count, setCount] = React.useState(0);
  React.useEffect(() => { LocalStorage.getItem("count").then(n => setCount(n || 0)); }, []);
  return h(List, null, h(List.Item, { title: "Counter " + count, icon: { source: "package.png" }, actions: h(ActionPanel, null,
    h(Action, { title: "Increment", onAction: async () => {
      await LocalStorage.setItem("count", count + 1); setCount(count + 1);
    } }),
    h(Action.Push, {title: "Details", target: h(Detail, {markdown: "Pushed content"})})
  ) }));
};
JS
cat > $folder/art.js <<'JS'
const { createElement: h } = require("react");
const { Grid, Icon } = require("@raycast/api");
const bytes = require("node:fs").readFileSync(require("node:path").join(__dirname, "assets/command.png"));
exports.default = () => h(Grid, null,
  h(Grid.Item, { title: "Remote tile", content: { source: "data:image/png;base64," + bytes.toString("base64") } }),
  h(Grid.Item, { title: "Symbol tile", content: { source: Icon.Star, tintColor: "#00ff00" } }));
JS
cat > $folder/input.js <<'JS'
const { Clipboard, showHUD } = require("@raycast/api");
exports.default = async ({ arguments: args }) => { await Clipboard.copy(args.word); await showHUD("Copied input"); };
JS
cat > $folder/menu.js <<'JS'
const { createElement: h } = require("react");
const { MenuBarExtra } = require("@raycast/api");
exports.default = () => h(MenuBarExtra, {title:"Menu Fixture"}, h(MenuBarExtra.Item, {title:"Item"}));
JS
cat > $folder/form.js <<'JS'
const { createElement: h } = require("react");
const { Form, ActionPanel, Action, Clipboard } = require("@raycast/api");
exports.default = () => h(Form, { actions: h(ActionPanel, null, h(Action.SubmitForm, {
  onSubmit: values => Clipboard.copy(values.note),
})) }, h(Form.TextField, {id:"note",title:"Note"}));
JS
echo 'exports.default = () => { throw Error("Fixture error"); };' > $folder/bad.js
mkdir $RF_T/cfg/extensions/broken
echo '{"commands":[null]}' > $RF_T/cfg/extensions/broken/package.json
rf_start
has() { [[ "$1" == *"$2"* ]] || { print -u2 -- "Expected '$2' in: $1"; return 1; }; }
wait_for() {
    local snapshot
    for i in {1..60}; do
        snapshot=$(rf_snap '@same')
        [[ "$snapshot" == *"$1"* ]] && return 0
    done
    print -u2 -- "Expected '$1' in: $snapshot"; return 1
}
s=$(RF_CONFIG_DIR=$RF_T/cfg $RF_BIN --run extensions list)
has "$s" 'extensions.demo/list'
[[ "$s" != *'windows'* && "$s" != *'disabled'* ]]
has "$(rf_snap 'discover plugins')" 'Raycast Extension Store'
has "$(rf_snap 'bluesky')" 'Fixture List'
icon_color() {
    local query=$1 pixels
    for i in {1..5}; do
        rf_png $RF_T/icon.png "$query"
        pixels=$($RF_T/px count $RF_T/icon.png "$2" "$3" "$4")
        (( pixels > 160 )) && return 0
        query=@same
    done
    print -u2 -- "Expected a visible RGB($2, $3, $4) icon for '$1', found $pixels pixels"
    return 1
}
icon_color 'bluesky' 240 20 100
icon_color 'fixture input' 0 230 230
rf_snap 'fixture artwork|enter' >/dev/null; wait_for 'Remote tile'
icon_color '@same' 240 20 100
icon_color '@same' 0 255 0
rf_snap 'fixture list|enter' >/dev/null; wait_for 'Counter 0'
icon_color '@same' 0 230 230
rf_snap '@same|enter' >/dev/null; wait_for 'Counter 1'
rf_snap '@same|cmdenter' >/dev/null; wait_for '# Actions'
rf_snap '@same|down|enter' >/dev/null; wait_for 'Pushed content'
rf_snap '@same|esc' >/dev/null; wait_for 'Counter'
rf_snap 'fixture list|enter' >/dev/null; wait_for 'Counter 1'
rf_snap '@same|esc' >/dev/null; wait_for '# Suggestions'
rf_snap '|cmd=extensions.demo/input' >/dev/null; wait_for 'Use entered value'
s=$(rf_snap '@same|q=  private  '); [[ "$s" != *private* ]]; has "$s" '••••'
rf_snap '@same|enter' >/dev/null; wait_for 'Copied input'
[[ "$(RF_PASTEBOARD=rayfast-test-$$ $RF_BIN --run scripts pb-get)" == '  private  ' ]]
rf_snap 'fixture form|enter' >/dev/null; wait_for '> Note'
rf_snap '@same|enter' >/dev/null; wait_for 'Use entered value'
rf_snap '@same|q=typed|enter' >/dev/null; wait_for 'Note | typed'
rf_snap '@same|down|enter' >/dev/null
for i in {1..30}; do [[ "$(RF_PASTEBOARD=rayfast-test-$$ $RF_BIN --run scripts pb-get)" == typed ]] && break; sleep .1; done
[[ "$(RF_PASTEBOARD=rayfast-test-$$ $RF_BIN --run scripts pb-get)" == typed ]]
rf_snap 'fixture menu|enter' >/dev/null; wait_for 'Stop Menu Bar Command'
rf_snap '@same|esc' >/dev/null; wait_for '# Suggestions'
rf_snap 'fixture menu|enter' >/dev/null; wait_for 'Stop Menu Bar Command'
rf_snap '@same|enter' >/dev/null; wait_for '# Suggestions'
rf_snap 'fixture failure|enter'  >/dev/null; wait_for 'Fixture error'
rf_snap 'fixture missing|enter' >/dev/null; wait_for 'Extension failed'
print 'PASS discovery, command and hotkey launch, React state, persistent storage, navigation, actions, secure arguments, forms, menu bar, clipboard and errors'
