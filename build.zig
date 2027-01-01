const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const root_mod = b.createModule(.{
        .root_source_file = b.path("source/root.zig"),
        .target = target,
        .optimize = optimize,
    });

    const tests = b.addTest(.{
        .root_module = root_mod,
    });
    const run_tests = b.addRunArtifact(tests);
    const test_step = b.step("test", "Run unit tests");
    test_step.dependOn(&run_tests.step);

    // Browser REPL compiler (wasm)
    const wasm_target = b.resolveTargetQuery(.{
        .cpu_arch = .wasm32,
        .os_tag = .freestanding,
    });
    const repl_mod = b.createModule(.{
        .root_source_file = b.path("source/repl_wasm.zig"),
        .target = wasm_target,
        .optimize = .ReleaseSmall,
    });
    repl_mod.addImport("tyto", b.createModule(.{
        .root_source_file = b.path("source/root.zig"),
        .target = wasm_target,
        .optimize = .ReleaseSmall,
    }));
    const repl_exe = b.addExecutable(.{
        .name = "tyto_repl",
        .root_module = repl_mod,
    });
    repl_exe.entry = .disabled;
    repl_exe.rdynamic = true;
    repl_exe.export_memory = true;

    const install_wasm = b.addInstallArtifact(repl_exe, .{});
    const wasm_step = b.step("wasm", "Build the browser REPL compiler wasm");
    wasm_step.dependOn(&install_wasm.step);

    // Install web assets alongside wasm for convenience
    const install_web = b.addInstallDirectory(.{
        .source_dir = b.path("web"),
        .install_dir = .prefix,
        .install_subdir = "web",
    });
    const install_wasm_to_web = b.addInstallFile(repl_exe.getEmittedBin(), "web/tyto_repl.wasm");

    const web_step = b.step("web", "Build wasm and install web assets");
    web_step.dependOn(&install_wasm.step);
    web_step.dependOn(&install_web.step);
    web_step.dependOn(&install_wasm_to_web.step);
}
