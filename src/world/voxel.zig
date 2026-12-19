//! Chunked procedural voxel volumes with sparse voxel edits, greedy face merging,
//! chunk padding, distance LOD, cancellation, and budgeted streaming.
//!
//! Only entities carrying `render.Voxel3D` are voxelized. Chunks own a fixed world extent at
//! every LOD; coarser levels increase voxel size and reduce cells per axis. Boundary face
//! queries use a one-cell padding ring around each chunk, so shared faces are culled without
//! cracks. Coarse chunks extend one coarse voxel into finer neighbours to overlap LOD seams.

const std = @import("std");
const edits_mod = @import("../edits.zig");
const types = @import("../render/types.zig");
const mesh_data = @import("../render/mesh.zig");
const jobs = @import("jobs.zig");

const Allocator = std.mem.Allocator;
const ArrayList = std.ArrayList;
const Vertex = types.Vertex;
const Color = types.Color;

pub const max_inline_edits = 4;
pub const lod_count: usize = 3;
pub const lod_strides = [_]u32{ 1, 2, 4 };

pub const Params = struct {
    shape: u32 = 1, // 0 sphere, 1 box
    size: f32 = 2.0,
    center: [3]f32 = .{ 0, 2, 0 },
    voxel_size: f32 = 0.5,
    chunk_voxels: u32 = 8,
    view_radius: i32 = 4,
    lod_full: i32 = 2,
    lod_coarse: i32 = 4,
    greedy: bool = true,
    max_mesh_jobs: u32 = 2,
    max_uploads: u32 = 2,
    edit_count: u8 = 0,
    edits: [max_inline_edits]edits_mod.VoxelChange = .{ undefined, undefined, undefined, undefined },

    pub fn appendEdit(self: *Params, change: edits_mod.VoxelChange) void {
        if (self.edit_count >= max_inline_edits) return;
        self.edits[self.edit_count] = change;
        self.edit_count += 1;
    }

    pub fn activeEdits(self: *const Params) []const edits_mod.VoxelChange {
        return self.edits[0..@min(@as(usize, self.edit_count), max_inline_edits)];
    }

    pub fn eql(self: Params, other: Params) bool {
        if (self.shape != other.shape or self.size != other.size or
            !std.meta.eql(self.center, other.center) or self.voxel_size != other.voxel_size or
            self.chunk_voxels != other.chunk_voxels or self.view_radius != other.view_radius or
            self.lod_full != other.lod_full or self.lod_coarse != other.lod_coarse or
            self.greedy != other.greedy or self.max_mesh_jobs != other.max_mesh_jobs or
            self.max_uploads != other.max_uploads or self.edit_count != other.edit_count)
        {
            return false;
        }
        for (self.activeEdits(), other.activeEdits()) |a, b| {
            if (!std.meta.eql(a, b)) return false;
        }
        return true;
    }
};

pub fn baseCells(params: Params) u32 {
    const n = @max(params.chunk_voxels, 4);
    return @max(4, (n / 4) * 4);
}

pub fn cellsForLod(params: Params, lod: u8) u32 {
    const stride = lod_strides[@min(lod, lod_count - 1)];
    return @max(1, baseCells(params) / stride);
}

pub fn chunkExtent(params: Params) f32 {
    return @as(f32, @floatFromInt(baseCells(params))) * @max(params.voxel_size, 0.05);
}

pub fn stepForLod(params: Params, lod: u8) f32 {
    const stride = @as(f32, @floatFromInt(lod_strides[@min(lod, lod_count - 1)]));
    return @max(params.voxel_size, 0.05) * stride;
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
    if (distance_squared <= @as(i64, full) * @as(i64, full)) return 0;
    if (distance_squared <= @as(i64, coarse) * @as(i64, coarse)) return 1;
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
        const half = @max(params.size, 0.05) + @max(params.voxel_size, 0.05) * 2.0;
        return .{
            .params = params,
            .bounds_min = .{ params.center[0] - half, params.center[1] - half, params.center[2] - half },
            .bounds_max = .{ params.center[0] + half, params.center[1] + half, params.center[2] + half },
        };
    }

    fn baseSolid(self: *const Field, point: [3]f32) bool {
        return switch (self.params.shape) {
            0 => blk: {
                var sum: f32 = 0;
                for (0..3) |axis| {
                    const delta = point[axis] - self.params.center[axis];
                    sum += delta * delta;
                }
                break :blk sum <= self.params.size * self.params.size;
            },
            else => blk: {
                for (0..3) |axis| {
                    if (@abs(point[axis] - self.params.center[axis]) > self.params.size) break :blk false;
                }
                break :blk true;
            },
        };
    }

    pub fn sampleAt(self: *const Field, point: [3]f32) edits_mod.VoxelSample {
        const sample = edits_mod.VoxelSample{ .solid = self.baseSolid(point), .material = 0 };
        const h = @max(self.params.voxel_size, 0.05);
        const ix: i32 = @intFromFloat(@floor(point[0] / h));
        const iy: i32 = @intFromFloat(@floor(point[1] / h));
        const iz: i32 = @intFromFloat(@floor(point[2] / h));
        return edits_mod.applyVoxelChangeList(sample, self.params.activeEdits(), ix, iy, iz);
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

pub const BuildParams = struct {
    origin: [3]f32,
    step: f32,
    cells: u32,
    extend_low: [3]u32 = .{ 0, 0, 0 },
    extend_high: [3]u32 = .{ 0, 0, 0 },
    greedy: bool = true,
    lod: u8 = 0,
};

pub const Mesh = struct {
    vertices: []Vertex,
    indices: []u32,
    bounds_min: [3]f32,
    bounds_max: [3]f32,
    triangles: u32,
    lod: u8 = 0,

    pub fn deinit(self: *Mesh, allocator: Allocator) void {
        allocator.free(self.vertices);
        allocator.free(self.indices);
        self.* = undefined;
    }

    pub fn data(self: *const Mesh) mesh_data.MeshData {
        return .{ .vertices = self.vertices, .indices = self.indices };
    }
};

fn faceColor(material: u16, normal: [3]f32, height: f32) Color {
    const base = if (material == 0)
        [3]f32{ 0.34, 0.48, 0.27 }
    else blk: {
        var hash: u32 = @as(u32, material) *% 2654435761;
        hash ^= hash >> 16;
        const palette = [5][3]f32{
            .{ 0.67, 0.55, 0.36 },
            .{ 0.56, 0.38, 0.29 },
            .{ 0.43, 0.48, 0.54 },
            .{ 0.79, 0.68, 0.33 },
            .{ 0.52, 0.32, 0.56 },
        };
        break :blk palette[hash % palette.len];
    };
    const shade: f32 = if (normal[1] > 0.5) 1.0 else if (normal[1] < -0.5) 0.55 else if (@abs(normal[0]) > 0.5) 0.82 else 0.72;
    const height_lift = std.math.clamp((height + 2.0) * 0.02, -0.08, 0.08);
    return .{
        .r = std.math.clamp(base[0] * shade + height_lift, 0.0, 1.0),
        .g = std.math.clamp(base[1] * shade + height_lift, 0.0, 1.0),
        .b = std.math.clamp(base[2] * shade + height_lift, 0.0, 1.0),
        .a = 1.0,
    };
}

fn addQuad(
    allocator: Allocator,
    vertices: *ArrayList(Vertex),
    indices: *ArrayList(u32),
    bounds_min: *[3]f32,
    bounds_max: *[3]f32,
    axis: usize,
    positive: bool,
    plane: f32,
    u_axis: usize,
    v_axis: usize,
    min_u: f32,
    max_u: f32,
    min_v: f32,
    max_v: f32,
    material: u16,
) !void {
    var normal = [3]f32{ 0, 0, 0 };
    normal[axis] = if (positive) 1.0 else -1.0;
    const color = faceColor(material, normal, plane);
    var p00 = [3]f32{ 0, 0, 0 };
    var p10 = [3]f32{ 0, 0, 0 };
    var p01 = [3]f32{ 0, 0, 0 };
    var p11 = [3]f32{ 0, 0, 0 };
    for ([_]struct { p: *[3]f32, u: f32, v: f32 }{
        .{ .p = &p00, .u = min_u, .v = min_v },
        .{ .p = &p10, .u = max_u, .v = min_v },
        .{ .p = &p01, .u = min_u, .v = max_v },
        .{ .p = &p11, .u = max_u, .v = max_v },
    }) |corner| {
        corner.p[axis] = plane;
        corner.p[u_axis] = corner.u;
        corner.p[v_axis] = corner.v;
        for (0..3) |i| {
            bounds_min[i] = @min(bounds_min[i], corner.p[i]);
            bounds_max[i] = @max(bounds_max[i], corner.p[i]);
        }
    }
    const start: u32 = @intCast(vertices.items.len);
    try vertices.appendSlice(allocator, &.{
        .{ .position = p00, .normal = normal, .uv = .{ 0, 0 }, .color = color },
        .{ .position = p10, .normal = normal, .uv = .{ max_u - min_u, 0 }, .color = color },
        .{ .position = p11, .normal = normal, .uv = .{ max_u - min_u, max_v - min_v }, .color = color },
        .{ .position = p01, .normal = normal, .uv = .{ 0, max_v - min_v }, .color = color },
    });
    if (positive) {
        try indices.appendSlice(allocator, &.{ start, start + 1, start + 2, start, start + 2, start + 3 });
    } else {
        try indices.appendSlice(allocator, &.{ start, start + 2, start + 1, start, start + 3, start + 2 });
    }
}

pub fn buildChunkMesh(allocator: Allocator, field: *const Field, build: BuildParams) !Mesh {
    const step = @max(build.step, 0.001);
    const nominal: u32 = @max(build.cells, 1);
    const owned = [3]usize{
        @as(usize, nominal) + @as(usize, build.extend_low[0]) + @as(usize, build.extend_high[0]),
        @as(usize, nominal) + @as(usize, build.extend_low[1]) + @as(usize, build.extend_high[1]),
        @as(usize, nominal) + @as(usize, build.extend_low[2]) + @as(usize, build.extend_high[2]),
    };
    const origin_adj = [3]f32{
        build.origin[0] - @as(f32, @floatFromInt(build.extend_low[0])) * step,
        build.origin[1] - @as(f32, @floatFromInt(build.extend_low[1])) * step,
        build.origin[2] - @as(f32, @floatFromInt(build.extend_low[2])) * step,
    };

    const grid = [3]usize{ owned[0] + 2, owned[1] + 2, owned[2] + 2 };
    const samples = try allocator.alloc(edits_mod.VoxelSample, grid[0] * grid[1] * grid[2]);
    defer allocator.free(samples);
    for (0..grid[2]) |gz| {
        for (0..grid[1]) |gy| {
            for (0..grid[0]) |gx| {
                const cell = [3]f32{
                    origin_adj[0] + (@as(f32, @floatFromInt(gx)) - 0.5) * step,
                    origin_adj[1] + (@as(f32, @floatFromInt(gy)) - 0.5) * step,
                    origin_adj[2] + (@as(f32, @floatFromInt(gz)) - 0.5) * step,
                };
                samples[(gz * grid[1] + gy) * grid[0] + gx] = field.sampleAt(cell);
            }
        }
    }

    var vertices: ArrayList(Vertex) = .empty;
    errdefer vertices.deinit(allocator);
    var indices: ArrayList(u32) = .empty;
    errdefer indices.deinit(allocator);
    var bounds_min = [3]f32{ std.math.inf(f32), std.math.inf(f32), std.math.inf(f32) };
    var bounds_max = [3]f32{ -std.math.inf(f32), -std.math.inf(f32), -std.math.inf(f32) };

    const max_mask = @max(owned[0] * owned[1], @max(owned[1] * owned[2], owned[0] * owned[2]));
    const mask = try allocator.alloc(u32, @max(max_mask, 1));
    defer allocator.free(mask);

    const Sample = struct {
        fn at(samples_slice: []const edits_mod.VoxelSample, grid_dims: [3]usize, c: [3]i32) edits_mod.VoxelSample {
            const gx: usize = @intCast(c[0] + 1);
            const gy: usize = @intCast(c[1] + 1);
            const gz: usize = @intCast(c[2] + 1);
            return samples_slice[(gz * grid_dims[1] + gy) * grid_dims[0] + gx];
        }
    };

    for (0..3) |axis| {
        const u_axis = (axis + 1) % 3;
        const v_axis = (axis + 2) % 3;
        const u_size = owned[u_axis];
        const v_size = owned[v_axis];
        const axis_size = owned[axis];
        for ([_]bool{ false, true }) |positive| {
            const dir: i32 = if (positive) 1 else -1;
            for (0..axis_size) |slice| {
                @memset(mask[0 .. u_size * v_size], 0);
                for (0..v_size) |v| {
                    for (0..u_size) |u| {
                        var cell = [3]i32{ 0, 0, 0 };
                        cell[axis] = @intCast(slice);
                        cell[u_axis] = @intCast(u);
                        cell[v_axis] = @intCast(v);
                        const current = Sample.at(samples, grid, cell);
                        if (!current.solid) continue;
                        cell[axis] += dir;
                        const neighbor = Sample.at(samples, grid, cell);
                        if (neighbor.solid) continue;
                        mask[v * u_size + u] = @as(u32, current.material) + 1;
                    }
                }

                const plane = origin_adj[axis] + (@as(f32, @floatFromInt(slice)) + if (positive) @as(f32, 1.0) else @as(f32, 0.0)) * step;
                if (build.greedy) {
                    var v: usize = 0;
                    while (v < v_size) : (v += 1) {
                        var u: usize = 0;
                        while (u < u_size) {
                            const value = mask[v * u_size + u];
                            if (value == 0) {
                                u += 1;
                                continue;
                            }
                            var width: usize = 1;
                            while (u + width < u_size and mask[v * u_size + u + width] == value) width += 1;
                            var height: usize = 1;
                            while (v + height < v_size) : (height += 1) {
                                var row_matches = true;
                                for (0..width) |du| {
                                    if (mask[(v + height) * u_size + u + du] != value) {
                                        row_matches = false;
                                        break;
                                    }
                                }
                                if (!row_matches) break;
                            }
                            for (0..height) |dv| {
                                for (0..width) |du| mask[(v + dv) * u_size + u + du] = 0;
                            }
                            const min_u = origin_adj[u_axis] + @as(f32, @floatFromInt(u)) * step;
                            const max_u = min_u + @as(f32, @floatFromInt(width)) * step;
                            const min_v = origin_adj[v_axis] + @as(f32, @floatFromInt(v)) * step;
                            const max_v = min_v + @as(f32, @floatFromInt(height)) * step;
                            try addQuad(allocator, &vertices, &indices, &bounds_min, &bounds_max, axis, positive, plane, u_axis, v_axis, min_u, max_u, min_v, max_v, @intCast(value - 1));
                            u += width;
                        }
                    }
                } else {
                    for (0..v_size) |v| {
                        for (0..u_size) |u| {
                            const value = mask[v * u_size + u];
                            if (value == 0) continue;
                            const min_u = origin_adj[u_axis] + @as(f32, @floatFromInt(u)) * step;
                            const min_v = origin_adj[v_axis] + @as(f32, @floatFromInt(v)) * step;
                            try addQuad(allocator, &vertices, &indices, &bounds_min, &bounds_max, axis, positive, plane, u_axis, v_axis, min_u, min_u + step, min_v, min_v + step, @intCast(value - 1));
                        }
                    }
                }
            }
        }
    }

    // Cheap vertex ambient occlusion: darken corners where solid voxels crowd the air layer
    // just outside a face. Flat faces stay unoccluded; corners near walls/crevices darken.
    for (vertices.items) |*vertex| {
        const normal = vertex.normal;
        const normal_axis: usize = if (@abs(normal[0]) > 0.5) 0 else if (@abs(normal[1]) > 0.5) 1 else 2;
        const t1_axis = (normal_axis + 1) % 3;
        const t2_axis = (normal_axis + 2) % 3;
        const probe_base = [3]f32{
            vertex.position[0] + normal[0] * step * 0.25,
            vertex.position[1] + normal[1] * step * 0.25,
            vertex.position[2] + normal[2] * step * 0.25,
        };
        var occluders: f32 = 0;
        for ([_][2]i32{ .{ -1, -1 }, .{ 0, -1 }, .{ 1, -1 }, .{ -1, 0 }, .{ 1, 0 }, .{ -1, 1 }, .{ 0, 1 }, .{ 1, 1 } }) |offset| {
            var probe = probe_base;
            probe[t1_axis] += @as(f32, @floatFromInt(offset[0])) * step * 0.55;
            probe[t2_axis] += @as(f32, @floatFromInt(offset[1])) * step * 0.55;
            if (field.sampleAt(probe).solid) occluders += 1.0;
        }
        const ao = 1.0 - 0.28 * (occluders / 8.0);
        vertex.color.r = std.math.clamp(vertex.color.r * ao, 0.0, 1.0);
        vertex.color.g = std.math.clamp(vertex.color.g * ao, 0.0, 1.0);
        vertex.color.b = std.math.clamp(vertex.color.b * ao, 0.0, 1.0);
    }

    const owned_vertices = try vertices.toOwnedSlice(allocator);
    const owned_indices = try indices.toOwnedSlice(allocator);
    return .{
        .vertices = owned_vertices,
        .indices = owned_indices,
        .bounds_min = bounds_min,
        .bounds_max = bounds_max,
        .triangles = @intCast(owned_indices.len / 3),
        .lod = build.lod,
    };
}

pub fn buildChunkMeshForLod(allocator: Allocator, field: *const Field, coord: ChunkCoord, lod: u8) !Mesh {
    return buildChunkMesh(allocator, field, .{
        .origin = chunkOrigin(coord, field.params),
        .step = stepForLod(field.params, lod),
        .cells = cellsForLod(field.params, lod),
        .greedy = field.params.greedy,
        .lod = lod,
    });
}

fn buildChunkMeshWithSeams(allocator: Allocator, field: *const Field, coord: ChunkCoord, lod: u8, focus: ChunkCoord) !Mesh {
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
    return buildChunkMesh(allocator, field, .{
        .origin = chunkOrigin(coord, field.params),
        .step = stepForLod(field.params, lod),
        .cells = cellsForLod(field.params, lod),
        .extend_low = extend_low,
        .extend_high = extend_high,
        .greedy = field.params.greedy,
        .lod = lod,
    });
}

pub const ReadyMesh = struct {
    coord: ChunkCoord,
    lod: u8,
    generation: u32,
    mesh: Mesh,
    allocator: Allocator,
};

const Slot = struct {
    coord: ChunkCoord,
    generation: u32 = 1,
    target_lod: u8 = 0,
    ready_mesh: ?Mesh = null,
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
    mesh: ?Mesh = null,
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

pub const VoxelStream = struct {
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

    pub fn init(allocator: Allocator, params: Params) VoxelStream {
        return .{
            .allocator = allocator,
            .mesh_allocator = allocator,
            .params = params,
            .field = Field.init(params),
        };
    }

    pub fn initThreaded(allocator: Allocator, params: Params, worker_count: u32) !VoxelStream {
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

    pub fn initPreferred(allocator: Allocator, params: Params) VoxelStream {
        if (comptime jobs.worker_threads_supported) {
            if (initThreaded(allocator, params, 2)) |stream| return stream else |_| {}
        }
        return init(allocator, params);
    }

    pub fn deinit(self: *VoxelStream) void {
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

    pub fn setParams(self: *VoxelStream, params: Params) void {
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

    pub fn update(self: *VoxelStream, focus_x: f32, focus_y: f32, focus_z: f32) void {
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

    fn isQueued(self: *const VoxelStream, coord: ChunkCoord, generation: u32) bool {
        for (self.queue.items) |job| {
            if (job.coord.eql(coord) and job.generation == generation) return true;
        }
        return false;
    }

    fn enqueueMissing(self: *VoxelStream) void {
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

    fn sortQueue(self: *VoxelStream) void {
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

    fn collectThreadResults(self: *VoxelStream) void {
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

    pub fn processJobs(self: *VoxelStream, max_jobs: u32) u32 {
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

    pub fn takeReadyMeshes(self: *VoxelStream, max_meshes: u32, out: *ArrayList(ReadyMesh)) void {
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
            out.append(self.allocator, .{ .coord = slot.coord, .lod = mesh.lod, .generation = slot.generation, .mesh = mesh, .allocator = self.mesh_allocator }) catch {
                var owned_mesh = mesh;
                owned_mesh.deinit(self.mesh_allocator);
                continue;
            };
            self.stats.uploads_taken += 1;
            taken += 1;
        }
        self.updateStats();
    }

    pub fn requeue(self: *VoxelStream, coord: ChunkCoord) void {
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

    pub fn contains(self: *const VoxelStream, coord: ChunkCoord) bool {
        return self.slots.contains(packCoord(coord));
    }

    pub fn slotGeneration(self: *const VoxelStream, coord: ChunkCoord) ?u32 {
        const slot = self.slots.get(packCoord(coord)) orelse return null;
        return slot.generation;
    }

    pub fn busy(self: *const VoxelStream) bool {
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

    fn updateStats(self: *VoxelStream) void {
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
        .shape = 1,
        .size = 2.0,
        .center = .{ 0, 2, 0 },
        .voxel_size = 0.5,
        .chunk_voxels = 8,
        .view_radius = 4,
        .lod_full = 1,
        .lod_coarse = 2,
    };
}

test "voxel greedy meshing merges flat faces and culls internal faces" {
    var params = testParams();
    params.shape = 1;
    params.size = 1.0;
    params.center = .{ 1, 1, 1 };
    params.voxel_size = 1.0;
    params.chunk_voxels = 4;
    const field = Field.init(params);
    // A 2x2x2 solid block at cells [0..2)^3: six faces merge to six quads = 12 triangles.
    var mesh = try buildChunkMesh(testing.allocator, &field, .{
        .origin = .{ 0, 0, 0 },
        .step = 1.0,
        .cells = 4,
        .greedy = true,
    });
    defer mesh.deinit(testing.allocator);
    try testing.expectEqual(@as(u32, 12), mesh.triangles);

    var nongreedy = try buildChunkMesh(testing.allocator, &field, .{
        .origin = .{ 0, 0, 0 },
        .step = 1.0,
        .cells = 4,
        .greedy = false,
    });
    defer nongreedy.deinit(testing.allocator);
    try testing.expect(nongreedy.triangles > mesh.triangles);
}

test "voxel sparse edits stay anchored when base parameters change" {
    var params = testParams();
    // Carve an LOD0 voxel at (2,2,2) corresponding to center (1.25,1.25,1.25).
    params.appendEdit(.{ .x = 2, .y = 2, .z = 2, .solid = false, .material = 0 });
    const field = Field.init(params);
    try testing.expect(!field.sampleAt(.{ 1.25, 1.25, 1.25 }).solid);
    try testing.expect(field.sampleAt(.{ 0.75, 0.75, 0.75 }).solid);
    var resized = params;
    resized.size = 3.0;
    const resized_field = Field.init(resized);
    try testing.expect(!resized_field.sampleAt(.{ 1.25, 1.25, 1.25 }).solid);
    try testing.expect(resized_field.sampleAt(.{ 2.25, 2.25, 2.25 }).solid);
}

test "voxel stream fills a window, budgets jobs/uploads, and cancels stale jobs" {
    var params = testParams();
    var stream = VoxelStream.init(testing.allocator, params);
    defer stream.deinit();
    stream.update(6, 4, 6);
    const resident = stream.stats.resident;
    try testing.expect(resident > 0);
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
    try testing.expectEqual(@as(u64, resident), stream.stats.mesh_builds);

    const before = stream.stats.mesh_builds;
    params.size = 1.5;
    stream.setParams(params);
    try testing.expect(stream.busy());
    frames = 0;
    while (stream.busy() and frames < 300) : (frames += 1) {
        _ = stream.processJobs(2);
        stream.takeReadyMeshes(2, &ready);
        for (ready.items) |*entry| entry.mesh.deinit(entry.allocator);
        ready.clearRetainingCapacity();
    }
    try testing.expect(!stream.busy());
    try testing.expect(stream.stats.mesh_builds >= before * 2);

    stream.update(1000, 1000, 1000);
    try testing.expectEqual(@as(u32, 0), stream.stats.resident);
    try testing.expect(!stream.busy());
}

test "voxel coarse chunks overlap a finer neighbour" {
    var params = testParams();
    params.shape = 1;
    params.size = 8.5;
    params.center = .{ 4.5, 4.5, 4.5 }; // box [-4, 13]^3
    params.voxel_size = 0.5;
    params.chunk_voxels = 8; // extent 4
    const field = Field.init(params);
    const coarse_coord = ChunkCoord{ .x = 2, .y = 1, .z = 0 }; // x 8..12
    const focus = ChunkCoord{ .x = 3, .y = 1, .z = 1 }; // coarse LOD1, +x neighbour LOD0
    var mesh = try buildChunkMeshWithSeams(testing.allocator, &field, coarse_coord, 1, focus);
    defer mesh.deinit(testing.allocator);
    try testing.expect(mesh.triangles > 0);
    const nominal_max_x = chunkOrigin(coarse_coord, params)[0] + chunkExtent(params);
    try testing.expect(mesh.bounds_max[0] > nominal_max_x);
}
