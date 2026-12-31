#!/usr/bin/env node
// Generate one-voxel-deep 3MF anomaly icons with rm-stacker's print library.
//
// Run from anywhere:
//   node tools/generate_anomaly_models.mjs_generated
//
// By default rm-stacker is expected at ../big-mesh-studios/apps/rm-stacker.
// Override with RM_STACKER_DIR=/path/to/apps/rm-stacker.

import { mkdirSync, rmSync } from "node:fs";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

const repoRoot = resolve(dirname(fileURLToPath(import.meta.url)), "..");
const stackerDir = process.env.RM_STACKER_DIR
  ? resolve(process.env.RM_STACKER_DIR)
  : resolve(repoRoot, "../big-mesh-studios/apps/rm-stacker");

const esbuild = await import(
  pathToFileURL(join(stackerDir, "node_modules/esbuild/lib/main.js")).href
);

const cacheDir = join(repoRoot, ".cache");
mkdirSync(cacheDir, { recursive: true });
const bundlePath = join(cacheDir, `anomaly-models-${process.pid}.mjs`);

try {
  await esbuild.build({
    entryPoints: [join(repoRoot, "tools/medicine_models.src.ts")],
    outfile: bundlePath,
    bundle: true,
    platform: "node",
    format: "esm",
    target: "node20",
    nodePaths: [join(stackerDir, "node_modules")],
    logLevel: "warning",
  });

  const module = await import(pathToFileURL(bundlePath).href);
  const written = await module.generateAnomalyModels({
    repoRoot,
    heightMm: process.env.ANOMALY_MODEL_HEIGHT_MM
      ? Number(process.env.ANOMALY_MODEL_HEIGHT_MM)
      : 48,
  });
  for (const file of written) console.log(`wrote ${file}`);
} finally {
  rmSync(bundlePath, { force: true });
}
