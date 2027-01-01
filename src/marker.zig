//! Generic authored room/entity marker component.
//!
//! Marker prefabs carry gameplay identity (kind, variant, ids, target links, flags, and grid
//! coordinates) in an editor-inspectable component. Project scripts query `gameplay.Marker`
//! entities to build room content from scene-authored prefab instances instead of
//! hand-maintained Lua entity lists, while editor previews still show the prefab sprites.

pub const text_capacity: usize = 64;

pub const Marker = extern struct {
    /// Entity category: prop, door, npc, sign, enemy, chest, pickup, save_point, rack,
    /// hazard, breakable, crack, secret_wall, brazier, boss, or spawn.
    kind: [text_capacity]u8 = @splat(0),
    /// Category-specific subtype (prop atlas name, enemy kind, pickup kind, breakable kind,
    /// door direction, chest reward, and so on).
    variant: [text_capacity]u8 = @splat(0),
    id: [text_capacity]u8 = @splat(0),
    group: [text_capacity]u8 = @splat(0),
    target: [text_capacity]u8 = @splat(0),
    entry: [text_capacity]u8 = @splat(0),
    flag: [text_capacity]u8 = @splat(0),
    requires_flag: [text_capacity]u8 = @splat(0),
    drop: [text_capacity]u8 = @splat(0),
    tx: i32 = 0,
    ty: i32 = 0,
    /// Authored ordering hint used to keep room entity lists deterministic when scene
    /// entities are reconciled into ECS storage out of document order.
    order: i32 = 0,
    locked_key: bool = false,
    hint: bool = false,
};
