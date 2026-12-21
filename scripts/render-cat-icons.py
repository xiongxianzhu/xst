"""Render the three cursor-cat variants and Windows ICO on macOS."""

from pathlib import Path
import struct
import subprocess
import tempfile

icons = Path(__file__).resolve().parents[1] / "assets/icons/cursor-cat"
rounded = icons / "xst-rounded.svg"
square = icons / "xst-square.svg"
transparent = icons / "xst-transparent.svg"


def render(source, output, size):
    subprocess.run(
        ["sips", "-s", "format", "png", "-z", str(size), str(size), source, "--out", output],
        check=True, stdout=subprocess.DEVNULL,
    )


# Extend the gradient to the corners without stretching the cat or its palette.
art = rounded.read_text()
tile = '<rect id="tile" x="1" y="1" width="254" height="254" rx="57"/>'
if art.count(tile) != 1:
    raise ValueError("Expected one rounded background tile")
art = art.replace(tile, '<rect id="tile" width="256" height="256"/>')
square.write_text("".join(line for line in art.splitlines(True) if 'stroke="url(#rim)"' not in line))
for svg in (rounded, square, transparent):
    render(svg, svg.with_suffix(".png"), 1024)

# Windows ICO directories encode 256 px as zero. Keep the intermediate DPI sizes.
sizes = (16, 20, 24, 28, 32, 36, 40, 44, 48, 56, 60, 64, 72, 80, 96, 128, 256)
directory = bytearray(struct.pack("<HHH", 0, 1, len(sizes)))
payload = bytearray()
with tempfile.TemporaryDirectory() as folder:
    frame = Path(folder) / "icon.png"
    for size in sizes:
        render(rounded, frame, size)
        data = frame.read_bytes()
        offset = 6 + 16 * len(sizes) + len(payload)
        side = size % 256
        directory.extend(struct.pack("<4B2H2I", side, side, 0, 0, 1, 32, len(data), offset))
        payload.extend(data)
(icons / "xst.ico").write_bytes(directory + payload)
