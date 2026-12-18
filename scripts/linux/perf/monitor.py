import gi
gi.require_version("Gdk", "4.0")
gi.require_version("Gtk", "4.0")
from gi.repository import Gdk, Gtk

Gtk.init()

display = Gdk.Display.get_default()
if display is None:
    raise SystemExit("Cannot open GTK's X11 display")
monitors = display.get_monitors()
scales = [monitors.get_item(i).get_scale_factor() for i in range(monitors.get_n_items())]
print(f"GTK monitor scales: {scales}")
if scales != [1]:
    raise SystemExit("Use one GTK scale-1 monitor for automated fixtures")
