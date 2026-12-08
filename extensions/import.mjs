// Developer import for private or unpublished Raycast source trees.
import { build } from "esbuild";
import { cp, mkdir, mkdtemp, readFile, rename, rm, stat, writeFile } from "node:fs/promises";
import { homedir } from "node:os";
import path from "node:path";

async function install(folder) {
  if (!folder) throw Error("Usage: node extensions/import.mjs <extension source directory>");
  const source = path.resolve(folder);
  const manifest = JSON.parse(await readFile(path.join(source, "package.json")));
  const slug = /^[\w-][\w.-]*$/;
  if (!slug.test(manifest.name ?? "") || !Array.isArray(manifest.commands)) throw Error("Invalid extension manifest.");
  const commands = manifest.commands.filter(c => !c.platforms || c.platforms.includes("macOS"));
  if (!commands.length || commands.some(c => !slug.test(c.name ?? ""))) throw Error("Expected macOS commands in the manifest.");
  const root = path.join(process.env.RF_CONFIG_DIR || path.join(homedir(), ".config/rayfast"), "extensions");
  await mkdir(root, { recursive: true });
  const dest = path.join(root, manifest.name);
  if (await stat(dest).catch(() => null)) throw Error(manifest.name + " is already installed.");
  const stage = await mkdtemp(path.join(root, ".import-"));
  try {
    await build({
      absWorkingDir: source,
      entryPoints: commands.map(c => "./src/" + c.name),
      bundle: true, outdir: stage, platform: "node", target: "node22", format: "cjs", jsx: "automatic",
      external: ["@raycast/api", "react", "react/jsx-runtime", "react/jsx-dev-runtime"],
    });
    const assets = path.join(source, "assets");
    if (await stat(assets).catch(() => null)) await cp(assets, path.join(stage, "assets"), { recursive: true });
    await writeFile(path.join(stage, "package.json"), JSON.stringify({ ...manifest, type: "commonjs" }, null, 2));
    await rename(stage, dest);
    console.log("Installed", manifest.title || manifest.name);
  } finally {
    await rm(stage, { recursive: true, force: true });
  }
}
install(process.argv[2]).catch(error => { console.error(error.message); process.exitCode = 1; });
