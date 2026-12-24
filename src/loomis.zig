//! Loomis engine public module.
//!
//! The core is deliberately independent of the windowing, rendering, asset, and scripting
//! layers. Those layers consume this API rather than owning parallel scene representations.

pub const core = @import("core/id.zig");
pub const ecs = struct {
    pub const Entity = @import("ecs/entity.zig").Entity;
    pub const ResourceId = @import("ecs/resource.zig").ResourceId;
    pub const ComponentId = @import("ecs/component.zig").ComponentId;
    pub const ComponentMeta = @import("ecs/component.zig").ComponentMeta;
    pub const FieldKind = @import("ecs/component.zig").FieldKind;
    pub const FieldMeta = @import("ecs/component.zig").FieldMeta;
    pub const Value = @import("ecs/component.zig").Value;
    pub const World = @import("ecs/world.zig").World;
    pub const QueryOptions = @import("ecs/world.zig").QueryOptions;
    pub const Query = @import("ecs/world.zig").Query;
    pub const Commands = @import("ecs/commands.zig").Commands;
    pub const Schedule = @import("ecs/schedule.zig").Schedule;
    pub const SystemFn = @import("ecs/schedule.zig").SystemFn;
    pub const AddOptions = @import("ecs/schedule.zig").AddOptions;
    pub const Events = @import("ecs/events.zig").Events;
    pub const snapshot = @import("ecs/snapshot.zig");
};
pub const Id = @import("core/id.zig").Id;
pub const model = @import("model.zig");
pub const model_io = @import("model_io.zig");
pub const model_definition = @import("model_definition.zig");
pub const scene = @import("scene.zig");
pub const scene_document = @import("scene_document.zig");
pub const prefab = @import("prefab.zig");
pub const data_assets = @import("data_assets.zig");
pub const behavior_schema = @import("behavior_schema.zig");
pub const tile_assets = @import("tile_assets.zig");
pub const scene_runtime = @import("scene_runtime.zig");
pub const editor = struct {
    pub const state = @import("editor/state.zig");
    pub const history = @import("editor/history.zig");
    pub const gizmo = @import("editor/gizmo.zig");
    pub const viewport_2d = @import("editor/viewport_2d.zig");
    pub const script_runtime = @import("editor/script_runtime.zig");
    pub const component_schema = @import("editor/component_schema.zig");
    pub const project_validation = @import("editor/project_validation.zig");
};
pub const history = @import("history.zig");
pub const edits = @import("edits.zig");
pub const audio = @import("audio.zig");
pub const scripting = struct {
    pub const luau = @import("scripting/luau.zig");
    pub const events = @import("scripting/events.zig");
    pub const typings = @import("scripting/typings.zig");
};
pub const project = struct {
    pub const manifest = @import("project/manifest.zig");
    pub const session = @import("project/session.zig");
    pub const scenario = @import("project/scenario.zig");
    pub const Project = manifest.Project;
    pub const MeshImportOptions = manifest.MeshImportOptions;
    pub const SourceAsset = manifest.SourceAsset;
    pub const TileAssetKind = manifest.TileAssetKind;
};
pub const assets = struct {
    pub const AssetPack = @import("assets/pack.zig").AssetPack;
    pub const gltf = @import("assets/gltf.zig");
    pub const obj = @import("assets/obj.zig");
    pub const png = @import("assets/png.zig");
    pub const wav = @import("assets/wav.zig");
    pub const cook = @import("assets/cook.zig");
    pub const ppm = @import("assets/ppm.zig");
    pub const stl = @import("assets/stl.zig");
    pub const three_mf = @import("assets/three_mf.zig");
};
pub const world = struct {
    pub const terrain = @import("world/terrain.zig");
    pub const surface_nets = @import("world/surface_nets.zig");
    pub const sdf = @import("world/sdf.zig");
    pub const voxel = @import("world/voxel.zig");
    pub const jobs = @import("world/jobs.zig");
};
pub const ui = struct {
    pub const layout = @import("ui/layout.zig");
    pub const components = @import("ui/components.zig");
    pub const text = @import("ui/text.zig");
    pub const texture = @import("ui/texture.zig");
    pub const input = @import("ui/input.zig");
    pub const play = @import("ui/play.zig");
    pub const theme = @import("ui/theme.zig");
    pub const world = @import("ui/world.zig");
    pub const renderer = @import("ui/renderer.zig");
};
pub const render = struct {
    pub const math = @import("render/math.zig");
    pub const types = @import("render/types.zig");
    pub const mesh = @import("render/mesh.zig");
    pub const font = @import("render/font.zig");
    pub const ui = @import("render/ui.zig");
    pub const rhi = @import("render/rhi.zig");
    pub const components = @import("render/components.zig");
    pub const scene_renderer = @import("render/scene_renderer.zig");
};

test {
    _ = @import("core/id.zig");
    _ = @import("ecs/entity.zig");
    _ = @import("ecs/component.zig");
    _ = @import("ecs/resource.zig");
    _ = @import("ecs/world.zig");
    _ = @import("ecs/commands.zig");
    _ = @import("ecs/schedule.zig");
    _ = @import("ecs/events.zig");
    _ = @import("ecs/snapshot.zig");
    _ = @import("model.zig");
    _ = @import("model_io.zig");
    _ = @import("model_definition.zig");
    _ = @import("scene.zig");
    _ = @import("scene_document.zig");
    _ = @import("prefab.zig");
    _ = @import("data_assets.zig");
    _ = @import("behavior_schema.zig");
    _ = @import("tile_assets.zig");
    _ = @import("scene_runtime.zig");
    _ = @import("editor/state.zig");
    _ = @import("editor/history.zig");
    _ = @import("editor/gizmo.zig");
    _ = @import("editor/viewport_2d.zig");
    _ = @import("editor/script_runtime.zig");
    _ = @import("editor/project_validation.zig");
    _ = @import("editor/component_schema.zig");
    _ = @import("history.zig");
    _ = @import("edits.zig");
    _ = @import("audio.zig");
    _ = @import("scripting/events.zig");
    _ = @import("scripting/typings.zig");
    _ = @import("assets/pack.zig");
    _ = @import("assets/gltf.zig");
    _ = @import("assets/obj.zig");
    _ = @import("assets/png.zig");
    _ = @import("assets/wav.zig");
    _ = @import("assets/cook.zig");
    _ = @import("assets/ppm.zig");
    _ = @import("assets/stl.zig");
    _ = @import("assets/three_mf.zig");
    _ = @import("project/manifest.zig");
    _ = @import("project/session.zig");
    _ = @import("project/scenario.zig");
    _ = @import("world/terrain.zig");
    _ = @import("world/surface_nets.zig");
    _ = @import("world/sdf.zig");
    _ = @import("world/voxel.zig");
    _ = @import("world/jobs.zig");
    _ = @import("ui/layout.zig");
    _ = @import("ui/components.zig");
    _ = @import("ui/text.zig");
    _ = @import("ui/texture.zig");
    _ = @import("ui/input.zig");
    _ = @import("ui/play.zig");
    _ = @import("ui/theme.zig");
    _ = @import("ui/world.zig");
    _ = @import("ui/renderer.zig");
    _ = @import("render/math.zig");
    _ = @import("render/rhi.zig");
    _ = @import("render/components.zig");
    _ = @import("render/scene_renderer.zig");
    _ = @import("render/font.zig");
    _ = @import("render/ui.zig");
}
