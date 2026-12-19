//! Project-defined, data-driven parametric model definitions.
//!
//! A `.lmdef` text file declares typed scalar parameters and a small generated node tree.
//! Files are ordinary project sources (`model = name = models/name.lmdef` in `loomis.project`)
//! parsed into an arena-owned definition whose context generator is registered with the model
//! expansion layer. Numeric attributes may be constants or parameter names.

const std = @import("std");
const model = @import("model.zig");

const Allocator = std.mem.Allocator;

pub const magic = "loomis_model_def";
pub const format_version = "1";

pub const NodeTemplate = struct {
    key: []const u8 = "",
    mesh: ?u64 = null,
    material: []const u8 = "default",
    visible: bool = true,
    position: [3][]const u8 = .{ "0", "0", "0" },
    scale: [3][]const u8 = .{ "1", "1", "1" },
    yaw: []const u8 = "0",
    tint: [4]f32 = .{ 0.72, 0.52, 0.88, 1.0 },
};

pub const ParsedDefinition = struct {
    arena: std.heap.ArenaAllocator,
    name: []const u8 = "",
    specs: []model.ParamSpec = &.{},
    nodes: []NodeTemplate = &.{},

    pub fn deinit(self: *ParsedDefinition) void {
        self.arena.deinit();
        self.* = undefined;
    }

    /// Build a `model.Definition` referencing this parsed definition as its opaque context.
    /// The ParsedDefinition must stay at a stable address for as long as the definition is used.
    pub fn definition(self: *ParsedDefinition) model.Definition {
        return .{
            .name = self.name,
            .specs = self.specs,
            .generate = unsupportedGenerate,
            .contextual_generate = generateFromContext,
            .context = self,
        };
    }
};

fn unsupportedGenerate(_: Allocator, _: model.Params) anyerror!model.GeneratedNode {
    return error.ContextualGeneratorRequired;
}

fn resolveScalar(expr: []const u8, params: model.Params) f32 {
    if (std.fmt.parseFloat(f32, expr)) |number| {
        return number;
    } else |_| {
        return @floatCast(params.float(expr));
    }
}

fn parseVec3(text: []const u8, arena: Allocator) ![3][]const u8 {
    var result: [3][]const u8 = .{ "0", "0", "0" };
    var count: usize = 0;
    var tokens = std.mem.splitScalar(u8, text, ',');
    while (tokens.next()) |raw| {
        const token = std.mem.trim(u8, raw, " \t");
        if (count >= 3) return error.TooManyVectorComponents;
        result[count] = try arena.dupe(u8, token);
        count += 1;
    }
    if (count != 3) return error.ExpectedThreeVectorComponents;
    return result;
}

fn parseVec4Floats(text: []const u8) ![4]f32 {
    var result: [4]f32 = .{ 1, 1, 1, 1 };
    var count: usize = 0;
    var tokens = std.mem.splitScalar(u8, text, ',');
    while (tokens.next()) |raw| {
        const token = std.mem.trim(u8, raw, " \t");
        if (count >= 4) return error.TooManyColorComponents;
        result[count] = std.fmt.parseFloat(f32, token) catch return error.InvalidColorComponent;
        count += 1;
    }
    if (count != 4) return error.ExpectedFourColorComponents;
    return result;
}

fn parseParam(specs: *std.ArrayList(model.ParamSpec), arena: Allocator, value: []const u8) !void {
    var tokens = std.mem.tokenizeAny(u8, value, " \t");
    const name = tokens.next() orelse return error.InvalidModelParam;
    const kind_text = tokens.next() orelse return error.InvalidModelParam;
    const default_text = tokens.next() orelse return error.InvalidModelParam;
    if (tokens.next() != null) return error.InvalidModelParam;
    const kind: model.ParamKind = if (std.mem.eql(u8, kind_text, "float"))
        .float
    else if (std.mem.eql(u8, kind_text, "int"))
        .int
    else if (std.mem.eql(u8, kind_text, "bool") or std.mem.eql(u8, kind_text, "boolean"))
        .boolean
    else
        return error.UnknownModelParamKind;
    const default: model.ParamValue = switch (kind) {
        .float => .{ .float = std.fmt.parseFloat(f64, default_text) catch return error.InvalidModelParamDefault },
        .int => .{ .int = std.fmt.parseInt(i64, default_text, 10) catch return error.InvalidModelParamDefault },
        .boolean => .{ .boolean = if (std.mem.eql(u8, default_text, "true") or std.mem.eql(u8, default_text, "1")) true else if (std.mem.eql(u8, default_text, "false") or std.mem.eql(u8, default_text, "0")) false else return error.InvalidModelParamDefault },
    };
    for (specs.items) |existing| {
        if (std.mem.eql(u8, existing.name, name)) return error.DuplicateModelParam;
    }
    try specs.append(arena, .{
        .name = try arena.dupe(u8, name),
        .kind = kind,
        .default = default,
    });
}

fn parseNode(nodes: *std.ArrayList(NodeTemplate), arena: Allocator, value: []const u8) !void {
    var tokens = std.mem.tokenizeAny(u8, value, " \t");
    const raw_key = tokens.next() orelse return error.InvalidModelNode;
    var node = NodeTemplate{
        .key = if (std.mem.eql(u8, raw_key, "@root")) "" else try arena.dupe(u8, raw_key),
        .material = try arena.dupe(u8, "default"),
    };
    while (tokens.next()) |token| {
        const equals = std.mem.indexOfScalar(u8, token, '=') orelse return error.InvalidModelNodeAttribute;
        const key = token[0..equals];
        const attr = token[equals + 1 ..];
        if (std.mem.eql(u8, key, "mesh")) {
            node.mesh = std.fmt.parseInt(u64, attr, 10) catch return error.InvalidModelNodeMesh;
        } else if (std.mem.eql(u8, key, "material")) {
            node.material = try arena.dupe(u8, attr);
        } else if (std.mem.eql(u8, key, "visible")) {
            if (std.mem.eql(u8, attr, "true") or std.mem.eql(u8, attr, "1")) {
                node.visible = true;
            } else if (std.mem.eql(u8, attr, "false") or std.mem.eql(u8, attr, "0")) {
                node.visible = false;
            } else return error.InvalidModelNodeVisible;
        } else if (std.mem.eql(u8, key, "position")) {
            node.position = try parseVec3(attr, arena);
        } else if (std.mem.eql(u8, key, "scale")) {
            node.scale = try parseVec3(attr, arena);
        } else if (std.mem.eql(u8, key, "yaw")) {
            node.yaw = try arena.dupe(u8, attr);
        } else if (std.mem.eql(u8, key, "tint")) {
            node.tint = try parseVec4Floats(attr);
        } else if (std.mem.eql(u8, key, "parent")) {
            if (!std.mem.eql(u8, attr, "root") and attr.len != 0) return error.UnsupportedModelNodeParent;
        } else {
            return error.UnknownModelNodeAttribute;
        }
    }
    for (nodes.items) |existing| {
        if (std.mem.eql(u8, existing.key, node.key)) return error.DuplicateModelNode;
    }
    try nodes.append(arena, node);
}

/// Parse a `.lmdef` source file. The returned structure owns all strings/specs/templates.
pub fn parse(backing_allocator: Allocator, bytes: []const u8) !ParsedDefinition {
    var arena = std.heap.ArenaAllocator.init(backing_allocator);
    errdefer arena.deinit();
    const allocator = arena.allocator();
    var name: []const u8 = "";
    var saw_header = false;
    var specs: std.ArrayList(model.ParamSpec) = .empty;
    var nodes: std.ArrayList(NodeTemplate) = .empty;

    var lines = std.mem.splitScalar(u8, bytes, '\n');
    while (lines.next()) |raw_line| {
        const comment = std.mem.indexOfScalar(u8, raw_line, '#') orelse raw_line.len;
        const line = std.mem.trim(u8, raw_line[0..comment], " \t\r");
        if (line.len == 0) continue;
        const equals = std.mem.indexOfScalar(u8, line, '=') orelse return error.InvalidModelDefLine;
        const key = std.mem.trim(u8, line[0..equals], " \t");
        const value = std.mem.trim(u8, line[equals + 1 ..], " \t");
        if (value.len == 0) return error.InvalidModelDefLine;
        if (std.mem.eql(u8, key, magic)) {
            if (!std.mem.eql(u8, value, format_version)) return error.UnsupportedModelDefVersion;
            saw_header = true;
        } else if (std.mem.eql(u8, key, "name")) {
            name = try allocator.dupe(u8, value);
        } else if (std.mem.eql(u8, key, "param")) {
            try parseParam(&specs, allocator, value);
        } else if (std.mem.eql(u8, key, "node")) {
            try parseNode(&nodes, allocator, value);
        } else {
            return error.UnknownModelDefKey;
        }
    }
    if (!saw_header) return error.MissingModelDefHeader;
    if (name.len == 0) return error.MissingModelDefName;
    if (nodes.items.len == 0) return error.MissingModelDefNodes;
    return .{
        .arena = arena,
        .name = name,
        .specs = try specs.toOwnedSlice(allocator),
        .nodes = try nodes.toOwnedSlice(allocator),
    };
}

fn buildNode(allocator: Allocator, template: NodeTemplate, params: model.Params) !model.GeneratedNode {
    var local = model.Transform{};
    for (0..3) |axis| {
        local.position[axis] = resolveScalar(template.position[axis], params);
        local.scale[axis] = resolveScalar(template.scale[axis], params);
    }
    local.rotation_degrees[1] = resolveScalar(template.yaw, params);
    var components: []const model.GeneratedComponent = &.{};
    if (template.mesh) |mesh_handle| {
        const tint = try allocator.alloc(f32, 4);
        tint[0] = template.tint[0];
        tint[1] = template.tint[1];
        tint[2] = template.tint[2];
        tint[3] = template.tint[3];
        const fields = try allocator.alloc(model.FieldValue, 3);
        fields[0] = .{ .name = "mesh", .value = .{ .u64 = mesh_handle } };
        fields[1] = .{ .name = "tint", .value = .{ .bytes = std.mem.sliceAsBytes(tint) } };
        fields[2] = .{ .name = "layer_mask", .value = .{ .u64 = 2 } };
        const component_slice = try allocator.alloc(model.GeneratedComponent, 1);
        component_slice[0] = .{ .name = "render.MeshInstance3D", .fields = fields };
        components = component_slice;
    }
    return .{
        .key = template.key,
        .local = local,
        .material = template.material,
        .visible = template.visible,
        .components = components,
    };
}

fn generateFromContext(allocator: Allocator, params: model.Params, context: ?*const anyopaque) anyerror!model.GeneratedNode {
    const parsed: *const ParsedDefinition = @ptrCast(@alignCast(context orelse return error.MissingModelDefinitionContext));
    var root_template: ?NodeTemplate = null;
    var child_count: usize = 0;
    for (parsed.nodes) |template| {
        if (template.key.len == 0) {
            root_template = template;
        } else {
            child_count += 1;
        }
    }
    const children = try allocator.alloc(model.GeneratedNode, child_count);
    var child_index: usize = 0;
    for (parsed.nodes) |template| {
        if (template.key.len == 0) continue;
        children[child_index] = try buildNode(allocator, template, params);
        child_index += 1;
    }
    if (root_template) |root| {
        var node = try buildNode(allocator, root, params);
        node.children = children;
        return node;
    }
    return .{
        .key = "",
        .material = "default",
        .children = children,
    };
}

const testing = std.testing;

test "project model definition file parses and generates parametric nodes" {
    const source =
        \\loomis_model_def = 1
        \\name = crate
        \\param = width float 1.5
        \\param = height float 0.7
        \\param = depth float 1.1
        \\node = @root mesh=1 material=wood scale=width,height,depth tint=0.72,0.52,0.88,1
        \\node = lid mesh=1 position=0,height,0 scale=width,0.1,depth
    ;
    var parsed = try parse(testing.allocator, source);
    defer parsed.deinit();
    try testing.expectEqualStrings("crate", parsed.name);
    try testing.expectEqual(@as(usize, 3), parsed.specs.len);
    var definition = parsed.definition();
    const assignments = [_]model.ParamAssignment{
        .{ .name = "width", .value = .{ .float = 2.0 } },
        .{ .name = "height", .value = .{ .float = 0.5 } },
        .{ .name = "depth", .value = .{ .float = 1.25 } },
    };
    var document = model.Document.init(testing.allocator);
    defer document.deinit();
    try document.addInstance(@import("core/id.zig").Id.fromWords(1, 1), &definition, &assignments);
    var resolved = try model.expand(testing.allocator, &document, &.{definition});
    defer resolved.deinit();
    try testing.expectEqual(@as(usize, 2), resolved.nodes.len);
    const root = resolved.find(@import("core/id.zig").Id.fromWords(1, 1), "").?;
    try testing.expectApproxEqAbs(@as(f32, 2.0), root.local.scale[0], 0.001);
    try testing.expectApproxEqAbs(@as(f32, 0.5), root.local.scale[1], 0.001);
    try testing.expectEqual(@as(usize, 1), root.components.len);
    const lid = resolved.find(@import("core/id.zig").Id.fromWords(1, 1), "lid").?;
    try testing.expectApproxEqAbs(@as(f32, 0.5), lid.local.position[1], 0.001);
}
