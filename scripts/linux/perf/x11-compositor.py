"""Verify that the benchmark's X11 screen has a compositor selection owner."""
import ctypes as c

x11 = c.CDLL("libX11.so.6")
x11.XOpenDisplay.argtypes = [c.c_char_p]
x11.XOpenDisplay.restype = c.c_void_p
x11.XDefaultScreen.argtypes = [c.c_void_p]
x11.XInternAtom.argtypes = [c.c_void_p, c.c_char_p, c.c_int]
x11.XInternAtom.restype = c.c_ulong
x11.XGetSelectionOwner.argtypes = [c.c_void_p, c.c_ulong]
x11.XGetSelectionOwner.restype = c.c_ulong
x11.XCloseDisplay.argtypes = [c.c_void_p]

display = x11.XOpenDisplay(None)
if not display:
    raise SystemExit("Cannot open the native X11 display")
try:
    selection = f"_NET_WM_CM_S{x11.XDefaultScreen(display)}"
    atom = x11.XInternAtom(display, selection.encode(), True)
    owner = x11.XGetSelectionOwner(display, atom) if atom else 0
    if not owner:
        raise SystemExit(f"No compositor owns {selection}")
    print(f"X11 compositor selection {selection}: 0x{owner:x}")
finally:
    x11.XCloseDisplay(display)
