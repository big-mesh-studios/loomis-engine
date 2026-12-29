// Bundled by tools/generate_vending_machine.mjs. Builds a vending machine as an
// sdf-modeller project made from boxes and rounded boxes. Subtractions carve the
// product window and dispensing bin; shelves and a back panel sit inside the window.
import { writeFileSync } from "node:fs";
import { join } from "node:path";
import { writeProject } from "@sdf-modeller/project";
import { placedPart } from "@sdf-modeller/part";

type Rgb = { r: number; g: number; b: number };

const COLORS = {
  body: { r: 38, g: 104, b: 112 } as Rgb,
  bodyDark: { r: 24, g: 70, b: 80 } as Rgb,
  interior: { r: 20, g: 27, b: 36 } as Rgb,
  shelf: { r: 194, g: 204, b: 208 } as Rgb,
  sign: { r: 246, g: 241, b: 219 } as Rgb,
  black: { r: 17, g: 20, b: 25 } as Rgb,
  metal: { r: 128, g: 139, b: 146 } as Rgb,
  green: { r: 58, g: 184, b: 112 } as Rgb,
  yellow: { r: 242, g: 188, b: 56 } as Rgb,
  red: { r: 204, g: 67, b: 67 } as Rgb,
};

export interface VendingMachineOptions {
  repoRoot: string;
}

export async function generateVendingMachine(options: VendingMachineOptions): Promise<string> {
  const parts: any[] = [];
  const palette: Array<{ r: number; g: number; b: number; a: number }> = [];
  const paletteKeys = new Set<number>();
  let serial = 0;

  const addColor = (color: Rgb) => {
    const key = (color.r << 16) | (color.g << 8) | color.b;
    if (!paletteKeys.has(key)) {
      paletteKeys.add(key);
      palette.push({ ...color, a: 255 });
    }
    return color;
  };

  const part = (
    shape: any,
    origin: { x: number; y: number; z: number },
    color: Rgb,
    combine: "Add" | "Subtract" = "Add",
  ) => {
    parts.push(
      placedPart(`vending-${++serial}`, shape, origin, {
        combine,
        colour: addColor(color),
      }),
    );
  };

  const box = (
    half: { x: number; y: number; z: number },
    origin: { x: number; y: number; z: number },
    color: Rgb,
    combine: "Add" | "Subtract" = "Add",
  ) => part({ type: "Box", len: half }, origin, color, combine);

  const roundBox = (
    half: { x: number; y: number; z: number },
    radius: number,
    origin: { x: number; y: number; z: number },
    color: Rgb,
    combine: "Add" | "Subtract" = "Add",
  ) => part({ type: "RoundBox", len: half, radius }, origin, color, combine);

  // Cabinet: 0.90 m wide, 1.80 m tall, 0.62 m deep, standing on the floor.
  roundBox({ x: 0.45, y: 0.90, z: 0.31 }, 0.035, { x: 0, y: 0.90, z: 0 }, COLORS.body);

  // Product window recess: cuts through the front (-z removed from the cabinet).
  box({ x: 0.35, y: 0.43, z: 0.16 }, { x: 0, y: 1.12, z: 0.25 }, COLORS.interior, "Subtract");
  // Dark interior back panel and three shelf boards inside the recess.
  box({ x: 0.345, y: 0.425, z: 0.006 }, { x: 0, y: 1.12, z: 0.084 }, COLORS.interior);
  for (const y of [0.80, 1.13, 1.46]) {
    roundBox({ x: 0.345, y: 0.012, z: 0.105 }, 0.008, { x: 0, y, z: 0.195 }, COLORS.shelf);
  }

  // Header sign panel above the product window.
  roundBox({ x: 0.34, y: 0.065, z: 0.018 }, 0.02, { x: 0, y: 1.675, z: 0.31 }, COLORS.sign);

  // Right-hand control strip: coin panel and three coloured selection buttons.
  roundBox({ x: 0.038, y: 0.105, z: 0.014 }, 0.012, { x: 0.393, y: 1.35, z: 0.314 }, COLORS.black);
  box({ x: 0.012, y: 0.045, z: 0.01 }, { x: 0.393, y: 1.375, z: 0.333 }, COLORS.metal);
  const buttons = [COLORS.green, COLORS.yellow, COLORS.red];
  for (let i = 0; i < buttons.length; i++) {
    roundBox({ x: 0.026, y: 0.022, z: 0.014 }, 0.01, { x: 0.393, y: 1.16 - i * 0.07, z: 0.32 }, buttons[i]);
  }

  // Dispensing bin carved into the lower front, with a recessed dark flap.
  box({ x: 0.25, y: 0.095, z: 0.10 }, { x: 0, y: 0.39, z: 0.27 }, COLORS.interior, "Subtract");
  roundBox({ x: 0.225, y: 0.07, z: 0.014 }, 0.014, { x: 0, y: 0.385, z: 0.265 }, COLORS.black);
  box({ x: 0.30, y: 0.028, z: 0.008 }, { x: 0, y: 0.285, z: 0.305 }, COLORS.metal);

  // Kick plate at the base.
  box({ x: 0.41, y: 0.045, z: 0.012 }, { x: 0, y: 0.055, z: 0.312 }, COLORS.bodyDark);

  const blob = await writeProject(parts, palette, {
    mode: "marching-cubes",
    resolution: 0.0625,
  });
  const target = join(
    options.repoRoot,
    "apps/animal-hospital/project/assets/models/vending-machine.sdfmod",
  );
  writeFileSync(target, Buffer.from(await blob.arrayBuffer()));
  return target;
}
