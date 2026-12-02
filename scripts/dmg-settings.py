# SPDX-License-Identifier: GPL-3.0-or-later
"""Finder layout used for both release architectures (no interactive Finder needed)."""
from pathlib import Path

application = str(Path(defines["app"]).resolve())
files = [application]
symlinks = {"Applications": "/Applications"}
format = "UDZO"
background = str(Path(defines["background"]).resolve())
icon = str(Path(application) / "Contents/Resources/PlaySync.icns")
window_rect = ((160, 160), (620, 386))
icon_locations = {"PlaySync.app": (158, 174), "Applications": (462, 174)}
default_view = "icon-view"
icon_size = 108
text_size = 13
show_status_bar = False
show_tab_view = False
show_toolbar = False
show_pathbar = False
show_sidebar = False
show_icon_preview = False
arrange_by = None
