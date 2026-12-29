//! `nizi focus` takes you to an app's window, `nizi bring` takes the window to
//! you. Both start the app when it has none.
const std = @import("std");
const Niri = @import("niri.zig").Niri;
const Window = @import("niri.zig").Window;
const Allocator = std.mem.Allocator;

const Choice = union(enum) { launch, nothing, focus: u64, bring: struct { id: u64, to: u64 } };

/// `args`: the app's id, then the command that starts it.
pub fn go(niri: Niri, arena: Allocator, args: []const [:0]const u8) !void {
    try act(niri, arena, args, choose(try niri.windows(arena), args[0]));
}

pub fn bring(niri: Niri, arena: Allocator, args: []const [:0]const u8) !void {
    const here = for (try niri.workspaces(arena)) |w| {
        if (w.is_focused) break w.id;
    } else return error.NoFocusedWorkspace;

    try act(niri, arena, args, chooseToBring(try niri.windows(arena), args[0], here));
}

fn act(niri: Niri, arena: Allocator, args: []const [:0]const u8, choice: Choice) !void {
    switch (choice) {
        .launch => try launch(niri.io, arena, args),
        .nothing => {},
        .focus => |id| try niri.do(arena, .{ .FocusWindow = .{ .id = id } }),
        .bring => |w| {
            try niri.do(arena, .{ .MoveWindowToWorkspace = .{ .window_id = w.id, .reference = .{ .Id = w.to }, .focus = true } });
            try niri.do(arena, .{ .FocusWindow = .{ .id = w.id } });
        },
    }
}

/// Becomes the command: no shell in between, and nizi doesn't stay around.
fn launch(io: std.Io, arena: Allocator, args: []const [:0]const u8) !noreturn {
    const words = if (args.len > 1) args[1..] else args;
    const argv = try arena.alloc([]const u8, words.len);
    for (words, argv) |word, *arg| arg.* = word;

    const err = std.process.replace(io, .{ .argv = argv });
    std.log.err("can't start {s}: {t}", .{ words[0], err });
    std.process.exit(127);
}

fn choose(windows: []const Window, app: []const u8) Choice {
    var last_used: ?*const Window = null;
    var focused: ?u64 = null;
    for (windows) |*w| {
        if (!isApp(w, app)) continue;
        if (w.is_focused) focused = w.id;
        last_used = later(last_used, w);
    }

    const current = focused orelse return .{ .focus = (last_used orelse return .launch).id };
    const next = nextAfter(windows, app, current);
    return if (next == current) .nothing else .{ .focus = next };
}

fn chooseToBring(windows: []const Window, app: []const u8, here: u64) Choice {
    var last_here: ?*const Window = null;
    var last_elsewhere: ?*const Window = null;
    var on_it = false;
    for (windows) |*w| {
        if (!isApp(w, app)) continue;
        if (w.is_focused) on_it = true;
        if (w.workspace_id == here) last_here = later(last_here, w) else last_elsewhere = later(last_elsewhere, w);
    }

    if (last_here) |w| if (!on_it) return .{ .focus = w.id };
    if (last_elsewhere) |w| return .{ .bring = .{ .id = w.id, .to = here } };
    return if (last_here == null) .launch else .nothing;
}

fn isApp(w: *const Window, app: []const u8) bool {
    return std.mem.eql(u8, w.app_id orelse return false, app);
}

/// Whichever was used later. One that never was counts as oldest.
fn later(best: ?*const Window, w: *const Window) *const Window {
    const b = best orelse return w;
    const new = w.focus_timestamp orelse return b;
    const old = b.focus_timestamp orelse return w;
    return if (new.secs > old.secs or (new.secs == old.secs and new.nanos > old.nanos)) w else b;
}

/// The next higher id, and after the highest the lowest. niri lists windows in
/// no particular order, so going by the list could skip some.
fn nextAfter(windows: []const Window, app: []const u8, current: u64) u64 {
    var next: ?u64 = null;
    var lowest = current;
    for (windows) |*w| {
        if (!isApp(w, app)) continue;
        lowest = @min(lowest, w.id);
        if (w.id > current) next = @min(next orelse w.id, w.id);
    }
    return next orelse lowest;
}

fn window(id: u64, app: ?[]const u8, workspace: u64, used: ?u64) Window {
    return .{
        .id = id,
        .app_id = app,
        .workspace_id = workspace,
        .focus_timestamp = if (used) |secs| .{ .secs = secs, .nanos = 0 } else null,
        .layout = .{ .tile_size = .{ 0, 0 }, .window_size = .{ 0, 0 } },
    };
}

fn focusedWindow(id: u64, app: []const u8, workspace: u64) Window {
    var w = window(id, app, workspace, 1000);
    w.is_focused = true;
    return w;
}

test "focus: launch, go to the one used last, then around in order" {
    const expectEqual = std.testing.expectEqual;
    const other = focusedWindow(1, "brave", 1);

    try expectEqual(Choice.launch, choose(&.{ other, window(2, null, 1, 5) }, "foot"));
    try expectEqual(Choice.nothing, choose(&.{focusedWindow(3, "foot", 1)}, "foot"));
    try expectEqual(Choice{ .focus = 3 }, choose(&.{ other, window(3, "foot", 1, null) }, "foot"));
    try expectEqual(Choice{ .focus = 4 }, choose(&.{ other, window(3, "foot", 1, null), window(4, "foot", 2, 7), window(5, "foot", 1, 6) }, "foot"));

    // Listed out of order, as niri does.
    try expectEqual(Choice{ .focus = 5 }, choose(&.{ window(9, "foot", 1, 8), focusedWindow(3, "foot", 1), window(5, "foot", 1, 1) }, "foot"));
    try expectEqual(Choice{ .focus = 3 }, choose(&.{ window(5, "foot", 1, 1), focusedWindow(9, "foot", 1), window(3, "foot", 1, 8) }, "foot"));
}

test "bring: one more window with each press" {
    const expectEqual = std.testing.expectEqual;
    const other = focusedWindow(1, "brave", 1);
    const near = window(3, "foot", 1, 2);
    const far = window(4, "foot", 2, 5);
    const further = window(5, "foot", 3, 9);

    try expectEqual(Choice.launch, chooseToBring(&.{other}, "foot", 1));
    try expectEqual(Choice{ .focus = 3 }, chooseToBring(&.{ other, near, further }, "foot", 1));
    try expectEqual(Choice{ .bring = .{ .id = 5, .to = 1 } }, chooseToBring(&.{ other, far, further }, "foot", 1));
    try expectEqual(Choice{ .bring = .{ .id = 4, .to = 1 } }, chooseToBring(&.{ focusedWindow(3, "foot", 1), far }, "foot", 1));
    try expectEqual(Choice.nothing, chooseToBring(&.{ focusedWindow(3, "foot", 1), window(6, "foot", 1, 1) }, "foot", 1));
}
