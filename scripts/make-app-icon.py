#!/usr/bin/env python3
"""Rebuild the iOS 1024 app icon from the official Linux arm64 Antigravity app.

Source (build-time only, not shipped): the official v2.38.0 Linux ARM64 package
  https://storage.googleapis.com/antigravity-public/antigravity-hub/2.38.0-6251994718011392/linux-arm/Antigravity.tar.gz
  → Antigravity-arm64/resources/app.asar → /icon.png (512×512, official product icon)

This script only needs that icon.png (or pass its path). It crops to the artwork,
fills the transparent corners with white (iOS app icons must be opaque; iOS applies
its own mask), and writes AppIcon-1024.png plus LaunchLogo.png.

Usage:
  python3 scripts/make-app-icon.py /path/to/icon.png
"""
import sys
from pathlib import Path
from PIL import Image

HERE = Path(__file__).resolve().parents[1]

def main():
    src = Path(sys.argv[1] if len(sys.argv) > 1 else "icon.png")
    im = Image.open(src).convert("RGBA")
    bbox = im.split()[-1].getbbox()
    if not bbox:
        raise SystemExit(f"no opaque pixels in {src}")
    cropped = im.crop(bbox)
    opaque = Image.new("RGBA", cropped.size, (255, 255, 255, 255))
    opaque.alpha_composite(cropped)
    rgb = opaque.convert("RGB")
    dest_icon = HERE / "App/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png"
    dest_logo = HERE / "App/Assets.xcassets/LaunchLogo.imageset/LaunchLogo.png"
    rgb.resize((1024, 1024), Image.Resampling.LANCZOS).save(dest_icon, "PNG", optimize=True)
    rgb.resize((512, 512), Image.Resampling.LANCZOS).save(dest_logo, "PNG", optimize=True)
    print(f"wrote {dest_icon} and {dest_logo} from {src} crop={bbox}")

if __name__ == "__main__":
    main()
