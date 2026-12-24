#!/usr/bin/env python3
"""Writes the client's icons from the admin's wordmark, which is the single
source of truth for the identity.

    python3 client/tool/brand_icons.py [--check]

Reads webui/brand/logo-playheadtv.png and writes:

  android/app/src/main/res/mipmap-*/ic_launcher.png  the launcher icons (mdpi
                                                     to xxxhdpi)
  android/app/src/main/res/drawable/tv_banner.png    the Android TV banner
                                                     (320x180, as leanback wants)
  packaging/linux/playheadtv.png                     256 px, the icon every
                                                     Linux install uses: the
                                                     user install's desktop
                                                     entry, the AppImage, and
                                                     the .deb's hicolor set
  packaging/linux/icons/playheadtv-<size>.png        the hicolor sizes the .deb
                                                     installs
  web/favicon.png                                     the browser tab icon
  web/icons/Icon-<size>.png                          the PWA icons (192, 512)
  web/icons/Icon-maskable-<size>.png                 the maskable PWA icons

Android gets a plate: the one the web UI uses (webui/scripts/brand-images.mjs),
a square of the ink colour #050b14 with the trimmed wordmark at 86% of it. A
launcher icon there is always drawn over something, and a transparent one turns
into a white box on a light launcher and disappears on a dark one.

Linux gets no plate. The wordmark is a complete illustration — white line art
with a black outline — so it already reads on a light and on a dark background,
and the desktop icon is drawn by the shell over its own background. Baking the
plate in painted a black square in the dock and in the app grid.

The browser gets a plate too: a transparent tab or PWA icon becomes a white box
on a light tab and disappears on a dark one. The maskable variants keep the
wordmark inside the inner 70% safe zone so a launcher that crops to a circle or
squircle still shows the whole mark.

The files are committed, because the Android and Linux builds must not depend on
Python or Pillow. Run this only when the wordmark changes; --check exits 1 if any
committed file differs from what the script would write (CI's identity gate).
"""
from __future__ import annotations

import io
import sys
from pathlib import Path

from PIL import Image

CLIENT = Path(__file__).resolve().parent.parent
REPO = CLIENT.parent
SOURCE = REPO / "webui" / "brand" / "logo-playheadtv.png"

INK = (5, 11, 20, 255)  # --color-ink in the web UI; --bg in the meta theme
INSET = 0.86  # share of the plate the wordmark occupies, as in brand-images.mjs

MIPMAPS = {
    "mdpi": 48,
    "hdpi": 72,
    "xhdpi": 96,
    "xxhdpi": 144,
    "xxxhdpi": 192,
}
TV_BANNER = (320, 180)  # Android TV rejects other banner shapes
HICOLOR = [48, 64, 128, 256, 512]
LINUX_INSET = 0.92  # the desktop icon is drawn alone, so it fills the canvas
WEB_ICON_SIZES = [192, 512]
WEB_MASKABLE_INSET = 0.70  # inside the maskable safe zone


def trimmed() -> Image.Image:
    return Image.open(SOURCE).convert("RGBA").crop(Image.open(SOURCE).convert("RGBA").getbbox())


def plate(size: tuple[int, int], wordmark: Image.Image, inset: float = INSET) -> Image.Image:
    """The wordmark centred on an ink plate of `size`, no larger than INSET of it."""
    return centred(size, wordmark, INK, inset)


def bare(size: tuple[int, int], wordmark: Image.Image) -> Image.Image:
    """The wordmark centred on a transparent canvas: the Linux desktop icon."""
    return centred(size, wordmark, None, LINUX_INSET)


def centred(size: tuple[int, int], wordmark: Image.Image, ink, inset: float) -> Image.Image:
    """`wordmark` centred on a canvas of `size`, over `ink` (None = transparent)."""
    canvas = Image.new("RGBA", size, (0, 0, 0, 0) if ink is None else ink)
    box = (round(size[0] * inset), round(size[1] * inset))
    scaled = wordmark.copy()
    scaled.thumbnail(box, Image.LANCZOS)
    canvas.alpha_composite(
        scaled,
        ((size[0] - scaled.width) // 2, (size[1] - scaled.height) // 2),
    )
    return canvas


def png(image: Image.Image) -> bytes:
    out = io.BytesIO()
    if image.getextrema()[3][0] == 255:
        # 32 colours is exact for two-line black-on-white art and about half the
        # bytes of the same picture in RGBA; the web UI's icons do the same.
        image.convert("RGB").quantize(colors=32, method=Image.Quantize.MEDIANCUT).save(
            out, format="PNG", optimize=True
        )
    else:
        # A palette cannot carry the antialiased edge of the artwork, so the
        # transparent icons keep all 8 bits of alpha.
        image.convert("RGBA").save(out, format="PNG", optimize=True)
    return out.getvalue()


def targets(wordmark: Image.Image) -> dict[Path, bytes]:
    written: dict[Path, bytes] = {}
    for density, size in MIPMAPS.items():
        path = CLIENT / "android/app/src/main/res" / f"mipmap-{density}" / "ic_launcher.png"
        written[path] = png(plate((size, size), wordmark))
    written[CLIENT / "android/app/src/main/res/drawable/tv_banner.png"] = png(
        plate(TV_BANNER, wordmark)
    )
    linux = CLIENT / "packaging/linux"
    written[linux / "playheadtv.png"] = png(bare((256, 256), wordmark))
    for size in HICOLOR:
        written[linux / "icons" / f"playheadtv-{size}.png"] = png(bare((size, size), wordmark))
    web = CLIENT / "web"
    written[web / "favicon.png"] = png(plate((64, 64), wordmark))
    for size in WEB_ICON_SIZES:
        written[web / "icons" / f"Icon-{size}.png"] = png(plate((size, size), wordmark))
        written[web / "icons" / f"Icon-maskable-{size}.png"] = png(
            plate((size, size), wordmark, WEB_MASKABLE_INSET)
        )
    return written


def main(argv: list[str]) -> int:
    check = "--check" in argv
    if not SOURCE.exists():
        print(f"brand_icons.py: {SOURCE} not found", file=sys.stderr)
        return 2
    wordmark = trimmed()
    files = targets(wordmark)
    stale = []
    for path, data in files.items():
        if check:
            current = path.read_bytes() if path.exists() else b""
            if current != data:
                stale.append(path)
            continue
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(data)
        print(f"wrote {path.relative_to(REPO)} ({len(data) / 1024:.1f} KB)")
    if check:
        for path in stale:
            print(f"stale: {path.relative_to(REPO)} (run client/tool/brand_icons.py)", file=sys.stderr)
        if stale:
            return 1
        print(f"brand icons: {len(files)} files match {SOURCE.relative_to(REPO)}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
