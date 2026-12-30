# Wickhaven's Last Light — vertical-slice spec

Status: **locked for the first slice (Phase 0)** — 2026-12-30
Project slug: `wickhaven` (`apps/wickhaven/`)
Parent plan: [`action-adventure-demo-plan.md`](action-adventure-demo-plan.md)
Friction log: [`action-adventure-friction-log.md`](action-adventure-friction-log.md)
Asset ledger: [`../apps/wickhaven/project/assets/CREDITS.md`](../apps/wickhaven/project/assets/CREDITS.md)

This document locks the content, flow, data model, and technical contracts for the first
15–25 minute vertical slice. Additions beyond this spec are scope increases and need an
explicit decision in the parent plan.

## 1. Identity and guardrails

- **Title:** *Wickhaven's Last Light* (working title; run a trademark/search check before
  release).
- **Genre framing:** original top-down 16-bit-style action-adventure. No Zelda/Nintendo names,
  characters, logos, sprites, maps, music, sound, fonts, or recognizable trade dress.
- **Platforms:** editor Play Here, standalone native, Android, and optional browser build from
  the same project. Browser + headless verification comes first in Phase 1; native/Android gate
  checks follow when a desktop/device is available.
- **Content status:** all textures, sprites, tilesets, music, SFX, and fonts are **original
  temporary placeholders** until final original assets replace them. Every one is recorded in
  `CREDITS.md`; nothing unlicensed or ripped is used.

## 2. Premise, tone, and story beats

Wickhaven is a small cliffside harbor village that stays warm through the night because its
lighthouse beacon, the **Everflame**, never goes out. A giant ash-moth, **The Snuffer**, has
taken the flame and nested in the drowned lighthouse called **The Sunken Lantern**. A fog bank
is rolling in off the breakwater; if the beacon is not relit, Wickhaven's ovens, hearths, and
mornings go cold.

- **Hero:** **Tavi**, an apprentice lamplighter. Starts with the **Tidecut** (short curved
  wharf blade). Old Pell gives Tavi the **Lamp-Shield** before the trip up the cliff.
- **Tone:** warm coastal dusk, practical villagers, cozy danger; short and hopeful. No grimdark
  or chosen-one prophecy.
- **Objective:** recover the Everflame from The Sunken Lantern, relight the beacon, return to
  the title screen through the ending/credits.
- **Ending:** defeat The Snuffer, collect the Everflame, enter the Beacon Chamber, see a short
  epilogue and credits, return to title.

## 3. Controls, movement, and feel

| Action | Keyboard | Touch |
| --- | --- | --- |
| Move | `WASD` or arrow keys | `ui.Joystick` (bottom-left) |
| Attack (Tidecut) | `F` or `J` | `ATK` button |
| Interact / Confirm | `E`, `Enter`, or `Space` | `USE` button |
| Use Signal Flares | `Q` or `K` | `ITEM` button |
| Pause / Cancel | `Esc` or `P` | `MENU` button |

- **Shield:** automatic and facing-based. While not attacking, moving, or in hit-stun, a
  frontal hit from the facing direction is blocked (0 damage, small knockback, block SFX,
  brief guard flash). Flank/rear hits and hits during a swing connect. No shield button.
- **Attack:** short arc in the facing direction, short cooldown; movement slowed during the
  swing. One damage per hit unless tuning says otherwise.
- **Movement:** four/eight-direction analog input normalized to four-direction movement,
  AABB vs solid tiles, axis-separated movement, collision box at the feet. Knockback never
  pushes through solids or room bounds.
- **Hit feedback:** 1.0 s invulnerability window with blink/flash, brief hit-stop or flash
  feedback, knockback, low-health warning visual/audio at 1 heart.
- **Orientation:** landscape-first 320×192 logical view, letterboxed and integer-scaled; touch
  overlay anchors to the lower corners and stays usable in portrait.
- **Input ownership:** dialogue, item banners, pause, game-over, and ending/credits are modal;
  gameplay is frozen and the player cannot move underneath the panel. `USE`/Confirm advances
  pages and dismisses panels; touch `ATK`/`ITEM`/joystick are ignored while modal.

## 4. World and room graph

All rooms are single-screen 20×12 tiles (320×192 px at 16 px tiles). No scrolling camera;
transfers use a short fade (or slide) and always place the player at the named arrival door.
Every room, door, chest, pickup, trigger, NPC, sign, hazard, and one-time enemy has a stable
authored string ID (see section 8).

### 4.1 Overworld rooms (4)

| Room ID | Display name | Contents | Exits |
| --- | --- | --- | --- |
| `room.village` | Wickhaven | Start spawn `spawn.village_start`; NPCs `npc.maren`, `npc.old_pell`, `npc.june`, `npc.tobin`; heal point `heal.june_pot`; signs `sign.village_notice`, `sign.village_controls`; title/village/overworld music. No enemies. | East `door.village_east` → Cliff Path |
| `room.cliff_path` | Cliff Path | Sign `sign.cliff_trail`; 1 Brine Crawler `enemy.cliff_crawler`; solid cliff/water edges, one tall pine for Y-sort/occlusion checks. | West `door.cliff_west` → Village; east `door.cliff_east` → Pine Hollow |
| `room.pine_hollow` | Pine Hollow | Sign `sign.pine_hollow`; 2 Brine Crawlers and 1 Cinder Wisp; recovery heart `pickup.pine_heart`; Y-sort pine trees. | West `door.pine_west` → Cliff Path; north `door.pine_north` → Lighthouse Approach |
| `room.lighthouse_approach` | Lighthouse Approach | Sign `sign.lighthouse_door`; 1 Cinder Wisp `enemy.approach_wisp`; dungeon entrance door; auto-checkpoint trigger on entering the dungeon. | South `door.approach_south` → Pine Hollow; north `door.approach_lantern` → Sunken Lantern Entry |

### 4.2 Sunken Lantern dungeon rooms (8)

| Room ID | Display name | Contents | Exits |
| --- | --- | --- | --- |
| `room.lantern_entrance` | Sunken Lantern: Entry | Arrival point from overworld; auto-save checkpoint `save.dungeon_entrance` on first entry; no enemies. | South `door.lantern_exit` → Lighthouse Approach; north `door.lantern_north` → Cistern Hub |
| `room.lantern_hub` | Sunken Lantern: Cistern Hub | Central hub; save point `save.hub_lamp`; locked north door `door.hub_item_locked`; landmark cistern/pipe tiles; no enemies. | South `door.hub_south` → Entry; west `door.hub_west` → Cistern Landing; east `door.hub_east` → Pump Room; north `door.hub_item_locked` → Flare Vault |
| `room.lantern_combat_a` | Sunken Lantern: Cistern Landing | 2 Brine Crawlers and 1 Cinder Wisp; one steam vent `hazard.combat_a_vent`; combat room. | East `door.combat_a_east` → Hub; north `door.combat_a_north` → Lamp Room |
| `room.lantern_key_room` | Sunken Lantern: Lamp Room | 1 Cinder Wisp; chest `chest.key_room` containing `item.small_key.a`; one steam vent `hazard.key_room_vent`. | South `door.key_room_south` → Cistern Landing |
| `room.lantern_combat_b` | Sunken Lantern: Pump Room (optional) | Optional reward room; 2 Brine Crawlers; 2 steam vents; heart container pickup `pickup.combat_b_heart_container`; recovery hearts drop normally. | West `door.combat_b_west` → Hub |
| `room.lantern_item_room` | Sunken Lantern: Flare Vault | Chest `chest.item_room` containing `item.signal_flares` (+4 flare ammo); refill station `supply.flare_rack` (repeatable, restores flares to 8); cracked north wall `crack.item_boss`. | South `door.item_south` → Hub; north `door.item_boss` (cracked) → Snuffer's Nest |
| `room.lantern_boss` | Sunken Lantern: Snuffer's Nest | Boss arena `boss.snuffer`; post-defeat relic pickup `pickup.everflame`; beating the boss sets `flag.boss_snuffer_defeated`; collecting the relic sets `flag.everflame_recovered` and auto-saves `save.ending_ready`. No save allowed while the boss is unresolved. | South `door.boss_south` → Flare Vault; north `door.boss_reward` → Beacon Chamber (opens when `flag.everflame_recovered`) |
| `room.lantern_ending` | Sunken Lantern: Beacon Chamber | Reward/ending room; entry triggers the ending sequence and credits; modal and input-locked until return to title. | South `door.ending_south` → Snuffer's Nest (used only for pairing validation; ending locks input) |

### 4.3 Door pairings

Every door ID is unique, belongs to one room, and pairs with exactly one other door. Validation
rejects missing, duplicated, asymmetric, or unreachable links.

| Door A | Door B | Kind / gate |
| --- | --- | --- |
| `door.village_east` (Village east) | `door.cliff_west` (Cliff Path west) | Open |
| `door.cliff_east` (Cliff Path east) | `door.pine_west` (Pine Hollow west) | Open |
| `door.pine_north` (Pine Hollow north) | `door.approach_south` (Lighthouse Approach south) | Open |
| `door.approach_lantern` (Lighthouse Approach north) | `door.lantern_exit` (Entry south) | Open; first entry into `room.lantern_entrance` triggers `save.dungeon_entrance` |
| `door.lantern_north` (Entry north) | `door.hub_south` (Hub south) | Open |
| `door.hub_west` (Hub west) | `door.combat_a_east` (Cistern Landing east) | Open |
| `door.combat_a_north` (Cistern Landing north) | `door.key_room_south` (Lamp Room south) | Open |
| `door.hub_east` (Hub east) | `door.combat_b_west` (Pump Room west) | Open |
| `door.hub_item_locked` (Hub north) | `door.item_south` (Flare Vault south) | Locked: requires `item.small_key.a`, consumes the key, sets `flag.door.hub_item_unlocked`; permanently open afterwards |
| `door.item_boss` (Flare Vault north) | `door.boss_south` (Snuffer's Nest south) | Cracked wall `crack.item_boss`: a Signal Flare detonation opens it and sets `flag.crack.item_boss_open`; permanently open afterwards |
| `door.boss_reward` (Snuffer's Nest north) | `door.ending_south` (Beacon Chamber south) | Requires `flag.everflame_recovered`; entering Beacon Chamber starts the ending |

### 4.4 Critical path

1. Title → New Game (or Continue with a valid save).
2. Wickhaven: talk to Maren for the objective, Old Pell for the Lamp-Shield, optionally June
   for a full heal and Tobin for hints; exit east.
3. Cliff Path → Pine Hollow → Lighthouse Approach → Sunken Lantern Entry (auto-save) → Hub.
4. Hub → west to Cistern Landing → north to Lamp Room → open `chest.key_room` for the Cistern
   Key → return to Hub.
5. Hub north: unlock `door.hub_item_locked` → Flare Vault → open `chest.item_room` for Signal
   Flares → detonate a flare at `crack.item_boss` → Snuffer's Nest.
6. Optional: Hub east → Pump Room for the Tideheart heart container.
7. Boss fight: break the Snuffer's ash coat/cocoon with Signal Flares and hit it with the
   Tidecut while exposed (two phases). Defeat sets `flag.boss_snuffer_defeated`; collect
   `pickup.everflame` (auto-save `save.ending_ready`) → north to Beacon Chamber → ending and
   credits → title.

Estimated play time: 15–25 minutes including optional Pump Room and one or two retries.

## 5. Items, enemies, boss, NPCs, and audio

### 5.1 Items and pickups

| ID | Name | Effect / use |
| --- | --- | --- |
| `item.sword` | Tidecut | Starting weapon. Short facing arc slash, 1 damage. |
| `item.shield` | Lamp-Shield | Given by Old Pell (`npc.old_pell`). Automatic facing-based guard while not attacking/moving; blocks frontal damage. Sets `flag.shield_granted`. |
| `item.small_key.a` | Cistern Key | Opens `door.hub_item_locked`; consumed on use; one key in the slice. |
| `item.signal_flares` | Signal Flares | Dungeon item (bombs). Max ammo 8. Use button tosses/places a flare a short distance in the facing direction; short fuse; burst breaks `crack.item_boss`, damages/staggers enemies, and breaks the Snuffer's ash coat/cocoon. Self-damage possible if too close. |
| `item.tideheart` | Tideheart | Heart container in Pump Room (`pickup.combat_b_heart_container`); +1 max heart (3 → 4) and full heal. |
| `pickup.heart` | Recovery Heart | Restores 1 heart. Transient enemy drop; authored pickup `pickup.pine_heart` is persistent until collected while injured. |
| `pickup.everflame` | Everflame | Quest relic dropped/spawned after the boss; collecting it sets `flag.everflame_recovered` and opens the path to Beacon Chamber. |

**Anti-softlock:** `supply.flare_rack` in Flare Vault always refills flares to 8, so spending
all flares before the cracked wall or boss cannot strand the player. Unlocked doors, chests,
pickups, and key use are persistent room progress.

### 5.2 Health, damage, and saves

- Start with **3 hearts** (3 HP), full health. Regular damage is 1 heart; i-frames 1.0 s.
- Recovery Hearts heal 1 heart; June's chowder pot (`heal.june_pot`) and Tideheart restore to
  full. Health is never lost on room transfer or save/load.
- **Save points:** Save from the pause menu in any room except Snuffer's Nest and Beacon
  Chamber (and never while dialogue/banner/transition/knockback/boss sequence is unresolved);
  interact with `save.hub_lamp` in the Hub; auto-checkpoints at `save.dungeon_entrance` (first
  entry) and `save.ending_ready` (collecting the Everflame).
- **Game over:** at 0 hearts, gameplay freezes and a modal offers Try Again (reload last save)
  or Return to Title. No mid-boss saves.

### 5.3 Enemies, hazards, and boss

| ID / archetype | Behaviour | Notes |
| --- | --- | --- |
| `enemy.brine_crawler` — Brine Crawler | Melee/contact coastal crab: scuttles toward Tavi, pauses, telegraphed short lunge. Contact 1 heart. | 2 HP; shield blocks frontal contact/lunge; respawns on room re-entry. |
| `enemy.cinder_wisp` — Cinder Wisp | Ranged hovering ember: drifts, telegraphs glow, fires a slow straight ember shot (1 heart). | 1 HP; shield blocks frontal shot; respawns on room re-entry. |
| `hazard.steam_vent` — Steam Vent | Environmental hazard: 0.6 s floor warning, then 0.5 s damaging plume (1 heart); cycles on a fixed period. | Authored per room with stable IDs; damage can be shielded if facing (or simple i-frame; tuning in Luau). |
| `boss.snuffer` — The Snuffer | See two-phase design below. | One-time; defeat persists in room progress. |

**The Snuffer (two phases, 12 HP; phase 2 at ≤6 HP):**

- **Phase 1 — Airborne (HP 12→7):** hovers/circles around the arena. Telegraphs a **swoop**
  (wing shimmer + floor shadow; 1 heart, shieldable when facing) and an **ember fan** (sac
  pulses; 3 slow bolts). After a swoop/fan it lands briefly to recover with its lantern-sac
  glowing. While landed, a Signal Flare burst within its blast radius cracks its ash coat,
  stuns it for 2.5 s, and allows Tidecut hits to deal damage; the ash coat otherwise negates
  sword damage. It takes off after the stun ends.
- **Phase 2 — Cocoon (HP ≤6):** drops to the arena center and wraps in a cracked ash cocoon;
  periodically emits a slow expanding ember ring with safe gaps and summons up to 2 Cinder
  Wisps. A Signal Flare burst shatters one shell layer, exposing the core for 2.5 s so Tidecut
  hits deal damage; the cocoon re-forms if the window expires. Repeat until HP reaches 0.
- **Defeat:** sets `flag.boss_snuffer_defeated`, clears hazards/projectiles/adds, and spawns
  `pickup.everflame`. Clear telegraphs: swoop shimmer, sac pulse, cocoon crack lines, ring
  windup. Boss room locks save while unresolved; dying offers Try Again (last save).

### 5.4 NPCs, dialogue, and heal point

Dialogue uses modal paged message boxes, instant text (no typewriter), advanced with
Interact/Confirm; each page must stay under the engine `ui.Text` 128-byte capacity (target
≤120 UTF-8 bytes per page). NPCs freeze gameplay while talking and repeat a short post-flag
line where noted.

- **`npc.maren` — Maren, Harbormaster (quest giver)**
  - "Tavi! The Everflame is gone from the lighthouse. Fog's already creeping over the
    breakwater."
  - "Tobin saw a great ash-winged thing drag it toward the old Sunken Lantern, up the cliff
    path."
  - "Take the east path and bring our light home."
  - After `flag.everflame_recovered` (title/ending only; repeat line in village if revisit):
    "The beacon's burning again. Wickhaven owes you its mornings."
- **`npc.old_pell` — Old Pell, Lighthouse Keeper (gives shield, hint)**
  - Before `flag.shield_granted`: "That thing's wings are all ash and ember. You'll want this
    Lamp-Shield." / "Face a blow while standing your ground and it turns the strike aside.
    Swing that blade and your guard drops, so mind your timing." / "The Sunken Lantern floods
    at high tide. Mind the floor vents down there." → grants `item.shield`, sets
    `flag.shield_granted`, shows item banner.
  - Repeat: "Face a blow to turn it. Rest at the old lamp in the cistern hub if you need to
    save your breath."
- **`npc.june` — June, Baker (heal point)**
  - "You look half-drowned, love. Sit, have some chowder — on the house." → restores health
    to full (`heal.june_pot`).
  - "Wickhaven's ovens only stay lit while the Everflame burns. Bring it back, hm?"
- **`npc.tobin` — Tobin, Dock Kid (hint giver)**
  - "I saw it! Big as a boat sail, with a glowing lantern stuck to its belly!"
  - "It flew into the old lighthouse and the doors slammed shut. Some walls inside look ready
    to fall — I bet a good bang would open them!"
  - "Maren says the cistern key is kept in a lamp room somewhere inside."
- **Signs:** `sign.village_notice` ("Wickhaven — home of the Everflame. Please wipe your
  boots."), `sign.village_controls` ("Move: WASD/arrows or stick. Attack: F. Interact: E.
  Flares: Q. Pause: Esc."), `sign.cliff_trail` ("CLIFF PATH — Wickhaven Lighthouse. Mind the
  gulls. They bite."), `sign.pine_hollow` ("PINE HOLLOW — Stay on the path. The trees lean
  in when they think you're lost."), `sign.lighthouse_door` ("SUNKEN LANTERN — Keeper's use
  only. Danger: unstable masonry.").
- **Item banners (modal, Confirm to dismiss):** e.g. "Lamp-Shield — Face a blow to turn it
  aside.", "Cistern Key — Opens the hub's north door.", "Signal Flares — Toss with Q/ITEM.
  Crack walls and ash shells.", "Tideheart — Your resolve grows. Max hearts +1.",
  "Everflame — Wickhaven's light is yours to carry home."

### 5.5 Audio

- **Music loops:** `music_overworld` (title, village, field), `music_dungeon`, `music_boss`
  (placeholder WAV files in the repo; OGG import remains supported by the asset cooker).
- **SFX (WAV):** `sfx.sword` (swing), `sfx.hit`, `sfx.hurt`, `sfx.pickup`, `sfx.chest`,
  `sfx.door`, `sfx.menu`, `sfx.locked`, `sfx.bomb_place`, `sfx.bomb_explode`,
  `sfx.shield_block`, `sfx.heal`, `sfx.boss_defeat`.

All tracks and effects are original placeholders until replaced; named audio channels, loop,
volume, fades, and browser audio unlock are Phase 1 engine work.

## 6. Screen flow

- **Title:** original dusk-harbor/lighthouse illustration, title text, **New Game** and
  **Continue** (disabled with a readable "No save found" state if none; corrupt save shows
  "Save data could not be read" and does not overwrite it until New Game confirms overwrite).
- **New Game:** starts in Wickhaven with starting inventory; confirms before replacing an
  existing save.
- **In game:** HUD shows hearts, key count, flare ammo, and current objective reminder only
  in the pause menu; pause menu = Resume / Save (disabled with a clear reason in boss/ending
  rooms) / Return to Title (asks confirmation).
- **Dialogue/item banners/pause/ending:** modal input context freezes gameplay and touch
  gameplay buttons.
- **Game over:** Try Again (reload last save) / Return to Title.
- **Ending:** collect Everflame → Beacon Chamber epilogue → credits roll → return to title.
  Continue after completion restores the pre-ending snapshot (`save.ending_ready`) in
  Snuffer's Nest with the relic collected, so entering Beacon Chamber replays the ending.

## 7. Art and pixel policy

- **Logical resolution:** 320×192 (5:3), landscape, integer scaling with letterboxing.
- **Grid:** 16×16 px tiles; rooms 20×12 tiles; hero 16×24 px with bottom-center feet anchor
  (`render.Sprite.anchor = (0.5, 0)`, source bottom-center pixel (8, 24)); regular enemies
  16×16–16×24; boss 48×48; items/chests 16×16; title illustration 320×192. Room cameras set
  `render.Camera2D.logical_width = 320` / `logical_height = 192` (with `half_height = 6` for
  a 20×12 world-unit room at 16 px/unit) for integer-scaled letterboxed play.
- **Sampling:** nearest-neighbor, no filtered scaling; authored at 1×. Confirm crisp integer
  scaling in editor Play Here and standalone browser/native during the Phase 0 art spike.
- **Palette (16 colors, original):** `#141b2b` ink, `#23304a` slate, `#3f5068` slate-light,
  `#123f4a` sea-deep, `#1f6f78` sea, `#4fb3a8` sea-light, `#b8e6d9` foam, `#c9d4d1` fog,
  `#f4e4c1` cream, `#f0a33c` amber, `#ffd166` flame, `#d95d39` ember, `#8c3b2a` rust,
  `#5d7a4e` moss, `#2e4a3a` pine, `#7a5a3a` wood.
- **Clips needed:** hero 4-dir idle/walk/attack/hurt; Brine Crawler idle/walk/lunge; Cinder
  Wisp hover/telegraph/shoot; Snuffer fly/swoop/stunned/cocoon/cracked/death; chest open;
  flare fuse/explode; pickups. Playback is data-driven and driven by Luau (Phase 1 engine
  work).
- **Source of truth:** external pixel tools or PNG atlases; authored rooms, tile layers,
  collision metadata, and scene objects in the Loomis editor. Keep source files and
  `CREDITS.md` beside project assets.
- **Asset list:** see `apps/wickhaven/project/assets/CREDITS.md` (tilesets village/field/
  dungeon, hero, Brine Crawler, Cinder Wisp, Snuffer, objects, UI icons, title illustration,
  bitmap font, 3 music loops, 13 SFX, tools).

## 8. Luau data model and stable IDs

Content lives in Luau data modules under `scripts/content/` (registered in the project
manifest and loaded with `require(...)`), separate from gameplay libraries. Runtime gameplay
state is authoritative plain data in ECS resources/components per
[`adr/0006-authoritative-game-state-in-ecs.md`](adr/0006-authoritative-game-state-in-ecs.md);
save files never store raw ECS worlds or entity handles.

### 8.1 ID namespaces

Global unique string IDs, lowercase snake case with dot namespaces:

```text
room.*  door.*  item.*  enemy.*  boss.*  hazard.*  chest.*  pickup.*
npc.*   sign.*  trigger.*  save.*  flag.*  music.*  sfx.*
```

Runtime entities are never keyed by entity index, array position, or display name. One-time
progress keys use the authored IDs above directly.

### 8.2 Module shapes (illustrative; exact field names settle in Phase 1)

```lua
-- scripts/content/rooms.luau
return {
  { id = "room.lantern_hub", name = "Sunken Lantern: Cistern Hub",
    group = "dungeon", scene = "scenes/room_lantern_hub.scene",
    size = { tiles_w = 20, tiles_h = 12 },
    music = "music.dungeon", doors = { "door.hub_south", "door.hub_west",
      "door.hub_east", "door.hub_item_locked" },
    save_points = { "save.hub_lamp" } },
}

-- scripts/content/doors.luau
return {
  { id = "door.hub_item_locked", room = "room.lantern_hub", to_room = "room.lantern_item_room",
    to_door = "door.item_south", kind = "locked", requires_item = "item.small_key.a",
    consumes_item = true, sets_flag = "flag.door.hub_item_unlocked" },
}

-- scripts/content/items.luau
return {
  { id = "item.signal_flares", name = "Signal Flares", kind = "bomb",
    max_ammo = 8, breaks = { "crack.item_boss" }, banner = "item.signal_flares.pickup" },
  { id = "item.small_key.a", name = "Cistern Key", kind = "key",
    opens = { "door.hub_item_locked" } },
}

-- scripts/content/enemies.luau
return {
  { id = "enemy.brine_crawler", name = "Brine Crawler", archetype = "melee",
    hp = 2, contact_damage = 1, respawns = true, drops = "pickup.heart" },
  { id = "boss.snuffer", name = "The Snuffer", archetype = "boss", hp = 12,
    phase_two_hp = 6, respawns = false },
}

-- scripts/content/dialogue.luau
return {
  { id = "npc.old_pell", speaker = "Old Pell", requires = { not_flag = "flag.shield_granted" },
    pages = { "That thing's wings are all ash and ember. You'll want this Lamp-Shield.", "...",
              "..." },
    gives_item = "item.shield", sets_flag = "flag.shield_granted" },
}

-- scripts/content/flags.luau
return {
  "flag.shield_granted", "flag.door.hub_item_unlocked", "flag.crack.item_boss_open",
  "flag.boss_snuffer_defeated", "flag.everflame_recovered",
}
```

### 8.3 Room runtime contract

- A **root shell scene** (persistent) holds the player, camera, HUD, modal/campaign
  controller, and global scripts. It stays loaded for the whole play session.
- Each **room scene** is loaded as an overlay in the same ECS world via
  `loomis.enter_room(room, entry)` (`room` resolves by project path, scene document name, or
  file stem; optional entry names a door/spawn marker). The previous room's entities and
  scripts are detached/despawned; root entities and their script VMs survive.
- After a successful swap the engine emits a `room.entered` string event carrying `entry`
  (`room.failed` carries the room name on failure). The persistent controller listens for it,
  finds an authored spawn marker (for example `Spawn west`) with `loomis.find`, and moves the
  persistent player to that transform. Node IDs must be unique across root + room documents.

### 8.4 Validation rules (headless test at load)

1. IDs are globally unique and match the namespace pattern; every category prefix matches its
   table.
2. Every door has a valid room and a reciprocal pairing whose target room/door exists; no
   duplicate pairings; every door is placed inside its room's bounds.
3. Every referenced room scene/tilemap, item, flag, NPC, sign, chest, pickup, hazard, trigger,
   and save point exists in its content table.
4. Every locked/cracked/gated door references an obtainable item or trigger; the critical-path
   solver from a new game must reach `flag.boss_snuffer_defeated`, `flag.everflame_recovered`,
   and `room.lantern_ending`, and every optional room must be reachable with current
   capabilities after its intended prerequisite.
5. One-time room-progress keys (chests, pickups, one-time enemies/boss, triggers, permanent
   doors) are unique per room; regular respawning enemies are excluded.
6. Dialogue pages are non-empty and each page is ≤120 UTF-8 bytes (engine `ui.Text` capacity
   guard); every dialogue `gives_item`/`sets_flag` resolves; every NPC/sign referenced by a
   room has dialogue.
7. Item/flag references in doors, chests, pickups, triggers, and dialogue all resolve to
   declared content; no undeclared flags.

## 9. Campaign state, room progress, and save schema

Three separate layers (do not serialize the ECS world):

1. **Campaign state (live, saved):** `health`, `max_health`, `flares`, inventory item IDs
   (`item.sword`, `item.shield`, `item.signal_flares`), small-key counts/IDs, permanent flags,
   `rng_state`, `play_time_seconds`.
2. **Room progress (sparse per room, saved):** opened chests, collected author pickups,
   defeated one-time enemies/boss, solved triggers, permanently opened cracked doors, and
   flare-rack-independent state keyed by authored IDs only.
3. **Room runtime (transient, not saved):** live regular enemies, projectiles, particles,
   coroutines, animation playback, camera, HUD, and modal UI; rebuilt on room load.

### 9.1 Save format (`format_version = 1`, `content_version = 1`)

Canonical JSON schema (single slot "Continue"; storage backend chosen behind a host
read/write/delete interface in Phase 1 — native/Android app-data file with atomic replace,
browser IndexedDB/localStorage adapter):

```json
{
  "format_version": 1,
  "content_version": 1,
  "saved_at": "2026-12-30T00:00:00Z",
  "play_time_seconds": 412,
  "campaign": {
    "health": 3,
    "max_health": 3,
    "flares": 4,
    "items": { "item.sword": true, "item.shield": true, "item.signal_flares": true },
    "keys": { "item.small_key.a": 0 },
    "flags": {
      "flag.shield_granted": true,
      "flag.door.hub_item_unlocked": true,
      "flag.crack.item_boss_open": false,
      "flag.boss_snuffer_defeated": false,
      "flag.everflame_recovered": false
    },
    "rng_state": [123456789, 362436069, 521288629, 88675123]
  },
  "room": {
    "id": "room.lantern_hub",
    "entry_door": "door.hub_south",
    "player": { "x": 160.0, "y": 150.0, "facing": "north" }
  },
  "progress": {
    "room.lantern_key_room": {
      "chests": { "chest.key_room": true },
      "pickups": {},
      "enemies": {},
      "triggers": {},
      "doors": {}
    }
  }
}
```

Implementation note (slice): `scripts/lib/save.luau` encodes the same fields in a flat JSON
object (`format_version:1`, `content_version:1`, `play_time_seconds`, `health`,
`max_health`, `flares`, `keys`, `has_shield`, `has_flares`, flag/progress strings, `room`,
`entry`, `x`, `y`) over `loomis.storage_write/read/clear` to avoid a JSON dependency in Luau.

Save rules: bump `content_version` when save-relevant IDs/content change; check
`format_version` and reject/migrate with a clear message; validate room/entry door/item/flag
IDs on load; corrupt/invalid saves never crash or get silently overwritten; keep older-save
fixtures for migration/rejection tests. Rebuild all sprites, UI, cameras, animation, and
transient coroutines from saved data on load. Slot metadata (exists, play time, room display
name, completed) is derived from the header.

## 10. Scope check and acceptance mapping

- Content cap: 4 overworld rooms, 8 dungeon rooms, 1 dungeon item (Signal Flares), 1 key,
  1 heart container, 2 regular enemy archetypes + 1 hazard + 1 two-phase boss, 4 NPCs, 3 music
  loops, 13 SFX, 15–25 minutes.
- All acceptance criteria in section 8 of `action-adventure-demo-plan.md` apply; the two-room
  gate in Phase 1 blocks Phase 2 content production.
- Phase 0 remaining before exit: run the pixel-art scaling/import spike with a minimal
  320×192 test room, create temporary placeholder assets against this asset list, record their
  provenance in `CREDITS.md`, and confirm the headless scenario/validation scaffolding plan.
