#!/usr/bin/env python3
"""Runs nizi in a private niri on an invisible X screen, and checks what it does.

Starts Xvfb, niri, `nizi watch` and some foot windows, all with their own
temporary home and runtime folder, and stops them again. Needs Xvfb, niri and
foot. Build first: zig build && tests/live.py
"""
import json, os, re, shutil, signal, socket, subprocess, tempfile, time

HERE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
NIZI = os.path.join(HERE, "zig-out/bin/nizi")
TMP = tempfile.mkdtemp(prefix="nizi-live-")
RUN, HOME = f"{TMP}/run", f"{TMP}/home"
os.mkdir(RUN, 0o700)
os.mkdir(HOME)
SAVED = f"{HOME}/.local/state/nizi/picture-in-picture.kdl"
VIDEO = "Picture in picture"

open(f"{TMP}/config.kdl", "w").write(f'''
hotkey-overlay {{ skip-at-startup; }}
animations {{ off; }}
layout {{ gaps 4; default-column-width {{ proportion 1.0; }}; struts {{ top 30; }}; }}
window-rule {{
    match title="^{VIDEO}$"
    open-floating true
    default-window-height {{ fixed 240; }}
    default-column-width {{ fixed 416; }}
    default-floating-position x=20 y=20 relative-to="bottom-right"
}}
include optional=true "{SAVED}"
''')

DROP = ("WAYLAND_DISPLAY", "NIRI_SOCKET", "DISPLAY", "DBUS_SESSION_BUS_ADDRESS")
env = {k: v for k, v in os.environ.items() if k not in DROP and not k.startswith("XDG_")}
env.update(XDG_RUNTIME_DIR=RUN, HOME=HOME, LIBGL_ALWAYS_SOFTWARE="1")
procs, failed = [], 0


def start(*args, log=None):
    out = open(f"{TMP}/{log}", "w") if log else subprocess.DEVNULL
    p = subprocess.Popen(args, env=env, stdout=out, stderr=subprocess.STDOUT)
    procs.append(p)
    return p


def check(what, ok, saw=""):
    global failed
    failed += not ok
    print(("ok    " if ok else "FAIL  ") + what + (f"   ({saw})" if not ok else ""), flush=True)


def wait(cond, secs=4):
    end = time.time() + secs
    while time.time() < end:
        if v := cond():
            return v
        time.sleep(0.05)
    return None


def rests(i):
    """Whether the window is here, and still is half a second later."""
    def still():
        if on(i) != here():
            return False
        time.sleep(0.5)
        return on(i) == here()
    return wait(still, 6)


def ask(request):
    with socket.socket(socket.AF_UNIX) as s:
        s.connect(env["NIRI_SOCKET"])
        s.sendall((json.dumps(request) + "\n").encode())
        return json.loads(s.makefile().readline())["Ok"]


def act(name, **args):
    ask({"Action": {name: args}})
    time.sleep(0.25)


def windows(): return {w["id"]: w for w in ask("Windows")["Windows"]}
def spaces(): return sorted(ask("Workspaces")["Workspaces"], key=lambda w: w["idx"])
def here(): return next(w["id"] for w in spaces() if w["is_focused"])
def focused(): return next((i for i, w in windows().items() if w["is_focused"]), None)
def of(app): return sorted(i for i, w in windows().items() if w["app_id"] == app)
def on(i): return windows()[i]["workspace_id"]
def size(i): return windows()[i]["layout"]["window_size"]
def place(i): return size(i) + [round(v) for v in windows()[i]["layout"]["tile_pos_in_workspace_view"]]


def nizi(*args, **more):
    r = subprocess.run([NIZI, *args], env={**env, **more}, capture_output=True, text=True, timeout=5)
    time.sleep(0.25)
    return r


def foot(app, title=None):
    old = set(windows())
    p = start("foot", "-c", "/dev/null", "--app-id", app, "--title", title or app, "sleep", "100")
    new = wait(lambda: set(windows()) - old)
    time.sleep(0.3)
    return p, new.pop()


try:
    number = next(n for n in range(100 + os.getpid() % 800, 1000) if not os.path.exists(f"/tmp/.X11-unix/X{n}"))
    env["DISPLAY"] = f":{number}"
    start("Xvfb", env["DISPLAY"], "-screen", "0", "1600x1000x24")
    wait(lambda: os.path.exists(f"/tmp/.X11-unix/X{number}"))
    niri = start("niri", "-c", f"{TMP}/config.kdl", log="niri.log")
    name = wait(lambda: [f for f in os.listdir(RUN) if re.fullmatch(r"niri\..*\.sock", f)], 10)[0]
    env.update(NIRI_SOCKET=f"{RUN}/{name}", WAYLAND_DISPLAY=name.split(".")[1])
    watch = start(NIZI, "watch", log="watch.log")
    time.sleep(0.5)

    # --- focus
    app = subprocess.Popen([NIZI, "focus", "one", "foot", "-c", "/dev/null", "--app-id", "one", "sleep", "100"], env=env)
    procs.append(app)
    check("focus launches an app that has no window", wait(lambda: of("one")))
    check("nizi has become the app", open(f"/proc/{app.pid}/comm").read() == "foot\n")
    ignored = nizi("focus", "nothing", "grep", "SigIgn", "/proc/self/status").stdout
    check("an app gets no ignored signals from nizi", re.fullmatch(r"SigIgn:\t0+\n", ignored), ignored)
    a = of("one")[0]
    _, b = foot("one")
    _, c = foot("one")
    _, other = foot("other")
    nizi("focus", "one")
    check("focus goes to the window used last", focused() == c, focused())
    seen = []
    for _ in range(3):
        nizi("focus", "one")
        seen.append(focused())
    check("focus goes around all three", seen == [a, b, c], seen)
    nizi("focus", "other")
    nizi("focus", "other")
    check("focus stays on an only window", focused() == other)

    # --- bring
    act("FocusWorkspaceDown")
    empty = here()
    nizi("bring", "other")
    check("bring pulls the window here and focuses it", (on(other), focused()) == (empty, other), (on(other), focused()))
    check("it stays tiled", not windows()[other]["is_floating"])
    nizi("bring", "one")
    first = focused()
    nizi("bring", "one")
    check("each press brings one more", first == c and focused() in (a, b) and on(focused()) == empty, (first, focused()))
    before = len(windows())
    procs.append(subprocess.Popen([NIZI, "bring", "new", "foot", "-c", "/dev/null", "--app-id", "new", "sleep", "100"], env=env))
    check("bring launches an app that has no window", wait(lambda: len(windows()) == before + 1))

    # --- follow
    act("FocusWindow", id=other)
    full = size(other)
    nizi("follow")
    small = size(other)
    check("follow floats and shrinks a tiled window", windows()[other]["is_floating"] and small[0] < full[0] / 2, (full, small))
    act("FocusWorkspaceUp")
    check("it comes along", on(other) == here(), (on(other), here()))
    watch.terminate(); watch.wait()
    watch = start(NIZI, "watch", log="watch2.log")
    time.sleep(0.4)
    act("FocusWorkspaceDown")
    check("also after `nizi watch` was restarted", on(other) == here())
    act("FocusWindow", id=other)
    nizi("follow")
    stays = here()
    act("FocusWorkspaceUp")
    check("a second press stops it", on(other) == stays and windows()[other]["is_floating"])

    # --- the video
    p, video = foot("", VIDEO)
    act("FocusWorkspaceDown")
    check("the video follows", on(video) == here())
    check("without taking the focus", focused() != video)
    mover = next(i for i, w in windows().items() if w["workspace_id"] == here() and not w["is_floating"])
    for _ in range(len(spaces())):
        act("FocusWindow", id=mover)
        act("MoveColumnToWorkspaceDown", focus=True)
    check("the video follows to a new workspace at the end", on(video) == here(), (on(video), here()))

    act("SetWindowWidth", id=video, change={"SetFixed": 600})
    act("SetWindowHeight", id=video, change={"SetFixed": 350})
    act("MoveFloatingWindow", id=video, x={"SetFixed": 333.0}, y={"SetFixed": 111.0})
    left = place(video)
    p.kill()
    check("closing it writes the rule", wait(lambda: os.path.exists(SAVED)))
    wrote = os.stat(SAVED).st_mtime_ns
    again = []
    for _ in range(3):
        time.sleep(0.9)
        p, video = foot("", VIDEO)
        again.append(place(video))
        p.kill()
        wait(lambda: video not in windows())
    check("it opens where it was, three times", again == [left] * 3, (left, again))
    time.sleep(0.3)
    check("the same rule isn't written again", os.stat(SAVED).st_mtime_ns == wrote)
    check("nothing half written is left", os.listdir(os.path.dirname(SAVED)) == ["picture-in-picture.kdl"])

    # --- falling behind
    p, video = foot("", VIDEO)
    os.kill(watch.pid, signal.SIGSTOP)
    log = lambda: open(f"{TMP}/niri.log").read()
    for _ in range(1500):
        ask({"Action": {"FocusWorkspaceUp": {}}})
        ask({"Action": {"FocusWorkspaceDown": {}}})
        if "too slowly" in log():
            break
    check("niri drops a reader that hangs", "too slowly" in log())
    act("FocusWorkspaceUp")
    os.kill(watch.pid, signal.SIGCONT)
    # It goes through what it missed first, so wait until the video rests here.
    check("nizi connects again and catches up", rests(video), (on(video), here()))
    act("FocusWorkspaceDown")
    check("and keeps following", rests(video) and watch.poll() is None, (on(video), here(), watch.poll()))

    # --- mistakes
    r = nizi("focus", "nothing", "no-such-program")
    check("a command that isn't there: 127", r.returncode == 127 and "no-such-program" in r.stderr, r)
    for args in ([], ["focus"], ["follow", "x"], ["dance"]):
        r = nizi(*args)
        check(f"usage for {args}", r.returncode == 1 and "nizi focus APP_ID" in r.stderr, r)
    r = nizi("follow", NIRI_SOCKET="/nowhere")
    check("no niri: a message and 1", r.returncode == 1 and r.stderr, r)

    # --- the end
    niri.terminate()
    check("nizi watch exits when niri does", wait(lambda: watch.poll() == 0, 2), watch.poll())
    text = open(f"{TMP}/watch.log").read() + open(f"{TMP}/watch2.log").read()
    check("no errors along the way", "error" not in text, text)
finally:
    for p in reversed(procs):
        if p.poll() is None:
            p.kill()
        p.wait()
    shutil.rmtree(TMP, ignore_errors=True)

print("all good" if not failed else f"{failed} FAILED")
raise SystemExit(failed > 0)
