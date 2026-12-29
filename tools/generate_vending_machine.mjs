#!/usr/bin/env node
// Build the hospital hallway vending machine as an sdf-modeller project, then
// convert the same model through tools/sdfmod-to-3mf.mjs (which decimates it).
//
// Run:
//   node tools/generate_vending_machine.mjs
//
// Override the big-mesh-studios checkout with BMS_ROOT.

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
  pathToFileURL(
    join(bmsRoot, "apps/rm-stacker/node_modules/esbuild/lib/main.js"),
  ).href
);

const cacheDir = join(repoRoot, ".cache");
mkdirSync(cacheDir, { recursive: true });
const bundlePath = join(cacheDir, `vending-machine-${process.pid}.mjs`);

let sdfmod;
try {
  await esbuild.build({
    entryPoints: [join(repoRoot, "tools/vending_machine.src.ts")],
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
  sdfmod = await module.generateVendingMachine({ repoRoot });
  console.log(`wrote ${sdfmod}`);
} finally {
  rmSync(bundlePath, { force: true });
}

const output = join(
  repoRoot,
  "apps/animal-hospital/project/assets/models/vending-machine.3mf",
);
const convert = spawnSync(
  process.execPath,
  [
    join(repoRoot, "tools/sdfmod-to-3mf.mjs"),
    sdfmod,
    output,
    "--voxel",
    process.env.VENDING_VOXEL ?? "0.03125",
    "--bms-root",
    bmsRoot,
    "--title",
    "Vending Machine",
  ],
  { stdio: "inherit" },
);
if (convert.status !== 0) process.exit(convert.status ?? 1);
console.log(`wrote ${output}`);
