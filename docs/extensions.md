# Raycast extensions in Rayfast

Open **Raycast Extension Store** from Rayfast. Searching the launcher for **discover plugins** also finds it. Browse the catalog, load more entries, type to search, or paste a Raycast Store listing URL. Press Return on a result to see its author, description, and commands. Choose **Install**. Then search for a command by title, extension name, or keyword in Rayfast. The listing also links to the original page with screenshots and release information. [Raycast Store](https://www.raycast.com/store)

Rayfast reads the live public macOS catalog and downloads the published command bundles directly from Raycast. The catalog includes extensions that use features Rayfast has yet to implement. A Store listing shows availability, and compatibility depends on the APIs each command uses. The Store endpoints may change independently of Rayfast.

The first visit to the Store or first command launch downloads Node.js from nodejs.org and checks its SHA-256 digest. The runtime is cached under `~/Library/Application Support/rayfast/extension-runtime`. Subsequent launches use that copy. A spinner tracks first-time setup while Rayfast shows downloaded bytes, verifies the archive, and unpacks it. Escape cancels setup. Regular launcher searches read local manifests without starting Node or contacting the Store. Each running extension has the permissions of your macOS account.

## Using commands

- Store listings show publisher artwork. Installed commands use their own icon or the extension icon. Rayfast loads thumbnails for visible rows and supports light and dark variants.
- Press Return for a row’s primary action. Press ⌘K or ⌘Return inside an extension for its action list. Escape goes back. At the launcher root, ⌘K binds a command to a global hotkey.
- Rayfast prompts for manifest arguments in order. ⌘Return on a root command with preferences edits its settings. Commands inherit extension preferences and can override them. Passwords are masked and requested at launch. Other preference values and extension storage live in separate per-extension databases under Rayfast’s application support folder.
- A menu bar command creates a macOS status item when launched. **Stop Menu Bar Command** removes it and releases the helper. Ordinary view commands release their helper when dismissed. Headless commands finish their work and exit.
- To enable a command marked `disabledByDefault`, add its folder and command names to the comma-separated `extensions.enable` setting, for example `extensions.enable = my-extension/debug`.

## The plugin interface

A Raycast extension declares commands, arguments, preferences, platforms, and entry point names in `package.json`. A source command under `src/` exports a default function. A published bundle supplies JavaScript for each command plus assets and any external packages. [Manifest](https://developers.raycast.com/information/manifest) · [File structure](https://developers.raycast.com/information/file-structure)

For a `no-view` command, Rayfast calls the function with launch props and awaits it. For a `view` or `menu-bar` command, React mounts the exported component. Rayfast uses OpenRay’s MIT-licensed component shim and React reconciler. The child keeps React state and callbacks, and sends rows, menu items, and host requests over pipes. Rayfast presents them with AppKit. [Raycast lifecycle](https://developers.raycast.com/information/lifecycle) · [OpenRay API shim](https://github.com/tuanpham-dev/openray/tree/main/packages/api-shim)

| Interface | Current coverage |
|---|---|
| Lists, grids, detail, forms | Searchable native rows, text details, text/password/checkbox/dropdown fields, form submission, actions and pushed views. Grid imagery, rich Markdown layout, split previews, and specialized form pickers have limited coverage. |
| System integration | Text, HTML and file clipboard access, paste, opening a URL or file, reveal in Finder, HUD and toast messages, preference values, local storage, cache, and Node built-ins. |
| Menu bar | On-demand native menus, sections, submenus and item callbacks. Interval scheduling is pending. |
| Raycast services | Raycast AI, AI tools, Raycast OAuth callbacks, Browser Extension APIs, private organization listings and automatic extension updates are outside current coverage. |

In tests with published bundles on macOS, Magic 8 Ball returned its answer, Typst Math Symbols rendered 1,154 searchable rows and copied a selected symbol name, and Format JSON reformatted a private test clipboard. The offline launcher tests also exercise React updates, actions, navigation, forms, menu bar lifetime, storage and secure arguments.

## Install from the CLI or local source

```sh
build/rayfast.app/Contents/MacOS/rayfast --run extensions install rocksack/8-ball
build/rayfast.app/Contents/MacOS/rayfast --run extensions list
```

For a local TypeScript or JavaScript extension, install its dependencies in the source directory, build Rayfast, then run `node extensions/import.mjs /path/to/extension` from this repository. The importer bundles standard Node dependencies with esbuild and copies assets. Extensions with native add-ons or custom build steps may need their published build. You can also place an already-built folder containing `package.json` and `<command>.js` directly in `~/.config/rayfast/extensions/`.

Removing the corresponding folder from `~/.config/rayfast/extensions/` removes its commands from the next catalog scan. Its saved preferences and storage stay in the application support folder.

## Performance on Apple M5

Measured on macOS 27.0 on December 8, 2026, against a fresh build of commit `d63ef59`. The extension build predates the plugin artwork, first-use progress animation and Ask AI changes. Both test apps used the same isolated configuration and warmed icon cache, with Magic 8 Ball and Typst Math Symbols in the extension directory.

| Metric | Before extensions | With extensions |
|---|---:|---:|
| Resting physical footprint | 11.03 MiB | 10.86 MiB |
| Physical footprint with normal app search open | 12.99 MiB | 12.74 MiB |
| Open after idle, median keypress to settled pixels | 55.5 ms | 56.9 ms |
| Rapid reopen, median keypress to settled pixels | 57.5 ms | 56.3 ms |
| Median launcher work from hotkey delivery to commit | 4.1 ms | 4.2 ms |
| Slowest observed screen sample, including first opens | 444.0 ms | 348.0 ms |
| App bundle, sum of file sizes | 405.5 KiB | 624.5 KiB |

Memory figures are medians of four alternating fresh processes per build, measured with macOS `footprint -f bytes`. The open-memory sample used the query `sa` and checked that the panel was visible before and after sampling. Every resting sample had zero child processes.

The patched QuickKey ScreenCaptureKit benchmark captured only the tested launcher. Each build had three rapid runs and three idle runs, with 0.4 s and 5.6 s respectively between closing and reopening. Of the 39 successful opens per build, the first open in each run had no preceding reopen interval. The medians use the remaining 21 rapid and 12 idle samples. The largest outliers occurred in the first rapid run of each build. The small median differences and variable tails do not establish a launcher speedup or slowdown.

| Extension workload, runtime already downloaded | Rayfast parent | Node helper | Time until results were available |
|---|---:|---:|---:|
| Browse the live Store | 12.7 MiB | 19.6 MiB | 0.20–0.75 s |
| Open Typst Math Symbols with 1,154 rows | 13.4 MiB | 40.5 MiB | 0.13–0.14 s |

The extension workloads used two headless launcher runs with native rows and a private pasteboard. Timings include polling for the first populated result. Both helpers exited on dismissal. After the normal respawn, the launcher measured 11.1 MiB. Other extensions can start their own processes or retain more data. A running menu bar command keeps its helper alive until stopped.

On this arm64 Mac the first extension use added 107.9 MiB of runtime files on disk. One cold download, checksum verification, and extraction took 18.4 s. Subsequent runs reused the verified copy.
