# nizi

One small Zig program for the window jobs niri doesn't do itself. It replaces two Go programs and brings back the follow key, which called `nirius` and stopped working because that isn't installed.

Built and tested privately on 2026-12-29 with niri 26.12 and Zig 0.17.0. Live since then.

## Why

| Today | Problem |
|---|---|
| `focus-or-spawn` (Go, own) | Works. Cycles windows in whatever order niri lists them. |
| `niri-float-sticky` v0.0.8 (Go, third party) | Spins at 100% CPU after niri exits. Misses some workspace switches (see [Which workspace is showing](#which-workspace-is-showing)). |

v0.0.9 of `niri-float-sticky` fixes the spin, so updating it is enough for that problem alone. nizi is worth building for the missed switches, and for having one program of your own instead of two.

It won't feel faster: the helpers it and Corner replace use about 16 MB together, and `focus-or-spawn` is already compiled.

## Scope

**In nizi**

- `nizi focus`: focus an app, cycle its windows, or launch it.
- `nizi bring`: pull an app's window to the workspace you are on, or launch it.
- `nizi follow`: make the focused window come along to every workspace, or stop it.
- `nizi watch`: the background part. Keeps picture-in-picture and followed windows on the workspace you see, and remembers the size and place of picture-in-picture.

**In Corner**

- `corner music play-pause|next|previous|stop`, replacing `niri-global-media.sh`, its watcher and the `playerctl` keys. Corner already follows every player.

**Stays as it is**

- `niri-aeri-mini-float.py`: a rule for one app doesn't belong in nizi, and the script works.
- `niri-xcursor-resources.sh`: runs once at login and works.
- Volume, brightness, Vicinae, Hex and fcitx5 keys: they already call one program each.

**Later**

- A quick terminal that one key shows and hides. niri has no hidden workspace, so Corner's bar would have to hide the one it is kept on.

**Not planned**

- Rules for single apps, and a config file. The picture-in-picture title is a constant in the code.
- Other compositors, a systemd unit.

## `nizi focus APP_ID [COMMAND [ARG...]]`

1. Ask niri for its windows. Keep those whose `app_id` is exactly `APP_ID`.
2. Then:

| Windows found | One of them is focused | Result |
|---|---|---|
| none | | launch `COMMAND` |
| one | yes | nothing |
| one or more | no | focus the one used last |
| two or more | yes | focus the next one |

- **Used last** is the highest `focus_timestamp`. A window without one counts as oldest.
- **Next** is the next higher window id, and after the highest the lowest. The order never changes while the windows are open, so with three windows every press reaches a new one. It is the opening order today, but niri doesn't promise that.
- **Launch** replaces nizi with `COMMAND` (exec). There is no shell, so each argument is its own word. Without `COMMAND` it runs `APP_ID`.

Changed from `focus-or-spawn`:

- `"vicinae app launch X"` in one string becomes `"vicinae" "app" "launch" "X"`.
- `--dbus` is gone. Telegram, its only user, gets the same `gdbus` call as its `COMMAND`.
- It doesn't search for a socket when `NIRI_SOCKET` is missing. niri sets it for everything it starts.

## `nizi bring APP_ID [COMMAND [ARG...]]`

`focus` takes you to the window. `bring` takes the window to you. "Here" is the focused workspace.

| The app's windows | Result |
|---|---|
| none | launch `COMMAND`, as `focus` does |
| one is here, but not focused | focus it; with several here, the one used last |
| none here, or one here is focused | move the one used last from elsewhere to here and focus it |
| all are here, one is focused | nothing |

So each press brings one more window. Windows on another monitor come too.

It asks niri for its windows and its workspaces, then sends `MoveWindowToWorkspace` with the workspace's id, and `FocusWindow`. The window stays tiled or floating, as it was.

## `nizi follow`

Bound to `Mod+Shift+J`. Acts on the focused window; without one it does nothing.

| Focused window | Result |
|---|---|
| tiled | float it, make it a third of the screen wide and half as high, and start following |
| floating, not followed | start following |
| floating, followed | stop following; it stays where it is, floating |

- **Why the new size:** niri keeps a window's size when it floats for the first time. A window that filled the screen would then cover every workspace.
- **Only floating windows follow.** Tiling one with `Mod+V` pauses it. A tiled window would land at the end of the row, often off screen.
- Picture-in-picture always follows. The key can't turn that off.
- It works the same as picture-in-picture: it stays on its own monitor.

**How `watch` learns about it:** `nizi follow` keeps the ids in a small text file next to niri's socket, `$NIRI_SOCKET.follow`, one id per line. `watch` reads it when a workspace switch happens. That needs no second socket and no messages between the two.

- The socket's name is different for every niri session, so an old list is never read again. The files are in `/run`, which is emptied at restart.
- The list survives a restart of `nizi watch`.
- Closed windows stay in the list. They are no longer in the table, so nothing happens.
- The id is written before the window is floated.

## `nizi watch`

Follows niri's event stream for as long as niri runs. It keeps two small tables:

- **Workspaces:** id, output, whether it is the active one on that output.
- **Floating windows:** id, workspace, and whether the title is exactly `Picture in picture`. For those, also the size and place.

### Events used

| Event | Effect on the tables |
|---|---|
| `WorkspacesChanged` | replaces all workspaces |
| `WorkspaceActivated` | that workspace becomes the active one on its output |
| `WindowsChanged` | replaces all windows |
| `WindowOpenedOrChanged` | adds, updates or drops one window |
| `WindowLayoutsChanged` | new size and place, for picture-in-picture |
| `WindowClosed` | drops the window; picture-in-picture is saved first |

Everything else is ignored, including events added by later versions of niri.

### Which windows follow

Picture-in-picture, and every floating window in the follow list. When the workspace showing on such a window's screen changes, move the window there without taking the focus:

```json
{"Action":{"MoveWindowToWorkspace":{"window_id":12,"reference":{"Id":4},"focus":false}}}
```

It stays on its own screen. Switching workspaces on the other monitor doesn't pull it over.

### Picture-in-picture opens where you left it

niri places the window, nizi only writes down where. That way the video opens in the right place and doesn't jump there afterwards.

When a picture-in-picture window closes, `watch` writes its last size and place as a niri window rule to `~/.local/state/nizi/picture-in-picture.kdl`:

```kdl
// Written by nizi when a picture-in-picture window closes.
window-rule {
    match title="^Picture in picture$"
    default-column-width { fixed 640; }
    default-window-height { fixed 360; }
    default-floating-position x=24 y=30 relative-to="bottom-right"
}
```

`config.kdl` includes this file after its own picture-in-picture rule, so these values win. Without the file, today's 416 × 240 applies. Deleting the file goes back to that.

- **Place:** measured from the bottom-right corner, in whole pixels. niri reports positions from the top-left of the screen but places windows inside the area below Corner's bar. Measured from the top, the window would move down by the height of the bar each time. This assumes no bar at the bottom or on the right.
- The size of the screen comes from niri's `"Outputs"`, asked for when the window closes.
- **Same text as before:** the file isn't written. niri reloads its config whenever the file changes, so this avoids needless reloads.
- **Written whole:** to a temporary file in the same folder, then renamed. niri must never read half a rule. nizi creates the folder when it's missing.
- A size with a zero in it isn't saved.
- Logging out with a video open doesn't save it: niri is gone before nizi can ask for the screen size.
- On a smaller screen, niri itself keeps part of the window visible.

### Which workspace is showing

niri reports a switch in one of two ways:

- Normally as `WorkspaceActivated`.
- When the switch also adds, removes or renumbers a workspace, **only** as `WorkspacesChanged`, with the new `is_active` values inside. niri clears its other workspace events in that case (`ipc_refresh_workspaces` in `src/ipc/server.rs`). Moving a window to the empty workspace at the end does this.

So nizi doesn't react to one event. For each window that follows it compares the active workspace of the window's screen before and after either event, and moves the window when they differ.

- The window's screen is looked up through its workspace each time, never stored. Unplugging a monitor then counts as a change too.
- It compares workspaces, not "is the window already there". After a fast switch there and back, niri's reports about the window can lag behind.
- When nizi sends a move, it writes the new workspace into its table at once. Moving the last window off a workspace removes that workspace, and niri reports the removal before the move. Without this, the window would briefly belong to a workspace nizi no longer knows.
- A workspace without an output has no active workspace. Nothing moves.

### Starting and stopping

- Started by `spawn-at-startup`, like the helpers today.
- When the stream ends, connect again. If that fails, niri has gone: print one line and exit with 0.
- The stream can also end while niri is running: niri drops a reader that falls 64 events behind (`EVENT_STREAM_BUFFER_SIZE` in `server.rs`), which can happen when the Mac is short of RAM.
- A new stream begins with the full lists, so the tables fill themselves again.
- Two copies at once do no harm: the second move of the same window changes nothing.

## Talking to niri

- A Unix socket at `NIRI_SOCKET`, one JSON value per line each way.
- `focus`, `bring` and `follow` send `"Windows"`, read the reply, then send their actions. `bring` also asks for `"Workspaces"`.
- `watch` sends `"EventStream"` on one connection. Each action goes on a connection of its own, and nizi reads the reply before the next one, so moves happen in order.
- Lines are read into a fixed 1 MiB buffer. A full window list with 100 windows is well under 100 KB.
- JSON is parsed into Zig structs holding only the fields used. Unknown fields are ignored.

## When something goes wrong

Messages go to stderr, which ends up in the journal.

| Case | `focus`, `bring`, `follow` | `watch` |
|---|---|---|
| `NIRI_SOCKET` missing, or can't connect | message, exit 1 | message, exit 1 |
| niri answers `Err` | message, exit 1 | message, carry on |
| A line that can't be parsed | message, exit 1 | message, skip the line |
| A line over 1 MiB | message, exit 1 | message, exit 1 |
| `COMMAND` can't be started | message, exit 127 | |
| The follow list can't be written | message, exit 1 | |
| The picture-in-picture rule can't be written | | message, carry on |
| The follow list can't be read | message, exit 1 | message, only picture-in-picture follows |
| The follow list is missing | an empty list | an empty list |
| A line in it isn't a number | skip the line | skip the line |
| Wrong arguments | usage, exit 1 | usage, exit 1 |

## Code

At `Projects/ZIG/nizi`. Zig 0.17.0, the standard library only, no libc.

```text
src/
├── main.zig    arguments and usage
├── niri.zig    the socket, requests, and the JSON types
├── focus.zig   focus and bring: choosing a window; launching
├── follow.zig  the follow list, and the key
├── watch.zig   the loop that follows niri's events
├── state.zig   its tables, and when to move a window
└── pip.zig     the saved rule for picture-in-picture
tests/
└── live.py     everything, in a private niri
```

The decisions are plain functions without a socket, so tests can call them:

- `focus.choose(windows, app_id)` returns focus this id, launch, or nothing.
- `focus.chooseToBring(windows, app_id, here)` returns focus this id, bring this id, launch, or nothing.
- `pip.rule(window, screen)` returns the text of the saved rule.
- `follow.toggle(window, list)` returns the new list and whether to float the window.
- `State.apply(event, followed, actions)` updates the tables and adds the actions to send to a list.

Library calls: `std.Io.net.UnixAddress`, `std.json`, `std.process.replace`.

## Change in Corner

`corner music WHAT` in `src/main.zig`, and one `Music` method in `src/shell/remote.zig` that takes the word and calls `src/services/mpris.zig`. `playPause`, `next` and `previous` exist there. `stop` is one new line like them.

All four control the player Corner shows: one that is playing, or else the one that played last. `playerctl` without a name can pick a different one.

Corner used to go by which player started last. With two paused players, a second press on Shift+Space could then start the other one instead of resuming the one it had just paused. So it now also notes when a player stops playing (`onAnswer` in `mpris.zig`).

Next, previous and stop also work on the lock screen, as today: Corner keeps running behind it.

When Corner isn't running, the keys do nothing.

## Changes in `config.kdl`

The file is `~/dotfiles/niri/.config/niri/config.kdl`. `~/.config/niri/config.kdl` is a link to it.

```kdl
// Startup: replaces niri-float-sticky. The line for niri-aeri-mini-float.py stays.
// The line for niri-global-media-watcher.sh goes away.
spawn-at-startup "~/.local/bin/nizi" "watch"

// After the existing window rule for "Picture in picture"
include optional=true "~/.local/state/nizi/picture-in-picture.kdl"

// Keys
Shift+Space { spawn "~/.local/bin/corner" "music" "play-pause"; }
XF86AudioStop allow-when-locked=true { spawn "~/.local/bin/corner" "music" "stop"; }
XF86AudioPrev allow-when-locked=true { spawn "~/.local/bin/corner" "music" "previous"; }
XF86AudioNext allow-when-locked=true { spawn "~/.local/bin/corner" "music" "next"; }
Mod+Shift+J repeat=false { spawn "~/.local/bin/nizi" "follow"; }
Alt+Ctrl+1  { spawn "~/.local/bin/nizi" "focus" "org.gnome.Nautilus" "nautilus"; }
Alt+Ctrl+2  { spawn "~/.local/bin/nizi" "focus" "brave-browser" "brave"; }
Alt+Ctrl+4  { spawn "~/.local/bin/nizi" "focus" "codium"; }
Mod+Alt+0   { spawn "~/.local/bin/nizi" "focus" "foot"; }

// Web apps: Alt+Ctrl+3, Alt+Ctrl+5 and Mod+Alt+8 follow this pattern.
Mod+Alt+8   { spawn "~/.local/bin/nizi" "focus" "brave-agimnkijcaahngcdmfeangaknmldooml-Default" "vicinae" "app" "launch" "brave-agimnkijcaahngcdmfeangaknmldooml-Default"; }

Mod+Alt+9   { spawn "~/.local/bin/nizi" "focus" "org.telegram.desktop" "gdbus" "call" "--session" "--dest" "org.telegram.desktop" "--object-path" "/org/telegram/desktop" "--method" "org.freedesktop.Application.Activate" "{}"; }
```

`bring` uses the same number or sign as `focus`, with `Mod+Alt+Ctrl`. All nine are free today:

```kdl
Mod+Alt+Ctrl+1     repeat=false { spawn "~/.local/bin/nizi" "bring" "org.gnome.Nautilus" "nautilus"; }
Mod+Alt+Ctrl+0     repeat=false { spawn "~/.local/bin/nizi" "bring" "foot"; }
// The same for 2, 3, 4, 5, 8, 9 and Minus, with the arguments of their focus key.
```

Titles (`hotkey-overlay-title`) and `repeat=false` stay as they are. `Mod+Alt+Minus` (Claude) changes the same way.

## Tried already

In a private niri 26.12, by sending the same requests by hand (2026-12-29):

- A saved size and place came back exactly, three times in a row, with 30 pixels reserved at the top like Corner's bar.
- A tiled window moved to the current workspace, got the focus and stayed tiled.
- A full-width window kept its full size when floated, and shrank with the two size actions.
- Moving a window to the empty last workspace sent only `WorkspacesChanged`, no `WorkspaceActivated`.

## Tests

**Unit tests** (`zig build test`)

`choose`:
- no window; one focused; one unfocused; three with the last one focused, which wraps to the first
- the window used last wins, and one without a timestamp loses

`chooseToBring`:
- every row of its table, and two windows elsewhere: the one used last comes

`rule`:
- a window 24 and 30 pixels from the corner gives exactly the text above
- the text read back as a position gives the same text again, also at scale 1.5

`toggle`:
- tiled: listed and floated; floating: listed; floating and listed: removed
- tiled but still listed: floated and kept, not removed

`apply`, fed with real lines from niri:
- a floating window in the list moves on a switch; the same window tiled, or not in the list, doesn't
- `WorkspaceActivated` on the same screen moves the window; on the other screen it doesn't
- a switch that arrives only as `WorkspacesChanged` moves the window
- a `WorkspacesChanged` with the same active workspace moves nothing
- the old workspace disappears in the same event that switches to a third one: the window still moves
- there and back before niri confirms the first move: two moves, ending on the first workspace
- a window that stops floating, or closes, is no longer moved
- an unknown event and a broken line change nothing

**In a private niri session** (`tests/live.py`), never the live one first:
- `nizi watch` exits within a second when that niri is stopped
- pause it with SIGSTOP, cause more than 64 events, resume it: it connects again and still follows
- picture-in-picture follows when a window is moved to the empty last workspace
- resize and move a window titled `Picture in picture`, close it, open it again five times: same size and place each time
- `nizi bring` from another workspace
- `nizi follow` on a full-width window: it shrinks, follows, and stops following on the second press

**By hand, live:** every changed key, `nizi bring` from a second monitor, and picture-in-picture from Brave with a wide and a tall video. If Brave changes the window's shape to fit the video, the saved size could shrink from one video to the next.

## Rollout

1. Run the tests, then `zig build -Doptimize=ReleaseSafe --prefix ~/.local`.
2. Install Corner, restart it.
3. Back up `config.kdl` and change the keys. niri applies keys when the file is saved.
4. Add the include line and check with `niri validate`. Change the startup lines, stop `niri-float-sticky` and the media watcher, and start the new one with `niri msg action spawn -- ~/.local/bin/nizi watch`.
5. Log out and in once. Check that one `nizi watch` runs and none from before.

**Undo:** put the backup back, then log out and in.

**Old files:** `~/.local/bin/focus-or-spawn` and `~/go/bin/niri-float-sticky` can go after a week without trouble. **Keep both `niri-global-media` scripts:** the Hyprland config uses them.

## Done when

- Every app key does what it does today, and three windows of one app cycle in order.
- Picture-in-picture is never left behind on a workspace switch, including moves to a new workspace.
- Each app's `bring` key pulls its window to the current workspace.
- Picture-in-picture opens at the size and place it was closed at.
- A followed window comes along to every workspace on its monitor until the key is pressed again.
- All four media keys control the player shown in the bar.
- After logging out, no nizi process is left.
- `config.kdl` no longer mentions `focus-or-spawn`, `niri-float-sticky` or either `niri-global-media` script.

## Open question

**Keyring script:** `niri-keyring-env.sh` always waits 15 seconds because its `busctl` command is invalid, then sets a variable the installed library doesn't mention. Remove its line? A login without it is untested.
