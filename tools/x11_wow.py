"""Shared X11 / XTest helpers targeting a World of Warcraft window."""
import ctypes as C
import subprocess

DEFAULT_DISPLAY = ":2"
DEFAULT_WINDOW = 0x5c00003

_X11_SPECS = {
    "XOpenDisplay": ([C.c_char_p], C.c_void_p),
    "XFlush": ([C.c_void_p], None),
    "XCloseDisplay": ([C.c_void_p], None),
    "XSetInputFocus": ([C.c_void_p, C.c_ulong, C.c_int, C.c_ulong], None),
    "XStringToKeysym": ([C.c_char_p], C.c_ulong),
    "XKeysymToKeycode": ([C.c_void_p, C.c_ulong], C.c_ubyte),
    "XDefaultScreen": ([C.c_void_p], None),
    "XDisplayWidth": ([C.c_void_p, C.c_int], None),
    "XDisplayHeight": ([C.c_void_p, C.c_int], None),
    "XDefaultRootWindow": ([C.c_void_p], C.c_ulong),
    "XQueryPointer": ([
        C.c_void_p, C.c_ulong, C.POINTER(C.c_ulong), C.POINTER(C.c_ulong),
        C.POINTER(C.c_int), C.POINTER(C.c_int), C.POINTER(C.c_int),
        C.POINTER(C.c_int), C.POINTER(C.c_uint),
    ], None),
}
_XTST_SPECS = {
    "XTestFakeKeyEvent": [C.c_void_p, C.c_uint, C.c_int, C.c_ulong],
    "XTestFakeMotionEvent": [C.c_void_p, C.c_int, C.c_int, C.c_int, C.c_ulong],
    "XTestFakeButtonEvent": [C.c_void_p, C.c_uint, C.c_int, C.c_ulong],
}


def _load_x11():
    x = C.CDLL("libX11.so.6")
    xt = C.CDLL("libXtst.so.6")
    for name, (argtypes, restype) in _X11_SPECS.items():
        fn = getattr(x, name)
        fn.argtypes = argtypes
        if restype is not None:
            fn.restype = restype
    for name, argtypes in _XTST_SPECS.items():
        getattr(xt, name).argtypes = argtypes
    return x, xt


class WowDisplay:
    def __init__(self, display=DEFAULT_DISPLAY, window=DEFAULT_WINDOW):
        self.display_name = display
        self.window = int(window, 0) if isinstance(window, str) else window
        self.x = self.xt = self.handle = None

    def __enter__(self):
        props = subprocess.check_output(
            ["xprop", "-display", self.display_name, "-id", hex(self.window), "_NET_WM_NAME"],
            text=True,
        )
        if "魔兽世界" not in props and "World of Warcraft" not in props:
            raise SystemExit("Target window is not World of Warcraft")
        self.x, self.xt = _load_x11()
        self.handle = self.x.XOpenDisplay(self.display_name.encode())
        if not self.handle:
            raise SystemExit("Cannot open game display")
        return self

    def __exit__(self, *_):
        if self.handle:
            self.x.XCloseDisplay(self.handle)

    def focus(self):
        self.x.XSetInputFocus(self.handle, self.window, 2, 0)

    def flush(self):
        self.x.XFlush(self.handle)

    def key(self, code, pressed):
        self.xt.XTestFakeKeyEvent(self.handle, code, pressed, 0)

    def keycode(self, name):
        # Printable ASCII characters have the same numeric values as their X11 keysyms.
        sym = ord(name) if len(name) == 1 else self.x.XStringToKeysym(name.encode())
        code = self.x.XKeysymToKeycode(self.handle, sym)
        if not code:
            raise ValueError("Unknown key " + name)
        return code
