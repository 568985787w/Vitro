# dmgbuild settings for Vitro's disk image (release.sh): the app and an Applications link over background.tiff.
#   dmgbuild -s Resources/DMG/settings.py -D app=.build/dist/Vitro.app -D background=Resources/DMG/background.tiff Vitro Vitro.dmg
# The positions match the background (Resources/DMG/build.sh): a 640 × 400 pt window, 128 pt icons, the app at
# (160, 200) and Applications at (480, 200), icon centres from the content's top left. A viewer whose Finder shows the path
# bar or status bar (View menu, global settings) sees the bottom of the background covered by them.
import os

app = defines["app"]
name = os.path.basename(app)

format = "UDZO"
filesystem = "HFS+"
files = [app]
symlinks = {"Applications": "/Applications"}
icon_locations = {name: (160, 200), "Applications": (480, 200)}
hide_extensions = [name]

background = defines["background"]
window_rect = ((200, 120), (640, 432))   # the background is 400 pt tall; Finder counts its 32 pt title bar in this
default_view = "icon-view"
icon_size = 128
text_size = 13
show_status_bar = False
show_toolbar = False
show_pathbar = False
show_sidebar = False
