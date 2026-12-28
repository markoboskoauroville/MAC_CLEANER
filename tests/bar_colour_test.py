#!/usr/bin/env python3
"""The resting menu-bar words are drawn in the kit orange #e9853b (Marko, 26.12.2026, v9); the bad state stays red.
Asks a built app (default: build, else /Applications; or give the .app path) for a pixel of the words it really draws.
Opens no window, makes no status item. Never run it on a build without the flag: that one starts the app."""
import pathlib, subprocess, sys
NAME = "Mac Cleaner (Mantra)"
built = pathlib.Path(__file__).resolve().parent.parent / "build" / (NAME + ".app")
app = pathlib.Path(sys.argv[1]) if len(sys.argv) > 1 else built if built.exists() else pathlib.Path("/Applications") / (NAME + ".app")
exe = app / "Contents/MacOS/MacCleaner"
if b"--print-bar-colour" not in exe.read_bytes():
    sys.exit(f"FAIL: {app} has no --print-bar-colour (built before v9); not started")

def colour(*state):
    r = subprocess.run([str(exe), "--print-bar-colour", *state], capture_output=True, text=True, timeout=15)
    return r.stdout.strip() if r.returncode == 0 else f"exit {r.returncode}: {r.stderr.strip()}"

rest, bad = colour(), colour("bad")
if rest != "#e9853b":
    sys.exit(f"FAIL: resting menu-bar colour is {rest!r}, wanted #e9853b")
red = bad.startswith("#") and len(bad) == 7 and int(bad[1:3], 16) > 200 and int(bad[3:5], 16) < 110 and int(bad[5:7], 16) < 110
if not red:
    sys.exit(f"FAIL: the bad state is {bad!r}, wanted red")
print(f"PASS: resting menu-bar colour #e9853b, bad state {bad}")
