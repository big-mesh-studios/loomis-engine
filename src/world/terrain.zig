//! Chunked procedural heightfield terrain with distance-based LOD streaming.
//!
//! This is the first Phase 6 world-geometry slice. It follows the reference terrain systems:
//! a chunk covers the same world extent at every level of detail and only the sample spacing
//! inside it changes; LOD is chosen by squared chunk-cell distance to the focus; chunks enter,
//! leave, and refill in place when their band changes; mesh work is generation-tagged so stale
//! answers are refused; and uploads are budgeted. The current scheduler is the deterministic
//! cooperative main-thread path used by both native and wasm; native worker threads can be
//! layered behind the same ready-mesh queue later.
//!
//! Geometry is optional: nothing here runs unless a renderer/system sees an entity carrying a
//! `render.Terrain3D` component. Chunk seams between different LOD rings are hidden by short
//! skirts around each chunk boundary, which keeps the heightfield mesh path simple while
//! preserving the chunked streaming/lod architecture for voxel/SDF Surface Nets later.

const std = @import("std");
const math = @import("../render/math.zig");
const types = @import("../render/types.zig");
const mesh_data = @import("../render/mesh.zig");
const edits_mod = @import("../edits.zig");
const jobs = @import("jobs.zig");

const Allocator = std.mem.Allocator;
const ArrayList = std.ArrayList;
const Vertex = types.Vertex;
const Color = types.Color;

pub const lod_count: usize = 3;
pub const lod_strides = [_]u32{ 1, 2, 4 };

pub const max_inline_height_edits = 4;

pub const Params = struct {
    seed: u64 = 1337,
    amplitude: f32 = 7.0,
    frequency: f32 = 0.032,
    base_height: f32 = 0.0,
    chunk_size: f32 = 32.0,
    segments: u32 = 16,
    view_radius: i32 = 4,
    lod_full: i32 = 2,
    lod_coarse: i32 = 3,
    max_mesh_jobs: u32 = 2,
    max_uploads: u32 = 2,
    edit_count: u8 = 0,
    height_edits: [max_inline_height_edits]edits_mod.HeightDelta = .{ undefined, undefined, undefined, undefined },

    pub fn appendHeightEdit(self: *Params, edit: edits_mod.HeightDelta) void {
        if (self.edit_count >= max_inline_height_edits) return;
        self.height_edits[self.edit_count] = edit;
        self.edit_count += 1;
    }

    pub fn activeHeightEdits(self: *const Params) []const edits_mod.HeightDelta {
        return self.height_edits[0..@min(@as(usize, self.edit_count), max_inline_height_edits)];
    }

    pub fn eql(self: Params, other: Params) bool {
        if (self.edit_count != other.edit_count) return false;
        for (self.activeHeightEdits(), other.activeHeightEdits()) |a, b| {
            if (!std.meta.eql(a, b)) return false;
        }
        return self.seed == other.seed and
            self.amplitude == other.amplitude and
            self.frequency == other.frequency and
            self.base_height == other.base_height and
            self.chunk_size == other.chunk_size and
            self.segments == other.segments and
            self.view_radius == other.view_radius and
            self.lod_full == other.lod_full and
            self.lod_coarse == other.lod_coarse and
            self.max_mesh_jobs == other.max_mesh_jobs and
            self.max_uploads == other.max_uploads;
    }
};

/// A terrain chunk cell in world XZ. Chunks are addressed unambiguously at every LOD.
pub const ChunkCoord = struct {
    x: i32,
    z: i32,

    pub fn eql(self: ChunkCoord, other: ChunkCoord) bool {
        return self.x == other.x and self.z == other.z;
    }
};

pub fn packCoord(coord: ChunkCoord) u64 {
    const x: u32 = @bitCast(coord.x);
    const z: u32 = @bitCast(coord.z);
    return (@as(u64, x) << 32) | @as(u64, z);
}

pub fn unpackCoord(key: u64) ChunkCoord {
    return .{
        .x = @bitCast(@as(u32, @truncate(key >> 32))),
        .z = @bitCast(@as(u32, @truncate(key))),
    };
}

pub fn chunksPerAxis(params: Params, lod: u8) u32 {
    const stride = lod_strides[@min(lod, lod_count - 1)];
    return @max(1, @max(params.segments, 4) / stride);
}

pub fn chunkSize(params: Params) f32 {
    return @max(params.chunk_size, 1.0);
}

pub fn chunkCoordAt(world_x: f32, world_z: f32, params: Params) ChunkCoord {
    const size = chunkSize(params);
    return .{
        .x = @intFromFloat(@floor(world_x / size)),
        .z = @intFromFloat(@floor(world_z / size)),
    };
}

pub fn chunkOrigin(coord: ChunkCoord, params: Params) [2]f32 {
    const size = chunkSize(params);
    return .{
        @as(f32, @floatFromInt(coord.x)) * size,
        @as(f32, @floatFromInt(coord.z)) * size,
    };
}

pub fn cellDistanceSquared(a: ChunkCoord, b: ChunkCoord) i64 {
    const dx = @as(i64, a.x) - @as(i64, b.x);
    const dz = @as(i64, a.z) - @as(i64, b.z);
    return dx * dx + dz * dz;
}

/// Three LOD bands measured from the focus chunk in Euclidean chunk space. The same formula
/// is used both to choose a chunk's LOD and to decide whether it needs a refill after scroll.
pub fn lodAt(coord: ChunkCoord, focus: ChunkCoord, params: Params) u8 {
    const distance_squared = cellDistanceSquared(coord, focus);
    const full = @max(params.lod_full, 0);
    const coarse = @max(params.lod_coarse, full);
    const full_squared = @as(i64, full) * @as(i64, full);
    const coarse_squared = @as(i64, coarse) * @as(i64, coarse);
    if (distance_squared <= full_squared) return 0;
    if (distance_squared <= coarse_squared) return 1;
    return 2;
}

pub fn inView(coord: ChunkCoord, focus: ChunkCoord, params: Params) bool {
    const radius = @max(params.view_radius, 0);
    return cellDistanceSquared(coord, focus) <= @as(i64, radius) * @as(i64, radius);
}

fn fullResSegments(params: Params) u32 {
    const n = @max(params.segments, 4);
    return @max(4, (n / 4) * 4);
}

fn segmentsFor(params: Params, lod: u8) u32 {
    const stride = lod_strides[@min(lod, lod_count - 1)];
    return @max(1, fullResSegments(params) / stride);
}

/// Deterministic procedural height field. Sparse generator-domain edits can be layered here
/// later without changing chunking, LOD, or meshing.
pub const Field = struct {
    params: Params,

    pub fn init(params: Params) Field {
        return .{ .params = params };
    }

    pub fn heightAt(self: Field, x: f32, z: f32) f32 {
        const p = self.params;
        const frequency = @max(p.frequency, 0.0001);
        const fx = x * frequency;
        const fz = z * frequency;
        const seed = p.seed;
        const base = self.fbm(fx, fz, seed);
        const ridge = @max(0.0, 1.0 - @abs(self.fbm(fx * 0.55 + 17.3, fz * 0.55 - 9.2, seed ^ 0x9E3779B97F4A7C15)));
        const range = std.math.clamp(self.fbm(fx * 0.25 - 33.1, fz * 0.25 + 21.7, seed ^ 0xD1B54A32D192ED03), -1.0, 1.0);
        const shape = base * 0.65 + ridge * range * 0.85;
        var height = p.base_height + p.amplitude * shape;
        // Sparse height edits are anchored in generator/world cell space, independent of the
        // noise parameters. A smooth unit-cell bump avoids hard steps at cell boundaries while
        // preserving the full delta at the edited cell center.
        for (p.activeHeightEdits()) |edit| {
            const center_x = @as(f32, @floatFromInt(edit.x)) + 0.5;
            const center_z = @as(f32, @floatFromInt(edit.z)) + 0.5;
            const dx = x - center_x;
            const dz = z - center_z;
            const distance_squared = dx * dx + dz * dz;
            if (distance_squared >= 1.0) continue;
            const t = 1.0 - @sqrt(distance_squared);
            const weight = t * t * (3.0 - 2.0 * t);
            height += edit.delta * weight;
        }
        return height;
    }

    pub fn normalAt(self: Field, x: f32, z: f32) [3]f32 {
        const segments = @as(f32, @floatFromInt(segmentsFor(self.params, 0)));
        const eps = @max(chunkSize(self.params) / segments * 0.25, 0.05);
        const h_left = self.heightAt(x - eps, z);
        const h_right = self.heightAt(x + eps, z);
        const h_down = self.heightAt(x, z - eps);
        const h_up = self.heightAt(x, z + eps);
        var n = [3]f32{ -(h_right - h_left) / (2.0 * eps), 1.0, -(h_up - h_down) / (2.0 * eps) };
        const length = @sqrt(n[0] * n[0] + n[1] * n[1] + n[2] * n[2]);
        if (length > 0.00001) {
            n[0] /= length;
            n[1] /= length;
            n[2] /= length;
        }
        return n;
    }

    fn hashGrid(ix: i32, iz: i32, seed: u64) f32 {
        var h: u64 = @as(u64, @bitCast(@as(i64, ix))) *% 0x9E3779B185EBCA87;
        h ^= @as(u64, @bitCast(@as(i64, iz))) *% 0xC2B2AE3D27D4EB4F;
        h ^= seed *% 0x165667B19E3779F9;
        h ^= h >> 30;
        h *%= 0xBF58476D1CE4E5B9;
        h ^= h >> 27;
        h *%= 0x94D049BB133111EB;
        h ^= h >> 31;
        const unit = @as(f32, @floatFromInt(h & 0xFFFFFF)) / @as(f32, 16777215.0);
        return unit * 2.0 - 1.0;
    }

    fn fade(t: f32) f32 {
        return t * t * t * (t * (t * 6.0 - 15.0) + 10.0);
    }

    fn valueNoise(self: Field, x: f32, z: f32, seed: u64) f32 {
        _ = self;
        const floor_x = @floor(x);
        const floor_z = @floor(z);
        const ix: i32 = @intFromFloat(floor_x);
        const iz: i32 = @intFromFloat(floor_z);
        const tx = fade(x - floor_x);
        const tz = fade(z - floor_z);
        const v00 = hashGrid(ix, iz, seed);
        const v10 = hashGrid(ix + 1, iz, seed);
        const v01 = hashGrid(ix, iz + 1, seed);
        const v11 = hashGrid(ix + 1, iz + 1, seed);
        const top = v00 + (v10 - v00) * tx;
        const bottom = v01 + (v11 - v01) * tx;
        return top + (bottom - top) * tz;
    }

    fn fbm(self: Field, x: f32, z: f32, seed: u64) f32 {
        var total: f32 = 0;
        var amplitude: f32 = 1;
        var norm: f32 = 0;
        var fx = x;
        var fz = z;
        var octave_seed = seed;
        for (0..4) |_| {
            total += self.valueNoise(fx, fz, octave_seed) * amplitude;
            norm += amplitude;
            amplitude *= 0.5;
            fx = fx * 2.03 + 11.7;
            fz = fz * 2.03 - 7.1;
            octave_seed +%= 0x9E3779B97F4A7C15;
        }
        return if (norm > 0.0) total / norm else 0.0;
    }
};

pub const ChunkMesh = struct {
    lod: u8,
    segments: u32,
    coord: ChunkCoord,
    vertices: []Vertex,
    indices: []u32,
    bounds_min: [3]f32,
    bounds_max: [3]f32,
    triangles: u32,

    pub fn deinit(self: *ChunkMesh, allocator: Allocator) void {
        allocator.free(self.vertices);
        allocator.free(self.indices);
        self.* = undefined;
    }

    pub fn data(self: *const ChunkMesh) mesh_data.MeshData {
        return .{ .vertices = self.vertices, .indices = self.indices };
    }
};

fn terrainColor(height: f32, normal_y: f32, params: Params) Color {
    const span = @max(params.amplitude, 0.1);
    const t = std.math.clamp((height - params.base_height) / (span * 2.0) + 0.5, 0.0, 1.0);
    const low = [3]f32{ 0.17, 0.34, 0.16 };
    const mid = [3]f32{ 0.27, 0.43, 0.20 };
    const high = [3]f32{ 0.56, 0.53, 0.48 };
    const rock = [3]f32{ 0.38, 0.36, 0.34 };
    var color: [3]f32 = undefined;
    if (t < 0.6) {
        const k = t / 0.6;
        for (0..3) |i| color[i] = low[i] + (mid[i] - low[i]) * k;
    } else {
        const k = (t - 0.6) / 0.4;
        for (0..3) |i| color[i] = mid[i] + (high[i] - mid[i]) * k;
    }
    const slope = std.math.clamp((0.82 - normal_y) / 0.45, 0.0, 1.0);
    for (0..3) |i| color[i] = color[i] + (rock[i] - color[i]) * slope;
    return .{ .r = color[0], .g = color[1], .b = color[2], .a = 1.0 };
}

/// Build one terrain chunk at `lod`. Chunk world extents are constant across LOD; only the
/// grid spacing changes. Short skirts close visible cracks where neighbouring LOD rings meet.
pub fn buildChunkMesh(allocator: Allocator, field: Field, coord: ChunkCoord, lod: u8) !ChunkMesh {
    const params = field.params;
    const segments = segmentsFor(params, lod);
    const stride: usize = @as(usize, segments) + 1;
    const size = chunkSize(params);
    const step = size / @as(f32, @floatFromInt(segments));
    const origin = chunkOrigin(coord, params);

    var vertices: ArrayList(Vertex) = .empty;
    errdefer vertices.deinit(allocator);
    var indices: ArrayList(u32) = .empty;
    errdefer indices.deinit(allocator);

    try vertices.ensureTotalCapacity(allocator, stride * stride + 4 * stride);
    try indices.ensureTotalCapacity(allocator, (@as(usize, segments) * @as(usize, segments) * 6) + (4 * @as(usize, segments) * 6));

    var bounds_min = [3]f32{ std.math.inf(f32), std.math.inf(f32), std.math.inf(f32) };
    var bounds_max = [3]f32{ -std.math.inf(f32), -std.math.inf(f32), -std.math.inf(f32) };

    for (0..stride) |j| {
        for (0..stride) |i| {
            const x = origin[0] + @as(f32, @floatFromInt(i)) * step;
            const z = origin[1] + @as(f32, @floatFromInt(j)) * step;
            const y = field.heightAt(x, z);
            const normal = field.normalAt(x, z);
            const color = terrainColor(y, normal[1], params);
            try vertices.append(allocator, .{
                .position = .{ x, y, z },
                .normal = normal,
                .uv = .{ 0, 0 },
                .color = color,
            });
            bounds_min[0] = @min(bounds_min[0], x);
            bounds_min[1] = @min(bounds_min[1], y);
            bounds_min[2] = @min(bounds_min[2], z);
            bounds_max[0] = @max(bounds_max[0], x);
            bounds_max[1] = @max(bounds_max[1], y);
            bounds_max[2] = @max(bounds_max[2], z);
        }
    }

    const indexAt = struct {
        fn at(i: usize, j: usize, row: usize) u32 {
            return @intCast(j * row + i);
        }
    }.at;

    for (0..segments) |j| {
        for (0..segments) |i| {
            const p00 = indexAt(i, j, stride);
            const p10 = indexAt(i + 1, j, stride);
            const p01 = indexAt(i, j + 1, stride);
            const p11 = indexAt(i + 1, j + 1, stride);
            // Upward-facing (+Y) winding in a right-handed Y-up world.
            try indices.appendSlice(allocator, &.{ p00, p01, p10, p10, p01, p11 });
        }
    }

    // Skirts hide cracks where a coarse chunk meets a finer neighbour. Each boundary edge gets
    // a dropped duplicate ring; this keeps the mesh path simple while preserving constant chunk
    // extents and distance-based LOD rings.
    const skirt_depth = @max(params.amplitude * 0.75, step * 1.5);
    const skirt_color = Color{ .r = 0.13, .g = 0.16, .b = 0.14, .a = 1.0 };
    try addSkirt(allocator, &vertices, &indices, &bounds_min, stride, segments, 0, 1, [3]f32{ 0, 0, -1 }, skirt_depth, skirt_color);
    try addSkirt(allocator, &vertices, &indices, &bounds_min, stride, segments, 0, -1, [3]f32{ 0, 0, 1 }, skirt_depth, skirt_color);
    try addSkirt(allocator, &vertices, &indices, &bounds_min, stride, segments, 2, 1, [3]f32{ -1, 0, 0 }, skirt_depth, skirt_color);
    try addSkirt(allocator, &vertices, &indices, &bounds_min, stride, segments, 2, -1, [3]f32{ 1, 0, 0 }, skirt_depth, skirt_color);

    const owned_vertices = try vertices.toOwnedSlice(allocator);
    const owned_indices = try indices.toOwnedSlice(allocator);
    return .{
        .lod = lod,
        .segments = segments,
        .coord = coord,
        .vertices = owned_vertices,
        .indices = owned_indices,
        .bounds_min = bounds_min,
        .bounds_max = bounds_max,
        .triangles = @intCast(owned_indices.len / 3),
    };
}

/// `axis`: 0 = edge along X (fixed Z side), 2 = edge along Z (fixed X side).
/// `side`: +1 high boundary, -1 low boundary.
fn addSkirt(
    allocator: Allocator,
    vertices: *ArrayList(Vertex),
    indices: *ArrayList(u32),
    bounds_min: *[3]f32,
    stride: usize,
    segments: u32,
    axis: u2,
    side: i32,
    normal: [3]f32,
    depth: f32,
    color: Color,
) !void {
    const base_vertex_count: u32 = @intCast(vertices.items.len);
    const edge: usize = @as(usize, segments);
    const row = stride;
    for (0..row) |step| {
        const grid_index: usize = if (axis == 0)
            (if (side > 0) edge * row + step else step)
        else
            (if (side > 0) step * row + edge else step * row);
        var vertex = vertices.items[grid_index];
        vertex.position[1] -= depth;
        vertex.normal = normal;
        vertex.color = color;
        try vertices.append(allocator, vertex);
        bounds_min[1] = @min(bounds_min[1], vertex.position[1]);
    }
    for (0..row - 1) |step| {
        const top0: u32 = @intCast(if (axis == 0)
            (if (side > 0) edge * row + step else step)
        else
            (if (side > 0) step * row + edge else step * row));
        const top1: u32 = @intCast(if (axis == 0)
            (if (side > 0) edge * row + step + 1 else step + 1)
        else
            (if (side > 0) (step + 1) * row + edge else (step + 1) * row));
        const bottom0: u32 = base_vertex_count + @as(u32, @intCast(step));
        const bottom1: u32 = base_vertex_count + @as(u32, @intCast(step + 1));
        if (side > 0) {
            try indices.appendSlice(allocator, &.{ top0, bottom0, top1, top1, bottom0, bottom1 });
        } else {
            try indices.appendSlice(allocator, &.{ top0, top1, bottom0, top1, bottom1, bottom0 });
        }
    }
}

pub const ReadyMesh = struct {
    coord: ChunkCoord,
    lod: u8,
    generation: u32,
    mesh: ChunkMesh,
    /// Allocator the chunk mesh's slices were allocated with (cooperative stream allocator or
    /// the worker-safe page allocator when threaded).
    allocator: Allocator,
};

const Slot = struct {
    coord: ChunkCoord,
    generation: u32 = 1,
    target_lod: u8 = 0,
    ready_mesh: ?ChunkMesh = null,
    completed_lod: ?u8 = null,
    completed_generation: u32 = 0,
    in_flight_generation: u32 = 0,
};

const Job = struct {
    coord: ChunkCoord,
    lod: u8,
    generation: u32,
};

const WorkerTask = struct {
    coord: ChunkCoord,
    lod: u8,
    generation: u32,
    params: Params,
};

const WorkerResult = struct {
    coord: ChunkCoord,
    lod: u8,
    generation: u32,
    mesh: ?ChunkMesh = null,
};

fn runWorkerTask(task: WorkerTask) WorkerResult {
    const field = Field.init(task.params);
    const mesh = buildChunkMesh(std.heap.page_allocator, field, task.coord, task.lod) catch return .{
        .coord = task.coord,
        .lod = task.lod,
        .generation = task.generation,
    };
    return .{
        .coord = task.coord,
        .lod = task.lod,
        .generation = task.generation,
        .mesh = mesh,
    };
}

pub const StreamStats = struct {
    resident: u32 = 0,
    completed: u32 = 0,
    ready_uploads: u32 = 0,
    queued: u32 = 0,
    mesh_builds: u64 = 0,
    cancelled_jobs: u64 = 0,
    uploads_taken: u64 = 0,
    evicted: u64 = 0,
};

pub const TerrainStream = struct {
    allocator: Allocator,
    mesh_allocator: Allocator,
    params: Params,
    field: Field,
    focus: ChunkCoord = .{ .x = 0, .z = 0 },
    slots: std.AutoHashMapUnmanaged(u64, Slot) = .empty,
    queue: ArrayList(Job) = .empty,
    scratch_keys: ArrayList(u64) = .empty,
    pending_results: ArrayList(WorkerResult) = .empty,
    pool: ?*jobs.ThreadPool(WorkerTask, WorkerResult) = null,
    stats: StreamStats = .{},
    has_focus: bool = false,
    window_dirty: bool = true,

    pub fn init(allocator: Allocator, params: Params) TerrainStream {
        return .{
            .allocator = allocator,
            .mesh_allocator = allocator,
            .params = params,
            .field = Field.init(params),
        };
    }

    pub fn initThreaded(allocator: Allocator, params: Params, worker_count: u32) !TerrainStream {
        var stream = init(allocator, params);
        if (comptime jobs.worker_threads_supported) {
            if (worker_count > 0) {
                const pool = try jobs.ThreadPool(WorkerTask, WorkerResult).init(std.heap.page_allocator, runWorkerTask, worker_count);
                stream.pool = pool;
                stream.mesh_allocator = std.heap.page_allocator;
            }
        }
        return stream;
    }

    /// Prefer native worker threads when available; falls back to the cooperative stream on
    /// wasm/single-threaded targets or if worker startup fails.
    pub fn initPreferred(allocator: Allocator, params: Params) TerrainStream {
        if (comptime jobs.worker_threads_supported) {
            if (initThreaded(allocator, params, 2)) |stream| return stream else |_| {}
        }
        return init(allocator, params);
    }

    pub fn deinit(self: *TerrainStream) void {
        if (self.pool) |pool| {
            pool.shutdownAndJoin();
            self.pending_results.clearRetainingCapacity();
            pool.takeCompleted(self.allocator, &self.pending_results);
            for (self.pending_results.items) |*result| {
                if (result.mesh) |*mesh| mesh.deinit(self.mesh_allocator);
            }
            self.pending_results.deinit(self.allocator);
            pool.deinit();
            self.pool = null;
        }
        var iterator = self.slots.valueIterator();
        while (iterator.next()) |slot| {
            if (slot.ready_mesh) |*mesh| mesh.deinit(self.mesh_allocator);
        }
        self.slots.deinit(self.allocator);
        self.queue.deinit(self.allocator);
        self.scratch_keys.deinit(self.allocator);
        self.* = undefined;
    }

    pub fn setParams(self: *TerrainStream, params: Params) void {
        if (self.params.eql(params)) return;
        self.params = params;
        self.field = Field.init(params);
        self.window_dirty = true;
        self.stats.cancelled_jobs += self.queue.items.len;
        self.queue.clearRetainingCapacity();
        var iterator = self.slots.valueIterator();
        while (iterator.next()) |slot| {
            if (slot.ready_mesh) |*mesh| {
                mesh.deinit(self.mesh_allocator);
                slot.ready_mesh = null;
            }
            slot.generation +%= 1;
            if (slot.generation == 0) slot.generation = 1;
            slot.completed_lod = null;
            slot.completed_generation = 0;
            slot.in_flight_generation = 0;
            if (self.has_focus) slot.target_lod = lodAt(slot.coord, self.focus, self.params);
        }
        self.enqueueMissing();
    }

    pub fn update(self: *TerrainStream, focus_x: f32, focus_z: f32) void {
        const focus = chunkCoordAt(focus_x, focus_z, self.params);
        // Idle frames do not rescan or re-sort the chunk window. Focus movement, parameter
        // changes, and the initial update are the only events that can change membership.
        if (self.has_focus and self.focus.eql(focus) and !self.window_dirty) return;
        self.focus = focus;
        self.has_focus = true;
        self.window_dirty = false;

        // Evict cells outside the circular view window.
        self.scratch_keys.clearRetainingCapacity();
        var iterator = self.slots.keyIterator();
        while (iterator.next()) |key| {
            const coord = unpackCoord(key.*);
            if (!inView(coord, focus, self.params)) {
                self.scratch_keys.append(self.allocator, key.*) catch break;
            }
        }
        for (self.scratch_keys.items) |key| {
            if (self.slots.fetchRemove(key)) |removed| {
                var slot = removed.value;
                if (slot.ready_mesh) |*mesh| mesh.deinit(self.mesh_allocator);
                self.stats.evicted += 1;
            }
        }

        // Add arriving cells and refill cells whose LOD band changed.
        const radius: i32 = @max(self.params.view_radius, 0);
        var dz: i32 = -radius;
        while (dz <= radius) : (dz += 1) {
            var dx: i32 = -radius;
            while (dx <= radius) : (dx += 1) {
                const coord = ChunkCoord{ .x = focus.x + dx, .z = focus.z + dz };
                if (!inView(coord, focus, self.params)) continue;
                const key = packCoord(coord);
                const wanted_lod = lodAt(coord, focus, self.params);
                if (self.slots.getPtr(key)) |slot| {
                    if (slot.target_lod != wanted_lod) {
                        if (slot.ready_mesh) |*mesh| {
                            mesh.deinit(self.mesh_allocator);
                            slot.ready_mesh = null;
                        }
                        slot.generation +%= 1;
                        if (slot.generation == 0) slot.generation = 1;
                        slot.target_lod = wanted_lod;
                        slot.completed_lod = null;
                        slot.completed_generation = 0;
                        slot.in_flight_generation = 0;
                        self.queue.append(self.allocator, .{ .coord = coord, .lod = wanted_lod, .generation = slot.generation }) catch {};
                    } else if (slot.completed_generation != slot.generation or slot.completed_lod == null) {
                        // A pending or failed job still needs a queue entry (normally already queued).
                        if (slot.in_flight_generation != slot.generation and !self.isQueued(coord, slot.generation)) {
                            self.queue.append(self.allocator, .{ .coord = coord, .lod = wanted_lod, .generation = slot.generation }) catch {};
                        }
                    }
                } else {
                    const slot = Slot{ .coord = coord, .target_lod = wanted_lod };
                    self.slots.put(self.allocator, key, slot) catch continue;
                    const stored = self.slots.getPtr(key) orelse continue;
                    self.queue.append(self.allocator, .{ .coord = coord, .lod = wanted_lod, .generation = stored.generation }) catch {};
                }
            }
        }

        self.sortQueue();
        self.updateStats();
    }

    fn isQueued(self: *const TerrainStream, coord: ChunkCoord, generation: u32) bool {
        for (self.queue.items) |job| {
            if (job.coord.eql(coord) and job.generation == generation) return true;
        }
        return false;
    }

    fn enqueueMissing(self: *TerrainStream) void {
        var iterator = self.slots.valueIterator();
        while (iterator.next()) |slot| {
            if (slot.completed_generation == slot.generation and slot.completed_lod != null) continue;
            if (slot.in_flight_generation == slot.generation) continue;
            if (!self.isQueued(slot.coord, slot.generation)) {
                self.queue.append(self.allocator, .{ .coord = slot.coord, .lod = slot.target_lod, .generation = slot.generation }) catch {};
            }
        }
        self.sortQueue();
    }

    fn sortQueue(self: *TerrainStream) void {
        const Context = struct {
            focus: ChunkCoord,
            fn lessThan(context: @This(), a: Job, b: Job) bool {
                const da = cellDistanceSquared(a.coord, context.focus);
                const db = cellDistanceSquared(b.coord, context.focus);
                if (da != db) return da > db; // far first, nearest last (pop gets nearest)
                if (a.coord.x != b.coord.x) return a.coord.x > b.coord.x;
                return a.coord.z > b.coord.z;
            }
        };
        std.mem.sort(Job, self.queue.items, Context{ .focus = self.focus }, Context.lessThan);
    }

    fn collectThreadResults(self: *TerrainStream) void {
        const pool = self.pool orelse return;
        self.pending_results.clearRetainingCapacity();
        pool.takeCompleted(self.allocator, &self.pending_results);
        for (self.pending_results.items) |*result| {
            if (result.mesh) |mesh_value| {
                var mesh = mesh_value;
                result.mesh = null;
                self.stats.mesh_builds += 1;
                const slot = self.slots.getPtr(packCoord(result.coord));
                if (slot == null) {
                    mesh.deinit(self.mesh_allocator);
                    self.stats.cancelled_jobs += 1;
                    continue;
                }
                const live = slot.?;
                if (live.generation != result.generation or live.target_lod != result.lod) {
                    mesh.deinit(self.mesh_allocator);
                    self.stats.cancelled_jobs += 1;
                    continue;
                }
                live.in_flight_generation = 0;
                if (live.ready_mesh) |*old| old.deinit(self.mesh_allocator);
                live.ready_mesh = mesh;
                live.completed_lod = result.lod;
                live.completed_generation = result.generation;
            } else {
                self.stats.cancelled_jobs += 1;
                const slot = self.slots.getPtr(packCoord(result.coord));
                if (slot) |live| {
                    if (live.generation == result.generation) {
                        live.in_flight_generation = 0;
                        if (!self.isQueued(live.coord, live.generation)) {
                            self.queue.append(self.allocator, .{ .coord = live.coord, .lod = live.target_lod, .generation = live.generation }) catch {};
                        }
                    }
                }
            }
        }
        self.pending_results.clearRetainingCapacity();
    }

    /// Cooperative job execution on the main thread, or bounded task submission/collection when
    /// a native worker pool is attached. Stale generations are dropped without rebuilding.
    pub fn processJobs(self: *TerrainStream, max_jobs: u32) u32 {
        if (self.pool) |pool| {
            self.collectThreadResults();
            var budget = max_jobs;
            var submitted: u32 = 0;
            while (budget > 0 and self.queue.items.len > 0) {
                const job = self.queue.pop().?;
                const key = packCoord(job.coord);
                const slot = self.slots.getPtr(key) orelse {
                    self.stats.cancelled_jobs += 1;
                    continue;
                };
                if (slot.generation != job.generation or slot.target_lod != job.lod) {
                    self.stats.cancelled_jobs += 1;
                    continue;
                }
                if (slot.in_flight_generation == slot.generation) continue;
                slot.in_flight_generation = slot.generation;
                pool.submit(.{
                    .coord = job.coord,
                    .lod = job.lod,
                    .generation = job.generation,
                    .params = self.params,
                }) catch {
                    slot.in_flight_generation = 0;
                    self.stats.cancelled_jobs += 1;
                    continue;
                };
                budget -= 1;
                submitted += 1;
            }
            self.updateStats();
            return submitted;
        }
        var budget = max_jobs;
        while (budget > 0 and self.queue.items.len > 0) {
            const job = self.queue.pop().?;
            const key = packCoord(job.coord);
            const slot = self.slots.getPtr(key) orelse {
                self.stats.cancelled_jobs += 1;
                continue;
            };
            if (slot.generation != job.generation or slot.target_lod != job.lod) {
                self.stats.cancelled_jobs += 1;
                continue;
            }
            const mesh = buildChunkMesh(self.allocator, self.field, job.coord, job.lod) catch {
                self.stats.cancelled_jobs += 1;
                continue;
            };
            if (slot.ready_mesh) |*old| old.deinit(self.mesh_allocator);
            slot.ready_mesh = mesh;
            slot.completed_lod = job.lod;
            slot.completed_generation = job.generation;
            self.stats.mesh_builds += 1;
            budget -= 1;
        }
        self.updateStats();
        return max_jobs - budget;
    }

    /// Transfers up to `max_meshes` completed CPU meshes to the renderer for GPU upload.
    pub fn takeReadyMeshes(self: *TerrainStream, max_meshes: u32, out: *ArrayList(ReadyMesh)) void {
        if (self.pool != null) self.collectThreadResults();
        const Context = struct {
            focus: ChunkCoord,
            fn lessThan(context: @This(), a: u64, b: u64) bool {
                const da = cellDistanceSquared(unpackCoord(a), context.focus);
                const db = cellDistanceSquared(unpackCoord(b), context.focus);
                if (da != db) return da < db;
                return a < b;
            }
        };
        self.scratch_keys.clearRetainingCapacity();
        var iterator = self.slots.valueIterator();
        while (iterator.next()) |slot| {
            if (slot.ready_mesh != null) {
                self.scratch_keys.append(self.allocator, packCoord(slot.coord)) catch break;
            }
        }
        std.mem.sort(u64, self.scratch_keys.items, Context{ .focus = self.focus }, Context.lessThan);
        var taken: u32 = 0;
        for (self.scratch_keys.items) |key| {
            if (taken >= max_meshes) break;
            const slot = self.slots.getPtr(key) orelse continue;
            const mesh = slot.ready_mesh orelse continue;
            slot.ready_mesh = null;
            out.append(self.allocator, .{
                .coord = slot.coord,
                .lod = mesh.lod,
                .generation = slot.generation,
                .mesh = mesh,
                .allocator = self.mesh_allocator,
            }) catch {
                var owned = mesh;
                owned.deinit(self.mesh_allocator);
                continue;
            };
            self.stats.uploads_taken += 1;
            taken += 1;
        }
        self.updateStats();
    }

    /// Called by the renderer when a chunk mesh could not be uploaded to the GPU. Clears the
    /// completed marker so the chunk is rebuilt instead of being left permanently empty.
    pub fn requeue(self: *TerrainStream, coord: ChunkCoord) void {
        const slot = self.slots.getPtr(packCoord(coord)) orelse return;
        if (slot.ready_mesh) |*mesh| {
            mesh.deinit(self.mesh_allocator);
            slot.ready_mesh = null;
        }
        slot.generation +%= 1;
        if (slot.generation == 0) slot.generation = 1;
        slot.completed_lod = null;
        slot.completed_generation = 0;
        slot.in_flight_generation = 0;
        if (!self.isQueued(coord, slot.generation)) {
            self.queue.append(self.allocator, .{ .coord = coord, .lod = slot.target_lod, .generation = slot.generation }) catch {};
        }
        self.sortQueue();
        self.updateStats();
    }

    pub fn contains(self: *const TerrainStream, coord: ChunkCoord) bool {
        return self.slots.contains(packCoord(coord));
    }

    pub fn slotLod(self: *const TerrainStream, coord: ChunkCoord) ?u8 {
        const slot = self.slots.get(packCoord(coord)) orelse return null;
        return slot.target_lod;
    }

    pub fn slotGeneration(self: *const TerrainStream, coord: ChunkCoord) ?u32 {
        const slot = self.slots.get(packCoord(coord)) orelse return null;
        return slot.generation;
    }

    pub fn busy(self: *const TerrainStream) bool {
        if (self.pool) |pool| {
            if (@constCast(pool).hasOutstanding()) return true;
        }
        if (self.queue.items.len > 0) return true;
        var iterator = self.slots.valueIterator();
        while (iterator.next()) |slot| {
            if (slot.ready_mesh != null) return true;
            if (slot.completed_generation != slot.generation or slot.completed_lod == null) return true;
        }
        return false;
    }

    fn updateStats(self: *TerrainStream) void {
        self.stats.resident = @intCast(self.slots.count());
        var completed: u32 = 0;
        var uploads: u32 = 0;
        var iterator = self.slots.valueIterator();
        while (iterator.next()) |slot| {
            if (slot.completed_generation == slot.generation and slot.completed_lod != null) completed += 1;
            if (slot.ready_mesh != null) uploads += 1;
        }
        self.stats.completed = completed;
        self.stats.ready_uploads = uploads;
        self.stats.queued = @intCast(self.queue.items.len);
    }
};

const testing = std.testing;

test "terrain sparse height edits stay anchored when noise parameters change" {
    var params = Params{ .seed = 9, .amplitude = 6.0, .frequency = 0.03, .base_height = 1.0 };
    params.appendHeightEdit(.{ .x = 3, .z = -2, .delta = 4.0 });
    const field = Field.init(params);
    const center = [2]f32{ 3.5, -1.5 };
    const bumped = field.heightAt(center[0], center[1]);
    const without = Field.init(.{ .seed = 9, .amplitude = 6.0, .frequency = 0.03, .base_height = 1.0 });
    try testing.expectApproxEqAbs(without.heightAt(center[0], center[1]) + 4.0, bumped, 0.0001);
    // Just outside the unit-cell radius the edit contributes nothing.
    try testing.expectApproxEqAbs(without.heightAt(5.0, -1.5), field.heightAt(5.0, -1.5), 0.0001);

    var changed = params;
    changed.amplitude = 11.0;
    changed.frequency = 0.05;
    const changed_field = Field.init(changed);
    const changed_without = Field.init(.{ .seed = 9, .amplitude = 11.0, .frequency = 0.05, .base_height = 1.0 });
    try testing.expectApproxEqAbs(changed_without.heightAt(center[0], center[1]) + 4.0, changed_field.heightAt(center[0], center[1]), 0.0001);
}

test "terrain field is deterministic and bounded, with working normal directions" {
    const params = Params{ .seed = 42, .amplitude = 5.0, .frequency = 0.04, .base_height = 1.5 };
    const field = Field.init(params);
    const a = field.heightAt(12.5, -8.25);
    const b = field.heightAt(12.5, -8.25);
    try testing.expectEqual(a, b);
    try testing.expect(a >= params.base_height - params.amplitude * 1.6);
    try testing.expect(a <= params.base_height + params.amplitude * 1.6);
    const n = field.normalAt(12.5, -8.25);
    try testing.expectApproxEqAbs(@as(f32, 1.0), @sqrt(n[0] * n[0] + n[1] * n[1] + n[2] * n[2]), 0.0001);
    try testing.expect(n[1] > 0.0);
}

test "lod bands choose full, coarse, and far levels by squared chunk distance" {
    const params = Params{ .lod_full = 2, .lod_coarse = 4 };
    const focus = ChunkCoord{ .x = 0, .z = 0 };
    try testing.expectEqual(@as(u8, 0), lodAt(.{ .x = 1, .z = 1 }, focus, params)); // 2 squared <= 4
    try testing.expectEqual(@as(u8, 1), lodAt(.{ .x = 3, .z = 0 }, focus, params)); // 9 <= 16
    try testing.expectEqual(@as(u8, 2), lodAt(.{ .x = 5, .z = 0 }, focus, params)); // 25 > 16
}

test "terrain chunk meshes are deterministic, lower-triangle at coarser LODs, and include skirts" {
    const params = Params{ .seed = 7, .segments = 16, .chunk_size = 32.0 };
    const field = Field.init(params);
    const coord = ChunkCoord{ .x = -1, .z = 2 };
    var lod0 = try buildChunkMesh(testing.allocator, field, coord, 0);
    defer lod0.deinit(testing.allocator);
    var lod0_again = try buildChunkMesh(testing.allocator, field, coord, 0);
    defer lod0_again.deinit(testing.allocator);
    try testing.expectEqual(lod0.vertices.len, lod0_again.vertices.len);
    try testing.expectEqualSlices(types.Vertex, lod0.vertices, lod0_again.vertices);
    try testing.expectEqualSlices(u32, lod0.indices, lod0_again.indices);
    try testing.expectEqual(@as(u32, 16), lod0.segments);
    try testing.expect(lod0.triangles > 16 * 16 * 2); // grid plus skirts
    try testing.expect(lod0.bounds_max[0] > lod0.bounds_min[0]);
    try testing.expect(lod0.bounds_min[1] < lod0.bounds_max[1]);

    var lod1 = try buildChunkMesh(testing.allocator, field, coord, 1);
    defer lod1.deinit(testing.allocator);
    var lod2 = try buildChunkMesh(testing.allocator, field, coord, 2);
    defer lod2.deinit(testing.allocator);
    try testing.expectEqual(@as(u32, 8), lod1.segments);
    try testing.expectEqual(@as(u32, 4), lod2.segments);
    try testing.expect(lod0.triangles > lod1.triangles);
    try testing.expect(lod1.triangles > lod2.triangles);
    try testing.expectApproxEqAbs(@as(f32, 32.0), lod0.bounds_max[0] - lod0.bounds_min[0], 0.001);
    try testing.expectApproxEqAbs(@as(f32, 32.0), lod2.bounds_max[0] - lod2.bounds_min[0], 0.001);
}

test "terrain stream fills a window, refills changed LODs, and budgets jobs and uploads" {
    const params = Params{ .view_radius = 2, .lod_full = 1, .lod_coarse = 1, .segments = 8 };
    var stream = TerrainStream.init(testing.allocator, params);
    defer stream.deinit();
    stream.update(0, 0);
    // radius 2 circle has 13 cells; nearest-first jobs complete with budget 1 at a time.
    try testing.expectEqual(@as(u32, 13), stream.slots.count());
    try testing.expect(stream.busy());
    var ready: ArrayList(ReadyMesh) = .empty;
    defer {
        for (ready.items) |*entry| entry.mesh.deinit(entry.allocator);
        ready.deinit(testing.allocator);
    }
    var built_before: u64 = 0;
    var idle_frames: usize = 0;
    while (stream.busy() and idle_frames < 200) : (idle_frames += 1) {
        _ = stream.processJobs(1);
        stream.takeReadyMeshes(1, &ready);
        for (ready.items) |*entry| entry.mesh.deinit(entry.allocator);
        ready.clearRetainingCapacity();
        built_before = stream.stats.mesh_builds;
    }
    try testing.expect(!stream.busy());
    try testing.expectEqual(@as(u64, 13), built_before);

    // Scroll far enough that every old cell evicts and a fresh window arrives.
    stream.update(160, 0);
    try testing.expectEqual(@as(u32, 13), stream.slots.count());
    try testing.expect(stream.busy());
    var rebuilt: usize = 0;
    while (stream.busy() and rebuilt < 200) : (rebuilt += 1) {
        _ = stream.processJobs(2);
        stream.takeReadyMeshes(2, &ready);
        for (ready.items) |*entry| entry.mesh.deinit(entry.allocator);
        ready.clearRetainingCapacity();
    }
    try testing.expect(!stream.busy());
    try testing.expect(stream.stats.mesh_builds >= 26);
    try testing.expect(stream.stats.evicted >= 13);
}

test "terrain threaded stream builds and rebuilds chunks with the native worker pool" {
    if (!jobs.worker_threads_supported) return;
    const params = Params{ .view_radius = 1, .lod_full = 1, .lod_coarse = 1, .segments = 8 };
    var stream = try TerrainStream.initThreaded(testing.allocator, params, 2);
    defer stream.deinit();
    stream.update(0, 0);
    var ready: ArrayList(ReadyMesh) = .empty;
    defer {
        for (ready.items) |*entry| entry.mesh.deinit(entry.allocator);
        ready.deinit(testing.allocator);
    }
    _ = stream.processJobs(2);
    var frames: usize = 0;
    while (stream.busy() and frames < 200000) : (frames += 1) {
        _ = stream.processJobs(2);
        stream.takeReadyMeshes(2, &ready);
        for (ready.items) |*entry| entry.mesh.deinit(entry.allocator);
        ready.clearRetainingCapacity();
        std.Thread.yield() catch {};
    }
    try testing.expect(!stream.busy());
    try testing.expectEqual(@as(u32, 5), stream.slots.count());
    try testing.expectEqual(@as(u64, 5), stream.stats.mesh_builds);

    const before = stream.stats.mesh_builds;
    var changed = params;
    changed.amplitude = 9.0;
    stream.setParams(changed);
    frames = 0;
    while (stream.busy() and frames < 200000) : (frames += 1) {
        _ = stream.processJobs(2);
        stream.takeReadyMeshes(2, &ready);
        for (ready.items) |*entry| entry.mesh.deinit(entry.allocator);
        ready.clearRetainingCapacity();
        std.Thread.yield() catch {};
    }
    try testing.expect(!stream.busy());
    try testing.expect(stream.stats.mesh_builds >= before + 5);
}

test "terrain stream job generations cancel stale work on parameter change" {
    const params = Params{ .view_radius = 1, .lod_full = 1, .lod_coarse = 2, .segments = 8 };
    var stream = TerrainStream.init(testing.allocator, params);
    defer stream.deinit();
    stream.update(0, 0);
    var changed = params;
    changed.amplitude = 11.0;
    stream.setParams(changed);
    try testing.expect(stream.busy());
    var ready: ArrayList(ReadyMesh) = .empty;
    defer {
        for (ready.items) |*entry| entry.mesh.deinit(entry.allocator);
        ready.deinit(testing.allocator);
    }
    var frames: usize = 0;
    while (stream.busy() and frames < 100) : (frames += 1) {
        _ = stream.processJobs(2);
        stream.takeReadyMeshes(2, &ready);
        for (ready.items) |*entry| {
            try testing.expectApproxEqAbs(changed.amplitude, stream.field.params.amplitude, 0.001);
            entry.mesh.deinit(entry.allocator);
        }
        ready.clearRetainingCapacity();
    }
    try testing.expect(!stream.busy());
    try testing.expectEqual(@as(u32, 5), stream.slots.count());
}
