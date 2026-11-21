"""Click the configured WoW window at an X11 screen coordinate."""
import argparse
import ctypes as C
import time

try:
    from tools.x11_wow import DEFAULT_DISPLAY, DEFAULT_WINDOW, WowDisplay
except ImportError:
    from x11_wow import DEFAULT_DISPLAY, DEFAULT_WINDOW, WowDisplay

MODIFIERS = {"alt": "Alt_L", "ctrl": "Control_L", "shift": "Shift_L"}


def pointer_on_target(wow, target_x, target_y):
    current = wow.x.XDefaultRootWindow(wow.handle)
    root, child = C.c_ulong(), C.c_ulong()
    screen_x, screen_y = C.c_int(), C.c_int()
    local_x, local_y = C.c_int(), C.c_int()
    mask = C.c_uint()
    while current:
        if not wow.x.XQueryPointer(
            wow.handle, current, C.byref(root), C.byref(child),
            C.byref(screen_x), C.byref(screen_y), C.byref(local_x),
            C.byref(local_y), C.byref(mask),
        ):
            return False
        if (screen_x.value, screen_y.value) != (target_x, target_y):
            return False
        if current == wow.window:
            return True
        current = child.value
    return False


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("x", type=int, help="Horizontal display coordinate in pixels")
    parser.add_argument("y", type=int, help="Vertical display coordinate in pixels")
    parser.add_argument("button", type=int, choices=(1, 2, 3))
    parser.add_argument("modifier", nargs="?", choices=("", *MODIFIERS), metavar="{alt,ctrl,shift}")
    args = parser.parse_args()
    if args.x < 0 or args.y < 0:
        parser.error("display coordinates must be nonnegative")

    with WowDisplay(DEFAULT_DISPLAY, DEFAULT_WINDOW) as wow:
        screen = wow.x.XDefaultScreen(wow.handle)
        width, height = wow.x.XDisplayWidth(wow.handle, screen), wow.x.XDisplayHeight(wow.handle, screen)
        if args.x >= width or args.y >= height:
            parser.error(f"coordinates must be inside the {width} × {height} display")
        wow.xt.XTestFakeMotionEvent(wow.handle, screen, args.x, args.y, 0)
        wow.flush()
        time.sleep(0.1)
        if not pointer_on_target(wow, args.x, args.y):
            raise SystemExit("Pointer is outside the requested point in the WoW window")

        mod_code = 0
        try:
            if args.modifier:
                try:
                    mod_code = wow.keycode(MODIFIERS[args.modifier])
                except ValueError:
                    raise SystemExit(f"Modifier is unavailable: {args.modifier}")
                wow.focus()
                wow.key(mod_code, 1)
            wow.xt.XTestFakeButtonEvent(wow.handle, args.button, 1, 0)
            try:
                wow.flush()
                time.sleep(0.08)
            finally:
                wow.xt.XTestFakeButtonEvent(wow.handle, args.button, 0, 0)
        finally:
            if mod_code:
                wow.key(mod_code, 0)
            wow.flush()
    print("Clicked WoW window")


if __name__ == "__main__":
    main()
