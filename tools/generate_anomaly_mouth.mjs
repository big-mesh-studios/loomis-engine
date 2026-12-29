#!/usr/bin/env node
// Build the shared anomaly mouth overlay as an sdf-modeller project and decimate it
// through tools/sdfmod-to-3mf.mjs.
import { spawnSync } from "node:child_process";
import { mkdirSync, rmSync } from "node:fs";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

const repoRoot = resolve(dirname(fileURLToPath(import.meta.url)), "..");
const bmsRoot = process.env.BMS_ROOT
  ? resolve(process.env.BMS_ROOT)
  : join(process.env.HOME ?? "", "GitHub/big-mesh-studios");
const sdfModeller = join(bmsRoot, "apps/sdf-modeller");
const esbuild = await import(
  pathToFileURL(join(bmsRoot, "apps/rm-stacker/node_modules/esbuild/lib/main.js")).href
);
const cacheDir = join(repoRoot, ".cache");
mkdirSync(cacheDir, { recursive: true });
const bundlePath = join(cacheDir, `anomaly-mouth-${process.pid}.mjs`);

let sdfmod;
try {
  await esbuild.build({
    entryPoints: [join(repoRoot, "tools/anomaly_mouth.src.ts")],
    outfile: bundlePath,
    bundle: true,
    platform: "node",
    format: "esm",
    target: "node20",
    nodePaths: [join(sdfModeller, "node_modules"), join(bmsRoot, "node_modules")],
    alias: {
      "@sdf-modeller/project": join(sdfModeller, "src/file/project.ts"),
      "@sdf-modeller/part": join(sdfModeller, "src/model/part.ts"),
    },
    logLevel: "warning",
  });
  const module = await import(pathToFileURL(bundlePath).href);
  sdfmod = await module.generateAnomalyMouth({ repoRoot });
  console.log(`wrote ${sdfmod}`);
} finally {
  rmSync(bundlePath, { force: true });
}

const output = join(
  repoRoot,
  "apps/animal-hospital/project/assets/models/anomaly-mouth.3mf",
);
const convert = spawnSync(
  process.execPath,
  [
    join(repoRoot, "tools/sdfmod-to-3mf.mjs"),
    sdfmod,
    output,
    "--voxel",
    process.env.ANOMALY_MOUTH_VOXEL ?? "0.01",
    "--bms-root",
    bmsRoot,
    "--title",
    "Anomaly Mouth",
  ],
  { stdio: "inherit" },
);
if (convert.status !== 0) process.exit(convert.status ?? 1);
console.log(`wrote ${output}`);
