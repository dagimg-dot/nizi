//! niri over its socket: one JSON value per line each way. The types hold only
//! the fields nizi uses.
const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Layout = struct {
    /// With niri's border around the window.
    tile_size: [2]f64,
    /// Without it.
    window_size: [2]i32,
    /// From the top left of the screen. Null for a window out of sight.
    tile_pos_in_workspace_view: ?[2]f64 = null,
};

pub const Window = struct {
    id: u64,
    title: ?[]const u8 = null,
    app_id: ?[]const u8 = null,
    workspace_id: ?u64 = null,
    is_focused: bool = false,
    is_floating: bool = false,
    focus_timestamp: ?struct { secs: u64, nanos: u64 } = null,
    layout: Layout,
};

pub const Workspace = struct {
    id: u64,
    output: ?[]const u8 = null,
    /// The one showing on its screen.
    is_active: bool = false,
    is_focused: bool = false,
};

pub const Output = struct {
    /// Null while the screen is off.
    logical: ?Size = null,

    pub const Size = struct { width: u32, height: u32 };
};

/// One line of the event stream. All null for an event nizi has no use for.
pub const Event = struct {
    WorkspacesChanged: ?struct { workspaces: []const Workspace } = null,
    WorkspaceActivated: ?struct { id: u64 } = null,
    WindowsChanged: ?struct { windows: []const Window } = null,
    WindowOpenedOrChanged: ?struct { window: Window } = null,
    WindowLayoutsChanged: ?struct { changes: []const struct { u64, Layout } } = null,
    WindowClosed: ?struct { id: u64 } = null,
};

pub const Action = union(enum) {
    FocusWindow: struct { id: u64 },
    MoveWindowToWorkspace: struct { window_id: u64, reference: struct { Id: u64 }, focus: bool },
    MoveWindowToFloating: struct { id: u64 },
    SetWindowWidth: struct { id: u64, change: Change },
    SetWindowHeight: struct { id: u64, change: Change },

    /// In percent of the screen.
    pub const Change = struct { SetProportion: f64 };
};

/// More than any line niri sends: a hundred windows are under 100 KB.
const LONGEST = 1 << 20;
var answer_buf: [LONGEST]u8 = undefined;
var event_buf: [LONGEST]u8 = undefined;

pub const Niri = struct {
    io: std.Io,
    path: []const u8,

    pub fn windows(niri: Niri, arena: Allocator) ![]const Window {
        return (try niri.ask(arena, struct { Windows: []const Window }, "Windows")).Windows;
    }

    pub fn workspaces(niri: Niri, arena: Allocator) ![]const Workspace {
        return (try niri.ask(arena, struct { Workspaces: []const Workspace }, "Workspaces")).Workspaces;
    }

    pub fn output(niri: Niri, arena: Allocator, name: []const u8) !?Output {
        const all = try niri.ask(arena, struct { Outputs: std.json.ArrayHashMap(Output) }, "Outputs");
        return all.Outputs.map.get(name);
    }

    /// Returns once niri has done it, so the next one can't overtake it.
    pub fn do(niri: Niri, arena: Allocator, action: Action) !void {
        _ = try niri.ask(arena, []const u8, .{ .Action = action });
    }

    fn ask(niri: Niri, arena: Allocator, comptime Answer: type, request: anytype) !Answer {
        const stream = try niri.send(request);
        defer stream.close(niri.io);

        var reader = stream.reader(niri.io, &answer_buf);
        const line = reader.interface.takeDelimiter('\n') catch |err| switch (err) {
            error.ReadFailed => return error.CantReachNiri,
            error.StreamTooLong => return err,
        } orelse return error.CantReachNiri;

        const reply = try parse(struct { Ok: ?Answer = null, Err: ?[]const u8 = null }, arena, line);
        if (reply.Err) |why| {
            std.log.err("niri says: {s}", .{why});
            return error.Refused;
        }
        return reply.Ok orelse error.UnexpectedAnswer;
    }

    /// Everything that happens from now on, after the state things are in.
    /// One at a time: they share a buffer.
    pub fn events(niri: Niri) !Events {
        const stream = try niri.send("EventStream");
        return .{ .io = niri.io, .stream = stream, .reader = stream.reader(niri.io, &event_buf) };
    }

    fn send(niri: Niri, request: anytype) !std.Io.net.Stream {
        const address: std.Io.net.UnixAddress = try .init(niri.path);
        const stream = address.connect(niri.io) catch return error.CantReachNiri;
        errdefer stream.close(niri.io);

        var buf: [512]u8 = undefined;
        var writer = stream.writer(niri.io, &buf);
        write(&writer.interface, request) catch return error.CantReachNiri;
        return stream;
    }

    fn write(writer: *std.Io.Writer, request: anytype) !void {
        try std.json.Stringify.value(request, .{}, writer);
        try writer.writeByte('\n');
        try writer.flush();
    }
};

pub const Events = struct {
    io: std.Io,
    stream: std.Io.net.Stream,
    reader: std.Io.net.Stream.Reader,

    /// Null when the stream has ended.
    pub fn next(events: *Events) error{StreamTooLong}!?[]const u8 {
        return events.reader.interface.takeDelimiter('\n') catch |err| switch (err) {
            error.ReadFailed => null,
            error.StreamTooLong => error.StreamTooLong,
        };
    }

    pub fn close(events: *Events) void {
        events.stream.close(events.io);
    }
};

/// What it returns doesn't point into `line`.
pub fn parse(comptime T: type, arena: Allocator, line: []const u8) !T {
    return std.json.parseFromSliceLeaky(T, arena, line, .{ .ignore_unknown_fields = true, .allocate = .alloc_always });
}

test "actions are written the way niri reads them" {
    var buf: [256]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buf);
    const action: Action = .{ .MoveWindowToWorkspace = .{ .window_id = 12, .reference = .{ .Id = 4 }, .focus = false } };
    try std.json.Stringify.value(.{ .Action = action }, .{}, &writer);

    try std.testing.expectEqualStrings(
        \\{"Action":{"MoveWindowToWorkspace":{"window_id":12,"reference":{"Id":4},"focus":false}}}
    , writer.buffered());
}
