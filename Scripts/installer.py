"""Finder layout for dmgbuild. The app comes from the signed update archive."""
import os

app = defines["app"]
files = [app]
symlinks = {"Applications": "/Applications"}
icon = os.path.join(app, "Contents/Resources/Taskbar.icns")
background = defines["background"]
window_rect = ((160, 160), (640, 420))
icon_locations = {"Taskbar.app": (162, 167), "Applications": (478, 167)}
icon_size = 100
text_size = 13
show_toolbar = False
show_status_bar = False
show_pathbar = False
show_sidebar = False
default_view = "icon-view"
format = "UDZO"
