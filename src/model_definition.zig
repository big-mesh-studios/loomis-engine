//! Project-defined, data-driven parametric model definitions.
//!
//! A `.lmdef` text file declares typed scalar parameters and a small generated node tree.
//! Files are ordinary project sources (`model = name = models/name.lmdef` in `loomis.project`)
//! parsed into an arena-owned definition whose context generator is registered with the model
//! expansion layer. Numeric/Boolean attributes may be constants, parameter names, or arithmetic
//! expressions (`+ - * /`, parentheses, and a few numeric functions). Nodes may declare a
//! `parent=<key>` to build nested generated hierarchies, or attach to the root (`parent=root`).

const std = @import("std");
const model = @import("model.zig");
const versioning = @import("versioning.zig");

const Allocator = std.mem.Allocator;

pub const magic = "loomis_model_def";
pub const format_version = "1";

pub const NodeTemplate = struct {
    key: []const u8 = "",
    parent: []const u8 = "",
    mesh: ?[]const u8 = null,
    material: []const u8 = "default",
    visible: []const u8 = "true",
    position: [3][]const u8 = .{ "0", "0", "0" },
    scale: [3][]const u8 = .{ "1", "1", "1" },
    yaw: []const u8 = "0",
    pitch: []const u8 = "0",
    roll: []const u8 = "0",
    tint: [4][]const u8 = .{ "0.72", "0.52", "0.88", "1" },
    layer_mask: []const u8 = "2",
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

const ExprError = error{
    InvalidModelExpression,
    ModelExpressionDivisionByZero,
    UnknownModelExpressionFunction,
    UnknownModelParam,
};

const ExprParser = struct {
    expr: []const u8,
    params: model.Params,
    index: usize = 0,

    fn parse(self: *ExprParser) !f32 {
        const value = try self.parseAddSub();
        self.skipSpaces();
        if (self.index != self.expr.len or !std.math.isFinite(value)) return error.InvalidModelExpression;
        return @floatCast(value);
    }

    fn skipSpaces(self: *ExprParser) void {
        while (self.index < self.expr.len and (self.expr[self.index] == ' ' or self.expr[self.index] == '\t')) self.index += 1;
    }

    fn parseAddSub(self: *ExprParser) ExprError!f64 {
        var value = try self.parseTerm();
        while (true) {
            self.skipSpaces();
            if (self.index >= self.expr.len) break;
            const operator = self.expr[self.index];
            if (operator != '+' and operator != '-') break;
            self.index += 1;
            const right = try self.parseTerm();
            if (operator == '+') value += right else value -= right;
        }
        return value;
    }

    fn parseTerm(self: *ExprParser) ExprError!f64 {
        var value = try self.parseUnary();
        while (true) {
            self.skipSpaces();
            if (self.index >= self.expr.len) break;
            const operator = self.expr[self.index];
            if (operator != '*' and operator != '/') break;
            self.index += 1;
            const right = try self.parseUnary();
            if (operator == '*') {
                value *= right;
            } else {
                if (right == 0.0) return error.ModelExpressionDivisionByZero;
                value /= right;
            }
        }
        return value;
    }

    fn parseUnary(self: *ExprParser) ExprError!f64 {
        self.skipSpaces();
        if (self.index < self.expr.len) {
            if (self.expr[self.index] == '+') {
                self.index += 1;
                return self.parseUnary();
            }
            if (self.expr[self.index] == '-') {
                self.index += 1;
                return -(try self.parseUnary());
            }
        }
        return self.parsePrimary();
    }

    fn parsePrimary(self: *ExprParser) ExprError!f64 {
        self.skipSpaces();
        if (self.index >= self.expr.len) return error.InvalidModelExpression;
        const character = self.expr[self.index];
        if (character == '(') {
            self.index += 1;
            const value = try self.parseAddSub();
            self.skipSpaces();
            if (self.index >= self.expr.len or self.expr[self.index] != ')') return error.InvalidModelExpression;
            self.index += 1;
            return value;
        }
        if (std.ascii.isDigit(character) or character == '.') return self.parseNumber();
        if (std.ascii.isAlphabetic(character) or character == '_') return self.parseIdentifier();
        return error.InvalidModelExpression;
    }

    fn parseNumber(self: *ExprParser) ExprError!f64 {
        const start = self.index;
        while (self.index < self.expr.len and std.ascii.isDigit(self.expr[self.index])) self.index += 1;
        if (self.index < self.expr.len and self.expr[self.index] == '.') {
            self.index += 1;
            while (self.index < self.expr.len and std.ascii.isDigit(self.expr[self.index])) self.index += 1;
        }
        if (self.index < self.expr.len and (self.expr[self.index] == 'e' or self.expr[self.index] == 'E')) {
            const exponent_start = self.index;
            self.index += 1;
            if (self.index < self.expr.len and (self.expr[self.index] == '+' or self.expr[self.index] == '-')) self.index += 1;
            const digits_start = self.index;
            while (self.index < self.expr.len and std.ascii.isDigit(self.expr[self.index])) self.index += 1;
            if (self.index == digits_start) {
                self.index = exponent_start;
            }
        }
        if (self.index == start) return error.InvalidModelExpression;
        return std.fmt.parseFloat(f64, self.expr[start..self.index]) catch return error.InvalidModelExpression;
    }

    fn parseIdentifier(self: *ExprParser) ExprError!f64 {
        const start = self.index;
        while (self.index < self.expr.len and (std.ascii.isAlphanumeric(self.expr[self.index]) or self.expr[self.index] == '_')) self.index += 1;
        const name = self.expr[start..self.index];
        self.skipSpaces();
        if (self.index < self.expr.len and self.expr[self.index] == '(') {
            self.index += 1;
            var args: [4]f64 = undefined;
            var count: usize = 0;
            self.skipSpaces();
            if (self.index < self.expr.len and self.expr[self.index] == ')') {
                self.index += 1;
            } else {
                while (true) {
                    if (count >= args.len) return error.InvalidModelExpression;
                    args[count] = try self.parseAddSub();
                    count += 1;
                    self.skipSpaces();
                    if (self.index >= self.expr.len) return error.InvalidModelExpression;
                    if (self.expr[self.index] == ',') {
                        self.index += 1;
                        continue;
                    }
                    if (self.expr[self.index] == ')') {
                        self.index += 1;
                        break;
                    }
                    return error.InvalidModelExpression;
                }
            }
            if (std.mem.eql(u8, name, "abs") and count == 1) return @abs(args[0]);
            if (std.mem.eql(u8, name, "min") and count == 2) return @min(args[0], args[1]);
            if (std.mem.eql(u8, name, "max") and count == 2) return @max(args[0], args[1]);
            if (std.mem.eql(u8, name, "clamp") and count == 3) return std.math.clamp(args[0], @min(args[1], args[2]), @max(args[1], args[2]));
            if (std.mem.eql(u8, name, "floor") and count == 1) return @floor(args[0]);
            if (std.mem.eql(u8, name, "ceil") and count == 1) return @ceil(args[0]);
            if (std.mem.eql(u8, name, "round") and count == 1) return @round(args[0]);
            return error.UnknownModelExpressionFunction;
        }
        const value = self.params.get(name) orelse return error.UnknownModelParam;
        return value.asFloat();
    }
};

fn resolveExpression(expr: []const u8, params: model.Params) !f32 {
    var parser = ExprParser{ .expr = expr, .params = params };
    return parser.parse();
}

fn resolveBool(expr: []const u8, params: model.Params) !bool {
    const trimmed = std.mem.trim(u8, expr, " \t");
    if (std.mem.eql(u8, trimmed, "true") or std.mem.eql(u8, trimmed, "1") or std.mem.eql(u8, trimmed, "on")) return true;
    if (std.mem.eql(u8, trimmed, "false") or std.mem.eql(u8, trimmed, "0") or std.mem.eql(u8, trimmed, "off")) return false;
    const value = params.get(trimmed) orelse return error.UnknownModelBoolParam;
    return switch (value) {
        .boolean => |flag| flag,
        .int => |number| number != 0,
        .float => |number| number != 0,
    };
}

fn resolveU64(expr: []const u8, params: model.Params) !u64 {
    const value = try resolveExpression(expr, params);
    if (!(value >= 0.0)) return error.InvalidModelIntegerExpression;
    return @intFromFloat(@round(value));
}

fn parseExpressionList(text: []const u8, arena: Allocator) ![]const []const u8 {
    var parts: std.ArrayList([]const u8) = .empty;
    var depth: usize = 0;
    var start: usize = 0;
    for (text, 0..) |character, index| {
        switch (character) {
            '(' => depth += 1,
            ')' => {
                if (depth == 0) return error.InvalidModelExpression;
                depth -= 1;
            },
            ',' => if (depth == 0) {
                try parts.append(arena, try arena.dupe(u8, std.mem.trim(u8, text[start..index], " \t")));
                start = index + 1;
            },
            else => {},
        }
    }
    if (depth != 0) return error.InvalidModelExpression;
    try parts.append(arena, try arena.dupe(u8, std.mem.trim(u8, text[start..], " \t")));
    for (parts.items) |part| {
        if (part.len == 0) return error.InvalidModelExpression;
    }
    return parts.toOwnedSlice(arena);
}

fn parseVec3(text: []const u8, arena: Allocator) ![3][]const u8 {
    const parts = try parseExpressionList(text, arena);
    if (parts.len > 3) return error.TooManyVectorComponents;
    if (parts.len != 3) return error.ExpectedThreeVectorComponents;
    return .{ parts[0], parts[1], parts[2] };
}

fn parseVec4Expressions(text: []const u8, arena: Allocator) ![4][]const u8 {
    const parts = try parseExpressionList(text, arena);
    if (parts.len > 4) return error.TooManyColorComponents;
    if (parts.len != 4) return error.ExpectedFourColorComponents;
    return .{ parts[0], parts[1], parts[2], parts[3] };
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

fn isRootParent(text: []const u8) bool {
    return text.len == 0 or std.mem.eql(u8, text, "root") or std.mem.eql(u8, text, "@root");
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
        if (attr.len == 0) return error.InvalidModelNodeAttribute;
        if (std.mem.eql(u8, key, "mesh")) {
            node.mesh = try arena.dupe(u8, attr);
        } else if (std.mem.eql(u8, key, "material")) {
            node.material = try arena.dupe(u8, attr);
        } else if (std.mem.eql(u8, key, "visible")) {
            node.visible = try arena.dupe(u8, attr);
        } else if (std.mem.eql(u8, key, "position")) {
            node.position = try parseVec3(attr, arena);
        } else if (std.mem.eql(u8, key, "scale")) {
            node.scale = try parseVec3(attr, arena);
        } else if (std.mem.eql(u8, key, "yaw")) {
            node.yaw = try arena.dupe(u8, attr);
        } else if (std.mem.eql(u8, key, "pitch")) {
            node.pitch = try arena.dupe(u8, attr);
        } else if (std.mem.eql(u8, key, "roll")) {
            node.roll = try arena.dupe(u8, attr);
        } else if (std.mem.eql(u8, key, "tint")) {
            node.tint = try parseVec4Expressions(attr, arena);
        } else if (std.mem.eql(u8, key, "layer_mask")) {
            node.layer_mask = try arena.dupe(u8, attr);
        } else if (std.mem.eql(u8, key, "parent")) {
            if (node.key.len == 0 and !isRootParent(attr)) return error.UnsupportedModelNodeParent;
            node.parent = if (isRootParent(attr)) "" else try arena.dupe(u8, attr);
        } else {
            return error.UnknownModelNodeAttribute;
        }
    }
    for (nodes.items) |existing| {
        if (std.mem.eql(u8, existing.key, node.key)) return error.DuplicateModelNode;
    }
    try nodes.append(arena, node);
}

fn findTemplateIndex(nodes: []const NodeTemplate, key: []const u8) ?usize {
    for (nodes, 0..) |node, index| {
        if (std.mem.eql(u8, node.key, key)) return index;
    }
    return null;
}

fn validateHierarchy(nodes: []const NodeTemplate) !void {
    for (nodes, 0..) |node, index| {
        if (node.key.len == 0) continue;
        if (node.parent.len == 0) continue;
        if (std.mem.eql(u8, node.parent, node.key)) return error.ModelNodeParentCycle;
        var parent_key = node.parent;
        var steps: usize = 0;
        while (parent_key.len != 0) {
            const parent_index = findTemplateIndex(nodes, parent_key) orelse return error.UnknownModelNodeParent;
            if (parent_index == index) return error.ModelNodeParentCycle;
            const parent_node = nodes[parent_index];
            if (parent_node.key.len == 0) break;
            parent_key = parent_node.parent;
            steps += 1;
            if (steps > nodes.len) return error.ModelNodeParentCycle;
        }
    }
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
            const header_version = versioning.parseHeaderLine(line, magic) orelse return error.UnsupportedModelDefVersion;
            if (!versioning.isSupported(.model_definition, header_version)) return error.UnsupportedModelDefVersion;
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
    try validateHierarchy(nodes.items);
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
        local.position[axis] = try resolveExpression(template.position[axis], params);
        local.scale[axis] = try resolveExpression(template.scale[axis], params);
    }
    local.rotation_degrees[0] = try resolveExpression(template.pitch, params);
    local.rotation_degrees[1] = try resolveExpression(template.yaw, params);
    local.rotation_degrees[2] = try resolveExpression(template.roll, params);
    const visible = try resolveBool(template.visible, params);
    var components: []const model.GeneratedComponent = &.{};
    if (template.mesh) |mesh_expr| {
        const mesh_handle = try resolveU64(mesh_expr, params);
        const tint = try allocator.alloc(f32, 4);
        for (0..4) |channel| tint[channel] = try resolveExpression(template.tint[channel], params);
        const layer_mask = try resolveU64(template.layer_mask, params);
        const fields = try allocator.alloc(model.FieldValue, 3);
        fields[0] = .{ .name = "mesh", .value = .{ .u64 = mesh_handle } };
        fields[1] = .{ .name = "tint", .value = .{ .bytes = std.mem.sliceAsBytes(tint) } };
        fields[2] = .{ .name = "layer_mask", .value = .{ .u64 = layer_mask } };
        const component_slice = try allocator.alloc(model.GeneratedComponent, 1);
        component_slice[0] = .{ .name = "render.MeshInstance3D", .fields = fields };
        components = component_slice;
    }
    return .{
        .key = template.key,
        .local = local,
        .material = template.material,
        .visible = visible,
        .components = components,
    };
}

fn buildNodeTree(
    allocator: Allocator,
    parsed: *const ParsedDefinition,
    params: model.Params,
    index: usize,
    visiting: []bool,
    built_count: *usize,
) !model.GeneratedNode {
    if (visiting[index]) return error.ModelNodeParentCycle;
    visiting[index] = true;
    const template = parsed.nodes[index];

    var child_count: usize = 0;
    for (parsed.nodes, 0..) |candidate, candidate_index| {
        if (candidate_index == index or candidate.key.len == 0) continue;
        if (std.mem.eql(u8, candidate.parent, template.key)) child_count += 1;
    }
    const children = try allocator.alloc(model.GeneratedNode, child_count);
    var child_index: usize = 0;
    for (parsed.nodes, 0..) |candidate, candidate_index| {
        if (candidate_index == index or candidate.key.len == 0) continue;
        if (!std.mem.eql(u8, candidate.parent, template.key)) continue;
        children[child_index] = try buildNodeTree(allocator, parsed, params, candidate_index, visiting, built_count);
        child_index += 1;
    }
    var node = try buildNode(allocator, template, params);
    node.children = children;
    visiting[index] = false;
    built_count.* += 1;
    return node;
}

fn generateFromContext(allocator: Allocator, params: model.Params, context: ?*const anyopaque) anyerror!model.GeneratedNode {
    const parsed: *const ParsedDefinition = @ptrCast(@alignCast(context orelse return error.MissingModelDefinitionContext));
    const visiting = try allocator.alloc(bool, parsed.nodes.len);
    @memset(visiting, false);
    var built_count: usize = 0;

    if (findTemplateIndex(parsed.nodes, "")) |root_index| {
        const root = try buildNodeTree(allocator, parsed, params, root_index, visiting, &built_count);
        if (built_count != parsed.nodes.len) return error.ModelNodeHierarchyInvalid;
        return root;
    }

    var top_level_count: usize = 0;
    for (parsed.nodes) |template| {
        if (template.parent.len == 0) top_level_count += 1;
    }
    const children = try allocator.alloc(model.GeneratedNode, top_level_count);
    var child_index: usize = 0;
    for (parsed.nodes, 0..) |template, index| {
        if (template.parent.len != 0) continue;
        children[child_index] = try buildNodeTree(allocator, parsed, params, index, visiting, &built_count);
        child_index += 1;
    }
    if (built_count != parsed.nodes.len) return error.ModelNodeHierarchyInvalid;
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

test "project model definition supports nested parents, expressions, and richer attributes" {
    const source =
        \\loomis_model_def = 1
        \\name = lamp
        \\param = width float 2
        \\param = height float 3
        \\param = lit bool true
        \\node = @root mesh=1 material=metal scale=width,height,width
        \\node = arm mesh=1 parent=root material=metal position=0,height*0.5,0 scale=min(width,height)/4,height*0.5,0.2 yaw=15*2 pitch=5-1
        \\node = shade mesh=2 parent=arm position=0,height*0.25+0.1,0 scale=width+0.5,0.4,width+0.5 visible=lit tint=0.9,0.8,0.6,1 layer_mask=3
    ;
    var parsed = try parse(testing.allocator, source);
    defer parsed.deinit();
    var definition = parsed.definition();
    const assignments = [_]model.ParamAssignment{
        .{ .name = "width", .value = .{ .float = 4.0 } },
        .{ .name = "height", .value = .{ .float = 2.0 } },
        .{ .name = "lit", .value = .{ .boolean = false } },
    };
    var document = model.Document.init(testing.allocator);
    defer document.deinit();
    try document.addInstance(@import("core/id.zig").Id.fromWords(2, 1), &definition, &assignments);
    var resolved = try model.expand(testing.allocator, &document, &.{definition});
    defer resolved.deinit();
    try testing.expectEqual(@as(usize, 3), resolved.nodes.len);
    const root = resolved.find(@import("core/id.zig").Id.fromWords(2, 1), "").?;
    try testing.expectApproxEqAbs(@as(f32, 4.0), root.local.scale[0], 0.001);
    const arm = resolved.find(@import("core/id.zig").Id.fromWords(2, 1), "arm").?;
    try testing.expectApproxEqAbs(@as(f32, 1.0), arm.local.position[1], 0.001);
    try testing.expectApproxEqAbs(@as(f32, 0.5), arm.local.scale[0], 0.001);
    try testing.expectApproxEqAbs(@as(f32, 30.0), arm.local.rotation_degrees[1], 0.001);
    try testing.expectApproxEqAbs(@as(f32, 4.0), arm.local.rotation_degrees[0], 0.001);
    const shade = resolved.find(@import("core/id.zig").Id.fromWords(2, 1), "arm/shade").?;
    try testing.expectApproxEqAbs(@as(f32, 0.6), shade.local.position[1], 0.001);
    try testing.expectApproxEqAbs(@as(f32, 4.5), shade.local.scale[0], 0.001);
    try testing.expect(!shade.visible);
    try testing.expectEqual(@as(u64, 3), shade.components[0].fields[2].value.u64);
}

test "project model definition rejects missing parents and cycles" {
    const missing =
        \\loomis_model_def = 1
        \\name = bad
        \\node = @root
        \\node = lid parent=missing
    ;
    try testing.expectError(error.UnknownModelNodeParent, parse(testing.allocator, missing));
    const cycle =
        \\loomis_model_def = 1
        \\name = bad
        \\node = @root
        \\node = a parent=b
        \\node = b parent=a
    ;
    try testing.expectError(error.ModelNodeParentCycle, parse(testing.allocator, cycle));
}
