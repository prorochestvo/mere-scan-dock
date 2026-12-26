#!/usr/bin/env python3
"""Render the iOS and macOS app icon PNGs from the SVG master.

Source: .agents/design/icon/merescan-icon.svg (full-bleed 1024 px artwork).
Targets: every image listed in the AppIcon.appiconset/Contents.json of both platforms, and
.agents/design/icon/merescan-icon-macos.svg (the macOS icon shape as SVG).

- iOS: full-bleed square without an alpha channel; the system applies the mask.
- macOS: rounded rectangle of 824 px with a drop shadow on a transparent 1024 px canvas
  (macOS icon grid).

Requires: resvg (brew install resvg) and Pillow.
Usage: python3 tool/gen_app_icons.py   (or: make icons)
"""

import json
import re
import shutil
import subprocess
import sys
from pathlib import Path

from PIL import Image

ROOT = Path(__file__).resolve().parent.parent
MASTER = ROOT / ".agents/design/icon/merescan-icon.svg"
MACOS_SVG = ROOT / ".agents/design/icon/merescan-icon-macos.svg"
IOS_SET = ROOT / "ios/Runner/Assets.xcassets/AppIcon.appiconset"
MACOS_SET = ROOT / "macos/Runner/Assets.xcassets/AppIcon.appiconset"

# macOS grid: 824 px shape centred on a 1024 px canvas, corner radius 185 px.
MACOS_WRAPPER = """<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024">
  <defs>
    <clipPath id="macShape"><rect x="100" y="100" width="824" height="824" rx="185"/></clipPath>
    <filter id="macShadow" x="-10%" y="-10%" width="120%" height="125%">
      <feDropShadow dx="0" dy="10" stdDeviation="10" flood-color="#000000" flood-opacity="0.3"/>
    </filter>
  </defs>
  <g filter="url(#macShadow)">
    <g clip-path="url(#macShape)">
      <svg x="100" y="100" width="824" height="824" viewBox="0 0 1024 1024">{body}</svg>
    </g>
  </g>
</svg>
"""


def svg_body(svg: str) -> str:
    """Return the content of the root <svg> element."""
    match = re.search(r"<svg[^>]*>(.*)</svg>", svg, re.S)
    if not match:
        sys.exit(f"cannot parse {MASTER}")
    return match.group(1)


def targets(icon_set: Path) -> dict[str, int]:
    """Map each PNG file name in Contents.json to its pixel size."""
    images = json.loads((icon_set / "Contents.json").read_text())["images"]
    result: dict[str, int] = {}
    for image in images:
        points = float(image["size"].split("x")[0])
        scale = int(image["scale"].rstrip("x"))
        result[image["filename"]] = round(points * scale)
    return result


def render(svg: Path, size: int, out: Path) -> None:
    subprocess.run(["resvg", "-w", str(size), "-h", str(size), str(svg), str(out)], check=True)


def main() -> None:
    if shutil.which("resvg") is None:
        sys.exit("resvg not found: brew install resvg")
    MACOS_SVG.write_text(MACOS_WRAPPER.format(body=svg_body(MASTER.read_text())))

    for name, size in targets(IOS_SET).items():
        out = IOS_SET / name
        render(MASTER, size, out)
        Image.open(out).convert("RGB").save(out, optimize=True)

    for name, size in targets(MACOS_SET).items():
        out = MACOS_SET / name
        render(MACOS_SVG, size, out)
        Image.open(out).save(out, optimize=True)


if __name__ == "__main__":
    main()
