// Bundled by tools/generate_anomaly_mouth.mjs. Builds the shared anomaly mouth
// overlay used by patient models: a dark maw, raised lips, and two rows of sharp teeth.
import { writeFileSync } from "node:fs";
import { join } from "node:path";
import { writeProject } from "@sdf-modeller/project";
import { axisAngle, placedPart } from "@sdf-modeller/part";

type Rgb = { r: number; g: number; b: number };
const COLORS = {
  cavity: { r: 18, g: 3, b: 7 } as Rgb,
  lip: { r: 112, g: 22, b: 34 } as Rgb,
  gum: { r: 160, g: 36, b: 48 } as Rgb,
  tooth: { r: 236, g: 228, b: 202 } as Rgb,
};

export async function generateAnomalyMouth(options: { repoRoot: string }): Promise<string> {
  const parts: any[] = [];
  const palette: Array<{ r: number; g: number; b: number; a: number }> = [];
  const seen = new Set<number>();
  let serial = 0;
  const addColor = (c: Rgb) => {
    const key = (c.r << 16) | (c.g << 8) | c.b;
    if (!seen.has(key)) {
      seen.add(key);
      palette.push({ ...c, a: 255 });
    }
    return c;
  };
  const part = (shape: any, origin: any, color: Rgb, orientation?: any) => {
    parts.push(
      placedPart(`maw-${++serial}`, shape, origin, {
        combine: "Add",
        colour: addColor(color),
        orientation,
      }),
    );
  };

  part({ type: "Box", len: { x: 0.16, y: 0.095, z: 0.035 } }, { x: 0, y: 0, z: 0 }, COLORS.cavity);
  part({ type: "Box", len: { x: 0.18, y: 0.026, z: 0.05 } }, { x: 0, y: 0.086, z: 0.012 }, COLORS.lip);
  part({ type: "Box", len: { x: 0.18, y: 0.026, z: 0.05 } }, { x: 0, y: -0.086, z: 0.012 }, COLORS.lip);
  part({ type: "Box", len: { x: 0.034, y: 0.08, z: 0.045 } }, { x: 0.16, y: 0, z: 0.01 }, COLORS.lip);
  part({ type: "Box", len: { x: 0.034, y: 0.08, z: 0.045 } }, { x: -0.16, y: 0, z: 0.01 }, COLORS.lip);
  part({ type: "Box", len: { x: 0.15, y: 0.018, z: 0.045 } }, { x: 0, y: 0.068, z: 0.022 }, COLORS.gum);
  part({ type: "Box", len: { x: 0.15, y: 0.018, z: 0.045 } }, { x: 0, y: -0.068, z: 0.022 }, COLORS.gum);

  const upperX = [-0.10, 0, 0.10];
  const upperLen = [0.072, 0.098, 0.072];
  for (let i = 0; i < upperX.length; i++) {
    const len = upperLen[i];
    part(
      { type: "Cone", len, radius: 0.026 },
      { x: upperX[i], y: 0.068 - len / 2, z: 0.058 },
      COLORS.tooth,
      axisAngle(1, 0, 0, Math.PI),
    );
  }
  const lowerX = [-0.055, 0.055];
  const lowerLen = [0.062, 0.062];
  for (let i = 0; i < lowerX.length; i++) {
    const len = lowerLen[i];
    part(
      { type: "Cone", len, radius: 0.024 },
      { x: lowerX[i], y: -0.068 + len / 2, z: 0.058 },
      COLORS.tooth,
    );
  }

  const blob = await writeProject(parts, palette, {
    mode: "marching-cubes",
    resolution: 0.0625,
  });
  const target = join(
    options.repoRoot,
    "apps/animal-hospital/project/assets/models/anomaly-mouth.sdfmod",
  );
  writeFileSync(target, Buffer.from(await blob.arrayBuffer()));
  return target;
}
