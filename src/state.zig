//! What `nizi watch` knows: the workspaces, the floating windows, and from
//! those when to move a window. Never talks to niri itself.
const std = @import("std");
const Action = @import("niri.zig").Action;
const Event = @import("niri.zig").Event;
const Layout = @import("niri.zig").Layout;
const Window = @import("niri.zig").Window;
const Workspace = @import("niri.zig").Workspace;
const parse = @import("niri.zig").parse;
const pip = @import("pip.zig");
const Allocator = std.mem.Allocator;

/// A floating window. The others never follow.
pub const Floating = struct {
    id: u64,
    workspace: ?u64,
    is_pip: bool,
    layout: Layout,
};

pub const State = struct {
    gpa: Allocator,
    floating: std.ArrayList(Floating) = .empty,
    workspaces: []Workspace = &.{},
    /// Holds `workspaces`.
    arena: std.heap.ArenaAllocator,

    pub fn init(gpa: Allocator) State {
        return .{ .gpa = gpa, .arena = .init(gpa) };
    }

    pub fn deinit(state: *State) void {
        state.floating.deinit(state.gpa);
        state.arena.deinit();
    }

    /// Takes in what happened and adds what to do about it to `actions`.
    /// Returns a picture-in-picture window that just closed.
    pub fn apply(state: *State, event: Event, followed: []const u64, arena: Allocator, actions: *std.ArrayList(Action)) !?Floating {
        // niri tells of a switch in one of these two, never both: when a
        // workspace also came or went, the first says it all.
        if (event.WorkspacesChanged) |e| {
            const before = try state.showing(arena);
            try state.setWorkspaces(e.workspaces);
            try state.catchUp(before, followed, arena, actions);
        }
        if (event.WorkspaceActivated) |e| {
            const before = try state.showing(arena);
            state.activate(e.id);
            try state.catchUp(before, followed, arena, actions);
        }

        if (event.WindowsChanged) |e| {
            state.floating.clearRetainingCapacity();
            for (e.windows) |w| try state.put(w);
        }
        if (event.WindowOpenedOrChanged) |e| try state.put(e.window);
        if (event.WindowLayoutsChanged) |e| for (e.changes) |change| {
            const id, const layout = change;
            if (state.find(id)) |i| state.floating.items[i].layout = layout;
        };
        if (event.WindowClosed) |e| if (state.find(e.id)) |i| {
            const w = state.floating.swapRemove(i);
            if (w.is_pip) return w;
        };
        return null;
    }

    /// For each floating window, the workspace showing on its screen.
    fn showing(state: *const State, arena: Allocator) ![]const ?u64 {
        const all = try arena.alloc(?u64, state.floating.items.len);
        for (state.floating.items, all) |w, *shown| shown.* = state.showingFor(w);
        return all;
    }

    fn showingFor(state: *const State, w: Floating) ?u64 {
        const output = state.outputOf(w.workspace orelse return null) orelse return null;
        for (state.workspaces) |other| {
            if (other.is_active and std.mem.eql(u8, other.output orelse continue, output)) return other.id;
        }
        return null;
    }

    pub fn outputOf(state: *const State, workspace: u64) ?[]const u8 {
        for (state.workspaces) |w| if (w.id == workspace) return w.output;
        return null;
    }

    /// Moves the windows that follow to where you are now. Goes by what is
    /// showing, not by where the window is: after a quick switch there and
    /// back, niri's word on the window is still on its way.
    fn catchUp(state: *State, before: []const ?u64, followed: []const u64, arena: Allocator, actions: *std.ArrayList(Action)) !void {
        for (state.floating.items, before) |*w, was| {
            if (!w.is_pip and std.mem.indexOfScalar(u64, followed, w.id) == null) continue;
            const now = state.showingFor(w.*) orelse continue;
            if (now == was) continue;

            try actions.append(arena, .{ .MoveWindowToWorkspace = .{ .window_id = w.id, .reference = .{ .Id = now }, .focus = false } });
            // At once: when this empties the old workspace, niri says that the
            // workspace is gone before it says that the window has moved.
            w.workspace = now;
        }
    }

    fn setWorkspaces(state: *State, new: []const Workspace) !void {
        _ = state.arena.reset(.retain_capacity);
        state.workspaces = &.{};

        const all = try state.arena.allocator().dupe(Workspace, new);
        for (all) |*w| if (w.output) |name| {
            w.output = try state.arena.allocator().dupe(u8, name);
        };
        state.workspaces = all;
    }

    fn activate(state: *State, id: u64) void {
        const output = state.outputOf(id) orelse return;
        for (state.workspaces) |*w| {
            if (std.mem.eql(u8, w.output orelse continue, output)) w.is_active = w.id == id;
        }
    }

    fn put(state: *State, w: Window) !void {
        const at = state.find(w.id);
        if (!w.is_floating) {
            if (at) |i| _ = state.floating.swapRemove(i);
            return;
        }

        const new: Floating = .{
            .id = w.id,
            .workspace = w.workspace_id,
            .is_pip = if (w.title) |title| std.mem.eql(u8, title, pip.TITLE) else false,
            .layout = w.layout,
        };
        if (at) |i| state.floating.items[i] = new else try state.floating.append(state.gpa, new);
    }

    fn find(state: *const State, id: u64) ?usize {
        for (state.floating.items, 0..) |w, i| if (w.id == id) return i;
        return null;
    }
};

/// Feeds a state lines as niri writes them, and keeps what it wants done.
const Try = struct {
    arena: std.heap.ArenaAllocator,
    state: State,
    actions: std.ArrayList(Action) = .empty,
    followed: []const u64 = &.{},

    /// Two screens. Workspace 1 shows on the laptop, 2 is behind it, 3 is on
    /// the monitor. Window 10 is a video on 1, 11 floats there too, 12 is tiled.
    fn init() !Try {
        var t: Try = .{ .arena = .init(std.testing.allocator), .state = .init(std.testing.allocator) };
        errdefer t.deinit();

        _ = try t.feed("{\"Ok\":\"Handled\"}");
        _ = try t.feed(try t.workspaces("1,eDP-1,true 2,eDP-1,false 3,HDMI-A-1,true 4,HDMI-A-1,false"));
        _ = try t.feed(try t.print("{{\"WindowsChanged\":{{\"windows\":[{s},{s},{s}]}}}}", .{
            try t.window(10, pip.TITLE, 1, true),
            try t.window(11, "foot", 1, true),
            try t.window(12, "code", 1, false),
        }));
        return t;
    }

    fn deinit(t: *Try) void {
        t.state.deinit();
        t.arena.deinit();
    }

    fn feed(t: *Try, line: []const u8) !?Floating {
        const arena = t.arena.allocator();
        return t.state.apply(try parse(Event, arena, line), t.followed, arena, &t.actions);
    }

    /// Checks which moves were asked for since the last time: window, workspace.
    fn expectMoves(t: *Try, moves: []const [2]u64) !void {
        try std.testing.expectEqual(moves.len, t.actions.items.len);
        for (moves, t.actions.items) |move, action| {
            const got = action.MoveWindowToWorkspace;
            try std.testing.expectEqual(move, [2]u64{ got.window_id, got.reference.Id });
            try std.testing.expect(!got.focus);
        }
        t.actions.clearRetainingCapacity();
    }

    /// From "id,screen,showing" for each, with spaces in between.
    fn workspaces(t: *Try, list: []const u8) ![]const u8 {
        var all: std.ArrayList(u8) = .empty;
        var items = std.mem.splitScalar(u8, list, ' ');
        while (items.next()) |item| {
            var parts = std.mem.splitScalar(u8, item, ',');
            if (all.items.len > 0) try all.append(t.arena.allocator(), ',');
            try all.print(t.arena.allocator(),
                \\{{"id":{s},"idx":1,"name":null,"output":"{s}","is_urgent":false,"is_active":{s},"is_focused":false,"active_window_id":null}}
            , .{ parts.next().?, parts.next().?, parts.next().? });
        }
        return t.print("{{\"WorkspacesChanged\":{{\"workspaces\":[{s}]}}}}", .{all.items});
    }

    fn window(t: *Try, id: u64, title: []const u8, workspace: u64, floating: bool) ![]const u8 {
        return t.print(
            \\{{"id":{d},"title":"{s}","app_id":"","pid":1,"workspace_id":{d},"is_focused":false,"is_floating":{},"is_urgent":false,"layout":{{"pos_in_scrolling_layout":null,"tile_size":[416.0,240.0],"window_size":[416,240],"tile_pos_in_workspace_view":[1580.0,1000.0],"window_offset_in_tile":[0.0,0.0]}},"focus_timestamp":null}}
        , .{ id, title, workspace, floating });
    }

    fn opened(t: *Try, id: u64, title: []const u8, workspace: u64, floating: bool) ![]const u8 {
        return t.print("{{\"WindowOpenedOrChanged\":{{\"window\":{s}}}}}", .{try t.window(id, title, workspace, floating)});
    }

    fn print(t: *Try, comptime fmt: []const u8, args: anytype) ![]const u8 {
        return std.fmt.allocPrint(t.arena.allocator(), fmt, args);
    }
};

test "the video follows on its own screen only" {
    var t: Try = try .init();
    defer t.deinit();
    try t.expectMoves(&.{});

    _ = try t.feed("{\"WorkspaceActivated\":{\"id\":4,\"focused\":true}}");
    try t.expectMoves(&.{});

    _ = try t.feed("{\"WorkspaceActivated\":{\"id\":2,\"focused\":true}}");
    try t.expectMoves(&.{.{ 10, 2 }});
}

test "a listed window follows while it floats" {
    var t: Try = try .init();
    defer t.deinit();
    t.followed = &.{ 11, 12, 99 };

    _ = try t.feed("{\"WorkspaceActivated\":{\"id\":2,\"focused\":true}}");
    try t.expectMoves(&.{ .{ 10, 2 }, .{ 11, 2 } });

    _ = try t.feed(try t.opened(11, "foot", 2, false));
    _ = try t.feed("{\"WorkspaceActivated\":{\"id\":1,\"focused\":true}}");
    try t.expectMoves(&.{.{ 10, 1 }});
}

test "a switch told only by the list of workspaces" {
    var t: Try = try .init();
    defer t.deinit();

    // A new empty one at the end, and nothing else.
    _ = try t.feed(try t.workspaces("1,eDP-1,true 2,eDP-1,false 5,eDP-1,false 3,HDMI-A-1,true"));
    try t.expectMoves(&.{});

    _ = try t.feed(try t.workspaces("1,eDP-1,false 2,eDP-1,false 5,eDP-1,true 6,eDP-1,false 3,HDMI-A-1,true"));
    try t.expectMoves(&.{.{ 10, 5 }});
}

test "the workspace it left disappears as you switch again" {
    var t: Try = try .init();
    defer t.deinit();

    _ = try t.feed("{\"WorkspaceActivated\":{\"id\":2,\"focused\":true}}");
    try t.expectMoves(&.{.{ 10, 2 }});

    _ = try t.feed(try t.workspaces("2,eDP-1,false 5,eDP-1,true 3,HDMI-A-1,true"));
    try t.expectMoves(&.{.{ 10, 5 }});
}

test "there and back before niri confirms the first move" {
    var t: Try = try .init();
    defer t.deinit();

    _ = try t.feed("{\"WorkspaceActivated\":{\"id\":2,\"focused\":true}}");
    _ = try t.feed("{\"WorkspaceActivated\":{\"id\":1,\"focused\":true}}");
    try t.expectMoves(&.{ .{ 10, 2 }, .{ 10, 1 } });

    _ = try t.feed(try t.opened(10, pip.TITLE, 2, true));
    _ = try t.feed("{\"WorkspaceActivated\":{\"id\":2,\"focused\":true}}");
    try t.expectMoves(&.{.{ 10, 2 }});
}

test "a monitor is unplugged" {
    var t: Try = try .init();
    defer t.deinit();
    _ = try t.feed(try t.opened(10, pip.TITLE, 3, true));

    _ = try t.feed(try t.workspaces("1,eDP-1,true 2,eDP-1,false 3,eDP-1,false"));
    try t.expectMoves(&.{.{ 10, 1 }});
}

test "a closed video is handed back with its last place, and follows no more" {
    var t: Try = try .init();
    defer t.deinit();

    _ = try t.feed("{\"WindowLayoutsChanged\":{\"changes\":[[10,{\"pos_in_scrolling_layout\":null,\"tile_size\":[600.0,350.0],\"window_size\":[600,350],\"tile_pos_in_workspace_view\":[333.0,145.0],\"window_offset_in_tile\":[0.0,0.0]}]]}}");
    const closed = (try t.feed("{\"WindowClosed\":{\"id\":10}}")).?;
    try std.testing.expectEqual([2]i32{ 600, 350 }, closed.layout.window_size);
    try std.testing.expectEqualStrings("eDP-1", t.state.outputOf(closed.workspace.?).?);

    try std.testing.expectEqual(null, try t.feed("{\"WindowClosed\":{\"id\":11}}"));
    _ = try t.feed("{\"WorkspaceActivated\":{\"id\":2,\"focused\":true}}");
    try t.expectMoves(&.{});
}

test "other events and broken lines change nothing" {
    var t: Try = try .init();
    defer t.deinit();

    _ = try t.feed("{\"SomethingNew\":{\"id\":2}}");
    try std.testing.expectError(error.UnexpectedEndOfInput, t.feed("{\"WorkspaceActivated\":{\"id\":2"));
    try t.expectMoves(&.{});
    try std.testing.expectEqual(2, t.state.floating.items.len);
}
