# dmgbuild settings for UsageTray's disk image — used by scripts/make-dmg.sh.
#
# dmgbuild writes the window layout (.DS_Store) itself, so no Finder
# scripting — and no Automation permission — is needed to build a DMG that
# opens as a proper install window. Paths arrive as -D defines.
import os

app = defines["app"]  # noqa: F821 — injected by dmgbuild
background_dir = defines["background_dir"]  # noqa: F821

files = [app]
symlinks = {"Applications": "/Applications"}

volume_name = defines.get("volume_name", "UsageTray")  # noqa: F821
icon = os.path.join(app, "Contents", "Resources", "AppIcon.icns")
format = "UDZO"
compression_level = 9
filesystem = "HFS+"

# background@2x.png beside it is picked up for Retina screens.
background = os.path.join(background_dir, "background.png")

# 640×400 of content, centred on the screen when the image opens. The icon
# centres must match the ones render-background.swift draws around.
window_rect = ((200, 160), (640, 400))
default_view = "icon-view"
show_status_bar = False
show_tab_view = False
show_toolbar = False
show_pathbar = False
show_sidebar = False
icon_size = 112
text_size = 13
icon_locations = {
    os.path.basename(app): (180, 212),
    "Applications": (460, 212),
}
