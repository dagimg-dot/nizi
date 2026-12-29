//! `nizi follow`: the focused window comes along to every workspace, until the
//! key is pressed again. The ids are kept in a small file that `nizi watch`
//! reads at every switch, so the two need no other way to talk.
const std = @import("std");
const Niri = @import("niri.zig").Niri;
const Window = @import("niri.zig").Window;
const Layout = @import("niri.zig").Layout;
const Allocator = std.mem.Allocator;

/// Room for a few thousand ids. A session has a handful.
const LONGEST = 64 * 1024;

pub fn key(niri: Niri, arena: Allocator) !void {
    const w = for (try niri.windows(arena)) |*w| {
        if (w.is_focused) break w;
    } else return;

    const change = try toggle(arena, w, try list(niri, arena));

    var text: std.ArrayList(u8) = .empty;
    for (change.list) |id| try text.print(arena, "{d}\n", .{id});
    try std.Io.Dir.cwd().writeFile(niri.io, .{ .sub_path = try path(niri, arena), .data = text.items });

    if (!change.float) return;
    try niri.do(arena, .{ .MoveWindowToFloating = .{ .id = w.id } });
    // It would keep its size, and one that filled the screen would then cover
    // every workspace.
    try niri.do(arena, .{ .SetWindowWidth = .{ .id = w.id, .change = .{ .SetProportion = 33.333 } } });
    try niri.do(arena, .{ .SetWindowHeight = .{ .id = w.id, .change = .{ .SetProportion = 50 } } });
}

/// The windows that follow. Some may have closed since.
pub fn list(niri: Niri, arena: Allocator) ![]const u64 {
    const text = std.Io.Dir.cwd().readFile(niri.io, try path(niri, arena), try arena.alloc(u8, LONGEST)) catch |err| switch (err) {
        error.FileNotFound => return &.{},
        else => return err,
    };
    return parse(arena, text);
}

fn parse(arena: Allocator, text: []const u8) ![]const u64 {
    var ids: std.ArrayList(u64) = .empty;
    var lines = std.mem.tokenizeScalar(u8, text, '\n');
    while (lines.next()) |line| {
        try ids.append(arena, std.fmt.parseInt(u64, line, 10) catch continue);
    }
    return ids.items;
}

/// Beside niri's socket: that name is new in every session, and so is the list.
fn path(niri: Niri, arena: Allocator) ![]const u8 {
    return std.fmt.allocPrint(arena, "{s}.follow", .{niri.path});
}

const Change = struct { list: []const u64, float: bool };

fn toggle(arena: Allocator, w: *const Window, ids: []const u64) !Change {
    const listed = std.mem.indexOfScalar(u64, ids, w.id) != null;

    var new: std.ArrayList(u64) = .empty;
    for (ids) |id| if (id != w.id) try new.append(arena, id);
    // Only floating windows follow, so for a tiled one the key means "start".
    if (!listed or !w.is_floating) try new.append(arena, w.id);

    return .{ .list = new.items, .float = !w.is_floating };
}

test "the key starts and stops, and a tiled window always starts" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const layout: Layout = .{ .tile_size = .{ 0, 0 }, .window_size = .{ 0, 0 } };
    const tiled: Window = .{ .id = 7, .layout = layout };
    const floating: Window = .{ .id = 7, .is_floating = true, .layout = layout };

    try std.testing.expectEqualDeep(Change{ .list = &.{ 3, 7 }, .float = true }, try toggle(a, &tiled, &.{3}));
    try std.testing.expectEqualDeep(Change{ .list = &.{ 3, 7 }, .float = true }, try toggle(a, &tiled, &.{ 7, 3 }));
    try std.testing.expectEqualDeep(Change{ .list = &.{ 3, 7 }, .float = false }, try toggle(a, &floating, &.{3}));
    try std.testing.expectEqualDeep(Change{ .list = &.{3}, .float = false }, try toggle(a, &floating, &.{ 7, 3 }));
}

test "a line that isn't a number is skipped" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();

    try std.testing.expectEqualSlices(u64, &.{ 12, 5 }, try parse(arena.allocator(), "12\nx\n\n5\n"));
}
