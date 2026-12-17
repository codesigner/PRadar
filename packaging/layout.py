"""Write a Finder layout to the mounted installer without automating Finder."""
from pathlib import Path
import sys

volume = Path(sys.argv[1])
sys.path[:0] = sys.argv[2:]
from ds_store import DSStore
from mac_alias import Alias

background = Alias.for_file(str(volume / ".background.tiff"))
# Finder uses the final volume name. Never embed the build machine's mount path.
background.volume.posix_path = "/Volumes/PRadar"
background.target.folder_name = "PRadar"
with DSStore.open(str(volume / ".DS_Store"), "w+") as store:
    root = store["."]
    root["vSrn"] = ("long", 1)
    root["icvl"] = ("type", b"icnv")
    root["bwsp"] = dict(WindowBounds="{{180, 140}, {640, 400}}", SidebarWidth=0,
                        ShowToolbar=False, ShowSidebar=False, ContainerShowSidebar=False,
                        ShowStatusBar=False, ShowPathbar=False, ShowTabView=False,
                        PreviewPaneVisibility=False)
    root["icvp"] = dict(viewOptionsVersion=1, backgroundType=2,
                        backgroundImageAlias=background.to_bytes(), arrangeBy="none",
                        iconSize=112.0, textSize=14.0, gridSpacing=100.0,
                        gridOffsetX=0.0, gridOffsetY=0.0, showIconPreview=True,
                        labelOnBottom=True, showItemInfo=False,
                        scrollPositionX=0.0, scrollPositionY=0.0)
    store["PRadar.app"]["Iloc"] = (155, 208)
    store["Applications"]["Iloc"] = (485, 208)

data = (volume / ".DS_Store").read_bytes().replace(b"\x00", b"")
if b"/Users/" in data or str(volume).encode() in data:
    raise ValueError("Finder layout contains a local build path")
