//! `nizi watch`: keeps picture-in-picture, and the windows `nizi follow` lists,
//! on the workspace you see. Runs for as long as niri does.
const std = @import("std");
const Niri = @import("niri.zig").Niri;
const Action = @import("niri.zig").Action;
const Event = @import("niri.zig").Event;
const parse = @import("niri.zig").parse;
const State = @import("state.zig").State;
const follow = @import("follow.zig");
const pip = @import("pip.zig");
const Allocator = std.mem.Allocator;

pub fn run(niri: Niri, gpa: Allocator, home: ?[]const u8) !void {
    var state: State = .init(gpa);
    defer state.deinit();

    var line_arena: std.heap.ArenaAllocator = .init(gpa);
    defer line_arena.deinit();

    var events = try niri.events();
    while (true) {
        while (try events.next()) |line| {
            _ = line_arena.reset(.{ .retain_with_limit = 256 * 1024 });
            handle(niri, &state, line_arena.allocator(), home, line) catch |err| {
                std.log.err("{t}, at {s}", .{ err, line[0..@min(line.len, 30)] });
            };
        }
        events.close();

        // niri also ends the stream of a reader that falls too far behind. The
        // new one starts with everything as it is now, and `state` still knows
        // how it was, so a switch in between isn't missed.
        events = niri.events() catch {
            std.log.info("niri has closed", .{});
            return;
        };
    }
}

fn handle(niri: Niri, state: *State, arena: Allocator, home: ?[]const u8, line: []const u8) !void {
    const event = try parse(Event, arena, line);
    const may_switch = event.WorkspacesChanged != null or event.WorkspaceActivated != null;
    const followed = if (may_switch) follow.list(niri, arena) catch |err| none: {
        std.log.err("can't read the follow list: {t}", .{err});
        break :none &.{};
    } else &.{};

    var actions: std.ArrayList(Action) = .empty;
    const closed = try state.apply(event, followed, arena, &actions);

    for (actions.items) |action| niri.do(arena, action) catch |err| switch (err) {
        // As you log out. The stream ends next.
        error.CantReachNiri => return,
        else => std.log.err("can't move a window: {t}", .{err}),
    };

    const w = closed orelse return;
    const output = state.outputOf(w.workspace orelse return) orelse return;
    try pip.save(niri, arena, home orelse return, output, w.layout);
}
