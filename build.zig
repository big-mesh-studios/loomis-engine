const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const deps_prefix = b.option([]const u8, "deps-prefix", "Dependency cache prefix (default: $LOOMIS_DEPS_PREFIX or ~/.local/share/loomis)") orelse defaultDepsPrefix(b);
    const cxx = b.option([]const u8, "cxx", "C++ compiler for native objects and C++ runtime lookup") orelse getEnv(b, "CXX") orelse "g++";

    const loomis = b.addModule("loomis", .{
        .root_source_file = b.path("src/loomis.zig"),
        .target = target,
        .optimize = optimize,
    });
    loomis.addCSourceFile(.{ .file = b.path("src/ui/font_stb.c"), .flags = &.{} });

    const tests = b.addTest(.{
        .root_module = loomis,
    });
    const run_tests = b.addRunArtifact(tests);

    const spike_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("spikes/platform/src/spike_tests.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    const run_spike_tests = b.addRunArtifact(spike_tests);

    const editor_ui_test_module = b.createModule(.{
        .root_source_file = b.path("apps/editor/src/editor_ui.zig"),
        .target = target,
        .optimize = optimize,
    });
    editor_ui_test_module.addImport("loomis", loomis);
    const editor_ui_tests = b.addTest(.{
        .root_module = editor_ui_test_module,
    });
    const run_editor_ui_tests = b.addRunArtifact(editor_ui_tests);

    const web_abi_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/web_abi_check.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    const run_web_abi_tests = b.addRunArtifact(web_abi_tests);

    const test_step = b.step("test", "Run the Loomis core and Phase 0 tests");
    test_step.dependOn(&run_tests.step);
    test_step.dependOn(&run_spike_tests.step);
    test_step.dependOn(&run_editor_ui_tests.step);
    test_step.dependOn(&run_web_abi_tests.step);

    // Browser host: a freestanding wasm module with no entry point. The checked-in JS host
    // supplies WebGL2 and canvas input. Node is not part of this build.
    const wasm_target = b.resolveTargetQuery(.{
        .cpu_arch = .wasm32,
        .os_tag = .freestanding,
    });
    const web_module = b.createModule(.{
        .root_source_file = b.path("spikes/platform/src/main_web.zig"),
        .target = wasm_target,
        .optimize = .ReleaseSmall,
    });
    const web_exe = b.addExecutable(.{
        .name = "loomis_phase0",
        .root_module = web_module,
    });
    web_exe.entry = .disabled;
    web_exe.export_memory = true;
    web_exe.rdynamic = true;

    const web_step = b.step("web", "Build the Phase 0 WebGL2 spike into zig-out/web");
    web_step.dependOn(&b.addInstallFileWithDir(web_exe.getEmittedBin(), .prefix, "web/loomis_phase0.wasm").step);
    addWebHostFiles(b, web_step, "web", "spikes/platform/web/host.js", null, "spikes/platform/web/index.html", null);

    // Build-time CLI tools run on the build host. Termux reports a *-linux-android host
    // target, for which Zig has no bundled Bionic libc; use a static musl host tool there
    // (which the Android kernel executes normally) so asset cooking still works.
    const host = b.graph.host;
    const host_is_android = host.result.os.tag == .linux and host.result.abi == .android;
    const tool_target = if (host_is_android)
        b.resolveTargetQuery(.{
            .cpu_arch = host.result.cpu.arch,
            .os_tag = .linux,
            .abi = .musl,
        })
    else
        host;
    const tool_loomis = if (target.result.cpu.arch == tool_target.result.cpu.arch and
        target.result.os.tag == tool_target.result.os.tag and
        target.result.abi == tool_target.result.abi)
        loomis
    else blk: {
        const module = b.createModule(.{
            .root_source_file = b.path("src/loomis.zig"),
            .target = tool_target,
            .optimize = optimize,
        });
        module.addCSourceFile(.{ .file = b.path("src/ui/font_stb.c"), .flags = &.{} });
        break :blk module;
    };

    // Source asset cooker: native CLI that imports OBJ/PPM files into a runtime pack.
    const assetc_module = b.createModule(.{
        .root_source_file = b.path("tools/assetc.zig"),
        .target = tool_target,
        .optimize = optimize,
    });
    assetc_module.addImport("loomis", tool_loomis);
    assetc_module.link_libc = true;
    assetc_module.addCSourceFile(.{
        .file = b.path("third_party/stb_vorbis.c"),
        .flags = &.{},
    });
    const assetc_exe = b.addExecutable(.{
        .name = "loomis-assetc",
        .root_module = assetc_module,
    });
    const assetc_step = b.step("assetc", "Build the Loomis source asset cooker");
    assetc_step.dependOn(&b.addInstallArtifact(assetc_exe, .{}).step);

    // Generate Luau/LuaLS definitions for the project script API.
    const luau_types_module = b.createModule(.{
        .root_source_file = b.path("tools/luau_types.zig"),
        .target = tool_target,
        .optimize = optimize,
    });
    luau_types_module.addImport("loomis", tool_loomis);
    const luau_types_exe = b.addExecutable(.{
        .name = "loomis-luau-types",
        .root_module = luau_types_module,
    });
    const luau_types_step = b.step("luau-types", "Build the project Luau/LuaLS type generator");
    luau_types_step.dependOn(&b.addInstallArtifact(luau_types_exe, .{}).step);

    const sdl3_prefix = prefixOrDefault(
        b,
        b.option([]const u8, "sdl3-prefix", "SDL3 install prefix containing include/ and lib/"),
        b.pathJoin(&.{ deps_prefix, "sdl3", "3.4.22" }),
        "include/SDL3/SDL.h",
    );
    const luau_prefix = prefixOrDefault(
        b,
        b.option([]const u8, "luau-prefix", "Luau 0.751 prefix containing include/{VM,Compiler,Ast,Common} and lib/libLuau.*.a"),
        b.pathJoin(&.{ deps_prefix, "luau", "0.751" }),
        "include/VM/lua.h",
    );
    const emxx = b.option([]const u8, "emxx", "Emscripten em++ path for browser modules") orelse findEmxx(b);
    const luau_wasm_lib = prefixOrDefault(
        b,
        b.option([]const u8, "luau-wasm-lib", "Directory containing Emscripten-built libLuau.*.a libraries"),
        b.pathJoin(&.{ deps_prefix, "luau", "0.751-wasm", "lib" }),
        "libLuau.VM.a",
    );
    // Cook the checked-in sandbox project into a runtime pack. The same bytes are copied to
    // both host outputs and can be regenerated with `zig build sandbox-cook`.
    const run_cook = b.addRunArtifact(assetc_exe);
    run_cook.addArg("cook");
    run_cook.addDirectoryArg(b.path("apps/sandbox/project"));
    for ([_][]const u8{
        "loomis.project",
        "scripts/player.luau",
        "scripts/bobber.luau",
        "assets/blip.ogg",
        "assets/cube.obj",
        "assets/font.pgm",
        "assets/plane.obj",
        "assets/pyramid.obj",
        "assets/tiles.ppm",
    }) |file| run_cook.addFileInput(b.path(b.fmt("apps/sandbox/project/{s}", .{file})));
    const cooked_pack = run_cook.addOutputFileArg("sandbox.pack");
    const sandbox_cook_step = b.step("sandbox-cook", "Cook apps/sandbox/project into a runtime pack");
    sandbox_cook_step.dependOn(&run_cook.step);
    sandbox_cook_step.dependOn(&b.addInstallFileWithDir(cooked_pack, .prefix, "sandbox-project/sandbox.pack").step);

    // Cook the Animal Hospital proof project.
    const run_cook_animal_hospital = b.addRunArtifact(assetc_exe);
    run_cook_animal_hospital.addArg("cook");
    run_cook_animal_hospital.addDirectoryArg(b.path("apps/animal-hospital/project"));
    for ([_][]const u8{
        "loomis.project",
        "scripts/main.luau",
        "scripts/actions.luau",
        "scripts/navigation.luau",
        "scripts/level_data.luau",
        "scenarios/hospital_play.lscenario",
        "assets/blip.ogg",
        "assets/audio/camera_flash.ogg",
        "assets/audio/computer_beep.ogg",
        "assets/audio/dna_beep.ogg",
        "assets/audio/dna_complete.ogg",
        "assets/audio/hospital_chime.ogg",
        "assets/audio/ouch.ogg",
        "assets/audio/reception_beep.ogg",
        "assets/font.pgm",
        "assets/cube.obj",
        "assets/models/anomaly-mouth.3mf",
        "assets/models/bed.3mf",
        "assets/models/camera.3mf",
        "assets/models/chair.3mf",
        "assets/models/computer.3mf",
        "assets/models/dna-machine.3mf",
        "assets/models/forms.3mf",
        "assets/models/fox-mascot.3mf",
        "assets/models/label.3mf",
        "assets/models/medicines/bandages.3mf",
        "assets/models/medicines/cough_syrup.3mf",
        "assets/models/medicines/eye_drops.3mf",
        "assets/models/medicines/herbs.3mf",
        "assets/models/medicines/iv_drops.3mf",
        "assets/models/medicines/maple_syrup.3mf",
        "assets/models/medicines/medicine.3mf",
        "assets/models/medicines/medkit.3mf",
        "assets/models/medicines/ointment.3mf",
        "assets/models/medicines/thermo.3mf",
        "assets/models/patient.3mf",
        "assets/models/perks/bracket.3mf",
        "assets/models/perks/chocolate.3mf",
        "assets/models/perks/energy_drink.3mf",
        "assets/models/perks/fire.3mf",
        "assets/models/perks/fire_extinguisher.3mf",
        "assets/models/anomalies/extra_eye.3mf",
        "assets/models/anomalies/extra_limb.3mf",
        "assets/models/surgery/antibiotics.3mf",
        "assets/models/surgery/organ.3mf",
        "assets/models/surgery/scalpel.3mf",
        "assets/models/surgery/scissors.3mf",
        "assets/models/surgery/transplant.3mf",
        "assets/models/perks/fast_dna.3mf",
        "assets/models/perks/fast_forms.3mf",
        "assets/models/perks/fast_recovery.3mf",
        "assets/models/perks/nerves.3mf",
        "assets/models/printer.3mf",
        "assets/models/solid.3mf",
        "assets/models/vending-machine.3mf",
        "levels/hospital.llevel",
        "scenes/hospital.scene",
    }) |file| run_cook_animal_hospital.addFileInput(b.path(b.fmt("apps/animal-hospital/project/{s}", .{file})));
    const cooked_animal_hospital_pack = run_cook_animal_hospital.addOutputFileArg("animal_hospital.pack");
    const animal_hospital_cook_step = b.step("animal-hospital-cook", "Cook apps/animal-hospital/project into a runtime pack");
    animal_hospital_cook_step.dependOn(&run_cook_animal_hospital.step);
    animal_hospital_cook_step.dependOn(&b.addInstallFileWithDir(cooked_animal_hospital_pack, .prefix, "animal-hospital-project/animal_hospital.pack").step);

    // Cook the Slime Slasher 2D example project.
    const run_cook_slime_slasher = b.addRunArtifact(assetc_exe);
    run_cook_slime_slasher.addArg("cook");
    run_cook_slime_slasher.addDirectoryArg(b.path("apps/slime-slasher/project"));
    for ([_][]const u8{
        "loomis.project",
        "scripts/rules.luau",
        "scripts/game.luau",
        "assets/tiles.png",
        "assets/hero.png",
        "assets/slime.png",
        "assets/sword.png",
        "assets/font.pgm",
        "assets/glade.tileset",
        "assets/glade.tilemap",
        "scenes/slime_glade.scene",
        "scenarios/slime_slasher.lscenario",
    }) |file| run_cook_slime_slasher.addFileInput(b.path(b.fmt("apps/slime-slasher/project/{s}", .{file})));
    const cooked_slime_slasher_pack = run_cook_slime_slasher.addOutputFileArg("slime_slasher.pack");
    const slime_slasher_cook_step = b.step("slime-slasher-cook", "Cook apps/slime-slasher/project into a runtime pack");
    slime_slasher_cook_step.dependOn(&run_cook_slime_slasher.step);
    slime_slasher_cook_step.dependOn(&b.addInstallFileWithDir(cooked_slime_slasher_pack, .prefix, "slime-slasher-project/slime_slasher.pack").step);

    // Cook the Wickhaven action-adventure slice project.
    const run_cook_wickhaven = b.addRunArtifact(assetc_exe);
    run_cook_wickhaven.addArg("cook");
    run_cook_wickhaven.addDirectoryArg(b.path("apps/wickhaven/project"));
    addProjectTreeInputs(b, run_cook_wickhaven, "apps/wickhaven/project");
    const cooked_wickhaven_pack = run_cook_wickhaven.addOutputFileArg("wickhaven.pack");
    const wickhaven_cook_step = b.step("wickhaven-cook", "Cook apps/wickhaven/project into a runtime pack");
    wickhaven_cook_step.dependOn(&run_cook_wickhaven.step);
    wickhaven_cook_step.dependOn(&b.addInstallFileWithDir(cooked_wickhaven_pack, .prefix, "wickhaven-project/wickhaven.pack").step);

    // Phase 3 sandbox: the engine world runs in wasm, with the host supplying WebGL2.
    const engine_web = b.createModule(.{
        .root_source_file = b.path("src/loomis.zig"),
        .target = wasm_target,
        .optimize = .ReleaseSmall,
    });
    engine_web.addCSourceFile(.{ .file = b.path("src/ui/font_stb.c"), .flags = &.{} });
    const sandbox_web_module = b.createModule(.{
        .root_source_file = b.path("apps/sandbox/src/main_web.zig"),
        .target = wasm_target,
        .optimize = .ReleaseSmall,
    });
    sandbox_web_module.addImport("loomis", engine_web);
    const sandbox_web_exe = b.addExecutable(.{
        .name = "loomis_sandbox",
        .root_module = sandbox_web_module,
    });
    sandbox_web_exe.entry = .disabled;
    sandbox_web_exe.export_memory = true;
    sandbox_web_exe.rdynamic = true;

    const sandbox_web_step = b.step("sandbox-web", "Build the Phase 3 sandbox for the browser");
    sandbox_web_step.dependOn(&b.addInstallFileWithDir(sandbox_web_exe.getEmittedBin(), .prefix, "sandbox-web/loomis_sandbox.wasm").step);
    addWebHostFiles(b, sandbox_web_step, "sandbox-web", "platform/web/host.js", "platform/web/luau_host.js", "apps/sandbox/web/index.html", null);
    sandbox_web_step.dependOn(&b.addInstallFileWithDir(cooked_pack, .prefix, "sandbox-web/sandbox.pack").step);
    sandbox_web_step.dependOn(&b.addInstallFileWithDir(b.path("apps/sandbox/project/scripts/player.luau"), .prefix, "sandbox-web/scripts/player.luau").step);
    sandbox_web_step.dependOn(&b.addInstallFileWithDir(b.path("apps/sandbox/project/scripts/bobber.luau"), .prefix, "sandbox-web/scripts/bobber.luau").step);

    // Animal Hospital proof slice: a script-driven first-person 3D world.
    const animal_hospital_web_module = b.createModule(.{
        .root_source_file = b.path("apps/animal-hospital/src/main_web.zig"),
        .target = wasm_target,
        .optimize = .ReleaseSmall,
    });
    animal_hospital_web_module.addImport("loomis", engine_web);
    const animal_hospital_web_exe = b.addExecutable(.{
        .name = "loomis_animal_hospital",
        .root_module = animal_hospital_web_module,
    });
    animal_hospital_web_exe.entry = .disabled;
    animal_hospital_web_exe.export_memory = true;
    animal_hospital_web_exe.rdynamic = true;
    const animal_hospital_web_step = b.step("animal-hospital-web", "Build the Animal Hospital proof slice for the browser");
    animal_hospital_web_step.dependOn(&b.addInstallFileWithDir(animal_hospital_web_exe.getEmittedBin(), .prefix, "animal-hospital-web/loomis_animal_hospital.wasm").step);
    addWebHostFiles(b, animal_hospital_web_step, "animal-hospital-web", "platform/web/host.js", "platform/web/luau_host.js", "apps/animal-hospital/web/index.html", null);
    animal_hospital_web_step.dependOn(&b.addInstallFileWithDir(cooked_animal_hospital_pack, .prefix, "animal-hospital-web/animal_hospital.pack").step);
    animal_hospital_web_step.dependOn(&b.addInstallFileWithDir(b.path("apps/animal-hospital/project/scenes/hospital.scene"), .prefix, "animal-hospital-web/scenes/hospital.scene").step);
    animal_hospital_web_step.dependOn(&b.addInstallFileWithDir(b.path("apps/animal-hospital/project/levels/hospital.llevel"), .prefix, "animal-hospital-web/levels/hospital.llevel").step);
    animal_hospital_web_step.dependOn(&b.addInstallFileWithDir(b.path("apps/editor/assets/LatoLatin-Regular.ttf"), .prefix, "animal-hospital-web/LatoLatin-Regular.ttf").step);
    for ([_][]const u8{ "main.luau", "actions.luau", "navigation.luau", "level_data.luau" }) |script_file| {
        animal_hospital_web_step.dependOn(&b.addInstallFileWithDir(
            b.path(b.fmt("apps/animal-hospital/project/scripts/{s}", .{script_file})),
            .prefix,
            b.fmt("animal-hospital-web/scripts/{s}", .{script_file}),
        ).step);
    }

    // Slime Slasher 2D example: a script-driven top-down hack-and-slash scene.
    const slime_slasher_web_module = b.createModule(.{
        .root_source_file = b.path("apps/slime-slasher/src/main_web.zig"),
        .target = wasm_target,
        .optimize = .ReleaseSmall,
    });
    slime_slasher_web_module.addImport("loomis", engine_web);
    const slime_slasher_web_exe = b.addExecutable(.{
        .name = "loomis_slime_slasher",
        .root_module = slime_slasher_web_module,
    });
    slime_slasher_web_exe.entry = .disabled;
    slime_slasher_web_exe.export_memory = true;
    slime_slasher_web_exe.rdynamic = true;
    const slime_slasher_web_step = b.step("slime-slasher-web", "Build the Slime Slasher 2D example for the browser");
    slime_slasher_web_step.dependOn(&b.addInstallFileWithDir(slime_slasher_web_exe.getEmittedBin(), .prefix, "slime-slasher-web/loomis_slime_slasher.wasm").step);
    addWebHostFiles(b, slime_slasher_web_step, "slime-slasher-web", "platform/web/host.js", "platform/web/luau_host.js", "apps/slime-slasher/web/index.html", null);
    slime_slasher_web_step.dependOn(&b.addInstallFileWithDir(cooked_slime_slasher_pack, .prefix, "slime-slasher-web/slime_slasher.pack").step);
    slime_slasher_web_step.dependOn(&b.addInstallFileWithDir(b.path("apps/slime-slasher/project/scenes/slime_glade.scene"), .prefix, "slime-slasher-web/scenes/slime_glade.scene").step);
    slime_slasher_web_step.dependOn(&b.addInstallFileWithDir(b.path("apps/slime-slasher/project/assets/glade.tileset"), .prefix, "slime-slasher-web/assets/glade.tileset").step);
    slime_slasher_web_step.dependOn(&b.addInstallFileWithDir(b.path("apps/slime-slasher/project/assets/glade.tilemap"), .prefix, "slime-slasher-web/assets/glade.tilemap").step);
    slime_slasher_web_step.dependOn(&b.addInstallFileWithDir(b.path("apps/editor/assets/LatoLatin-Regular.ttf"), .prefix, "slime-slasher-web/LatoLatin-Regular.ttf").step);
    for ([_][]const u8{ "rules.luau", "game.luau" }) |script_file| {
        slime_slasher_web_step.dependOn(&b.addInstallFileWithDir(
            b.path(b.fmt("apps/slime-slasher/project/scripts/{s}", .{script_file})),
            .prefix,
            b.fmt("slime-slasher-web/scripts/{s}", .{script_file}),
        ).step);
    }

    // Wickhaven's Last Light standalone browser player: the shared editor runtime in
    // player mode (no editor chrome), loading the same authored project tree.
    const wickhaven_web_module = b.createModule(.{
        .root_source_file = b.path("apps/editor/src/main_web.zig"),
        .target = wasm_target,
        .optimize = .ReleaseSmall,
    });
    wickhaven_web_module.addImport("loomis", engine_web);
    const wickhaven_web_exe = b.addExecutable(.{
        .name = "loomis_wickhaven",
        .root_module = wickhaven_web_module,
    });
    wickhaven_web_exe.entry = .disabled;
    wickhaven_web_exe.export_memory = true;
    wickhaven_web_exe.rdynamic = true;
    const wickhaven_web_step = b.step("wickhaven-web", "Build the Wickhaven standalone browser player");
    wickhaven_web_step.dependOn(&b.addInstallFileWithDir(wickhaven_web_exe.getEmittedBin(), .prefix, "wickhaven-web/loomis_editor.wasm").step);
    addWebHostFiles(b, wickhaven_web_step, "wickhaven-web", "apps/editor/web/host.js", "platform/web/luau_host.js", "apps/wickhaven/web/index.html", null);
    wickhaven_web_step.dependOn(&b.addInstallFileWithDir(b.path("apps/editor/assets/LatoLatin-Regular.ttf"), .prefix, "wickhaven-web/LatoLatin-Regular.ttf").step);
    addInstallProjectTree(b, wickhaven_web_step, "apps/wickhaven/project", "wickhaven-web/project");

    // Optional browser Luau VM module (Emscripten). Without the options the host uses its
    // no-op stub and the shared runtime falls back to built-in player/camera systems.
    var luau_web_output: ?std.Build.LazyPath = null;
    var luau_web_build_step: ?*std.Build.Step = null;
    if (emxx != null and luau_prefix != null and luau_wasm_lib != null) {
        const web_luau = b.addSystemCommand(&.{ emxx.?, "-O2", "-std=c++17", "-fexceptions" });
        for ([_][]const u8{ "VM", "Compiler", "Ast", "Common" }) |include_dir| {
            web_luau.addArg(b.fmt("-I{s}/include/{s}", .{ luau_prefix.?, include_dir }));
        }
        web_luau.addFileArg(b.path("src/scripting/luau_bridge.cpp"));
        web_luau.addArg("-Wl,--start-group");
        for ([_][]const u8{ "VM", "Compiler", "Ast", "Bytecode", "Common" }) |library| {
            web_luau.addFileArg(.{
                .cwd_relative = b.pathJoin(&.{ luau_wasm_lib.?, b.fmt("libLuau.{s}.a", .{library}) }),
            });
        }
        web_luau.addArgs(&.{
            "-Wl,--end-group",
            "--no-entry",
            "-sMODULARIZE=1",
            "-sEXPORT_ES6=1",
            "-sENVIRONMENT=web,node",
            "-sSINGLE_FILE=1",
            "-sALLOW_TABLE_GROWTH=1",
            "-sEXPORTED_FUNCTIONS=[\"_loomis_luau_context_create\",\"_loomis_luau_context_update\",\"_loomis_luau_context_start\",\"_loomis_luau_context_destroy_entity\",\"_loomis_luau_context_frame\",\"_loomis_luau_context_advance\",\"_loomis_luau_context_dispatch_event\",\"_loomis_luau_context_set_budget\",\"_loomis_luau_context_set_memory_budget\",\"_loomis_luau_context_reload\",\"_loomis_luau_context_validate_source\",\"_loomis_luau_context_get_behavior_declaration\",\"_loomis_luau_context_invoke_behavior\",\"_loomis_luau_context_destroy\",\"_loomis_luau_bridge_abi_version\",\"_malloc\",\"_free\"]",
            "-sEXPORTED_RUNTIME_METHODS=[\"addFunction\",\"HEAPU8\",\"HEAP32\",\"HEAPF64\"]",
            "-o",
        });
        const luau_web_module = web_luau.addOutputFileArg("luau_web.mjs");
        luau_web_output = luau_web_module;
        luau_web_build_step = &web_luau.step;
        sandbox_web_step.dependOn(&web_luau.step);
        sandbox_web_step.dependOn(&b.addInstallFileWithDir(luau_web_module, .prefix, "sandbox-web/luau_web.mjs").step);
        animal_hospital_web_step.dependOn(&web_luau.step);
        animal_hospital_web_step.dependOn(&b.addInstallFileWithDir(luau_web_module, .prefix, "animal-hospital-web/luau_web.mjs").step);
        slime_slasher_web_step.dependOn(&web_luau.step);
        slime_slasher_web_step.dependOn(&b.addInstallFileWithDir(luau_web_module, .prefix, "slime-slasher-web/luau_web.mjs").step);
        wickhaven_web_step.dependOn(&web_luau.step);
        wickhaven_web_step.dependOn(&b.addInstallFileWithDir(luau_web_module, .prefix, "wickhaven-web/luau_web.mjs").step);
    }

    // Editor-only Luau Analysis module (completion + live diagnostics). Kept separate from
    // luau_web so standalone game builds do not carry the type checker.
    var luau_analysis_web_output: ?std.Build.LazyPath = null;
    var luau_analysis_web_build_step: ?*std.Build.Step = null;
    if (emxx != null and luau_prefix != null and luau_wasm_lib != null) {
        const analysis_wasm_lib = b.pathJoin(&.{ luau_wasm_lib.?, "libLuau.Analysis.a" });
        if (std.Io.Dir.cwd().access(b.graph.io, analysis_wasm_lib, .{})) |_| {
            const web_analysis = b.addSystemCommand(&.{ emxx.?, "-O2", "-std=c++17", "-fexceptions" });
            for ([_][]const u8{ "VM", "Compiler", "Ast", "Common", "Analysis", "Config" }) |include_dir| {
                web_analysis.addArg(b.fmt("-I{s}/include/{s}", .{ luau_prefix.?, include_dir }));
            }
            web_analysis.addFileArg(b.path("src/scripting/luau_analysis.cpp"));
            web_analysis.addArg("-Wl,--start-group");
            for ([_][]const u8{ "Analysis", "Config", "Compiler", "Ast", "VM", "Bytecode", "Common" }) |library| {
                web_analysis.addFileArg(.{
                    .cwd_relative = b.pathJoin(&.{ luau_wasm_lib.?, b.fmt("libLuau.{s}.a", .{library}) }),
                });
            }
            web_analysis.addArgs(&.{
                "-Wl,--end-group",
                "--no-entry",
                "-sMODULARIZE=1",
                "-sEXPORT_ES6=1",
                "-sENVIRONMENT=web,node",
                "-sSINGLE_FILE=1",
                "-sALLOW_MEMORY_GROWTH=1",
                "-sINITIAL_MEMORY=33554432",
                "-sMAXIMUM_MEMORY=268435456",
                "-sSTACK_SIZE=1048576",
                "-sEXPORTED_FUNCTIONS=[\"_loomis_analysis_create\",\"_loomis_analysis_destroy\",\"_loomis_analysis_reset\",\"_loomis_analysis_set_source\",\"_loomis_analysis_remove_source\",\"_loomis_analysis_set_specifier\",\"_loomis_analysis_check\",\"_loomis_analysis_complete\",\"_loomis_analysis_free\",\"_malloc\",\"_free\"]",
                "-sEXPORTED_RUNTIME_METHODS=[\"HEAPU8\"]",
                "-o",
            });
            const analysis_web_module = web_analysis.addOutputFileArg("luau_analysis_web.mjs");
            luau_analysis_web_output = analysis_web_module;
            luau_analysis_web_build_step = &web_analysis.step;
        } else |_| {}
    }

    const editor_web_step = b.step("editor-web", "Build the Loomis editor for the browser");
    const editor_native_step = b.step("editor-native", "Build the Loomis editor natively with SDL3 + OpenGL");

    // Loomis editor (browser): freestanding Zig runtime with the shared RHI renderer and ECS UI
    // shell, plus the optional Emscripten-built Luau VM module.
    const editor_web_module = b.createModule(.{
        .root_source_file = b.path("apps/editor/src/main_web.zig"),
        .target = wasm_target,
        .optimize = .ReleaseSmall,
    });
    editor_web_module.addImport("loomis", engine_web);
    const editor_web_exe = b.addExecutable(.{
        .name = "loomis_editor",
        .root_module = editor_web_module,
    });
    editor_web_exe.entry = .disabled;
    editor_web_exe.export_memory = true;
    editor_web_exe.rdynamic = true;
    editor_web_step.dependOn(&b.addInstallFileWithDir(editor_web_exe.getEmittedBin(), .prefix, "editor-web/loomis_editor.wasm").step);
    addWebHostFiles(b, editor_web_step, "editor-web", "apps/editor/web/host.js", "platform/web/luau_host.js", "apps/editor/web/index.html", "apps/editor/web/agent_bridge.js");
    editor_web_step.dependOn(&b.addInstallFileWithDir(b.path("apps/editor/assets/LatoLatin-Regular.ttf"), .prefix, "editor-web/LatoLatin-Regular.ttf").step);
    addInstallProjectTree(b, editor_web_step, "apps/editor/project", "editor-web/project");
    addInstallProjectTree(b, editor_web_step, "apps/editor/template", "editor-web/template");
    addEditorExamples(b, editor_web_step, "editor-web/examples");
    if (luau_web_output != null and luau_web_build_step != null) {
        editor_web_step.dependOn(luau_web_build_step.?);
        editor_web_step.dependOn(&b.addInstallFileWithDir(luau_web_output.?, .prefix, "editor-web/luau_web.mjs").step);
    } else {
        editor_web_step.dependOn(&b.addFail(
            "the editor web build needs em++ and the Luau wasm libraries; run ./bootstrap.sh web (or pass -Demxx=... -Ddeps-prefix=...)",
        ).step);
        wickhaven_web_step.dependOn(&b.addFail(
            "the Wickhaven web build needs em++ and the Luau wasm libraries; run ./bootstrap.sh web (or pass -Demxx=... -Ddeps-prefix=...)",
        ).step);
    }
    if (luau_analysis_web_output != null and luau_analysis_web_build_step != null) {
        editor_web_step.dependOn(luau_analysis_web_build_step.?);
        editor_web_step.dependOn(&b.addInstallFileWithDir(luau_analysis_web_output.?, .prefix, "editor-web/luau_analysis_web.mjs").step);
    } else {
        editor_web_step.dependOn(&b.addFail(
            "the editor web analysis build needs em++ and Luau.Analysis wasm libraries; rebuild web deps with tools/build_web_deps.sh",
        ).step);
    }

    // Native host: SDL3 provides the window, GL context, and input events. Dependencies
    // default to the cache populated by ./bootstrap.sh; override with -Ddeps-prefix=... or
    // the individual -D...-prefix options.
    const native_step = b.step("native", "Build the Phase 0 SDL3 + OpenGL spike");
    const sandbox_native_step = b.step("sandbox-native", "Build the sandbox natively with SDL3 + OpenGL + Luau");
    const animal_hospital_native_step = b.step("animal-hospital-native", "Build the Animal Hospital proof slice natively");
    const slime_slasher_native_step = b.step("slime-slasher-native", "Build the Slime Slasher 2D example natively");
    const wickhaven_native_step = b.step("wickhaven-native", "Build the Wickhaven standalone native player");
    if (sdl3_prefix) |prefix| {
        const native_module = b.createModule(.{
            .root_source_file = b.path("spikes/platform/src/main_native.zig"),
            .target = target,
            .optimize = optimize,
        });
        native_module.addLibraryPath(.{ .cwd_relative = b.pathJoin(&.{ prefix, "lib" }) });
        native_module.addRPathSpecial(b.pathJoin(&.{ prefix, "lib" }));
        native_module.linkSystemLibrary("SDL3", .{});

        // Zig 0.17 has no @cImport. Translate the small SDL3 header at build time and import
        // the generated Zig module instead.
        const sdl_translate = b.addTranslateC(.{
            .root_source_file = b.path("spikes/platform/src/sdl3_bindings.h"),
            .target = target,
            .optimize = optimize,
        });
        sdl_translate.addIncludePath(.{ .cwd_relative = b.pathJoin(&.{ prefix, "include" }) });
        if (target.result.os.tag == .linux and target.result.abi == .android) {
            sdl_translate.addCFlags(&.{"-D__ANDROID_MIN_SDK_VERSION__=24"});
        }
        const sdl3_module = sdl_translate.createModule();
        native_module.addImport("sdl3", sdl3_module);

        const native_exe = b.addExecutable(.{
            .name = "loomis_phase0_native",
            .root_module = native_module,
        });
        const install_native = b.addInstallArtifact(native_exe, .{
            .dest_dir = .{ .override = .prefix },
        });
        native_step.dependOn(&install_native.step);

        const native_platform_module = b.createModule(.{
            .root_source_file = b.path("platform/native.zig"),
            .target = target,
            .optimize = optimize,
        });
        native_platform_module.addImport("sdl3", sdl3_module);

        if (luau_prefix) |lp| {
            const sandbox_native_module = b.createModule(.{
                .root_source_file = b.path("apps/sandbox/src/main_native.zig"),
                .target = target,
                .optimize = optimize,
            });
            sandbox_native_module.addImport("loomis", loomis);
            sandbox_native_module.addImport("sdl3", sdl3_module);
            sandbox_native_module.addImport("native_platform", native_platform_module);
            sandbox_native_module.link_libc = true;
            sandbox_native_module.addLibraryPath(.{ .cwd_relative = b.pathJoin(&.{ prefix, "lib" }) });
            sandbox_native_module.addRPathSpecial(b.pathJoin(&.{ prefix, "lib" }));
            sandbox_native_module.linkSystemLibrary("SDL3", .{});
            const sandbox_native_exe = b.addExecutable(.{
                .name = "loomis_sandbox_native",
                .root_module = sandbox_native_module,
            });
            const install_sandbox_native = b.addInstallArtifact(sandbox_native_exe, .{
                .dest_dir = .{ .override = .prefix },
            });
            sandbox_native_step.dependOn(&install_sandbox_native.step);
            sandbox_native_step.dependOn(&b.addInstallFileWithDir(cooked_pack, .prefix, "sandbox-project/sandbox.pack").step);

            const bridge = b.addSystemCommand(&.{ cxx, "-O2", "-std=c++17", "-fPIC" });
            for ([_][]const u8{ "VM", "Compiler", "Ast", "Common" }) |include_dir| {
                bridge.addArg(b.fmt("-I{s}/include/{s}", .{ lp, include_dir }));
            }
            bridge.addArg("-c");
            bridge.addFileArg(b.path("src/scripting/luau_bridge.cpp"));
            bridge.addArg("-o");
            const bridge_object = bridge.addOutputFileArg("luau_bridge.o");
            sandbox_native_module.addObjectFile(bridge_object);
            for ([_][]const u8{ "VM", "Compiler", "Ast", "Bytecode", "Common" }) |library| {
                sandbox_native_module.addObjectFile(.{
                    .cwd_relative = b.pathJoin(&.{ lp, "lib", b.fmt("libLuau.{s}.a", .{library}) }),
                });
            }
            addCxxRuntime(b, cxx, sandbox_native_module);
            sandbox_native_module.linkSystemLibrary("m", .{});

            const animal_hospital_native_module = b.createModule(.{
                .root_source_file = b.path("apps/animal-hospital/src/main_native.zig"),
                .target = target,
                .optimize = optimize,
            });
            animal_hospital_native_module.addImport("loomis", loomis);
            animal_hospital_native_module.addImport("sdl3", sdl3_module);
            animal_hospital_native_module.addImport("native_platform", native_platform_module);
            animal_hospital_native_module.link_libc = true;
            animal_hospital_native_module.addLibraryPath(.{ .cwd_relative = b.pathJoin(&.{ prefix, "lib" }) });
            animal_hospital_native_module.addRPathSpecial(b.pathJoin(&.{ prefix, "lib" }));
            animal_hospital_native_module.linkSystemLibrary("SDL3", .{});
            const animal_hospital_native_exe = b.addExecutable(.{
                .name = "loomis_animal_hospital_native",
                .root_module = animal_hospital_native_module,
            });
            const install_animal_hospital_native = b.addInstallArtifact(animal_hospital_native_exe, .{
                .dest_dir = .{ .override = .prefix },
            });
            animal_hospital_native_step.dependOn(&install_animal_hospital_native.step);
            animal_hospital_native_step.dependOn(&b.addInstallFileWithDir(cooked_animal_hospital_pack, .prefix, "animal-hospital-project/animal_hospital.pack").step);
            animal_hospital_native_module.addObjectFile(bridge_object);
            for ([_][]const u8{ "VM", "Compiler", "Ast", "Bytecode", "Common" }) |library| {
                animal_hospital_native_module.addObjectFile(.{
                    .cwd_relative = b.pathJoin(&.{ lp, "lib", b.fmt("libLuau.{s}.a", .{library}) }),
                });
            }
            addCxxRuntime(b, cxx, animal_hospital_native_module);
            animal_hospital_native_module.linkSystemLibrary("m", .{});

            const slime_slasher_native_module = b.createModule(.{
                .root_source_file = b.path("apps/slime-slasher/src/main_native.zig"),
                .target = target,
                .optimize = optimize,
            });
            slime_slasher_native_module.addImport("loomis", loomis);
            slime_slasher_native_module.addImport("sdl3", sdl3_module);
            slime_slasher_native_module.addImport("native_platform", native_platform_module);
            slime_slasher_native_module.link_libc = true;
            slime_slasher_native_module.addLibraryPath(.{ .cwd_relative = b.pathJoin(&.{ prefix, "lib" }) });
            slime_slasher_native_module.addRPathSpecial(b.pathJoin(&.{ prefix, "lib" }));
            slime_slasher_native_module.linkSystemLibrary("SDL3", .{});
            const slime_slasher_native_exe = b.addExecutable(.{
                .name = "loomis_slime_slasher_native",
                .root_module = slime_slasher_native_module,
            });
            const install_slime_slasher_native = b.addInstallArtifact(slime_slasher_native_exe, .{
                .dest_dir = .{ .override = .prefix },
            });
            slime_slasher_native_step.dependOn(&install_slime_slasher_native.step);
            slime_slasher_native_step.dependOn(&b.addInstallFileWithDir(cooked_slime_slasher_pack, .prefix, "slime-slasher-project/slime_slasher.pack").step);
            slime_slasher_native_module.addObjectFile(bridge_object);
            for ([_][]const u8{ "VM", "Compiler", "Ast", "Bytecode", "Common" }) |library| {
                slime_slasher_native_module.addObjectFile(.{
                    .cwd_relative = b.pathJoin(&.{ lp, "lib", b.fmt("libLuau.{s}.a", .{library}) }),
                });
            }
            addCxxRuntime(b, cxx, slime_slasher_native_module);
            slime_slasher_native_module.linkSystemLibrary("m", .{});

            const wickhaven_runtime_module = b.createModule(.{
                .root_source_file = b.path("apps/editor/src/runtime.zig"),
                .target = target,
                .optimize = optimize,
            });
            wickhaven_runtime_module.addImport("loomis", loomis);
            const wickhaven_native_module = b.createModule(.{
                .root_source_file = b.path("apps/wickhaven/src/main_native.zig"),
                .target = target,
                .optimize = optimize,
            });
            wickhaven_native_module.addImport("loomis", loomis);
            wickhaven_native_module.addImport("sdl3", sdl3_module);
            wickhaven_native_module.addImport("native_platform", native_platform_module);
            wickhaven_native_module.addImport("editor_runtime", wickhaven_runtime_module);
            wickhaven_native_module.link_libc = true;
            wickhaven_native_module.addCSourceFile(.{ .file = b.path("third_party/stb_vorbis.c"), .flags = &.{} });
            wickhaven_native_module.addCSourceFile(.{ .file = b.path("apps/wickhaven/src/analysis_stubs.c"), .flags = &.{} });
            wickhaven_native_module.addLibraryPath(.{ .cwd_relative = b.pathJoin(&.{ prefix, "lib" }) });
            wickhaven_native_module.addRPathSpecial(b.pathJoin(&.{ prefix, "lib" }));
            wickhaven_native_module.linkSystemLibrary("SDL3", .{});
            wickhaven_native_module.addObjectFile(bridge_object);
            for ([_][]const u8{ "VM", "Compiler", "Ast", "Bytecode", "Common" }) |library| {
                wickhaven_native_module.addObjectFile(.{
                    .cwd_relative = b.pathJoin(&.{ lp, "lib", b.fmt("libLuau.{s}.a", .{library}) }),
                });
            }
            addCxxRuntime(b, cxx, wickhaven_native_module);
            if (target.result.os.tag == .linux and target.result.abi == .android) {
                wickhaven_native_module.addLibraryPath(.{ .cwd_relative = "/data/data/com.termux/files/usr/lib" });
                wickhaven_native_module.addLibraryPath(.{ .cwd_relative = "/system/lib64" });
            } else {
                wickhaven_native_module.linkSystemLibrary("m", .{});
                wickhaven_native_module.linkSystemLibrary("dl", .{});
            }
            const wickhaven_native_exe = b.addExecutable(.{
                .name = "loomis_wickhaven_native",
                .root_module = wickhaven_native_module,
            });
            wickhaven_native_step.dependOn(&b.addInstallArtifact(wickhaven_native_exe, .{
                .dest_dir = .{ .override = .prefix },
            }).step);
        } else {
            sandbox_native_step.dependOn(&b.addFail(
                "the native sandbox needs a Luau prefix; run ./bootstrap.sh (or pass -Ddeps-prefix=...)",
            ).step);
            animal_hospital_native_step.dependOn(&b.addFail(
                "the native animal-hospital app needs a Luau prefix; run ./bootstrap.sh (or pass -Ddeps-prefix=...)",
            ).step);
            slime_slasher_native_step.dependOn(&b.addFail(
                "the native slime-slasher app needs a Luau prefix; run ./bootstrap.sh (or pass -Ddeps-prefix=...)",
            ).step);
            wickhaven_native_step.dependOn(&b.addFail(
                "the native Wickhaven player needs a Luau prefix; run ./bootstrap.sh (or pass -Ddeps-prefix=...)",
            ).step);
        }
        if (luau_prefix) |lp| {
            const editor_luau_bridge = b.addSystemCommand(&.{ cxx, "-O2", "-std=c++17", "-fPIC" });
            for ([_][]const u8{ "VM", "Compiler", "Ast", "Common" }) |include_dir| {
                editor_luau_bridge.addArg(b.fmt("-I{s}/include/{s}", .{ lp, include_dir }));
            }
            editor_luau_bridge.addArg("-c");
            editor_luau_bridge.addFileArg(b.path("src/scripting/luau_bridge.cpp"));
            editor_luau_bridge.addArg("-o");
            const editor_luau_bridge_object = editor_luau_bridge.addOutputFileArg("editor_luau_bridge.o");

            const editor_luau_analysis = b.addSystemCommand(&.{ cxx, "-O2", "-std=c++17", "-fPIC" });
            for ([_][]const u8{ "VM", "Compiler", "Ast", "Common", "Analysis", "Config" }) |include_dir| {
                editor_luau_analysis.addArg(b.fmt("-I{s}/include/{s}", .{ lp, include_dir }));
            }
            editor_luau_analysis.addArg("-c");
            editor_luau_analysis.addFileArg(b.path("src/scripting/luau_analysis.cpp"));
            editor_luau_analysis.addArg("-o");
            const editor_luau_analysis_object = editor_luau_analysis.addOutputFileArg("editor_luau_analysis.o");

            const editor_native_module = b.createModule(.{
                .root_source_file = b.path("apps/editor/src/main_native.zig"),
                .target = target,
                .optimize = optimize,
            });
            editor_native_module.addImport("loomis", loomis);
            editor_native_module.addImport("sdl3", sdl3_module);
            editor_native_module.addImport("native_platform", native_platform_module);
            editor_native_module.link_libc = true;
            editor_native_module.addCSourceFile(.{ .file = b.path("third_party/stb_vorbis.c"), .flags = &.{} });
            editor_native_module.addLibraryPath(.{ .cwd_relative = b.pathJoin(&.{ prefix, "lib" }) });
            editor_native_module.addRPathSpecial(b.pathJoin(&.{ prefix, "lib" }));
            editor_native_module.linkSystemLibrary("SDL3", .{});
            editor_native_module.addObjectFile(editor_luau_bridge_object);
            editor_native_module.addObjectFile(editor_luau_analysis_object);
            for ([_][]const u8{ "Analysis", "Config", "VM", "Compiler", "Ast", "Bytecode", "Common" }) |library| {
                editor_native_module.addObjectFile(.{
                    .cwd_relative = b.pathJoin(&.{ lp, "lib", b.fmt("libLuau.{s}.a", .{library}) }),
                });
            }
            addCxxRuntime(b, cxx, editor_native_module);
            editor_native_module.linkSystemLibrary("m", .{});
            editor_native_module.linkSystemLibrary("dl", .{});
            const editor_native_exe = b.addExecutable(.{
                .name = "loomis_editor_native",
                .root_module = editor_native_module,
            });
            editor_native_step.dependOn(&b.addInstallArtifact(editor_native_exe, .{
                .dest_dir = .{ .override = .prefix },
            }).step);
            addEditorExamples(b, editor_native_step, "examples");
            addInstallProjectTree(b, editor_native_step, "apps/editor/template", "examples/template");
        } else {
            editor_native_step.dependOn(&b.addFail(
                "the native editor needs a Luau prefix; run ./bootstrap.sh (or pass -Ddeps-prefix=...)",
            ).step);
        }
    } else {
        native_step.dependOn(&b.addFail(
            "the native spike needs an SDL3 prefix; run ./bootstrap.sh (or pass -Ddeps-prefix=...)",
        ).step);
        sandbox_native_step.dependOn(&b.addFail(
            "the native sandbox needs an SDL3 prefix; run ./bootstrap.sh (or pass -Ddeps-prefix=...)",
        ).step);
        animal_hospital_native_step.dependOn(&b.addFail(
            "the native animal-hospital app needs an SDL3 prefix; run ./bootstrap.sh (or pass -Ddeps-prefix=...)",
        ).step);
        slime_slasher_native_step.dependOn(&b.addFail(
            "the native slime-slasher app needs an SDL3 prefix; run ./bootstrap.sh (or pass -Ddeps-prefix=...)",
        ).step);
        wickhaven_native_step.dependOn(&b.addFail(
            "the native Wickhaven player needs an SDL3 prefix; run ./bootstrap.sh (or pass -Ddeps-prefix=...)",
        ).step);
        editor_native_step.dependOn(&b.addFail(
            "the native editor needs SDL3 and Luau prefixes; run ./bootstrap.sh (or pass -Ddeps-prefix=...)",
        ).step);
    }

    const editor_headless_smoke_step = b.step("editor-headless-smoke", "Build the headless Loomis editor UI smoke (no SDL/GL)");
    if (luau_prefix) |lp| {
        const smoke_stubs = b.addSystemCommand(&.{ cxx, "-O2", "-std=c++17", "-fPIC" });
        smoke_stubs.addArg("-c");
        smoke_stubs.addFileArg(b.path("apps/editor/src/headless_stubs.c"));
        smoke_stubs.addArg("-o");
        const smoke_stubs_object = smoke_stubs.addOutputFileArg("headless_stubs.o");

        const smoke_luau_bridge = b.addSystemCommand(&.{ cxx, "-O2", "-std=c++17", "-fPIC" });
        for ([_][]const u8{ "VM", "Compiler", "Ast", "Common" }) |include_dir| {
            smoke_luau_bridge.addArg(b.fmt("-I{s}/include/{s}", .{ lp, include_dir }));
        }
        smoke_luau_bridge.addArg("-c");
        smoke_luau_bridge.addFileArg(b.path("src/scripting/luau_bridge.cpp"));
        smoke_luau_bridge.addArg("-o");
        const smoke_luau_bridge_object = smoke_luau_bridge.addOutputFileArg("editor_luau_bridge_headless.o");

        const smoke_luau_analysis = b.addSystemCommand(&.{ cxx, "-O2", "-std=c++17", "-fPIC" });
        for ([_][]const u8{ "VM", "Compiler", "Ast", "Common", "Analysis", "Config" }) |include_dir| {
            smoke_luau_analysis.addArg(b.fmt("-I{s}/include/{s}", .{ lp, include_dir }));
        }
        smoke_luau_analysis.addArg("-c");
        smoke_luau_analysis.addFileArg(b.path("src/scripting/luau_analysis.cpp"));
        smoke_luau_analysis.addArg("-o");
        const smoke_luau_analysis_object = smoke_luau_analysis.addOutputFileArg("editor_luau_analysis_headless.o");

        const smoke_module = b.createModule(.{
            .root_source_file = b.path("apps/editor/src/main_headless_smoke.zig"),
            .target = target,
            .optimize = optimize,
        });
        smoke_module.addImport("loomis", loomis);
        smoke_module.link_libc = true;
        smoke_module.addCSourceFile(.{ .file = b.path("third_party/stb_vorbis.c"), .flags = &.{} });
        smoke_module.addObjectFile(smoke_stubs_object);
        smoke_module.addObjectFile(smoke_luau_bridge_object);
        smoke_module.addObjectFile(smoke_luau_analysis_object);
        for ([_][]const u8{ "Analysis", "Config", "VM", "Compiler", "Ast", "Bytecode", "Common" }) |library| {
            smoke_module.addObjectFile(.{ .cwd_relative = b.pathJoin(&.{ lp, "lib", b.fmt("libLuau.{s}.a", .{library}) }) });
        }
        addCxxRuntime(b, cxx, smoke_module);
        // Termux/bionic does not ship standalone libm/libdl.
        if (target.result.os.tag == .linux and target.result.abi == .android) {
            smoke_module.addLibraryPath(.{ .cwd_relative = "/data/data/com.termux/files/usr/lib" });
            smoke_module.addSystemIncludePath(.{ .cwd_relative = "/data/data/com.termux/files/usr/include" });
        } else {
            smoke_module.linkSystemLibrary("m", .{});
            smoke_module.linkSystemLibrary("dl", .{});
        }
        const smoke_exe = b.addExecutable(.{
            .name = "loomis_editor_headless_smoke",
            .root_module = smoke_module,
        });
        editor_headless_smoke_step.dependOn(&b.addInstallArtifact(smoke_exe, .{
            .dest_dir = .{ .override = .prefix },
        }).step);
    } else {
        editor_headless_smoke_step.dependOn(&b.addFail("headless editor smoke needs a Luau prefix; run ./bootstrap.sh").step);
    }

    // Android arm64 engine library: a static archive linked by the NDK NativeActivity host
    // into libloomis_android.so. The C glue and APK packaging live in tools/build_android.sh.
    const android_target = b.resolveTargetQuery(.{
        .cpu_arch = .aarch64,
        .os_tag = .linux,
        .abi = .android,
    });
    const android_engine_loomis = b.createModule(.{
        .root_source_file = b.path("src/loomis.zig"),
        .target = android_target,
        .optimize = optimize,
        .pic = true,
        .link_libc = true,
    });
    android_engine_loomis.addCSourceFile(.{ .file = b.path("src/ui/font_stb.c"), .flags = &.{} });
    const android_engine_module = b.createModule(.{
        .root_source_file = b.path("platform/android/engine_main.zig"),
        .target = android_target,
        .optimize = optimize,
        .pic = true,
        .link_libc = true,
    });
    android_engine_module.addImport("loomis", android_engine_loomis);
    const android_engine_lib = b.addLibrary(.{
        .name = "loomis_android_engine",
        .root_module = android_engine_module,
        .linkage = .static,
    });
    const android_engine_step = b.step("android-engine", "Build the arm64 Android engine static library for the NativeActivity host");
    android_engine_step.dependOn(&b.addInstallFileWithDir(
        android_engine_lib.getEmittedBin(),
        .prefix,
        "android/libloomis_android_engine.a",
    ).step);

    // Android editor core: the shared editor runtime + Android GLES3 wrappers as a static
    // archive. The Luau bridge and NativeActivity glue are compiled by the NDK toolchain in
    // tools/build_android.sh and linked together into libloomis_android.so.
    const android_editor_runtime = b.createModule(.{
        .root_source_file = b.path("apps/editor/src/runtime.zig"),
        .target = android_target,
        .optimize = optimize,
        .pic = true,
        .link_libc = true,
    });
    android_editor_runtime.addImport("loomis", android_engine_loomis);
    const android_editor_module = b.createModule(.{
        .root_source_file = b.path("platform/android/editor_main.zig"),
        .target = android_target,
        .optimize = optimize,
        .pic = true,
        .link_libc = true,
    });
    android_editor_module.addImport("loomis", android_engine_loomis);
    android_editor_module.addImport("editor_runtime", android_editor_runtime);
    const android_editor_lib = b.addLibrary(.{
        .name = "loomis_android_editor_core",
        .root_module = android_editor_module,
        .linkage = .static,
    });
    const android_editor_step = b.step("android-editor-core", "Build the arm64 Android editor runtime static library");
    android_editor_step.dependOn(&b.addInstallFileWithDir(
        android_editor_lib.getEmittedBin(),
        .prefix,
        "android/libloomis_android_editor_core.a",
    ).step);
}

fn readRepoFile(b: *std.Build, path: []const u8) []const u8 {
    return std.Io.Dir.cwd().readFileAlloc(b.graph.io, path, b.allocator, .limited(4 * 1024 * 1024)) catch |err| {
        std.debug.panic("failed to read {s}: {s}", .{ path, @errorName(err) });
    };
}

fn webContentHash(b: *std.Build, path: []const u8) []const u8 {
    const bytes = readRepoFile(b, path);
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(bytes, &digest, .{});
    const hex = std.fmt.bytesToHex(digest, .lower);
    return b.fmt("{s}", .{hex[0..16]});
}

/// Installs every authored project file except local runtime state (.loomis saves/recoveries)
/// under `install_subdir/`. Used by standalone hosts that serve/package the source project.
fn addInstallProjectTree(
    b: *std.Build,
    step: *std.Build.Step,
    source_subdir: []const u8,
    install_subdir: []const u8,
) void {
    const io = b.graph.io;
    var dir = std.Io.Dir.cwd().openDir(io, source_subdir, .{ .iterate = true }) catch |err| {
        std.debug.panic("failed to open project directory {s}: {s}", .{ source_subdir, @errorName(err) });
    };
    defer dir.close(io);
    var walker = dir.walk(b.allocator) catch @panic("OOM");
    defer walker.deinit();
    while (true) {
        const maybe_entry = walker.next(io) catch |err| {
            std.debug.panic("failed to walk project directory {s}: {s}", .{ source_subdir, @errorName(err) });
        };
        const entry = maybe_entry orelse break;
        if (entry.kind != .file) continue;
        const relative = entry.path;
        if (std.mem.startsWith(u8, relative, ".loomis/") or std.mem.indexOf(u8, relative, "/.loomis/") != null) continue;
        const relative_copy = b.dupe(relative);
        const source_path = b.fmt("{s}/{s}", .{ source_subdir, relative_copy });
        step.dependOn(&b.addInstallFileWithDir(
            b.path(source_path),
            .prefix,
            b.fmt("{s}/{s}", .{ install_subdir, relative_copy }),
        ).step);
    }
}

const editor_example_projects = [_]struct { id: []const u8, source: []const u8 }{
    .{ .id = "animal-hospital", .source = "apps/animal-hospital/project" },
    .{ .id = "editor-project", .source = "apps/editor/project" },
    .{ .id = "editor-world", .source = "apps/editor/project_world" },
    .{ .id = "nes-platformer", .source = "apps/nes-platformer/project" },
    .{ .id = "slime-slasher", .source = "apps/slime-slasher/project" },
    .{ .id = "wickhaven", .source = "apps/wickhaven/project" },
    .{ .id = "sandbox", .source = "apps/sandbox/project" },
};

fn addEditorExamples(b: *std.Build, step: *std.Build.Step, install_prefix: []const u8) void {
    for (editor_example_projects) |example| {
        addInstallProjectTree(b, step, example.source, b.fmt("{s}/{s}", .{ install_prefix, example.id }));
    }
}

fn addProjectTreeInputs(b: *std.Build, run: *std.Build.Step.Run, source_subdir: []const u8) void {
    const io = b.graph.io;
    var dir = std.Io.Dir.cwd().openDir(io, source_subdir, .{ .iterate = true }) catch |err| {
        std.debug.panic("failed to open project directory {s}: {s}", .{ source_subdir, @errorName(err) });
    };
    defer dir.close(io);
    var walker = dir.walk(b.allocator) catch @panic("OOM");
    defer walker.deinit();
    while (true) {
        const maybe_entry = walker.next(io) catch |err| {
            std.debug.panic("failed to walk project directory {s}: {s}", .{ source_subdir, @errorName(err) });
        };
        const entry = maybe_entry orelse break;
        if (entry.kind != .file) continue;
        const relative = entry.path;
        if (std.mem.startsWith(u8, relative, ".loomis/") or std.mem.indexOf(u8, relative, "/.loomis/") != null) continue;
        run.addFileInput(b.path(b.fmt("{s}/{s}", .{ source_subdir, relative })));
    }
}

/// Installs the browser host script(s) under content-hashed filenames and writes an
/// index.html whose placeholders point at those exact files, avoiding stale browser cache
/// reuse after host API changes.
fn addWebHostFiles(
    b: *std.Build,
    step: *std.Build.Step,
    out_dir: []const u8,
    host_source: []const u8,
    luau_host_source: ?[]const u8,
    html_source: []const u8,
    extra_script_source: ?[]const u8,
) void {
    const host_name = b.fmt("host-{s}.js", .{webContentHash(b, host_source)});
    step.dependOn(&b.addInstallFileWithDir(b.path(host_source), .prefix, b.fmt("{s}/{s}", .{ out_dir, host_name })).step);

    var html = readRepoFile(b, html_source);
    if (luau_host_source) |source| {
        const luau_name = b.fmt("luau_host-{s}.js", .{webContentHash(b, source)});
        step.dependOn(&b.addInstallFileWithDir(b.path(source), .prefix, b.fmt("{s}/{s}", .{ out_dir, luau_name })).step);
        html = std.mem.replaceOwned(u8, b.allocator, html, "{{LUAU_HOST_JS}}", luau_name) catch @panic("OOM");
    }
    html = std.mem.replaceOwned(u8, b.allocator, html, "{{HOST_JS}}", host_name) catch @panic("OOM");
    if (extra_script_source) |source| {
        const extra_name = b.fmt("agent-bridge-{s}.js", .{webContentHash(b, source)});
        step.dependOn(&b.addInstallFileWithDir(b.path(source), .prefix, b.fmt("{s}/{s}", .{ out_dir, extra_name })).step);
        html = std.mem.replaceOwned(u8, b.allocator, html, "{{AGENT_BRIDGE_JS}}", extra_name) catch @panic("OOM");
    }
    if (std.mem.indexOf(u8, html, "{{") != null) {
        std.debug.panic("unresolved web host placeholder in {s}", .{html_source});
    }
    const generated = b.addWriteFiles();
    const index_file = generated.add("index.html", html);
    step.dependOn(&generated.step);
    step.dependOn(&b.addInstallFileWithDir(index_file, .prefix, b.fmt("{s}/index.html", .{out_dir})).step);
}

fn getEnv(b: *std.Build, key: []const u8) ?[]const u8 {
    return b.graph.environ_map.get(key);
}

fn defaultDepsPrefix(b: *std.Build) []const u8 {
    if (getEnv(b, "LOOMIS_DEPS_PREFIX")) |prefix| return prefix;
    if (getEnv(b, "XDG_DATA_HOME")) |data_home| return b.pathJoin(&.{ data_home, "loomis" });
    if (getEnv(b, "HOME")) |home| return b.pathJoin(&.{ home, ".local", "share", "loomis" });
    return b.pathResolve(&.{".deps"});
}

fn pathExists(b: *std.Build, path: []const u8) bool {
    std.Io.Dir.cwd().access(b.graph.io, path, .{}) catch return false;
    return true;
}

fn prefixOrDefault(
    b: *std.Build,
    override: ?[]const u8,
    default_path: []const u8,
    marker: []const u8,
) ?[]const u8 {
    if (override) |prefix| return prefix;
    b.graph.cache_poison = .poisoned;
    if (pathExists(b, b.pathJoin(&.{ default_path, marker }))) return default_path;
    return null;
}

fn findInPath(b: *std.Build, name: []const u8) ?[]const u8 {
    const path_env = getEnv(b, "PATH") orelse return null;
    var it = std.mem.tokenizeScalar(u8, path_env, std.fs.path.delimiter);
    while (it.next()) |dir| {
        const candidate = b.pathJoin(&.{ dir, name });
        if (pathExists(b, candidate)) {
            b.graph.cache_poison = .poisoned;
            return candidate;
        }
    }
    return null;
}

fn findEmxx(b: *std.Build) ?[]const u8 {
    if (getEnv(b, "EMXX")) |emxx| return emxx;
    if (findInPath(b, "em++")) |emxx| return emxx;
    if (getEnv(b, "EMSDK")) |emsdk| {
        const candidate = b.pathJoin(&.{ emsdk, "upstream", "emscripten", "em++" });
        if (pathExists(b, candidate)) {
            b.graph.cache_poison = .poisoned;
            return candidate;
        }
    }
    return null;
}

fn queryCompilerFile(b: *std.Build, cxx: []const u8, name: []const u8) ?[]const u8 {
    const print_arg = b.fmt("-print-file-name={s}", .{name});
    const result = std.process.run(b.allocator, b.graph.io, .{
        .argv = &.{ cxx, print_arg },
    }) catch return null;
    if (!result.term.success()) return null;
    const path = std.mem.trim(u8, result.stdout, " \t\r\n");
    if (path.len == 0 or std.mem.indexOfScalar(u8, path, std.fs.path.sep) == null) return null;
    if (!pathExists(b, path)) return null;
    b.graph.cache_poison = .poisoned;
    return b.graph.dupeString(path);
}

fn addCxxRuntime(b: *std.Build, cxx: []const u8, module: *std.Build.Module) void {
    const candidates = [_][]const u8{ "libstdc++.so.6", "libc++_shared.so" };
    for (candidates) |name| {
        if (queryCompilerFile(b, cxx, name)) |path| {
            module.addObjectFile(.{ .cwd_relative = path });
            if (std.mem.eql(u8, name, "libstdc++.so.6")) {
                if (queryCompilerFile(b, cxx, "libgcc_s.so.1")) |gcc_s| {
                    module.addObjectFile(.{ .cwd_relative = gcc_s });
                }
            }
            return;
        }
    }
    module.linkSystemLibrary("stdc++", .{});
    module.linkSystemLibrary("gcc_s", .{});
}
