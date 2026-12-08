import { build } from "esbuild";
import { readFile, writeFile, mkdir } from "node:fs/promises";
import { resolve } from "node:path";

const dir = resolve(process.argv[2]);
await mkdir(dir, { recursive: true });
await build({
  entryPoints: ["host.cjs"],
  outfile: resolve(dir, "host.cjs"),
  bundle: true,
  minify: true,
  platform: "node",
  target: "node22",
  define: { "process.env.NODE_ENV": '"production"' },
  legalComments: "eof",
});
const notices = [];
for (const name of ["@openray/api-shim", "react", "react-reconciler", "scheduler"]) {
  notices.push(name + "\n" + await readFile(`node_modules/${name}/LICENSE`, "utf8"));
}
await writeFile(resolve(dir, "Third-party notices.txt"), notices.join("\n"));
