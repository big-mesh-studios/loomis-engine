const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const deps_prefix = b.option([]const u8, "deps-prefix", "Dependency cache prefix (default: $LOOMIS_DEPS_PREFIX or ~/.local/share/loomis)") orelse defaultDepsPrefix(b);
    const cxx = b.option([]const u8, "cxx", "C++ compiler for native objects and C++ runtime lookup") orelse getEnv(b, "CXX") orelse "g++";
    const zig_editor_ui = b.option(bool, "zig-editor-ui", "Use the new Zig editor shell (Milestone 6 vertical slice)") orelse false;
    const editor_options = b.addOptions();
    editor_options.addOption(bool, "zig_editor_ui", zig_editor_ui);
    const editor_options_module = editor_options.createModule();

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

    const test_step = b.step("test", "Run the Loomis core and Phase 0 tests");
    test_step.dependOn(&run_tests.step);
    test_step.dependOn(&run_spike_tests.step);
    test_step.dependOn(&run_editor_ui_tests.step);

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
    web_step.dependOn(&b.addInstallFileWithDir(b.path("spikes/platform/web/index.html"), .prefix, "web/index.html").step);
    web_step.dependOn(&b.addInstallFileWithDir(b.path("spikes/platform/web/host.js"), .prefix, "web/host.js").step);

    // Source asset cooker: native CLI that imports OBJ/PPM files into a runtime pack.
    const assetc_module = b.createModule(.{
        .root_source_file = b.path("tools/assetc.zig"),
        .target = target,
        .optimize = optimize,
    });
    assetc_module.addImport("loomis", loomis);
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
        .target = target,
        .optimize = optimize,
    });
    luau_types_module.addImport("loomis", loomis);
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
    const rmlui_prefix = prefixOrDefault(
        b,
        b.option([]const u8, "rmlui-prefix", "RmlUi 6.3 native prefix containing include/, backends/, and lib/librmlui.a"),
        b.pathJoin(&.{ deps_prefix, "rmlui", "6.3" }),
        "lib/librmlui.a",
    );
    const rmlui_wasm_prefix = prefixOrDefault(
        b,
        b.option([]const u8, "rmlui-wasm-prefix", "RmlUi 6.3 Emscripten prefix containing include/, backends/, and lib/librmlui.a"),
        b.pathJoin(&.{ deps_prefix, "rmlui", "6.3-wasm" }),
        "lib/librmlui.a",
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
        "assets/blip.ogg",
        "assets/font.pgm",
        "assets/cube.obj",
        "assets/patient.obj",
        "assets/bed.obj",
        "assets/chair.obj",
        "assets/computer.obj",
        "assets/printer.obj",
        "assets/camera.obj",
        "assets/forms.obj",
        "assets/label.obj",
    }) |file| run_cook_animal_hospital.addFileInput(b.path(b.fmt("apps/animal-hospital/project/{s}", .{file})));
    const cooked_animal_hospital_pack = run_cook_animal_hospital.addOutputFileArg("animal_hospital.pack");
    const animal_hospital_cook_step = b.step("animal-hospital-cook", "Cook apps/animal-hospital/project into a runtime pack");
    animal_hospital_cook_step.dependOn(&run_cook_animal_hospital.step);
    animal_hospital_cook_step.dependOn(&b.addInstallFileWithDir(cooked_animal_hospital_pack, .prefix, "animal-hospital-project/animal_hospital.pack").step);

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
    sandbox_web_step.dependOn(&b.addInstallFileWithDir(b.path("apps/sandbox/web/index.html"), .prefix, "sandbox-web/index.html").step);
    sandbox_web_step.dependOn(&b.addInstallFileWithDir(b.path("platform/web/host.js"), .prefix, "sandbox-web/host.js").step);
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
    animal_hospital_web_step.dependOn(&b.addInstallFileWithDir(b.path("apps/animal-hospital/web/index.html"), .prefix, "animal-hospital-web/index.html").step);
    animal_hospital_web_step.dependOn(&b.addInstallFileWithDir(b.path("platform/web/host.js"), .prefix, "animal-hospital-web/host.js").step);
    animal_hospital_web_step.dependOn(&b.addInstallFileWithDir(cooked_animal_hospital_pack, .prefix, "animal-hospital-web/animal_hospital.pack").step);
    for ([_][]const u8{ "main.luau", "actions.luau", "navigation.luau", "level_data.luau" }) |script_file| {
        animal_hospital_web_step.dependOn(&b.addInstallFileWithDir(
            b.path(b.fmt("apps/animal-hospital/project/scripts/{s}", .{script_file})),
            .prefix,
            b.fmt("animal-hospital-web/scripts/{s}", .{script_file}),
        ).step);
    }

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
            "-sEXPORTED_FUNCTIONS=[\"_loomis_luau_context_create\",\"_loomis_luau_context_update\",\"_loomis_luau_context_start\",\"_loomis_luau_context_destroy_entity\",\"_loomis_luau_context_frame\",\"_loomis_luau_context_advance\",\"_loomis_luau_context_dispatch_event\",\"_loomis_luau_context_set_budget\",\"_loomis_luau_context_set_memory_budget\",\"_loomis_luau_context_reload\",\"_loomis_luau_context_validate_source\",\"_loomis_luau_context_get_behavior_declaration\",\"_loomis_luau_context_invoke_behavior\",\"_loomis_luau_context_destroy\",\"_malloc\",\"_free\"]",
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
    }

    const rmlui_spike_web_step = b.step("rmlui-spike-web", "Build the RmlUi retained-UI spike for the browser");
    const rmlui_spike_native_step = b.step("rmlui-spike-native", "Build the RmlUi retained-UI spike natively");
    const editor_web_step = b.step("editor-web", "Build the Loomis editor for the browser");
    const editor_native_step = b.step("editor-native", "Build the Loomis editor natively with SDL3 + OpenGL + RmlUi");

    if (emxx != null and rmlui_wasm_prefix != null) {
        const rmlui_web = b.addSystemCommand(&.{emxx.?});
        rmlui_web.addArgs(&.{
            "-O2",
            "-std=c++17",
            "-fexceptions",
            "-DRMLUI_STATIC_LIB",
            "-sUSE_FREETYPE=1",
            "-sMAX_WEBGL_VERSION=2",
            "-sMIN_WEBGL_VERSION=2",
            "-sALLOW_MEMORY_GROWTH=1",
        });
        rmlui_web.addArg(b.fmt("-I{s}/include", .{rmlui_wasm_prefix.?}));
        rmlui_web.addArg(b.fmt("-I{s}/backends", .{rmlui_wasm_prefix.?}));
        rmlui_web.addFileArg(b.path("spikes/rmlui/src/facade.cpp"));
        rmlui_web.addFileArg(.{
            .cwd_relative = b.pathJoin(&.{ rmlui_wasm_prefix.?, "backends", "RmlUi_Renderer_GL3.cpp" }),
        });
        rmlui_web.addFileArg(.{
            .cwd_relative = b.pathJoin(&.{ rmlui_wasm_prefix.?, "lib", "librmlui.a" }),
        });
        rmlui_web.addArgs(&.{
            "--no-entry",
            "-sMODULARIZE=1",
            "-sEXPORT_ES6=1",
            "-sENVIRONMENT=web,node",
            "-sSINGLE_FILE=1",
            "-sEXPORTED_FUNCTIONS=[\"_loomis_ui_init\",\"_loomis_ui_init_memory\",\"_loomis_ui_shutdown\",\"_loomis_ui_resize\",\"_loomis_ui_set_coarse_pointer\",\"_loomis_ui_is_dirty\",\"_loomis_ui_frame\",\"_loomis_ui_pointer_move\",\"_loomis_ui_pointer_down\",\"_loomis_ui_pointer_up\",\"_loomis_ui_pointer_leave\",\"_loomis_ui_wheel\",\"_loomis_ui_key_down\",\"_loomis_ui_key_up\",\"_loomis_ui_text_input\",\"_loomis_ui_text_input_codepoint\",\"_loomis_ui_selected_index\",\"_loomis_ui_selected_name\",\"_loomis_ui_gizmo_mode\",\"_loomis_ui_is_mobile\",\"_loomis_ui_drawer_open\",\"_loomis_ui_frame_count\",\"_loomis_ui_is_playing\",\"_malloc\",\"_free\"]",
            "-sEXPORTED_RUNTIME_METHODS=[\"HEAPU8\",\"UTF8ToString\"]",
            "-o",
        });
        const rmlui_web_module = rmlui_web.addOutputFileArg("rmlui_web.mjs");
        rmlui_spike_web_step.dependOn(&b.addInstallFileWithDir(rmlui_web_module, .prefix, "rmlui-spike-web/rmlui_web.mjs").step);
        rmlui_spike_web_step.dependOn(&b.addInstallFileWithDir(b.path("spikes/rmlui/web/index.html"), .prefix, "rmlui-spike-web/index.html").step);
        rmlui_spike_web_step.dependOn(&b.addInstallFileWithDir(b.path("spikes/rmlui/web/host.js"), .prefix, "rmlui-spike-web/host.js").step);
        rmlui_spike_web_step.dependOn(&b.addInstallFileWithDir(b.path("spikes/rmlui/assets/LatoLatin-Regular.ttf"), .prefix, "rmlui-spike-web/LatoLatin-Regular.ttf").step);
    } else {
        rmlui_spike_web_step.dependOn(&b.addFail(
            "the RmlUi web spike needs em++ and the RmlUi wasm prefix; run ./bootstrap.sh web (or pass -Demxx=... -Ddeps-prefix=...)",
        ).step);
    }

    // Loomis editor (browser): freestanding Zig runtime + Emscripten RmlUi facade sharing one
    // WebGL2 context on the canvas. The engine wasm imports the UI facade helpers via host.js.
    const editor_web_module = b.createModule(.{
        .root_source_file = b.path("apps/editor/src/main_web.zig"),
        .target = wasm_target,
        .optimize = .ReleaseSmall,
    });
    editor_web_module.addImport("loomis", engine_web);
    editor_web_module.addImport("editor_options", editor_options_module);
    const editor_web_exe = b.addExecutable(.{
        .name = "loomis_editor",
        .root_module = editor_web_module,
    });
    editor_web_exe.entry = .disabled;
    editor_web_exe.export_memory = true;
    editor_web_exe.rdynamic = true;
    editor_web_step.dependOn(&b.addInstallFileWithDir(editor_web_exe.getEmittedBin(), .prefix, "editor-web/loomis_editor.wasm").step);
    editor_web_step.dependOn(&b.addInstallFileWithDir(b.path("apps/editor/web/index.html"), .prefix, "editor-web/index.html").step);
    editor_web_step.dependOn(&b.addInstallFileWithDir(b.path("apps/editor/web/host.js"), .prefix, "editor-web/host.js").step);
    editor_web_step.dependOn(&b.addInstallFileWithDir(b.path("apps/editor/assets/LatoLatin-Regular.ttf"), .prefix, "editor-web/LatoLatin-Regular.ttf").step);
    const editor_project_install = b.addInstallDirectory(.{
        .source_dir = b.path("apps/editor/project"),
        .install_dir = .prefix,
        .install_subdir = "editor-web/project",
    });
    editor_web_step.dependOn(&editor_project_install.step);
    if (emxx != null and rmlui_wasm_prefix != null and luau_web_output != null) {
        const editor_ui_web = b.addSystemCommand(&.{emxx.?});
        editor_ui_web.addArgs(&.{
            "-O2",
            "-std=c++17",
            "-fexceptions",
            "-DRMLUI_STATIC_LIB",
            "-sUSE_FREETYPE=1",
            "-sMAX_WEBGL_VERSION=2",
            "-sMIN_WEBGL_VERSION=2",
            "-sALLOW_MEMORY_GROWTH=1",
        });
        editor_ui_web.addArg(b.fmt("-I{s}/include", .{rmlui_wasm_prefix.?}));
        editor_ui_web.addArg(b.fmt("-I{s}/backends", .{rmlui_wasm_prefix.?}));
        editor_ui_web.addFileArg(b.path("apps/editor/src/editor_ui.cpp"));
        editor_ui_web.addFileArg(.{
            .cwd_relative = b.pathJoin(&.{ rmlui_wasm_prefix.?, "backends", "RmlUi_Renderer_GL3.cpp" }),
        });
        editor_ui_web.addFileArg(.{
            .cwd_relative = b.pathJoin(&.{ rmlui_wasm_prefix.?, "lib", "librmlui.a" }),
        });
        editor_ui_web.addArgs(&.{
            "--no-entry",
            "-sMODULARIZE=1",
            "-sEXPORT_ES6=1",
            "-sENVIRONMENT=web,node",
            "-sSINGLE_FILE=1",
            "-sEXPORTED_FUNCTIONS=[\"_loomis_ui_init\",\"_loomis_ui_init_memory\",\"_loomis_ui_shutdown\",\"_loomis_ui_resize\",\"_loomis_ui_set_dp_ratio\",\"_loomis_ui_is_dirty\",\"_loomis_ui_invalidate\",\"_loomis_ui_frame\",\"_loomis_ui_pointer_move\",\"_loomis_ui_pointer_down\",\"_loomis_ui_pointer_up\",\"_loomis_ui_pointer_leave\",\"_loomis_ui_touch_scroll_begin\",\"_loomis_ui_touch_scroll_by\",\"_loomis_ui_touch_scroll_end\",\"_loomis_ui_wheel\",\"_loomis_ui_key_down\",\"_loomis_ui_key_up\",\"_loomis_ui_text_input_codepoint\",\"_loomis_ui_copy_clipboard\",\"_loomis_ui_get_clipboard\",\"_loomis_ui_text_input_active\",\"_loomis_ui_text_input_rect\",\"_loomis_ui_text_input_value_copy\",\"_loomis_ui_ime_begin\",\"_loomis_ui_ime_update\",\"_loomis_ui_ime_commit\",\"_loomis_ui_ime_cancel\",\"_loomis_ui_text_editing_utf8\",\"_loomis_ui_set_header\",\"_loomis_ui_set_play_state\",\"_loomis_ui_set_status\",\"_loomis_ui_set_profiler\",\"_loomis_ui_set_layout\",\"_loomis_ui_set_panel_layout\",\"_loomis_ui_clear_nodes\",\"_loomis_ui_add_node\",\"_loomis_ui_commit_nodes\",\"_loomis_ui_set_selection\",\"_loomis_ui_set_reference\",\"_loomis_ui_clear_definitions\",\"_loomis_ui_add_definition\",\"_loomis_ui_commit_definitions\",\"_loomis_ui_set_model\",\"_loomis_ui_set_terrain\",\"_loomis_ui_set_sdf\",\"_loomis_ui_set_voxel\",\"_loomis_ui_set_tilemap\",\"_loomis_ui_set_tile_authoring\",\"_loomis_ui_set_tileset_slice\",\"_loomis_ui_set_atlas_image\",\"_loomis_ui_set_auto_tile_state\",\"_loomis_ui_clear_model_params\",\"_loomis_ui_add_model_param\",\"_loomis_ui_commit_model_params\",\"_loomis_ui_clear_authoring_components\",\"_loomis_ui_add_available_component\",\"_loomis_ui_add_authoring_component\",\"_loomis_ui_add_authoring_field\",\"_loomis_ui_commit_authoring_components\",\"_loomis_ui_clear_scenes\",\"_loomis_ui_add_scene\",\"_loomis_ui_commit_scenes\",\"_loomis_ui_clear_scripts\",\"_loomis_ui_add_script\",\"_loomis_ui_commit_scripts\",\"_loomis_ui_set_script_details\",\"_loomis_ui_viewport_rect\",\"_loomis_ui_poll_command\",\"_loomis_ui_command_index\",\"_loomis_ui_command_flag\",\"_loomis_ui_command_value\",\"_loomis_ui_command_text_copy\",\"_loomis_ui_element_rect\",\"_loomis_ui_element_child_count\",\"_loomis_ui_scroll_element_into_view\",\"_malloc\",\"_free\"]",
            "-sEXPORTED_RUNTIME_METHODS=[\"HEAPU8\",\"HEAP32\"]",
            "-o",
        });
        const editor_ui_web_module = editor_ui_web.addOutputFileArg("editor_ui_web.mjs");
        editor_web_step.dependOn(&editor_ui_web.step);
        editor_web_step.dependOn(&b.addInstallFileWithDir(editor_ui_web_module, .prefix, "editor-web/editor_ui_web.mjs").step);
        editor_web_step.dependOn(luau_web_build_step.?);
        editor_web_step.dependOn(&b.addInstallFileWithDir(luau_web_output.?, .prefix, "editor-web/luau_web.mjs").step);
    } else {
        editor_web_step.dependOn(&b.addFail(
            "the editor web build needs em++ and the web dependency prefixes; run ./bootstrap.sh web (or pass -Demxx=... -Ddeps-prefix=...)",
        ).step);
    }

    // Native host: SDL3 provides the window, GL context, and input events. Dependencies
    // default to the cache populated by ./bootstrap.sh; override with -Ddeps-prefix=... or
    // the individual -D...-prefix options.
    const native_step = b.step("native", "Build the Phase 0 SDL3 + OpenGL spike");
    const sandbox_native_step = b.step("sandbox-native", "Build the sandbox natively with SDL3 + OpenGL + Luau");
    const animal_hospital_native_step = b.step("animal-hospital-native", "Build the Animal Hospital proof slice natively");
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
        } else {
            sandbox_native_step.dependOn(&b.addFail(
                "the native sandbox needs a Luau prefix; run ./bootstrap.sh (or pass -Ddeps-prefix=...)",
            ).step);
            animal_hospital_native_step.dependOn(&b.addFail(
                "the native animal-hospital app needs a Luau prefix; run ./bootstrap.sh (or pass -Ddeps-prefix=...)",
            ).step);
        }
        if (rmlui_prefix) |rp| {
            const rmlui_facade = b.addSystemCommand(&.{ cxx, "-O2", "-std=c++17", "-fPIC", "-DRMLUI_STATIC_LIB" });
            rmlui_facade.addArg(b.fmt("-I{s}/include", .{rp}));
            rmlui_facade.addArg(b.fmt("-I{s}/backends", .{rp}));
            // RmlUi may include freetype headers.
            rmlui_facade.addArg("-I/usr/include/freetype2");
            rmlui_facade.addArg("-I/data/data/com.termux/files/usr/include/freetype2");
            rmlui_facade.addArg("-I/usr/local/include/freetype2");
            rmlui_facade.addArg("-c");
            rmlui_facade.addFileArg(b.path("spikes/rmlui/src/facade.cpp"));
            rmlui_facade.addArg("-o");
            const rmlui_facade_object = rmlui_facade.addOutputFileArg("rmlui_facade.o");

            const rmlui_renderer = b.addSystemCommand(&.{ cxx, "-O2", "-std=c++17", "-fPIC", "-DRMLUI_STATIC_LIB" });
            rmlui_renderer.addArg(b.fmt("-I{s}/include", .{rp}));
            rmlui_renderer.addArg(b.fmt("-I{s}/backends", .{rp}));
            rmlui_renderer.addArg("-c");
            rmlui_renderer.addFileArg(.{
                .cwd_relative = b.pathJoin(&.{ rp, "backends", "RmlUi_Renderer_GL3.cpp" }),
            });
            rmlui_renderer.addArg("-o");
            const rmlui_renderer_object = rmlui_renderer.addOutputFileArg("RmlUi_Renderer_GL3.o");

            const rmlui_native_module = b.createModule(.{
                .root_source_file = b.path("spikes/rmlui/src/main_native.zig"),
                .target = target,
                .optimize = optimize,
            });
            rmlui_native_module.addImport("sdl3", sdl3_module);
            rmlui_native_module.link_libc = true;
            rmlui_native_module.addLibraryPath(.{ .cwd_relative = b.pathJoin(&.{ prefix, "lib" }) });
            rmlui_native_module.addRPathSpecial(b.pathJoin(&.{ prefix, "lib" }));
            rmlui_native_module.linkSystemLibrary("SDL3", .{});
            rmlui_native_module.addObjectFile(rmlui_facade_object);
            rmlui_native_module.addObjectFile(rmlui_renderer_object);
            rmlui_native_module.addObjectFile(.{
                .cwd_relative = b.pathJoin(&.{ rp, "lib", "librmlui.a" }),
            });
            addCxxRuntime(b, cxx, rmlui_native_module);
            rmlui_native_module.linkSystemLibrary("m", .{});
            rmlui_native_module.linkSystemLibrary("dl", .{});
            rmlui_native_module.linkSystemLibrary("freetype", .{});
            const rmlui_native_exe = b.addExecutable(.{
                .name = "loomis_rmlui_spike_native",
                .root_module = rmlui_native_module,
            });
            rmlui_spike_native_step.dependOn(&b.addInstallArtifact(rmlui_native_exe, .{
                .dest_dir = .{ .override = .prefix },
            }).step);

            // Loomis editor (native): shared Zig runtime + RmlUi facade on the SDL OpenGL context.
            const editor_facade = b.addSystemCommand(&.{ cxx, "-O2", "-std=c++17", "-fPIC", "-DRMLUI_STATIC_LIB" });
            editor_facade.addArg(b.fmt("-I{s}/include", .{rp}));
            editor_facade.addArg(b.fmt("-I{s}/backends", .{rp}));
            editor_facade.addArg(b.fmt("-I{s}/include", .{prefix}));
            // RmlUi may include freetype headers.
            editor_facade.addArg("-I/usr/include/freetype2");
            editor_facade.addArg("-I/data/data/com.termux/files/usr/include/freetype2");
            editor_facade.addArg("-I/usr/local/include/freetype2");
            editor_facade.addArg("-c");
            editor_facade.addFileArg(b.path("apps/editor/src/editor_ui.cpp"));
            editor_facade.addArg("-o");
            const editor_facade_object = editor_facade.addOutputFileArg("editor_ui.o");

            if (luau_prefix) |lp| {
                const editor_luau_bridge = b.addSystemCommand(&.{ cxx, "-O2", "-std=c++17", "-fPIC" });
                for ([_][]const u8{ "VM", "Compiler", "Ast", "Common" }) |include_dir| {
                    editor_luau_bridge.addArg(b.fmt("-I{s}/include/{s}", .{ lp, include_dir }));
                }
                editor_luau_bridge.addArg("-c");
                editor_luau_bridge.addFileArg(b.path("src/scripting/luau_bridge.cpp"));
                editor_luau_bridge.addArg("-o");
                const editor_luau_bridge_object = editor_luau_bridge.addOutputFileArg("editor_luau_bridge.o");

                const editor_native_module = b.createModule(.{
                    .root_source_file = b.path("apps/editor/src/main_native.zig"),
                    .target = target,
                    .optimize = optimize,
                });
                editor_native_module.addImport("loomis", loomis);
                editor_native_module.addImport("editor_options", editor_options_module);
                editor_native_module.addImport("sdl3", sdl3_module);
                editor_native_module.addImport("native_platform", native_platform_module);
                editor_native_module.link_libc = true;
                editor_native_module.addLibraryPath(.{ .cwd_relative = b.pathJoin(&.{ prefix, "lib" }) });
                editor_native_module.addRPathSpecial(b.pathJoin(&.{ prefix, "lib" }));
                editor_native_module.linkSystemLibrary("SDL3", .{});
                editor_native_module.addObjectFile(editor_facade_object);
                editor_native_module.addObjectFile(rmlui_renderer_object);
                editor_native_module.addObjectFile(.{
                    .cwd_relative = b.pathJoin(&.{ rp, "lib", "librmlui.a" }),
                });
                editor_native_module.addObjectFile(editor_luau_bridge_object);
                for ([_][]const u8{ "VM", "Compiler", "Ast", "Bytecode", "Common" }) |library| {
                    editor_native_module.addObjectFile(.{
                        .cwd_relative = b.pathJoin(&.{ lp, "lib", b.fmt("libLuau.{s}.a", .{library}) }),
                    });
                }
                addCxxRuntime(b, cxx, editor_native_module);
                editor_native_module.linkSystemLibrary("m", .{});
                editor_native_module.linkSystemLibrary("dl", .{});
                editor_native_module.linkSystemLibrary("freetype", .{});
                const editor_native_exe = b.addExecutable(.{
                    .name = "loomis_editor_native",
                    .root_module = editor_native_module,
                });
                editor_native_step.dependOn(&b.addInstallArtifact(editor_native_exe, .{
                    .dest_dir = .{ .override = .prefix },
                }).step);
            } else {
                editor_native_step.dependOn(&b.addFail(
                    "the native editor needs a Luau prefix; run ./bootstrap.sh (or pass -Ddeps-prefix=...)",
                ).step);
            }
        } else {
            rmlui_spike_native_step.dependOn(&b.addFail(
                "the RmlUi native spike needs an RmlUi prefix; run ./bootstrap.sh (or pass -Ddeps-prefix=...)",
            ).step);
            editor_native_step.dependOn(&b.addFail(
                "the native editor needs an RmlUi prefix; run ./bootstrap.sh (or pass -Ddeps-prefix=...)",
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
        rmlui_spike_native_step.dependOn(&b.addFail(
            "the native RmlUi spike needs an SDL3 prefix; run ./bootstrap.sh (or pass -Ddeps-prefix=...)",
        ).step);
        editor_native_step.dependOn(&b.addFail(
            "the native editor needs SDL3, RmlUi, and Luau prefixes; run ./bootstrap.sh (or pass -Ddeps-prefix=...)",
        ).step);
    }

    const editor_headless_smoke_step = b.step("editor-headless-smoke", "Build the headless Loomis editor UI smoke (no SDL/GL)");
    if (rmlui_prefix) |rp| {
        if (luau_prefix) |lp| {
            const smoke_facade = b.addSystemCommand(&.{ cxx, "-O2", "-std=c++17", "-fPIC", "-DRMLUI_STATIC_LIB", "-DLOOMIS_UI_HEADLESS" });
            smoke_facade.addArg(b.fmt("-I{s}/include", .{rp}));
            smoke_facade.addArg(b.fmt("-I{s}/backends", .{rp}));
            // RmlUi may include freetype headers.
            smoke_facade.addArg("-I/usr/include/freetype2");
            smoke_facade.addArg("-I/data/data/com.termux/files/usr/include/freetype2");
            smoke_facade.addArg("-I/usr/local/include/freetype2");
            smoke_facade.addArg("-c");
            smoke_facade.addFileArg(b.path("apps/editor/src/editor_ui.cpp"));
            smoke_facade.addArg("-o");
            const smoke_facade_object = smoke_facade.addOutputFileArg("editor_ui_headless.o");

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

            const smoke_module = b.createModule(.{
                .root_source_file = b.path("apps/editor/src/main_headless_smoke.zig"),
                .target = target,
                .optimize = optimize,
            });
            smoke_module.addImport("loomis", loomis);
            smoke_module.addImport("editor_options", editor_options_module);
            smoke_module.link_libc = true;
            smoke_module.addObjectFile(smoke_facade_object);
            smoke_module.addObjectFile(smoke_stubs_object);
            smoke_module.addObjectFile(.{ .cwd_relative = b.pathJoin(&.{ rp, "lib", "librmlui.a" }) });
            smoke_module.addObjectFile(smoke_luau_bridge_object);
            for ([_][]const u8{ "VM", "Compiler", "Ast", "Bytecode", "Common" }) |library| {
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
            smoke_module.linkSystemLibrary("freetype", .{});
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
    } else {
        editor_headless_smoke_step.dependOn(&b.addFail("headless editor smoke needs an RmlUi prefix; run ./bootstrap.sh").step);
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
    });
    android_engine_loomis.addCSourceFile(.{ .file = b.path("src/ui/font_stb.c"), .flags = &.{} });
    const android_engine_module = b.createModule(.{
        .root_source_file = b.path("platform/android/engine_main.zig"),
        .target = android_target,
        .optimize = optimize,
        .pic = true,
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
    // archive. The C++ RmlUi facade, Luau bridge and NativeActivity glue are compiled by the
    // NDK toolchain in tools/build_android.sh and linked together into libloomis_android.so.
    const android_editor_runtime = b.createModule(.{
        .root_source_file = b.path("apps/editor/src/runtime.zig"),
        .target = android_target,
        .optimize = optimize,
        .pic = true,
    });
    android_editor_runtime.addImport("loomis", android_engine_loomis);
    android_editor_runtime.addImport("editor_options", editor_options_module);
    const android_editor_module = b.createModule(.{
        .root_source_file = b.path("platform/android/editor_main.zig"),
        .target = android_target,
        .optimize = optimize,
        .pic = true,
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
