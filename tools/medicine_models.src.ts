// Bundled by tools/generate_medicine_models.mjs. Uses rm-stacker's print library to
// turn each 24x24 RGBA medicine icon into a one-voxel-deep sprite stack and 3MF.
import { mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { decode } from "fast-png";
import { Bitmap, Vector3D } from "@big-mesh-studios/maths";
import { encodeThreeMf, printFigure } from "@big-mesh-studios/stacker/print";

type Sides = { front: any; back: any; left: any; right: any; top: any; bottom: any };
type Part = {
  name: string;
  sides: Sides;
  sections: any[];
  root: any;
  pivot: any;
  turn: any;
  scale: number;
  parent: string | null;
};
type Figure = { parts: Part[]; palette: Rgba[] };

type Rgba = { r: number; g: number; b: number; a: number };

const SIZE = 24;
const EMPTY = Bitmap.EMPTY;

export const MEDICINE_ICONS = [
  "eye_drops",
  "iv_drops",
  "medkit",
  "thermo",
  "ointment",
  "bandages",
  "medicine",
  "herbs",
  "maple_syrup",
  "cough_syrup",
] as const;

export const PERK_ICONS = ["fast_forms", "fast_dna", "fast_recovery", "energy_drink", "chocolate", "fire_extinguisher", "fire", "bracket", "coffee", "nerves"] as const;

export const SURGERY_ICONS = ["scalpel", "scissors", "organ", "transplant", "antibiotics"] as const;

export const ANOMALY_ICONS = ["extra_eye", "extra_limb"] as const;

function readRgba(path: string): Uint8Array {
  const png = decode(readFileSync(path));
  if (png.width !== SIZE || png.height !== SIZE) {
    throw new Error(`${path}: expected ${SIZE}x${SIZE}, got ${png.width}x${png.height}`);
  }
  const out = new Uint8Array(SIZE * SIZE * 4);
  const channels = png.channels;
  const src = png.data as Uint8Array;
  for (let i = 0; i < SIZE * SIZE; i++) {
    const s = i * channels;
    out[i * 4 + 0] = src[s] ?? 0;
    out[i * 4 + 1] = src[s + (channels > 1 ? 1 : 0)] ?? 0;
    out[i * 4 + 2] = src[s + (channels > 2 ? 2 : 0)] ?? 0;
    out[i * 4 + 3] = channels === 4 ? (src[s + 3] ?? 0) : 255;
  }
  return out;
}

/** Add a one-pixel black silhouette around every opaque region. */
function outline(rgba: Uint8Array): Uint8Array {
  const out = new Uint8Array(rgba);
  const opaque = (x: number, y: number) =>
    x >= 0 && x < SIZE && y >= 0 && y < SIZE && rgba[(y * SIZE + x) * 4 + 3] >= 128;

  for (let y = 0; y < SIZE; y++) {
    for (let x = 0; x < SIZE; x++) {
      const at = (y * SIZE + x) * 4;
      if (rgba[at + 3] >= 128) continue;
      let touches = false;
      for (let dy = -1; dy <= 1 && !touches; dy++) {
        for (let dx = -1; dx <= 1; dx++) {
          if ((dx !== 0 || dy !== 0) && opaque(x + dx, y + dy)) {
            touches = true;
            break;
          }
        }
      }
      if (touches) {
        out[at] = 0;
        out[at + 1] = 0;
        out[at + 2] = 0;
        out[at + 3] = 255;
      }
    }
  }
  return out;
}

function buildFigure(name: string, rgba: Uint8Array): Figure {
  const palette: Rgba[] = [{ r: 0, g: 0, b: 0, a: 255 }];
  const paletteByColor = new Map<number, number>([ [0, 0] ]);

  const front = Bitmap.create(SIZE, SIZE);
  for (let y = 0; y < SIZE; y++) {
    for (let x = 0; x < SIZE; x++) {
      const at = (y * SIZE + x) * 4;
      if (rgba[at + 3] < 128) continue;
      const key = (rgba[at] << 16) | (rgba[at + 1] << 8) | rgba[at + 2];
      let index = paletteByColor.get(key);
      if (index === undefined) {
        index = palette.length;
        palette.push({ r: rgba[at], g: rgba[at + 1], b: rgba[at + 2], a: 255 });
        paletteByColor.set(key, index);
      }
      front.data[y * SIZE + x] = index;
    }
  }

  const back = Bitmap.create(SIZE, SIZE);
  for (let y = 0; y < SIZE; y++) {
    for (let x = 0; x < SIZE; x++) {
      back.data[y * SIZE + x] = front.data[y * SIZE + (SIZE - 1 - x)];
    }
  }

  // One voxel deep: the four side drawings are one-pixel-wide black lines.
  const left = Bitmap.create(1, SIZE);
  const right = Bitmap.create(1, SIZE);
  left.data.fill(0);
  right.data.fill(0);
  const top = Bitmap.create(SIZE, 1);
  const bottom = Bitmap.create(SIZE, 1);
  top.data.fill(0);
  bottom.data.fill(0);

  const sides: Sides = { front, back, left, right, top, bottom };
  const part: Part = {
    name,
    sides,
    sections: [],
    root: Vector3D.create(),
    pivot: Vector3D.create(SIZE / 2, SIZE / 2, 0.5),
    turn: Vector3D.create(),
    scale: 1,
    parent: null,
  };
  return { parts: [part], palette };
}

export interface GenerateOptions {
  repoRoot: string;
  heightMm?: number;
}

async function generateSet(
  options: GenerateOptions,
  icons: readonly string[],
  folder: string,
): Promise<string[]> {
  const iconDir = join(options.repoRoot, `apps/animal-hospital/project/assets/icons/${folder}`);
  const outDir = join(options.repoRoot, `apps/animal-hospital/project/assets/models/${folder}`);
  mkdirSync(outDir, { recursive: true });
  const written: string[] = [];

  for (const name of icons) {
    const source = readRgba(join(iconDir, `${name}.png`));
    const figure = buildFigure(name, outline(source));
    const solid = printFigure(figure, { height: options.heightMm ?? 48 });
    const blob = await encodeThreeMf(solid, figure.palette, { title: name.replaceAll("_", " ") });
    const bytes = Buffer.from(await blob.arrayBuffer());
    const target = join(outDir, `${name}.3mf`);
    writeFileSync(target, bytes);
    written.push(target);
  }
  return written;
}

export async function generateMedicineModels(options: GenerateOptions): Promise<string[]> {
  return generateSet(options, MEDICINE_ICONS, "medicines");
}

export async function generatePerkModels(options: GenerateOptions): Promise<string[]> {
  return generateSet(options, PERK_ICONS, "perks");
}

export async function generateSurgeryModels(options: GenerateOptions): Promise<string[]> {
  return generateSet(options, SURGERY_ICONS, "surgery");
}

export async function generateAnomalyModels(options: GenerateOptions): Promise<string[]> {
  return generateSet(options, ANOMALY_ICONS, "anomalies");
}
