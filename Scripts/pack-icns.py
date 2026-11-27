"""Write macOS ICNS from the script's pre-sized transparent PNG representations."""
from pathlib import Path
import struct
import sys

representations = {
    b"icp4": "icon_16x16.png",
    b"icp5": "icon_32x32.png",
    b"icp6": "icon_32x32@2x.png",
    b"ic07": "icon_128x128.png",
    b"ic08": "icon_256x256.png",
    b"ic09": "icon_512x512.png",
    b"ic10": "icon_512x512@2x.png",
    b"ic11": "icon_16x16@2x.png",
    b"ic12": "icon_32x32@2x.png",
    b"ic13": "icon_128x128@2x.png",
    b"ic14": "icon_256x256@2x.png",
}
directory = Path(sys.argv[1])
blocks = []
for kind, name in representations.items():
    png = (directory / name).read_bytes()
    if png[:8] != b"\x89PNG\r\n\x1a\n":
        raise ValueError(f"Invalid PNG: {name}")
    blocks.append(struct.pack(">4sI", kind, 8 + len(png)) + png)
content = b"".join(blocks)
Path(sys.argv[2]).write_bytes(struct.pack(">4sI", b"icns", 8 + len(content)) + content)
