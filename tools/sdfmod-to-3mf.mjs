#!/usr/bin/env node
/**
 * Convert an sdf-modeller `.sdfmod` project into a game-ready Loomis `.3mf`.
 *
 * The geometry comes from the same TypeScript mesher the sdf-modeller app uses, at the
 * high-resolution print budget. Objects made from boxes or other piecewise-planar SDFs
 * come out of marching cubes heavily subdivided, so the mesh is then simplified by removing
 * vertices whose incident triangles are coplanar (or meet along a straight colour/feature
 * edge) and retriangulating the resulting planar polygons. That pass is exact: it removes
 * primitive subdivisions without moving or approximating the surface.
 *
 * Coordinates are written in the convention Loomis' `src/assets/three_mf.zig` expects:
 * SDF `(x, y, z)` -> 3MF `(x, -z, y) * 1000` millimetres. Colours are per face (`p1`), and
 * the palette/container layout matches the checked-in Animal Hospital `.3mf` meshes.
 *
 * Usage:
 *   node tools/sdfmod-to-3mf.mjs <input.sdfmod> [output.3mf] [options]
 *
 * Options:
 *   -o, --output <file>       Output 3MF path (default: input path with .3mf extension)
 *       --voxel <size>        Print voxel size passed to the SDF mesher (default: 0.03125)
 *       --title <text>        3MF Title metadata (default: output basename)
 *       --application <text>  3MF Application metadata (default: sdf-modeller)
 *       --bms-root <dir>      big-mesh-studios checkout (default: $BMS_ROOT or ~/GitHub/big-mesh-studios)
 *       --no-decimate         Skip the coplanar decimation pass (debugging/reference)
 *   -h, --help                Show this help
 */

import { spawnSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { access, mkdir, readFile, writeFile } from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { deflateRawSync } from 'node:zlib';
import { register } from 'node:module';

const scriptPath = fileURLToPath(import.meta.url);

// The sdf-modeller TypeScript sources use parameter properties, so Node needs the transform
// loader rather than strip-only type support. Re-exec once with the flag enabled.
if (!process.execArgv.includes('--experimental-transform-types')) {
  const child = spawnSync(
    process.execPath,
    [
      '--experimental-transform-types',
      '--disable-warning=ExperimentalWarning',
      scriptPath,
      ...process.argv.slice(2),
    ],
    { stdio: 'inherit' },
  );
  if (child.error) throw child.error;
  process.exit(child.status ?? 1);
}

const USAGE = `Usage: node tools/sdfmod-to-3mf.mjs <input.sdfmod> [output.3mf] [options]

Options:
  -o, --output <file>       Output 3MF path (default: input path with .3mf extension)
      --voxel <size>        Print voxel size passed to the SDF mesher (default: 0.03125)
      --title <text>        3MF Title metadata (default: output basename)
      --application <text>  3MF Application metadata (default: sdf-modeller)
      --bms-root <dir>      big-mesh-studios checkout (default: $BMS_ROOT or ~/GitHub/big-mesh-studios)
      --no-decimate         Skip the coplanar decimation pass
  -h, --help                Show this help
`;

function parseArgs(argv) {
  const options = {
    input: undefined,
    output: undefined,
    voxel: 0.03125,
    title: undefined,
    application: 'sdf-modeller',
    bmsRoot: process.env.BMS_ROOT || path.join(os.homedir(), 'GitHub', 'big-mesh-studios'),
    decimate: true,
  };
  const positional = [];
  for (let i = 0; i < argv.length; i++) {
    const arg = argv[i];
    const value = () => {
      const next = argv[++i];
      if (next === undefined) throw new Error(`${arg} needs a value`);
      return next;
    };
    if (arg === '-h' || arg === '--help') {
      process.stdout.write(USAGE);
      process.exit(0);
    } else if (arg === '-o' || arg === '--output') {
      options.output = value();
    } else if (arg === '--voxel') {
      options.voxel = Number(value());
      if (!Number.isFinite(options.voxel) || options.voxel <= 0) {
        throw new Error('--voxel must be a positive number');
      }
    } else if (arg === '--title') {
      options.title = value();
    } else if (arg === '--application') {
      options.application = value();
    } else if (arg === '--bms-root') {
      options.bmsRoot = value();
    } else if (arg === '--no-decimate') {
      options.decimate = false;
    } else if (arg.startsWith('-')) {
      throw new Error(`unknown option: ${arg}`);
    } else {
      positional.push(arg);
    }
  }
  if (positional.length === 0) throw new Error('missing input .sdfmod');
  if (positional.length > 2) throw new Error('too many positional arguments');
  options.input = path.resolve(positional[0]);
  options.output = path.resolve(
    positional[1] ?? options.output ?? options.input.replace(/\.sdfmod$/i, '') + '.3mf',
  );
  options.title ??= path.basename(options.output, path.extname(options.output));
  options.bmsRoot = path.resolve(options.bmsRoot);
  return options;
}

// The sdf-modeller sources use extensionless relative imports; map those to `.ts` or
// `/index.ts` when Node resolves them.
const resolveHook = `
export async function resolve(specifier, context, nextResolve) {
  if (
    (specifier.startsWith('./') || specifier.startsWith('../')) &&
    !/\\.[cm]?[jt]sx?$/.test(specifier)
  ) {
    for (const suffix of ['.ts', '/index.ts']) {
      try {
        return await nextResolve(specifier + suffix, context);
      } catch {}
    }
  }
  return nextResolve(specifier, context);
}`;
register('data:text/javascript,' + encodeURIComponent(resolveHook));

// ---------------------------------------------------------------------------
// Safety limits used by the planar simplifier.
// ---------------------------------------------------------------------------

function computeMeshTolerances(positions, vertexCount) {
  let minX = Infinity, minY = Infinity, minZ = Infinity;
  let maxX = -Infinity, maxY = -Infinity, maxZ = -Infinity;
  for (let i = 0; i < vertexCount; i++) {
    const x = positions[i * 3], y = positions[i * 3 + 1], z = positions[i * 3 + 2];
    if (x < minX) minX = x;
    if (x > maxX) maxX = x;
    if (y < minY) minY = y;
    if (y > maxY) maxY = y;
    if (z < minZ) minZ = z;
    if (z > maxZ) maxZ = z;
  }
  const extent = Math.hypot(maxX - minX, maxY - minY, maxZ - minZ);
  return {
    extent,
    weldTol: Math.max(1e-7, extent * 1e-6),
    planeTol: Math.max(1e-6, extent * 1e-6),
    normalTol: 1 - 1e-7,
    areaEps: Math.max(1e-12, extent * extent * 1e-12),
  };
}

/**
 * Weld duplicate positions (marching cubes can repeat a vertex on chunk seams) using a small
 * spatial hash, so the result is an index-manifold independent of chunk boundaries.
 */
function weldMesh(raw, rawColors, tolerances) {
  const { weldTol } = tolerances;
  const cell = weldTol * 2;
  const buckets = new Map();
  const remap = new Uint32Array(raw.vertexCount);
  const positions = [];
  const cellKey = (ix, iy, iz) => `${ix},${iy},${iz}`;

  for (let i = 0; i < raw.vertexCount; i++) {
    const x = raw.positions[i * 3];
    const y = raw.positions[i * 3 + 1];
    const z = raw.positions[i * 3 + 2];
    const ix = Math.floor(x / cell);
    const iy = Math.floor(y / cell);
    const iz = Math.floor(z / cell);
    let found = -1;
    for (let dx = -1; dx <= 1 && found < 0; dx++) {
      for (let dy = -1; dy <= 1 && found < 0; dy++) {
        for (let dz = -1; dz <= 1 && found < 0; dz++) {
          const bucket = buckets.get(cellKey(ix + dx, iy + dy, iz + dz));
          if (bucket === undefined) continue;
          for (const candidate of bucket) {
            const cx = positions[candidate * 3];
            const cy = positions[candidate * 3 + 1];
            const cz = positions[candidate * 3 + 2];
            const d2 = (x - cx) ** 2 + (y - cy) ** 2 + (z - cz) ** 2;
            if (d2 <= weldTol * weldTol) {
              found = candidate;
              break;
            }
          }
        }
      }
    }
    if (found < 0) {
      found = positions.length / 3;
      positions.push(x, y, z);
      const key = cellKey(ix, iy, iz);
      const bucket = buckets.get(key);
      if (bucket) bucket.push(found);
      else buckets.set(key, [found]);
    }
    remap[i] = found;
  }

  const indices = [];
  const colors = [];
  let dropped = 0;
  for (let t = 0; t < raw.triangleCount; t++) {
    const a = remap[raw.indices[t * 3]];
    const b = remap[raw.indices[t * 3 + 1]];
    const c = remap[raw.indices[t * 3 + 2]];
    if (a === b || b === c || c === a) {
      dropped++;
      continue;
    }
    indices.push(a, b, c);
    colors.push(rawColors[t]);
  }
  return {
    positions: new Float64Array(positions),
    vertexCount: positions.length / 3,
    indices: new Uint32Array(indices),
    colors: new Uint32Array(colors),
    dropped,
  };
}

/**
 * Remove a vertex whose incident triangle fan can be retriangulated without changing the
 * surface:
 * - all incident triangles lie on one plane and have one colour; or
 * - they form two planar/colour regions meeting along a straight feature line through the
 *   vertex, so replacing the two collinear boundary edges with one edge preserves the line.
 *
 * All replacement geometry is validated for planar orientation and 2-manifold edge counts
 * before any mutation, so rejected vertices leave the mesh untouched.
 */
function coplanarDecimate(welded, tolerances) {
  const { planeTol, normalTol, areaEps } = tolerances;
  const P = welded.positions;
  const V = welded.vertexCount;
  const initialTris = welded.indices.length / 3;

  let capacity = Math.max(1024, initialTris + 1024);
  let triV = new Uint32Array(capacity * 3);
  let triColor = new Uint32Array(capacity);
  let triNx = new Float64Array(capacity);
  let triNy = new Float64Array(capacity);
  let triNz = new Float64Array(capacity);
  let triD = new Float64Array(capacity);
  let triAlive = new Uint8Array(capacity);
  let triCount = 0;
  const vertexTris = Array.from({ length: V }, () => []);

  const grow = (needed) => {
    let next = capacity;
    while (next < needed) next *= 2;
    const nv = new Uint32Array(next * 3); nv.set(triV); triV = nv;
    const nc = new Uint32Array(next); nc.set(triColor); triColor = nc;
    const nx = new Float64Array(next); nx.set(triNx); triNx = nx;
    const ny = new Float64Array(next); ny.set(triNy); triNy = ny;
    const nz = new Float64Array(next); nz.set(triNz); triNz = nz;
    const nd = new Float64Array(next); nd.set(triD); triD = nd;
    const na = new Uint8Array(next); na.set(triAlive); triAlive = na;
    capacity = next;
  };

  const addTriangle = (a, b, c, color) => {
    const ax = P[a * 3], ay = P[a * 3 + 1], az = P[a * 3 + 2];
    const bx = P[b * 3], by = P[b * 3 + 1], bz = P[b * 3 + 2];
    const cx = P[c * 3], cy = P[c * 3 + 1], cz = P[c * 3 + 2];
    const ux = bx - ax, uy = by - ay, uz = bz - az;
    const vx = cx - ax, vy = cy - ay, vz = cz - az;
    let nx = uy * vz - uz * vy;
    let ny = uz * vx - ux * vz;
    let nz = ux * vy - uy * vx;
    const len = Math.hypot(nx, ny, nz);
    if (!(len > 1e-14)) return -1;
    nx /= len; ny /= len; nz /= len;
    if (triCount >= capacity) grow(triCount + 1);
    const id = triCount++;
    triV[id * 3] = a; triV[id * 3 + 1] = b; triV[id * 3 + 2] = c;
    triColor[id] = color;
    triNx[id] = nx; triNy[id] = ny; triNz[id] = nz;
    triD[id] = nx * ax + ny * ay + nz * az;
    triAlive[id] = 1;
    vertexTris[a].push(id);
    vertexTris[b].push(id);
    vertexTris[c].push(id);
    return id;
  };

  for (let t = 0; t < initialTris; t++) {
    if (addTriangle(
      welded.indices[t * 3],
      welded.indices[t * 3 + 1],
      welded.indices[t * 3 + 2],
      welded.colors[t],
    ) < 0) {
      throw new Error(`weld produced a degenerate triangle at ${t}`);
    }
  }

  // Undirected edge incidence. A closed manifold starts at 2 everywhere; every edit must
  // restore that invariant.
  const edgeKey = (a, b) => (a < b ? a * V + b : b * V + a);
  const edges = new Map();
  const bumpEdge = (a, b, delta) => {
    const key = edgeKey(a, b);
    const next = (edges.get(key) ?? 0) + delta;
    if (next === 0) edges.delete(key);
    else edges.set(key, next);
  };
  for (let id = 0; id < triCount; id++) {
    const a = triV[id * 3], b = triV[id * 3 + 1], c = triV[id * 3 + 2];
    bumpEdge(a, b, 1);
    bumpEdge(b, c, 1);
    bumpEdge(c, a, 1);
  }
  let nonManifold = 0;
  for (const count of edges.values()) if (count !== 2) nonManifold++;
  if (nonManifold > 0) {
    throw new Error(
      `cannot coplanar-decimate a mesh with ${nonManifold} non-manifold or boundary edges ` +
      `(try --no-decimate for a raw conversion)`,
    );
  }

  const samePlane = (t1, t2) => {
    if (triColor[t1] !== triColor[t2]) return false;
    const dot =
      triNx[t1] * triNx[t2] + triNy[t1] * triNy[t2] + triNz[t1] * triNz[t2];
    if (dot < normalTol) return false;
    return Math.abs(triD[t1] - triD[t2]) <= planeTol;
  };

  const activeIncident = (v) => {
    const list = vertexTris[v];
    let write = 0;
    for (let i = 0; i < list.length; i++) {
      const id = list[i];
      if (triAlive[id]) list[write++] = id;
    }
    list.length = write;
    return list;
  };

  // Clip a simple planar polygon given in surface-winding order.
  const earClip = (poly, nx, ny, nz) => {
    const n = poly.length;
    if (n < 3) return null;
    const ax = Math.abs(nx), ay = Math.abs(ny), az = Math.abs(nz);
    let u, v;
    if (ax >= ay && ax >= az) { u = 1; v = 2; }
    else if (ay >= ax && ay >= az) { u = 0; v = 2; }
    else { u = 0; v = 1; }
    const xs = new Float64Array(n);
    const ys = new Float64Array(n);
    for (let i = 0; i < n; i++) {
      const id = poly[i];
      xs[i] = P[id * 3 + u];
      ys[i] = P[id * 3 + v];
    }
    let area2 = 0;
    for (let i = 0; i < n; i++) {
      const j = (i + 1) % n;
      area2 += xs[i] * ys[j] - xs[j] * ys[i];
    }
    if (Math.abs(area2) <= areaEps) return null;
    const sign = area2 > 0 ? 1 : -1;
    const remaining = Array.from({ length: n }, (_, i) => i);
    const out = [];
    const cross2 = (x0, y0, x1, y1, x2, y2) =>
      (x1 - x0) * (y2 - y0) - (y1 - y0) * (x2 - x0);

    let guard = 0;
    while (remaining.length > 3) {
      if (++guard > n * n * 4 + 100) return null;
      const count = remaining.length;
      let ear = -1;
      for (let k = 0; k < count; k++) {
        const ia = remaining[(k + count - 1) % count];
        const ib = remaining[k];
        const ic = remaining[(k + 1) % count];
        const x0 = xs[ia], y0 = ys[ia];
        const x1 = xs[ib], y1 = ys[ib];
        const x2 = xs[ic], y2 = ys[ic];
        if (cross2(x0, y0, x1, y1, x2, y2) * sign <= areaEps) continue;
        let blocked = false;
        for (let q = 0; q < count; q++) {
          if (q === k || q === (k + count - 1) % count || q === (k + 1) % count) continue;
          const jq = remaining[q];
          const px = xs[jq], py = ys[jq];
          if (cross2(x0, y0, x1, y1, px, py) * sign < -areaEps) continue;
          if (cross2(x1, y1, x2, y2, px, py) * sign < -areaEps) continue;
          if (cross2(x2, y2, x0, y0, px, py) * sign < -areaEps) continue;
          blocked = true;
          break;
        }
        if (!blocked) { ear = k; break; }
      }
      if (ear < 0) return null;
      const ia = remaining[(ear + count - 1) % count];
      const ib = remaining[ear];
      const ic = remaining[(ear + 1) % count];
      out.push(poly[ia], poly[ib], poly[ic]);
      remaining.splice(ear, 1);
    }
    const ia = remaining[0], ib = remaining[1], ic = remaining[2];
    if (cross2(xs[ia], ys[ia], xs[ib], ys[ib], xs[ic], ys[ic]) * sign <= areaEps) {
      return null;
    }
    out.push(poly[ia], poly[ib], poly[ic]);
    return out;
  };

  const tryRemove = (v) => {
    const incident = activeIncident(v);
    const k = incident.length;
    if (k < 3) return null;

    // Build the oriented link around v: each triangle contributes an edge p -> q in the
    // opposite face chain. A manifold vertex has one closed cycle.
    const outgoing = new Map();
    for (let i = 0; i < k; i++) {
      const id = incident[i];
      const a = triV[id * 3], b = triV[id * 3 + 1], c = triV[id * 3 + 2];
      let p, q;
      if (a === v) { p = b; q = c; }
      else if (b === v) { p = c; q = a; }
      else if (c === v) { p = a; q = b; }
      else return null;
      if (p === q || p === v || q === v || outgoing.has(p)) return null;
      outgoing.set(p, id);
    }

    const start = outgoing.keys().next().value;
    const neighbors = [];
    const triOrder = [];
    const seen = new Set();
    let cursor = start;
    for (let i = 0; i < k; i++) {
      if (seen.has(cursor)) return null;
      const id = outgoing.get(cursor);
      if (id === undefined) return null;
      const a = triV[id * 3], b = triV[id * 3 + 1], c = triV[id * 3 + 2];
      let p, q;
      if (a === v) { p = b; q = c; }
      else if (b === v) { p = c; q = a; }
      else { p = a; q = b; }
      if (p !== cursor) return null;
      seen.add(cursor);
      neighbors.push(cursor);
      triOrder.push(id);
      cursor = q;
    }
    if (cursor !== start || seen.size !== k) return null;

    // Partition the fan into runs of matching plane + colour. One run is an interior planar
    // vertex. Two runs are a straight crease/colour edge; both regions must collapse onto
    // the same replacement edge.
    const sameNext = new Uint8Array(k);
    let boundaries = 0;
    for (let i = 0; i < k; i++) {
      const same = samePlane(triOrder[i], triOrder[(i + 1) % k]);
      sameNext[i] = same ? 1 : 0;
      if (!same) boundaries++;
    }

    let groups;
    if (boundaries === 0) {
      groups = [{ start: 0, length: k, whole: true }];
    } else {
      if (boundaries !== 2) return null;
      let startIndex = -1;
      for (let i = 0; i < k; i++) {
        if (!sameNext[(i + k - 1) % k]) { startIndex = i; break; }
      }
      if (startIndex < 0) return null;
      groups = [];
      let offset = 0;
      while (offset < k) {
        const startAt = (startIndex + offset) % k;
        let length = 1;
        while (offset + length < k && sameNext[(startAt + length - 1) % k]) length++;
        groups.push({ start: startAt, length, whole: false });
        offset += length;
      }
      if (groups.length !== 2) return null;
    }

    const vx = P[v * 3], vy = P[v * 3 + 1], vz = P[v * 3 + 2];
    const linkEdges = new Set();
    for (let i = 0; i < k; i++) {
      linkEdges.add(edgeKey(neighbors[i], neighbors[(i + 1) % k]));
    }

    const replacements = [];
    for (const group of groups) {
      if (group.whole ? group.length < 3 : group.length < 2) return null;
      const firstTri = triOrder[group.start];
      const nx = triNx[firstTri], ny = triNy[firstTri], nz = triNz[firstTri];
      const d = triD[firstTri];
      const color = triColor[firstTri];
      const polygon = [];

      if (group.whole) {
        for (let i = 0; i < k; i++) polygon.push(neighbors[i]);
      } else {
        for (let i = 0; i <= group.length; i++) {
          polygon.push(neighbors[(group.start + i) % k]);
        }
        const p0 = polygon[0];
        const p1 = polygon[polygon.length - 1];
        const ax = P[p0 * 3] - vx, ay = P[p0 * 3 + 1] - vy, az = P[p0 * 3 + 2] - vz;
        const bx = P[p1 * 3] - vx, by = P[p1 * 3 + 1] - vy, bz = P[p1 * 3 + 2] - vz;
        // v must be between the two far endpoints on a straight line.
        if (!(ax * bx + ay * by + az * bz < 0)) return null;
        const sx = ax + bx, sy = ay + by, sz = az + bz;
        const span = Math.hypot(sx, sy, sz);
        if (!(span > 0)) return null;
        const cx = ay * bz - az * by;
        const cy = az * bx - ax * bz;
        const cz = ax * by - ay * bx;
        if (Math.hypot(cx, cy, cz) / span > planeTol) return null;
      }

      // Every vertex of the replacement polygon must lie in the group's plane.
      for (const p of polygon) {
        const distance = Math.abs(
          nx * P[p * 3] + ny * P[p * 3 + 1] + nz * P[p * 3 + 2] - d,
        );
        if (distance > planeTol) return null;
      }

      const clipped = earClip(polygon, nx, ny, nz);
      if (clipped === null) return null;
      for (let i = 0; i < clipped.length; i += 3) {
        const a = clipped[i], b = clipped[i + 1], c = clipped[i + 2];
        const ax = P[a * 3], ay = P[a * 3 + 1], az = P[a * 3 + 2];
        const ux = P[b * 3] - ax, uy = P[b * 3 + 1] - ay, uz = P[b * 3 + 2] - az;
        const wx = P[c * 3] - ax, wy = P[c * 3 + 1] - ay, wz = P[c * 3 + 2] - az;
        const tnx = uy * wz - uz * wy;
        const tny = uz * wx - ux * wz;
        const tnz = ux * wy - uy * wx;
        const length = Math.hypot(tnx, tny, tnz);
        if (!(length > 1e-14)) return null;
        if ((tnx * nx + tny * ny + tnz * nz) / length < 0.999) return null;
        replacements.push(a, b, c, color);
      }
    }

    // Check topology before mutating:
    // - existing link edges must keep exactly their outside neighbour plus one new face;
    // - every other new edge must be internal to this replacement (two new faces) and not
    //   already exist anywhere in the mesh.
    const replacementEdges = new Map();
    for (let i = 0; i < replacements.length; i += 4) {
      const a = replacements[i], b = replacements[i + 1], c = replacements[i + 2];
      for (const [u, w] of [[a, b], [b, c], [c, a]]) {
        const key = edgeKey(u, w);
        replacementEdges.set(key, (replacementEdges.get(key) ?? 0) + 1);
      }
    }
    for (const [key, count] of replacementEdges) {
      const current = edges.get(key) ?? 0;
      if (linkEdges.has(key)) {
        if (count !== 1 || current !== 2) return null;
      } else if (count !== 2 || current !== 0) {
        return null;
      }
    }
    for (const key of linkEdges) {
      if ((replacementEdges.get(key) ?? 0) !== 1) return null;
    }

    // Commit the edit.
    for (const id of triOrder) {
      triAlive[id] = 0;
      const a = triV[id * 3], b = triV[id * 3 + 1], c = triV[id * 3 + 2];
      bumpEdge(a, b, -1);
      bumpEdge(b, c, -1);
      bumpEdge(c, a, -1);
    }
    vertexTris[v].length = 0;
    for (let i = 0; i < replacements.length; i += 4) {
      const a = replacements[i], b = replacements[i + 1], c = replacements[i + 2];
      const id = addTriangle(a, b, c, replacements[i + 3]);
      if (id < 0) throw new Error('planar replacement triangle is degenerate');
      bumpEdge(a, b, 1);
      bumpEdge(b, c, 1);
      bumpEdge(c, a, 1);
    }
    return neighbors;
  };

  // Process all vertices, re-enqueueing the neighbours of every changed star.
  const inQueue = new Uint8Array(V);
  let queue = new Int32Array(Math.max(V * 4, 1024));
  let head = 0;
  let tail = 0;
  for (let v = 0; v < V; v++) {
    queue[tail++] = v;
    inQueue[v] = 1;
  }
  const enqueue = (v) => {
    if (inQueue[v]) return;
    if (tail >= queue.length) {
      const next = new Int32Array(queue.length * 2);
      next.set(queue.subarray(head, tail));
      tail -= head;
      head = 0;
      queue = next;
    }
    inQueue[v] = 1;
    queue[tail++] = v;
  };

  let removed = 0;
  let attempts = 0;
  while (head < tail) {
    const v = queue[head++];
    inQueue[v] = 0;
    attempts++;
    const neighbors = tryRemove(v);
    if (neighbors !== null) {
      removed++;
      for (const n of neighbors) enqueue(n);
    }
    if (head > 65536 && head > queue.length / 2) {
      queue.copyWithin(0, head, tail);
      tail -= head;
      head = 0;
    }
  }

  let aliveCount = 0;
  for (let id = 0; id < triCount; id++) if (triAlive[id]) aliveCount++;

  // Compact to the vertices still referenced by live triangles.
  const remap = new Int32Array(V).fill(-1);
  const positions = [];
  const indices = new Uint32Array(aliveCount * 3);
  const colors = new Uint32Array(aliveCount);
  let out = 0;
  for (let id = 0; id < triCount; id++) {
    if (!triAlive[id]) continue;
    for (let k = 0; k < 3; k++) {
      const a = triV[id * 3 + k];
      if (remap[a] < 0) {
        remap[a] = positions.length / 3;
        positions.push(P[a * 3], P[a * 3 + 1], P[a * 3 + 2]);
      }
      indices[out * 3 + k] = remap[a];
    }
    colors[out++] = triColor[id];
  }

  return {
    positions: new Float64Array(positions),
    vertexCount: positions.length / 3,
    indices,
    colors,
    stats: {
      initialVertices: V,
      initialTriangles: initialTris,
      removedVertices: removed,
      attempts,
      finalVertices: positions.length / 3,
      finalTriangles: aliveCount,
    },
  };
}

/** Pack a ChunkMesh's per-vertex RGB into one integer per triangle, requiring uniform colour. */
function extractTriangleColors(raw) {
  const colors = new Uint32Array(raw.triangleCount);
  for (let t = 0; t < raw.triangleCount; t++) {
    const a = raw.indices[t * 3];
    const b = raw.indices[t * 3 + 1];
    const c = raw.indices[t * 3 + 2];
    const pack = (i) =>
      (raw.colours[i * 4] << 16) | (raw.colours[i * 4 + 1] << 8) | raw.colours[i * 4 + 2];
    const ca = pack(a);
    if (ca !== pack(b) || ca !== pack(c)) {
      throw new Error(
        `triangle ${t} has per-corner colour variation; this converter writes per-face colours`,
      );
    }
    colors[t] = ca;
  }
  return colors;
}

function validateMesh(mesh, reportMesh, label) {
  const report = reportMesh({
    positions: new Float32Array(mesh.positions),
    normalOct: new Int16Array(mesh.vertexCount * 2),
    colours: new Uint8Array(mesh.vertexCount * 4),
    indices: mesh.indices,
    vertexCount: mesh.vertexCount,
    triangleCount: mesh.indices.length / 3,
  });
  if (
    !report.watertight ||
    report.boundaryEdges !== 0 ||
    report.nonManifoldEdges !== 0 ||
    report.inconsistentEdges !== 0 ||
    report.degenerateTriangles !== 0
  ) {
    throw new Error(`${label} mesh is invalid: ${JSON.stringify(report)}`);
  }
  return report;
}

/** 3MF XML escaping for metadata text. */
function escapeXml(text) {
  return text.replace(
    /[&<>"']/g,
    (ch) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&apos;' })[ch],
  );
}

/** Millimetres to four decimal places (matching the checked-in 3MF models), without `-0`. */
function formatMm(value) {
  let text = value.toFixed(4);
  if (text.includes('.')) text = text.replace(/0+$/, '').replace(/\.$/, '');
  return text === '-0' ? '0' : text;
}

function buildModelXml(mesh, title, application) {
  // Keep palette order deterministic and aligned with first face appearance.
  const paletteIndex = new Map();
  const palette = [];
  const facePalette = new Uint32Array(mesh.indices.length / 3);
  for (let t = 0; t < facePalette.length; t++) {
    const color = mesh.colors[t];
    let index = paletteIndex.get(color);
    if (index === undefined) {
      index = palette.length;
      paletteIndex.set(color, index);
      palette.push(color);
    }
    facePalette[t] = index;
  }

  const lines = [
    '<?xml version="1.0" encoding="UTF-8"?>',
    '<model unit="millimeter" xml:lang="en-US" xmlns="http://schemas.microsoft.com/3dmanufacturing/core/2015/02" xmlns:m="http://schemas.microsoft.com/3dmanufacturing/material/2015/02" xmlns:s="https://big-mesh-studios.io/ns/sdf-modeller">',
    `  <metadata name="Title">${escapeXml(title)}</metadata>`,
    `  <metadata name="Application">${escapeXml(application)}</metadata>`,
    '  <resources>',
    '    <m:colorgroup id="1">',
  ];
  for (const color of palette) {
    const hex = color.toString(16).padStart(6, '0').toUpperCase();
    lines.push(`      <m:color color="#${hex}FF" />`);
  }
  lines.push(
    '    </m:colorgroup>',
    '    <object id="2" type="model" pid="1" pindex="0">',
    '      <mesh>',
    '        <vertices>',
  );

  // Transform SDF (x, y, z) into print/slicer Z-up millimetres. Loomis' 3MF importer maps
  // (x, y, z) back to SDF (x, -z, y), so this round trip is exact.
  for (let i = 0; i < mesh.vertexCount; i++) {
    const x = mesh.positions[i * 3] * 1000;
    const y = -mesh.positions[i * 3 + 2] * 1000;
    const z = mesh.positions[i * 3 + 1] * 1000;
    lines.push(
      `          <vertex x="${formatMm(x)}" y="${formatMm(y)}" z="${formatMm(z)}" />`,
    );
  }
  lines.push('        </vertices>', '        <triangles>');
  for (let t = 0; t < facePalette.length; t++) {
    lines.push(
      `          <triangle v1="${mesh.indices[t * 3]}" v2="${mesh.indices[t * 3 + 1]}" v3="${mesh.indices[t * 3 + 2]}" p1="${facePalette[t]}" />`,
    );
  }
  lines.push(
    '        </triangles>',
    '      </mesh>',
    '    </object>',
    '  </resources>',
    '  <build>',
    '    <item objectid="2" />',
    '  </build>',
    '</model>',
    '',
  );
  return lines.join('\n');
}

const CRC32_TABLE = (() => {
  const table = new Uint32Array(256);
  for (let n = 0; n < 256; n++) {
    let c = n;
    for (let k = 0; k < 8; k++) c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1;
    table[n] = c >>> 0;
  }
  return table;
})();

function crc32(buffer) {
  let crc = 0xffffffff;
  for (let i = 0; i < buffer.length; i++) {
    crc = CRC32_TABLE[(crc ^ buffer[i]) & 0xff] ^ (crc >>> 8);
  }
  return (crc ^ 0xffffffff) >>> 0;
}

/** Minimal OPC/ZIP writer: deflated entries, no ZIP64 (3MF models here are small). */
function createZip(entries) {
  const localParts = [];
  const centralParts = [];
  let offset = 0;
  const DOS_TIME = 0;
  const DOS_DATE = 0x0021; // 1980-01-01

  for (const { name, data } of entries) {
    const nameBytes = Buffer.from(name, 'utf8');
    const raw = Buffer.isBuffer(data) ? data : Buffer.from(data);
    const compressed = deflateRawSync(raw, { level: 9 });
    const method = compressed.length < raw.length ? 8 : 0;
    const payload = method === 8 ? compressed : raw;
    const checksum = crc32(raw);

    const local = Buffer.alloc(30);
    local.writeUInt32LE(0x04034b50, 0);
    local.writeUInt16LE(20, 4);
    local.writeUInt16LE(0, 6);
    local.writeUInt16LE(method, 8);
    local.writeUInt16LE(DOS_TIME, 10);
    local.writeUInt16LE(DOS_DATE, 12);
    local.writeUInt32LE(checksum, 14);
    local.writeUInt32LE(payload.length, 18);
    local.writeUInt32LE(raw.length, 22);
    local.writeUInt16LE(nameBytes.length, 26);
    local.writeUInt16LE(0, 28);

    const central = Buffer.alloc(46);
    central.writeUInt32LE(0x02014b50, 0);
    central.writeUInt16LE(20, 4);
    central.writeUInt16LE(20, 6);
    central.writeUInt16LE(0, 8);
    central.writeUInt16LE(method, 10);
    central.writeUInt16LE(DOS_TIME, 12);
    central.writeUInt16LE(DOS_DATE, 14);
    central.writeUInt32LE(checksum, 16);
    central.writeUInt32LE(payload.length, 20);
    central.writeUInt32LE(raw.length, 24);
    central.writeUInt16LE(nameBytes.length, 28);
    central.writeUInt16LE(0, 30);
    central.writeUInt16LE(0, 32);
    central.writeUInt16LE(0, 34);
    central.writeUInt16LE(0, 36);
    central.writeUInt32LE(0, 38);
    central.writeUInt32LE(offset, 42);

    localParts.push(local, nameBytes, payload);
    centralParts.push(central, nameBytes);
    offset += local.length + nameBytes.length + payload.length;
  }

  const centralSize = centralParts.reduce((sum, part) => sum + part.length, 0);
  const eocd = Buffer.alloc(22);
  eocd.writeUInt32LE(0x06054b50, 0);
  eocd.writeUInt16LE(0, 4);
  eocd.writeUInt16LE(0, 6);
  eocd.writeUInt16LE(entries.length, 8);
  eocd.writeUInt16LE(entries.length, 10);
  eocd.writeUInt32LE(centralSize, 12);
  eocd.writeUInt32LE(offset, 16);
  eocd.writeUInt16LE(0, 20);

  return Buffer.concat([...localParts, ...centralParts, eocd]);
}

const CONTENT_TYPES_XML = `<?xml version="1.0" encoding="UTF-8"?>
<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
  <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml" />
  <Default Extension="png" ContentType="image/png" />
  <Override PartName="/3D/3dmodel.model" ContentType="application/vnd.ms-package.3dmanufacturing-3dmodel+xml" />
</Types>
`;

const ROOT_RELS_XML = `<?xml version="1.0" encoding="UTF-8"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
  <Relationship Id="rel-1" Type="http://schemas.microsoft.com/3dmanufacturing/2013/01/3dmodel" Target="/3D/3dmodel.model" />
</Relationships>
`;

function writeThreeMf(modelXml) {
  return createZip([
    { name: '[Content_Types].xml', data: CONTENT_TYPES_XML },
    { name: '_rels/.rels', data: ROOT_RELS_XML },
    { name: '3D/3dmodel.model', data: modelXml },
  ]);
}

async function main() {
  const options = parseArgs(process.argv.slice(2));
  const sdfModellerSrc = path.join(options.bmsRoot, 'apps', 'sdf-modeller', 'src');
  const meshingSrc = path.join(options.bmsRoot, 'packages', 'meshing', 'src');
  try {
    await access(path.join(sdfModellerSrc, 'file', 'project.ts'));
  } catch {
    throw new Error(
      `big-mesh-studios checkout not found at ${options.bmsRoot}; pass --bms-root or set BMS_ROOT`,
    );
  }

  const { readProject } = await import(
    pathToFileURL(path.join(sdfModellerSrc, 'file', 'project.ts')).href
  );
  const { meshParts } = await import(
    pathToFileURL(path.join(sdfModellerSrc, 'model', 'mesh-model.ts')).href
  );
  const { printBudgetFor } = await import(
    pathToFileURL(path.join(sdfModellerSrc, 'print', 'print-budget.ts')).href
  );
  const { reportMesh } = await import(
    pathToFileURL(path.join(meshingSrc, 'mesh-report.ts')).href
  );

  const sourceBytes = await readFile(options.input);
  const project = await readProject(new Blob([sourceBytes]));
  if (project.parts.length === 0) throw new Error('the project has no parts to mesh');

  console.log(`input:  ${options.input}`);
  console.log(`output: ${options.output}`);
  console.log(
    `mesh:   ${project.parts.length} parts, voxel ${options.voxel}, budget samples ` +
    `${printBudgetFor(options.voxel).maxSamplesPerAxis}`,
  );

  const meshStart = performance.now();
  const result = meshParts(project.parts, printBudgetFor(options.voxel), 'marching-cubes');
  if (result === undefined) throw new Error('the SDF mesher returned no mesh');
  const raw = result.mesh;
  const rawColors = extractTriangleColors(raw);
  console.log(
    `marching cubes: ${raw.vertexCount} verts / ${raw.triangleCount} tris ` +
    `(${Math.round(performance.now() - meshStart)} ms), watertight=${result.report.watertight}`,
  );

  const tolerances = computeMeshTolerances(raw.positions, raw.vertexCount);
  const welded = weldMesh(raw, rawColors, tolerances);
  if (welded.dropped > 0) {
    console.log(`weld:   dropped ${welded.dropped} degenerate triangles`);
  }

  let mesh;
  if (options.decimate) {
    const decStart = performance.now();
    const decimated = coplanarDecimate(welded, tolerances);
    mesh = decimated;
    const stats = decimated.stats;
    console.log(
      `coplanar decimation: ${stats.initialVertices} verts / ${stats.initialTriangles} tris -> ` +
      `${stats.finalVertices} verts / ${stats.finalTriangles} tris ` +
      `(removed ${stats.removedVertices} verts in ${Math.round(performance.now() - decStart)} ms)`,
    );
  } else {
    mesh = {
      positions: welded.positions,
      vertexCount: welded.vertexCount,
      indices: welded.indices,
      colors: welded.colors,
    };
    console.log('coplanar decimation: skipped (--no-decimate)');
  }

  const report = validateMesh(mesh, reportMesh, 'output');
  const rawVolume = result.report.volume;
  const volumeDelta = Math.abs(report.volume - rawVolume);
  console.log(
    `validated: ${mesh.vertexCount} verts / ${report.triangleCount} tris, ` +
    `watertight, volume ${report.volume.toFixed(6)} (raw ${rawVolume.toFixed(6)}, ` +
    `delta ${volumeDelta.toExponential(2)})`,
  );

  let minX = Infinity, minY = Infinity, minZ = Infinity;
  let maxX = -Infinity, maxY = -Infinity, maxZ = -Infinity;
  for (let i = 0; i < mesh.vertexCount; i++) {
    const x = mesh.positions[i * 3], y = mesh.positions[i * 3 + 1], z = mesh.positions[i * 3 + 2];
    if (x < minX) minX = x;
    if (x > maxX) maxX = x;
    if (y < minY) minY = y;
    if (y > maxY) maxY = y;
    if (z < minZ) minZ = z;
    if (z > maxZ) maxZ = z;
  }
  console.log(
    `bounds: SDF min (${minX.toFixed(4)}, ${minY.toFixed(4)}, ${minZ.toFixed(4)}) ` +
    `max (${maxX.toFixed(4)}, ${maxY.toFixed(4)}, ${maxZ.toFixed(4)})`,
  );

  const modelXml = buildModelXml(mesh, options.title, options.application);
  const archive = writeThreeMf(modelXml);
  await mkdir(path.dirname(options.output), { recursive: true });
  await writeFile(options.output, archive);
  const sha = createHash('sha256').update(archive).digest('hex').slice(0, 12);
  console.log(`wrote ${options.output} (${archive.length} bytes, sha256 ${sha})`);
}

main().catch((error) => {
  console.error(`error: ${error instanceof Error ? error.message : String(error)}`);
  process.exit(1);
});
