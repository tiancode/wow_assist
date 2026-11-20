"""Click the configured WoW window at an X11 screen coordinate."""
import argparse
import ctypes as C
import subprocess
import time

display = ':2'
window = 0x5c00003
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('x', type=int, help='Horizontal display coordinate in pixels')
parser.add_argument('y', type=int, help='Vertical display coordinate in pixels')
parser.add_argument('button', type=int, choices=(1, 2, 3))
parser.add_argument('modifier', nargs='?', choices=('', 'alt', 'ctrl', 'shift'), metavar='{alt,ctrl,shift}')
args = parser.parse_args()
if args.x < 0 or args.y < 0:
    parser.error('display coordinates must be nonnegative')
props = subprocess.check_output(['xprop', '-display', display, '-id', hex(window), '_NET_WM_NAME'], text=True)
if '魔兽世界' not in props and 'World of Warcraft' not in props:
    raise SystemExit('Target window is not World of Warcraft')
x = C.CDLL('libX11.so.6')
t = C.CDLL('libXtst.so.6')
x.XOpenDisplay.argtypes = [C.c_char_p]
x.XOpenDisplay.restype = C.c_void_p
x.XFlush.argtypes = [C.c_void_p]
x.XCloseDisplay.argtypes = [C.c_void_p]
x.XSetInputFocus.argtypes = [C.c_void_p, C.c_ulong, C.c_int, C.c_ulong]
x.XDefaultScreen.argtypes = [C.c_void_p]
x.XDisplayWidth.argtypes = [C.c_void_p, C.c_int]
x.XDisplayHeight.argtypes = [C.c_void_p, C.c_int]
x.XDefaultRootWindow.argtypes = [C.c_void_p]
x.XDefaultRootWindow.restype = C.c_ulong
x.XQueryPointer.argtypes = [C.c_void_p, C.c_ulong, C.POINTER(C.c_ulong), C.POINTER(C.c_ulong),
                            C.POINTER(C.c_int), C.POINTER(C.c_int), C.POINTER(C.c_int),
                            C.POINTER(C.c_int), C.POINTER(C.c_uint)]
t.XTestFakeMotionEvent.argtypes = [C.c_void_p, C.c_int, C.c_int, C.c_int, C.c_ulong]
t.XTestFakeButtonEvent.argtypes = [C.c_void_p, C.c_uint, C.c_int, C.c_ulong]
t.XTestFakeKeyEvent.argtypes = [C.c_void_p, C.c_uint, C.c_int, C.c_ulong]
x.XStringToKeysym.argtypes = [C.c_char_p]
x.XStringToKeysym.restype = C.c_ulong
x.XKeysymToKeycode.argtypes = [C.c_void_p, C.c_ulong]
x.XKeysymToKeycode.restype = C.c_ubyte
d = x.XOpenDisplay(display.encode())
if not d:
    raise SystemExit('Cannot open game display')


def pointer_on_target():
    current = x.XDefaultRootWindow(d)
    root, child = C.c_ulong(), C.c_ulong()
    screen_x, screen_y = C.c_int(), C.c_int()
    local_x, local_y = C.c_int(), C.c_int()
    mask = C.c_uint()
    while current:
        if not x.XQueryPointer(d, current, C.byref(root), C.byref(child),
                               C.byref(screen_x), C.byref(screen_y), C.byref(local_x),
                               C.byref(local_y), C.byref(mask)):
            return False
        if (screen_x.value, screen_y.value) != (args.x, args.y):
            return False
        if current == window:
            return True
        current = child.value
    return False


keycode = 0
try:
    screen = x.XDefaultScreen(d)
    width, height = x.XDisplayWidth(d, screen), x.XDisplayHeight(d, screen)
    if args.x >= width or args.y >= height:
        parser.error(f'coordinates must be inside the {width} × {height} display')
    t.XTestFakeMotionEvent(d, screen, args.x, args.y, 0)
    x.XFlush(d)
    time.sleep(.1)
    if not pointer_on_target():
        raise SystemExit('Pointer is outside the requested point in the WoW window')
    if args.modifier:
        symbol = {'alt': b'Alt_L', 'ctrl': b'Control_L', 'shift': b'Shift_L'}[args.modifier]
        keycode = x.XKeysymToKeycode(d, x.XStringToKeysym(symbol))
        if not keycode:
            raise SystemExit(f'Modifier is unavailable: {args.modifier}')
        x.XSetInputFocus(d, window, 2, 0)
        t.XTestFakeKeyEvent(d, keycode, 1, 0)
    t.XTestFakeButtonEvent(d, args.button, 1, 0)
    try:
        x.XFlush(d)
        time.sleep(.08)
    finally:
        t.XTestFakeButtonEvent(d, args.button, 0, 0)
finally:
    if keycode: t.XTestFakeKeyEvent(d, keycode, 0, 0)
    x.XFlush(d)
    x.XCloseDisplay(d)
print('Clicked WoW window')
