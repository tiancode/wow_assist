"""Stage a setup command in WoW chat on a US-layout X11 keyboard, or submit the open chat box."""
import argparse
import time

try:
    from tools.x11_wow import DEFAULT_DISPLAY, DEFAULT_WINDOW, WowDisplay
except ImportError:
    from x11_wow import DEFAULT_DISPLAY, DEFAULT_WINDOW, WowDisplay

ALLOWED = ("/reload", "/naima", "/nm", "/console scriptErrors", "/run", "/dump", "/gtfo test", "/dbm")
SHIFTED = set('ABCDEFGHIJKLMNOPQRSTUVWXYZ~!@#$%^&*()_+{}|:"<>?')


def tap(wow, code, modifier=None):
    if modifier:
        wow.key(modifier, 1)
    try:
        wow.key(code, 1)
        try:
            wow.flush()
            time.sleep(0.035)
        finally:
            wow.key(code, 0)
    finally:
        if modifier:
            wow.key(modifier, 0)
        wow.flush()
    time.sleep(0.035)


def parse_args():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("command", nargs="?", default="",
                        help="Slash command to stage. Start with chat closed, or use --replace if it is open.")
    modes = parser.add_mutually_exclusive_group()
    modes.add_argument("--submit-only", action="store_true",
                       help="Press Enter after inspecting the text in the open chat box")
    modes.add_argument("--replace", action="store_true", help="Replace text in an already open chat box")
    parser.add_argument("--display", default=DEFAULT_DISPLAY)
    parser.add_argument("--window", default=hex(DEFAULT_WINDOW))
    args = parser.parse_args()
    if args.submit_only:
        if args.command:
            parser.error("--submit-only operates on text already in the chat box")
    elif not (args.command.isascii() and args.command.isprintable()
              and any(args.command == name or args.command.startswith(name + " ") for name in ALLOWED)):
        parser.error("expected a single printable ASCII setup command")
    return args


def main():
    args = parse_args()
    with WowDisplay(args.display, args.window) as wow:
        enter = wow.keycode("Return")
        codes = {char: wow.keycode(char) for char in set(args.command)}
        shift = wow.keycode("Shift_L") if SHIFTED.intersection(args.command) else None
        control = wow.keycode("Control_L") if args.replace else None
        wow.focus()
        if args.submit_only:
            tap(wow, enter)
        else:
            tap(wow, wow.keycode("a"), control) if args.replace else tap(wow, enter)
            time.sleep(0.15)
            for char in args.command:
                tap(wow, codes[char], shift if char in SHIFTED else None)
                time.sleep(0.025)
            time.sleep(0.25)
    print("Pressed Enter in WoW" if args.submit_only else "Command staged for inspection")


if __name__ == "__main__":
    main()
