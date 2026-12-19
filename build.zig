const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const loomis = b.addModule("loomis", .{
        .root_source_file = b.path("src/loomis.zig"),
        .target = target,
        .optimize = optimize,
    });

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

    const test_step = b.step("test", "Run the Loomis core and Phase 0 tests");
    test_step.dependOn(&run_tests.step);
    test_step.dependOn(&run_spike_tests.step);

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

    const luau_prefix = b.option([]const u8, "luau-prefix", "Luau 0.751 prefix containing include/{VM,Compiler,Ast,Common} and lib/libLuau.*.a");
    const emxx = b.option([]const u8, "emxx", "Emscripten em++ path for the browser Luau module");
    const luau_wasm_lib = b.option([]const u8, "luau-wasm-lib", "Directory containing Emscripten-built libLuau.*.a libraries");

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
            "-sEXPORTED_FUNCTIONS=[\"_loomis_luau_context_create\",\"_loomis_luau_context_update\",\"_loomis_luau_context_start\",\"_loomis_luau_context_destroy_entity\",\"_loomis_luau_context_frame\",\"_loomis_luau_context_advance\",\"_loomis_luau_context_dispatch_event\",\"_loomis_luau_context_set_budget\",\"_loomis_luau_context_set_memory_budget\",\"_loomis_luau_context_reload\",\"_loomis_luau_context_validate_source\",\"_loomis_luau_context_destroy\",\"_malloc\",\"_free\"]",
            "-sEXPORTED_RUNTIME_METHODS=[\"addFunction\",\"HEAPU8\",\"HEAP32\",\"HEAPF64\"]",
            "-o",
        });
        const luau_web_module = web_luau.addOutputFileArg("luau_web.mjs");
        sandbox_web_step.dependOn(&web_luau.step);
        sandbox_web_step.dependOn(&b.addInstallFileWithDir(luau_web_module, .prefix, "sandbox-web/luau_web.mjs").step);
        animal_hospital_web_step.dependOn(&web_luau.step);
        animal_hospital_web_step.dependOn(&b.addInstallFileWithDir(luau_web_module, .prefix, "animal-hospital-web/luau_web.mjs").step);
    }

    // Native host: SDL3 provides the window, GL context, and input events. Point
    // `-Dsdl3-prefix=` at an SDL3 install prefix containing include/ and lib/.
    const native_step = b.step("native", "Build the Phase 0 SDL3 + OpenGL spike");
    const sandbox_native_step = b.step("sandbox-native", "Build the sandbox natively with SDL3 + OpenGL + Luau");
    const animal_hospital_native_step = b.step("animal-hospital-native", "Build the Animal Hospital proof slice natively");
    if (b.option([]const u8, "sdl3-prefix", "SDL3 install prefix containing include/ and lib/")) |prefix| {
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

        if (luau_prefix) |lp| {
            const sandbox_native_module = b.createModule(.{
                .root_source_file = b.path("apps/sandbox/src/main_native.zig"),
                .target = target,
                .optimize = optimize,
            });
            sandbox_native_module.addImport("loomis", loomis);
            sandbox_native_module.addImport("sdl3", sdl3_module);
            const native_platform_module = b.createModule(.{
                .root_source_file = b.path("platform/native.zig"),
                .target = target,
                .optimize = optimize,
            });
            native_platform_module.addImport("sdl3", sdl3_module);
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

            const bridge = b.addSystemCommand(&.{ "g++", "-O2", "-std=c++17", "-fPIC" });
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
            // Luau is built by g++, so link against the system libstdc++ ABI it uses.
            sandbox_native_module.addObjectFile(.{ .cwd_relative = "/usr/lib/x86_64-linux-gnu/libstdc++.so.6" });
            sandbox_native_module.addObjectFile(.{ .cwd_relative = "/usr/lib/x86_64-linux-gnu/libgcc_s.so.1" });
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
            animal_hospital_native_module.addObjectFile(.{ .cwd_relative = "/usr/lib/x86_64-linux-gnu/libstdc++.so.6" });
            animal_hospital_native_module.addObjectFile(.{ .cwd_relative = "/usr/lib/x86_64-linux-gnu/libgcc_s.so.1" });
            animal_hospital_native_module.linkSystemLibrary("m", .{});
        } else {
            sandbox_native_step.dependOn(&b.addFail(
                "the native sandbox needs a Luau prefix: add -Dluau-prefix=/path/to/luau-prefix",
            ).step);
            animal_hospital_native_step.dependOn(&b.addFail(
                "the native animal-hospital app needs a Luau prefix: add -Dluau-prefix=/path/to/luau-prefix",
            ).step);
        }
    } else {
        native_step.dependOn(&b.addFail(
            "the native spike needs an SDL3 prefix: zig build native -Dsdl3-prefix=/path/to/sdl3",
        ).step);
        sandbox_native_step.dependOn(&b.addFail(
            "the native sandbox needs an SDL3 prefix: zig build sandbox-native -Dsdl3-prefix=/path/to/sdl3",
        ).step);
        animal_hospital_native_step.dependOn(&b.addFail(
            "the native animal-hospital app needs an SDL3 prefix: zig build animal-hospital-native -Dsdl3-prefix=/path/to/sdl3",
        ).step);
    }
}
