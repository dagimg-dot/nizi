//! Where a picture-in-picture window was when it closed, kept as a niri window
//! rule. niri's config includes the file, so niri itself opens the next one
//! there.
const std = @import("std");
const Niri = @import("niri.zig").Niri;
const Layout = @import("niri.zig").Layout;
const Output = @import("niri.zig").Output;
const Allocator = std.mem.Allocator;

/// What Chromium browsers call it.
pub const TITLE = "Picture in picture";
const FOLDER = ".local/state/nizi";
const FILE = "picture-in-picture.kdl";

pub fn save(niri: Niri, arena: Allocator, home: []const u8, output: []const u8, layout: Layout) !void {
    const screen = (try niri.output(arena, output) orelse return).logical orelse return;
    const text = try rule(arena, layout, screen) orelse return;

    const folder = try std.fs.path.join(arena, &.{ home, FOLDER });
    const file = try std.fs.path.join(arena, &.{ folder, FILE });
    const cwd = std.Io.Dir.cwd();

    // niri reloads its config when the file changes, so don't touch it for nothing.
    var buf: [1024]u8 = undefined;
    const before = cwd.readFile(niri.io, file, &buf) catch "";
    if (std.mem.eql(u8, before, text)) return;

    // Renamed into place: niri must never read half a rule.
    const half = try std.fmt.allocPrint(arena, "{s}.new", .{file});
    try cwd.createDirPath(niri.io, folder);
    try cwd.writeFile(niri.io, .{ .sub_path = half, .data = text });
    try cwd.rename(half, cwd, file, niri.io);
}

/// Null when niri doesn't say where the window is.
///
/// Measured from the bottom right. niri reports places on the whole screen but
/// takes them within the part below the bar, so from the top the window would
/// sink by the height of the bar each time.
fn rule(arena: Allocator, layout: Layout, screen: Output.Size) !?[]const u8 {
    const x, const y = layout.tile_pos_in_workspace_view orelse return null;
    const width, const height = layout.window_size;
    if (width <= 0 or height <= 0) return null;

    return try std.fmt.allocPrint(arena,
        \\// Written by nizi when a picture-in-picture window closes.
        \\window-rule {{
        \\    match title="^{s}$"
        \\    default-column-width {{ fixed {d}; }}
        \\    default-window-height {{ fixed {d}; }}
        \\    default-floating-position x={d} y={d} relative-to="bottom-right"
        \\}}
        \\
    , .{ TITLE, width, height, gap(screen.width, x, layout.tile_size[0]), gap(screen.height, y, layout.tile_size[1]) });
}

/// From the window's far edge to the screen's, in whole pixels.
fn gap(screen: u32, start: f64, size: f64) i32 {
    return @round(@as(f64, @floatFromInt(screen)) - start - size);
}

test "the rule says where the window was" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();

    const layout: Layout = .{ .tile_size = .{ 640, 360 }, .window_size = .{ 640, 360 }, .tile_pos_in_workspace_view = .{ 2016 - 640 - 24, 1260 - 360 - 30 } };
    try std.testing.expectEqualStrings(
        \\// Written by nizi when a picture-in-picture window closes.
        \\window-rule {
        \\    match title="^Picture in picture$"
        \\    default-column-width { fixed 640; }
        \\    default-window-height { fixed 360; }
        \\    default-floating-position x=24 y=30 relative-to="bottom-right"
        \\}
        \\
    , (try rule(arena.allocator(), layout, .{ .width = 2016, .height = 1260 })).?);

    var nowhere = layout;
    nowhere.tile_pos_in_workspace_view = null;
    try std.testing.expectEqual(null, try rule(arena.allocator(), nowhere, .{ .width = 2016, .height = 1260 }));

    var empty = layout;
    empty.window_size = .{ 0, 360 };
    try std.testing.expectEqual(null, try rule(arena.allocator(), empty, .{ .width = 2016, .height = 1260 }));
}

test "a window opened from the rule gives the same rule again" {
    // niri puts windows on whole physical pixels: at scale 1.5 those are thirds.
    const scale = 1.5;
    for (0..50) |asked| {
        const start = @round((2016 - 415 - @as(f64, @floatFromInt(asked))) * scale) / scale;
        try std.testing.expectEqual(@as(i32, @intCast(asked)), gap(2016, start, 415));
    }
}
