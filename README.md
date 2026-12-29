# nizi

The window jobs [niri](https://github.com/niri-wm/niri) doesn't do itself, in one small Zig program.

| Command | Does |
|---|---|
| `nizi focus APP_ID [COMMAND...]` | goes to the app's window, or its next one, or starts it |
| `nizi bring APP_ID [COMMAND...]` | pulls the app's window to this workspace, or starts it |
| `nizi follow` | makes the focused window come along to every workspace; again to stop |
| `nizi watch` | runs in the background. Keeps picture-in-picture and followed windows on the workspace you see |

Picture-in-picture also opens at the size and place where you last closed it.

## Install

It needs Zig 0.17 and niri 26.04 or later.

```sh
zig build -Doptimize=ReleaseSafe --prefix ~/.local
```

In niri's config:

```kdl
spawn-at-startup "~/.local/bin/nizi" "watch"

// After your own rule for picture-in-picture, if you have one.
include optional=true "~/.local/state/nizi/picture-in-picture.kdl"

binds {
    Alt+Ctrl+2 { spawn "~/.local/bin/nizi" "focus" "brave-browser" "brave"; }
    Mod+Alt+Ctrl+2 repeat=false { spawn "~/.local/bin/nizi" "bring" "brave-browser" "brave"; }
    Mod+Shift+J repeat=false { spawn "~/.local/bin/nizi" "follow"; }
}
```

`niri msg windows` shows the app ids. Picture-in-picture is known by the title Chromium browsers give it.

## Development

`zig build test` runs the unit tests. `zig build && tests/live.py` tries everything in a private niri on an invisible screen; it needs Xvfb and foot.

How it works and why: [docs/spec.md](docs/spec.md).

## License

[MIT](LICENSE)
