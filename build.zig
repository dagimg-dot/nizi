const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const main = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .strip = optimize != .debug,
    });

    const exe = b.addExecutable(.{ .name = "nizi", .root_module = main });
    b.installArtifact(exe);

    const tests = b.addTest(.{ .root_module = main });
    b.step("test", "Run unit tests").dependOn(&b.addRunArtifact(tests).step);
}
