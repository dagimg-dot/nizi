//! nizi: the window jobs niri doesn't do itself. Picks what to run.
const std = @import("std");
const Niri = @import("niri.zig").Niri;
const focus = @import("focus.zig");
const follow = @import("follow.zig");
const watch = @import("watch.zig");

const usage =
    \\nizi focus APP_ID [COMMAND...]  goes to the app's window, or its next one, or runs COMMAND
    \\nizi bring APP_ID [COMMAND...]  pulls the app's window to this workspace, or runs COMMAND
    \\nizi follow                     makes the focused window come along to every workspace, or stop
    \\nizi watch                      runs in the background; needed for `follow` and picture-in-picture
    \\
    \\Without COMMAND, APP_ID itself is run.
    \\
;

const Command = enum { focus, bring, follow, watch };

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    if (args.len < 2) fail();

    const command = std.meta.stringToEnum(Command, args[1]) orelse fail();
    const rest = args[2..];
    const takes_app = command == .focus or command == .bring;
    if (takes_app != (rest.len > 0)) fail();

    const niri: Niri = .{
        .io = init.io,
        .path = init.environ_map.get("NIRI_SOCKET") orelse {
            std.log.err("NIRI_SOCKET isn't set. nizi only works inside niri.", .{});
            std.process.exit(1);
        },
    };

    const done = switch (command) {
        .focus => focus.go(niri, arena, rest),
        .bring => focus.bring(niri, arena, rest),
        .follow => follow.key(niri, arena),
        .watch => watch.run(niri, init.gpa, init.environ_map.get("HOME")),
    };

    done catch |err| {
        // Refused has already said what niri answered.
        if (err != error.Refused) std.log.err("{t}", .{err});
        std.process.exit(1);
    };
}

fn fail() noreturn {
    std.debug.print(usage, .{});
    std.process.exit(1);
}

test {
    _ = @import("niri.zig");
    _ = @import("pip.zig");
    _ = @import("state.zig");
    _ = focus;
    _ = follow;
}
