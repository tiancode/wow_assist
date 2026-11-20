"""Stage a setup command in WoW chat on a US-layout X11 keyboard, or submit the open chat box."""
import argparse
import ctypes as C
import subprocess
import time

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("command", nargs="?", default="",
                    help="Slash command to stage. Start with chat closed, or use --replace if it is open.")
modes = parser.add_mutually_exclusive_group()
modes.add_argument("--submit-only", action="store_true", help="Press Enter after inspecting the text in the open chat box")
modes.add_argument("--replace", action="store_true", help="Replace text in an already open chat box")
parser.add_argument("--display", default=":2")
parser.add_argument("--window", default="0x5c00003")
args = parser.parse_args()
allowed = ("/reload", "/naima", "/nm", "/console scriptErrors", "/run", "/dump", "/gtfo test", "/dbm")
if args.submit_only:
    if args.command:
        parser.error("--submit-only operates on text already in the chat box")
elif not (args.command.isascii() and args.command.isprintable()
          and any(args.command == name or args.command.startswith(name + " ") for name in allowed)):
    parser.error("expected a single printable ASCII setup command")
props = subprocess.check_output(["xprop", "-display", args.display, "-id", args.window, "_NET_WM_NAME"], text=True)
if "魔兽世界" not in props and "World of Warcraft" not in props:
    raise SystemExit("Target window is not World of Warcraft")
x = C.CDLL("libX11.so.6")
xt = C.CDLL("libXtst.so.6")
x.XOpenDisplay.argtypes = [C.c_char_p]
x.XOpenDisplay.restype = C.c_void_p
x.XSetInputFocus.argtypes = [C.c_void_p, C.c_ulong, C.c_int, C.c_ulong]
x.XStringToKeysym.argtypes = [C.c_char_p]
x.XStringToKeysym.restype = C.c_ulong
x.XKeysymToKeycode.argtypes = [C.c_void_p, C.c_ulong]
x.XKeysymToKeycode.restype = C.c_ubyte
x.XFlush.argtypes = [C.c_void_p]
x.XCloseDisplay.argtypes = [C.c_void_p]
xt.XTestFakeKeyEvent.argtypes = [C.c_void_p, C.c_uint, C.c_int, C.c_ulong]
d = x.XOpenDisplay(args.display.encode())
if not d:
    raise SystemExit("Cannot open game's display")


def keycode(name):
    # Printable ASCII characters have the same numeric values as their X11 keysyms.
    sym = ord(name) if len(name) == 1 else x.XStringToKeysym(name.encode())
    code = x.XKeysymToKeycode(d, sym)
    if not code:
        raise ValueError("Unknown key " + name)
    return code


def tap(code, modifier=None):
    if modifier:
        xt.XTestFakeKeyEvent(d, modifier, 1, 0)
    try:
        xt.XTestFakeKeyEvent(d, code, 1, 0)
        try:
            x.XFlush(d)
            time.sleep(0.035)
        finally:
            xt.XTestFakeKeyEvent(d, code, 0, 0)
    finally:
        if modifier:
            xt.XTestFakeKeyEvent(d, modifier, 0, 0)
        x.XFlush(d)
    time.sleep(0.035)


shifted = set('ABCDEFGHIJKLMNOPQRSTUVWXYZ~!@#$%^&*()_+{}|:"<>?')
try:
    enter = keycode("Return")
    codes = {char: keycode(char) for char in set(args.command)}
    shift = keycode("Shift_L") if shifted.intersection(args.command) else None
    control = keycode("Control_L") if args.replace else None
    x.XSetInputFocus(d, int(args.window, 0), 2, 0)
    if args.submit_only:
        tap(enter)
    else:
        if args.replace:
            tap(keycode("a"), control)
        else:
            tap(enter)
        time.sleep(0.15)
        for char in args.command:
            tap(codes[char], shift if char in shifted else None)
            time.sleep(0.025)
        time.sleep(0.25)
finally:
    x.XCloseDisplay(d)
print("Pressed Enter in WoW" if args.submit_only else "Command staged for inspection")
