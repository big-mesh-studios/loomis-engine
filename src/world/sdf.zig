//! Chunked signed-distance-field solids with CSG operations, sparse domain edits,
//! Surface Nets meshing, distance LOD, cancellation, and budgeted streaming.
//!
//! Only entities carrying `render.Sdf3D` are meshed. Chunk world extent stays constant across
//! LOD; sample spacing changes instead, and coarse chunks overlap one cell into finer
//! neighbours to hide level seams. Jobs are generation-tagged so parameter edits cancel stale
//! work, and completed CPU meshes are handed to the renderer within an upload budget.

const std = @import("std");
const edits_mod = @import("../edits.zig");
const surface_nets = @import("surface_nets.zig");
const types = @import("../render/types.zig");
const mesh_data = @import("../render/mesh.zig");
const jobs = @import("jobs.zig");

const Allocator = std.mem.Allocator;
const ArrayList = std.ArrayList;
const Vertex = types.Vertex;

pub const max_inline_ops = 4;
pub const lod_count: usize = 3;
pub const lod_strides = [_]u32{ 1, 2, 4 };

pub const Shape = enum(u32) {
    sphere = 0,
    box = 1,
};

pub const Params = struct {
    base: edits_mod.SdfPrimitive = .{ .box = .{ .center = .{ 0, 2, 0 }, .half_extents = .{ 2, 2, 2 } } },
    op_count: u8 = 1,
    ops: [max_inline_ops]edits_mod.SdfEdit = .{
        .{
            .operation = .subtract,
            .primitive = .{ .sphere = .{ .center = .{ 0.8, 2.6, 0.8 }, .radius = 1.25 } },
        },
        undefined,
        undefined,
        undefined,
    },
    cell_size: f32 = 0.5,
    chunk_cells: u32 = 16,
    view_radius: i32 = 3,
    lod_full: i32 = 1,
    lod_coarse: i32 = 2,
    sharp_edges: bool = true,
    max_mesh_jobs: u32 = 2,
    max_uploads: u32 = 2,

    pub fn appendOp(self: *Params, op: edits_mod.SdfEdit) void {
        if (self.op_count >= max_inline_ops) return;
        self.ops[self.op_count] = op;
        self.op_count += 1;
    }

    pub fn activeOps(self: *const Params) []const edits_mod.SdfEdit {
        return self.ops[0..@min(@as(usize, self.op_count), max_inline_ops)];
    }

    pub fn eql(self: Params, other: Params) bool {
        if (self.op_count != other.op_count or !primitiveEql(self.base, other.base)) return false;
        for (self.activeOps(), other.activeOps()) |a, b| {
            if (a.operation != b.operation or !primitiveEql(a.primitive, b.primitive)) return false;
        }
        return self.cell_size == other.cell_size and
            self.chunk_cells == other.chunk_cells and
            self.view_radius == other.view_radius and
            self.lod_full == other.lod_full and
            self.lod_coarse == other.lod_coarse and
            self.sharp_edges == other.sharp_edges and
            self.max_mesh_jobs == other.max_mesh_jobs and
            self.max_uploads == other.max_uploads;
    }
};

fn primitiveEql(a: edits_mod.SdfPrimitive, b: edits_mod.SdfPrimitive) bool {
    return std.meta.activeTag(a) == std.meta.activeTag(b) and switch (a) {
        .sphere => std.meta.eql(a.sphere, b.sphere),
        .box => std.meta.eql(a.box, b.box),
        .cylinder => std.meta.eql(a.cylinder, b.cylinder),
        .capsule => std.meta.eql(a.capsule, b.capsule),
        .torus => std.meta.eql(a.torus, b.torus),
    };
}

pub fn primitiveBounds(primitive: edits_mod.SdfPrimitive) struct { min: [3]f32, max: [3]f32 } {
    return switch (primitive) {
        .sphere => |sphere| .{
            .min = .{ sphere.center[0] - sphere.radius, sphere.center[1] - sphere.radius, sphere.center[2] - sphere.radius },
            .max = .{ sphere.center[0] + sphere.radius, sphere.center[1] + sphere.radius, sphere.center[2] + sphere.radius },
        },
        .box => |box| .{
            .min = .{ box.center[0] - box.half_extents[0], box.center[1] - box.half_extents[1], box.center[2] - box.half_extents[2] },
            .max = .{ box.center[0] + box.half_extents[0], box.center[1] + box.half_extents[1], box.center[2] + box.half_extents[2] },
        },
        .cylinder => |cylinder| .{
            .min = .{ cylinder.center[0] - cylinder.radius, cylinder.center[1] - cylinder.half_height, cylinder.center[2] - cylinder.radius },
            .max = .{ cylinder.center[0] + cylinder.radius, cylinder.center[1] + cylinder.half_height, cylinder.center[2] + cylinder.radius },
        },
        .capsule => |capsule| .{
            .min = .{
                @min(capsule.a[0], capsule.b[0]) - capsule.radius,
                @min(capsule.a[1], capsule.b[1]) - capsule.radius,
                @min(capsule.a[2], capsule.b[2]) - capsule.radius,
            },
            .max = .{
                @max(capsule.a[0], capsule.b[0]) + capsule.radius,
                @max(capsule.a[1], capsule.b[1]) + capsule.radius,
                @max(capsule.a[2], capsule.b[2]) + capsule.radius,
            },
        },
        .torus => |torus| .{
            .min = .{
                torus.center[0] - torus.major_radius - torus.minor_radius,
                torus.center[1] - torus.minor_radius,
                torus.center[2] - torus.major_radius - torus.minor_radius,
            },
            .max = .{
                torus.center[0] + torus.major_radius + torus.minor_radius,
                torus.center[1] + torus.minor_radius,
                torus.center[2] + torus.major_radius + torus.minor_radius,
            },
        },
    };
}

pub fn baseCells(params: Params) u32 {
    const n = @max(params.chunk_cells, 4);
    return @max(4, (n / 4) * 4);
}

pub fn cellsForLod(params: Params, lod: u8) u32 {
    const stride = lod_strides[@min(lod, lod_count - 1)];
    return @max(1, baseCells(params) / stride);
}

pub fn chunkExtent(params: Params) f32 {
    return @as(f32, @floatFromInt(baseCells(params))) * @max(params.cell_size, 0.05);
}

pub fn stepForLod(params: Params, lod: u8) f32 {
    const stride = @as(f32, @floatFromInt(lod_strides[@min(lod, lod_count - 1)]));
    return @max(params.cell_size, 0.05) * stride;
}

pub const ChunkCoord = struct {
    x: i32,
    y: i32,
    z: i32,

    pub fn eql(self: ChunkCoord, other: ChunkCoord) bool {
        return self.x == other.x and self.y == other.y and self.z == other.z;
    }
};

pub fn packCoord(coord: ChunkCoord) u64 {
    const mask: u64 = 0x1fffff;
    const x: u64 = @as(u32, @bitCast(coord.x)) & mask;
    const y: u64 = @as(u32, @bitCast(coord.y)) & mask;
    const z: u64 = @as(u32, @bitCast(coord.z)) & mask;
    return (x << 42) | (y << 21) | z;
}

fn signExtend21(value: u32) i32 {
    const bits: i32 = @bitCast((value & 0x1fffff) << 11);
    return bits >> 11;
}

pub fn unpackCoord(key: u64) ChunkCoord {
    const z: u32 = @truncate(key);
    const y: u32 = @truncate(key >> 21);
    const x: u32 = @truncate(key >> 42);
    return .{ .x = signExtend21(x), .y = signExtend21(y), .z = signExtend21(z) };
}

pub fn chunkCoordAt(point: [3]f32, params: Params) ChunkCoord {
    const extent = chunkExtent(params);
    return .{
        .x = @intFromFloat(@floor(point[0] / extent)),
        .y = @intFromFloat(@floor(point[1] / extent)),
        .z = @intFromFloat(@floor(point[2] / extent)),
    };
}

pub fn chunkOrigin(coord: ChunkCoord, params: Params) [3]f32 {
    const extent = chunkExtent(params);
    return .{
        @as(f32, @floatFromInt(coord.x)) * extent,
        @as(f32, @floatFromInt(coord.y)) * extent,
        @as(f32, @floatFromInt(coord.z)) * extent,
    };
}

pub fn cellDistanceSquared(a: ChunkCoord, b: ChunkCoord) i64 {
    const dx = @as(i64, a.x) - @as(i64, b.x);
    const dy = @as(i64, a.y) - @as(i64, b.y);
    const dz = @as(i64, a.z) - @as(i64, b.z);
    return dx * dx + dy * dy + dz * dz;
}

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

pub const Field = struct {
    params: Params,
    bounds_min: [3]f32,
    bounds_max: [3]f32,

    pub fn init(params: Params) Field {
        var bounds = primitiveBounds(params.base);
        for (params.activeOps()) |operation| {
            const op_bounds = primitiveBounds(operation.primitive);
            for (0..3) |axis| {
                bounds.min[axis] = @min(bounds.min[axis], op_bounds.min[axis]);
                bounds.max[axis] = @max(bounds.max[axis], op_bounds.max[axis]);
            }
        }
        const margin = @max(@max(params.cell_size, 0.05) * 4.0, 0.25);
        for (0..3) |axis| {
            bounds.min[axis] -= margin;
            bounds.max[axis] += margin;
        }
        return .{ .params = params, .bounds_min = bounds.min, .bounds_max = bounds.max };
    }

    pub fn distanceAt(self: *const Field, point: [3]f32) f32 {
        return self.distanceAndGradient(point).distance;
    }

    pub fn normalAt(self: *const Field, point: [3]f32) [3]f32 {
        const gradient = self.distanceAndGradient(point).gradient;
        const length = @sqrt(gradient[0] * gradient[0] + gradient[1] * gradient[1] + gradient[2] * gradient[2]);
        if (!(length > 0.000001) or !std.math.isFinite(length)) return .{ 0, 1, 0 };
        return .{ gradient[0] / length, gradient[1] / length, gradient[2] / length };
    }

    const Sample = struct { distance: f32, gradient: [3]f32 };

    fn distanceAndGradient(self: *const Field, point: [3]f32) Sample {
        var distance = self.params.base.distance(point);
        var gradient = self.params.base.gradient(point);
        for (self.params.activeOps()) |operation| {
            const primitive_distance = operation.primitive.distance(point);
            const primitive_gradient = operation.primitive.gradient(point);
            switch (operation.operation) {
                .union_ => if (primitive_distance < distance) {
                    distance = primitive_distance;
                    gradient = primitive_gradient;
                },
                .subtract => if (-primitive_distance > distance) {
                    distance = -primitive_distance;
                    gradient = .{ -primitive_gradient[0], -primitive_gradient[1], -primitive_gradient[2] };
                },
                .intersect => if (primitive_distance > distance) {
                    distance = primitive_distance;
                    gradient = primitive_gradient;
                },
            }
        }
        return .{ .distance = distance, .gradient = gradient };
    }

    pub fn chunkRange(self: *const Field) struct { min: ChunkCoord, max: ChunkCoord } {
        const extent = chunkExtent(self.params);
        return .{
            .min = .{
                .x = @intFromFloat(@floor(self.bounds_min[0] / extent)),
                .y = @intFromFloat(@floor(self.bounds_min[1] / extent)),
                .z = @intFromFloat(@floor(self.bounds_min[2] / extent)),
            },
            .max = .{
                .x = @intFromFloat(@floor(self.bounds_max[0] / extent)),
                .y = @intFromFloat(@floor(self.bounds_max[1] / extent)),
                .z = @intFromFloat(@floor(self.bounds_max[2] / extent)),
            },
        };
    }

    pub fn containsChunk(self: *const Field, coord: ChunkCoord) bool {
        const range = self.chunkRange();
        return coord.x >= range.min.x and coord.x <= range.max.x and
            coord.y >= range.min.y and coord.y <= range.max.y and
            coord.z >= range.min.z and coord.z <= range.max.z;
    }
};

pub const ChunkMesh = surface_nets.Mesh;

pub fn buildChunkMesh(allocator: Allocator, field: *const Field, coord: ChunkCoord, lod: u8) !ChunkMesh {
    return surface_nets.buildChunkMesh(Field, allocator, field, .{
        .origin = chunkOrigin(coord, field.params),
        .cell_size = stepForLod(field.params, lod),
        .cells = cellsForLod(field.params, lod),
        .sharp_edges = field.params.sharp_edges,
        .lod = lod,
    });
}

fn buildChunkMeshWithSeams(allocator: Allocator, field: *const Field, coord: ChunkCoord, lod: u8, focus: ChunkCoord) !ChunkMesh {
    var extend_low = [3]u32{ 0, 0, 0 };
    var extend_high = [3]u32{ 0, 0, 0 };
    if (lod > 0) {
        const offsets = [6]struct { delta: ChunkCoord, axis: usize, low: bool }{
            .{ .delta = .{ .x = -1, .y = 0, .z = 0 }, .axis = 0, .low = true },
            .{ .delta = .{ .x = 1, .y = 0, .z = 0 }, .axis = 0, .low = false },
            .{ .delta = .{ .x = 0, .y = -1, .z = 0 }, .axis = 1, .low = true },
            .{ .delta = .{ .x = 0, .y = 1, .z = 0 }, .axis = 1, .low = false },
            .{ .delta = .{ .x = 0, .y = 0, .z = -1 }, .axis = 2, .low = true },
            .{ .delta = .{ .x = 0, .y = 0, .z = 1 }, .axis = 2, .low = false },
        };
        for (offsets) |entry| {
            const neighbor = ChunkCoord{
                .x = coord.x + entry.delta.x,
                .y = coord.y + entry.delta.y,
                .z = coord.z + entry.delta.z,
            };
            if (!field.containsChunk(neighbor)) continue;
            if (!inView(neighbor, focus, field.params)) continue;
            if (lodAt(neighbor, focus, field.params) < lod) {
                if (entry.low) extend_low[entry.axis] = 1 else extend_high[entry.axis] = 1;
            }
        }
    }
    return surface_nets.buildChunkMesh(Field, allocator, field, .{
        .origin = chunkOrigin(coord, field.params),
        .cell_size = stepForLod(field.params, lod),
        .cells = cellsForLod(field.params, lod),
        .extend_low = extend_low,
        .extend_high = extend_high,
        .sharp_edges = field.params.sharp_edges,
        .lod = lod,
    });
}

pub const ReadyMesh = struct {
    coord: ChunkCoord,
    lod: u8,
    generation: u32,
    mesh: ChunkMesh,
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
    focus: ChunkCoord,
};

const WorkerResult = struct {
    coord: ChunkCoord,
    lod: u8,
    generation: u32,
    mesh: ?ChunkMesh = null,
};

fn runWorkerTask(task: WorkerTask) WorkerResult {
    const field = Field.init(task.params);
    const mesh = buildChunkMeshWithSeams(std.heap.page_allocator, &field, task.coord, task.lod, task.focus) catch return .{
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

pub const SdfStream = struct {
    allocator: Allocator,
    mesh_allocator: Allocator,
    params: Params,
    field: Field,
    focus: ChunkCoord = .{ .x = 0, .y = 0, .z = 0 },
    slots: std.AutoHashMapUnmanaged(u64, Slot) = .empty,
    queue: ArrayList(Job) = .empty,
    scratch_keys: ArrayList(u64) = .empty,
    pending_results: ArrayList(WorkerResult) = .empty,
    pool: ?*jobs.ThreadPool(WorkerTask, WorkerResult) = null,
    stats: StreamStats = .{},
    has_focus: bool = false,
    window_dirty: bool = true,

    pub fn init(allocator: Allocator, params: Params) SdfStream {
        return .{
            .allocator = allocator,
            .mesh_allocator = allocator,
            .params = params,
            .field = Field.init(params),
        };
    }

    pub fn initThreaded(allocator: Allocator, params: Params, worker_count: u32) !SdfStream {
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

    pub fn initPreferred(allocator: Allocator, params: Params) SdfStream {
        if (comptime jobs.worker_threads_supported) {
            if (initThreaded(allocator, params, 2)) |stream| return stream else |_| {}
        }
        return init(allocator, params);
    }

    pub fn deinit(self: *SdfStream) void {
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

    pub fn setParams(self: *SdfStream, params: Params) void {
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

    pub fn update(self: *SdfStream, focus_x: f32, focus_y: f32, focus_z: f32) void {
        const focus = chunkCoordAt(.{ focus_x, focus_y, focus_z }, self.params);
        if (self.has_focus and self.focus.eql(focus) and !self.window_dirty) return;
        self.focus = focus;
        self.has_focus = true;
        self.window_dirty = false;

        const range = self.field.chunkRange();
        self.scratch_keys.clearRetainingCapacity();
        var iterator = self.slots.keyIterator();
        while (iterator.next()) |key| {
            const coord = unpackCoord(key.*);
            if (!self.field.containsChunk(coord) or !inView(coord, focus, self.params)) {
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

        var cz = range.min.z;
        while (cz <= range.max.z) : (cz += 1) {
            var cy = range.min.y;
            while (cy <= range.max.y) : (cy += 1) {
                var cx = range.min.x;
                while (cx <= range.max.x) : (cx += 1) {
                    const coord = ChunkCoord{ .x = cx, .y = cy, .z = cz };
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
        }

        self.sortQueue();
        self.updateStats();
    }

    fn isQueued(self: *const SdfStream, coord: ChunkCoord, generation: u32) bool {
        for (self.queue.items) |job| {
            if (job.coord.eql(coord) and job.generation == generation) return true;
        }
        return false;
    }

    fn enqueueMissing(self: *SdfStream) void {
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

    fn sortQueue(self: *SdfStream) void {
        const Context = struct {
            focus: ChunkCoord,
            fn lessThan(context: @This(), a: Job, b: Job) bool {
                const da = cellDistanceSquared(a.coord, context.focus);
                const db = cellDistanceSquared(b.coord, context.focus);
                if (da != db) return da > db;
                if (a.coord.x != b.coord.x) return a.coord.x > b.coord.x;
                if (a.coord.y != b.coord.y) return a.coord.y > b.coord.y;
                return a.coord.z > b.coord.z;
            }
        };
        std.mem.sort(Job, self.queue.items, Context{ .focus = self.focus }, Context.lessThan);
    }

    fn collectThreadResults(self: *SdfStream) void {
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

    pub fn processJobs(self: *SdfStream, max_jobs: u32) u32 {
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
                    .focus = self.focus,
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
            const mesh = buildChunkMeshWithSeams(self.mesh_allocator, &self.field, job.coord, job.lod, self.focus) catch {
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

    pub fn takeReadyMeshes(self: *SdfStream, max_meshes: u32, out: *ArrayList(ReadyMesh)) void {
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
            if (slot.ready_mesh != null) self.scratch_keys.append(self.allocator, packCoord(slot.coord)) catch break;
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

    pub fn requeue(self: *SdfStream, coord: ChunkCoord) void {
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

    pub fn contains(self: *const SdfStream, coord: ChunkCoord) bool {
        return self.slots.contains(packCoord(coord));
    }

    pub fn slotLod(self: *const SdfStream, coord: ChunkCoord) ?u8 {
        const slot = self.slots.get(packCoord(coord)) orelse return null;
        return slot.target_lod;
    }

    pub fn slotGeneration(self: *const SdfStream, coord: ChunkCoord) ?u32 {
        const slot = self.slots.get(packCoord(coord)) orelse return null;
        return slot.generation;
    }

    pub fn busy(self: *const SdfStream) bool {
        if (self.pool) |pool| {
            if (pool.hasOutstanding()) return true;
        }
        if (self.queue.items.len > 0) return true;
        var iterator = self.slots.valueIterator();
        while (iterator.next()) |slot| {
            if (slot.ready_mesh != null) return true;
            if (slot.completed_generation != slot.generation or slot.completed_lod == null) return true;
        }
        return false;
    }

    fn updateStats(self: *SdfStream) void {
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

fn testParams() Params {
    return .{
        .base = .{ .box = .{ .center = .{ 0, 2, 0 }, .half_extents = .{ 2, 2, 2 } } },
        .op_count = 1,
        .ops = .{
            .{ .operation = .subtract, .primitive = .{ .sphere = .{ .center = .{ 0.8, 2.6, 0.8 }, .radius = 1.25 } } },
            undefined,
            undefined,
            undefined,
        },
        .cell_size = 0.5,
        .chunk_cells = 8,
        .view_radius = 4,
        .lod_full = 1,
        .lod_coarse = 2,
        .sharp_edges = true,
    };
}

test "sdf field combines base primitive, CSG operations, and anchored sparse edits" {
    var params = testParams();
    var field = Field.init(params);
    // Base box center (0,2,0), half 2; point outside cut sphere but inside box is solid.
    try testing.expect(field.distanceAt(.{ -1.5, 2.0, -1.5 }) < 0);
    // Point inside the subtracted sphere is carved out.
    try testing.expect(field.distanceAt(.{ 0.8, 2.6, 0.8 }) > 0);

    // Add a sparse union sphere anchored in local space; it stays when base size changes.
    params.appendOp(.{ .operation = .union_, .primitive = .{ .sphere = .{ .center = .{ 4.0, 2.0, 0 }, .radius = 1.0 } } });
    var with_edit = Field.init(params);
    try testing.expect(with_edit.distanceAt(.{ 4.0, 2.0, 0 }) < 0);
    params.base = .{ .box = .{ .center = .{ 0, 2, 0 }, .half_extents = .{ 1.0, 1.0, 1.0 } } };
    var resized = Field.init(params);
    try testing.expect(resized.distanceAt(.{ 3.5, 2.0, 0 }) < 0);
    // The carved sphere sample is still carved as the base shrinks away from it.
    try testing.expect(resized.distanceAt(.{ 0.8, 2.6, 0.8 }) > 0);
    const normal = resized.normalAt(.{ 4.0, 2.0, 0.0 });
    try testing.expectApproxEqAbs(@as(f32, 1.0), @sqrt(normal[0] * normal[0] + normal[1] * normal[1] + normal[2] * normal[2]), 0.001);
}

test "sdf extra primitives report signed distance and gradient on both sides" {
    const primitives = [_]edits_mod.SdfPrimitive{
        .{ .cylinder = .{ .center = .{ 0, 2, 0 }, .radius = 1.0, .half_height = 2.0 } },
        .{ .capsule = .{ .a = .{ 0, 0, 0 }, .b = .{ 0, 4, 0 }, .radius = 0.75 } },
        .{ .torus = .{ .center = .{ 0, 2, 0 }, .major_radius = 2.0, .minor_radius = 0.5 } },
    };
    const inside = [3][3]f32{ .{ 0, 2, 0 }, .{ 0, 2, 0 }, .{ 2, 2, 0 } };
    const outside = [3][3]f32{ .{ 1.5, 2, 0 }, .{ 1.5, 2, 0 }, .{ 0, 2, 0 } };
    for (primitives, 0..) |primitive, index| {
        try testing.expect(primitive.distance(inside[index]) < 0.0);
        try testing.expect(primitive.distance(outside[index]) > 0.0);
        const gradient = primitive.gradient(inside[index]);
        const length = @sqrt(gradient[0] * gradient[0] + gradient[1] * gradient[1] + gradient[2] * gradient[2]);
        try testing.expectApproxEqAbs(@as(f32, 1.0), length, 0.01);
    }
}

test "sdf chunk mesh has real geometry and sharp-edge mode adds split normals" {
    const params = testParams();
    const field = Field.init(params);
    const coord = ChunkCoord{ .x = 0, .y = 0, .z = 0 };
    var mesh = try buildChunkMesh(testing.allocator, &field, coord, 0);
    defer mesh.deinit(testing.allocator);
    try testing.expect(mesh.vertices.len > 0);
    try testing.expect(mesh.triangles > 0);
    var smooth_params = params;
    smooth_params.sharp_edges = false;
    const smooth_field = Field.init(smooth_params);
    var smooth = try buildChunkMesh(testing.allocator, &smooth_field, coord, 0);
    defer smooth.deinit(testing.allocator);
    try testing.expect(smooth.triangles > 0);
    try testing.expect(mesh.vertices.len >= smooth.vertices.len);
}

test "sdf lod bands use 3D squared chunk distance and coarse chunks overlap finer neighbours" {
    var params = testParams();
    params.lod_full = 1;
    params.lod_coarse = 2;
    const focus = ChunkCoord{ .x = 0, .y = 0, .z = 0 };
    try testing.expectEqual(@as(u8, 0), lodAt(.{ .x = 1, .y = 0, .z = 0 }, focus, params));
    try testing.expectEqual(@as(u8, 1), lodAt(.{ .x = 1, .y = 1, .z = 0 }, focus, params));
    try testing.expectEqual(@as(u8, 2), lodAt(.{ .x = 2, .y = 1, .z = 1 }, focus, params));

    var big = testParams();
    big.base = .{ .box = .{ .center = .{ 8, 4, 8 }, .half_extents = .{ 12, 4, 12 } } };
    big.op_count = 0;
    big.cell_size = 0.5;
    big.chunk_cells = 8; // chunk extent 4
    const big_field = Field.init(big);
    // Focus chunk (1,1,1); chunk (0,1,1) has distance^2=1 -> LOD0, chunk (0,1,0) distance^2=2 -> LOD1,
    // and the coarse chunk sits next to a finer chunk so it reaches one coarse cell into it.
    const coarse_coord = ChunkCoord{ .x = 0, .y = 1, .z = 0 };
    const coarse_focus = ChunkCoord{ .x = 1, .y = 1, .z = 1 };
    var coarse = try buildChunkMeshWithSeams(testing.allocator, &big_field, coarse_coord, 1, coarse_focus);
    defer coarse.deinit(testing.allocator);
    try testing.expect(coarse.triangles > 0);
    const nominal_max_x = chunkOrigin(coarse_coord, big)[0] + chunkExtent(big);
    try testing.expect(coarse.bounds_max[0] > nominal_max_x);
}

test "sdf stream fills a bounded window, budgets jobs/uploads, and rebuilds on params" {
    var params = testParams();
    params.chunk_cells = 8;
    params.view_radius = 4;
    var stream = SdfStream.init(testing.allocator, params);
    defer stream.deinit();
    stream.update(6, 4, 6);
    const initial_resident = stream.stats.resident;
    try testing.expect(initial_resident > 0);
    try testing.expect(stream.busy());
    var ready: ArrayList(ReadyMesh) = .empty;
    defer {
        for (ready.items) |*entry| entry.mesh.deinit(entry.allocator);
        ready.deinit(testing.allocator);
    }
    var frames: usize = 0;
    while (stream.busy() and frames < 300) : (frames += 1) {
        _ = stream.processJobs(1);
        stream.takeReadyMeshes(1, &ready);
        for (ready.items) |*entry| entry.mesh.deinit(entry.allocator);
        ready.clearRetainingCapacity();
    }
    try testing.expect(!stream.busy());
    try testing.expectEqual(@as(u64, initial_resident), stream.stats.mesh_builds);

    const builds_before = stream.stats.mesh_builds;
    var changed = params;
    changed.base = .{ .box = .{ .center = .{ 0, 2, 0 }, .half_extents = .{ 1.5, 2, 1.5 } } };
    stream.setParams(changed);
    try testing.expect(stream.busy());
    frames = 0;
    while (stream.busy() and frames < 300) : (frames += 1) {
        _ = stream.processJobs(2);
        stream.takeReadyMeshes(2, &ready);
        for (ready.items) |*entry| entry.mesh.deinit(entry.allocator);
        ready.clearRetainingCapacity();
    }
    try testing.expect(!stream.busy());
    try testing.expect(stream.stats.mesh_builds >= builds_before * 2);

    // Moving focus far outside the view radius evicts all bounded chunks.
    stream.update(4000, 4000, 4000);
    try testing.expectEqual(@as(u32, 0), stream.stats.resident);
    try testing.expect(!stream.busy());
}
