#!/usr/bin/env python3
"""Cross-checks PhotoFun's PSD support against psd-tools, an independent implementation.

Usage:
    check-psd.py make  DIR   # write DIR/from-psd-tools.psd for PhotoFun's reader test
    check-psd.py check DIR   # validate DIR/from-photofun.psd written by PhotoFun

DIR is the directory passed to the Swift tests as PHOTOFUN_PSD_DIR.
Requires: pip install psd-tools pillow
"""
import sys
from pathlib import Path

from PIL import Image
from psd_tools import PSDImage
from psd_tools.constants import BlendMode


def make(directory: Path) -> None:
    psd = PSDImage.new("RGB", (32, 24), color=(10, 20, 30))
    background = psd.create_pixel_layer(Image.new("RGB", (32, 24), (10, 20, 30)), name="Background")
    green = psd.create_pixel_layer(Image.new("RGBA", (10, 8), (0, 200, 0, 255)), name="Green square", top=6, left=5)
    red = psd.create_pixel_layer(Image.new("RGBA", (12, 10), (255, 0, 0, 128)), name="Half red", top=8, left=16)
    red.opacity = 128
    red.blend_mode = BlendMode.SCREEN
    for layer in (background, green, red):
        psd.append(layer)
    psd.save(directory / "from-psd-tools.psd")
    print("wrote", directory / "from-psd-tools.psd")


def check(directory: Path) -> None:
    psd = PSDImage.open(directory / "from-photofun.psd")
    failures = []

    def expect(condition, what):
        print(("ok    " if condition else "FAIL  ") + what)
        if not condition:
            failures.append(what)

    expect(psd.size == (40, 30), f"canvas size {psd.size}")
    expect(psd.color_mode.name == "RGB" and psd.depth == 8, "8-bit RGB")
    layers = list(psd)
    expect([l.name for l in layers] == ["Background", "Red box", "Blue ellipse ✓", "Hidden"],
           f"layer names {[l.name for l in layers]}")
    expect([l.visible for l in layers] == [True, True, True, False], "visibility flags")
    expect(abs(layers[1].opacity - 128) <= 1, f"opacity {layers[1].opacity}")
    expect(layers[2].blend_mode == BlendMode.MULTIPLY, f"blend mode {layers[2].blend_mode}")
    expect(layers[1].bbox == (5, 6, 17, 16), f"layer bounds trimmed to content {layers[1].bbox}")

    red = layers[1].topil().convert("RGBA")
    expect(red.size == (12, 10) and red.getpixel((3, 3)) == (255, 0, 0, 255), "layer pixels")
    ellipse = layers[2].topil().convert("RGBA")
    expect(ellipse.getpixel((9, 8)) == (0, 0, 255, 255), "antialiased layer centre is solid")

    mask = layers[2].mask
    expect(mask is not None and not mask.disabled, "layer mask present and enabled")
    if mask is not None:
        m = mask.topil()
        expect(m.size == (40, 30) and m.getpixel((0, 0)) == 255 and m.getpixel((39, 29)) == 0, "mask pixels")
    expect(layers[0].mask is None, "unmasked layer has no mask")

    merged = psd.topil().convert("RGBA")
    reference = Image.frombytes("RGBA", (40, 30), (directory / "from-photofun.rgba").read_bytes())
    worst = max(abs(a - b) for a, b in zip(merged.tobytes(), reference.tobytes()))
    expect(worst == 0, f"merged image matches PhotoFun's composite (max difference {worst})")

    if failures:
        sys.exit(f"{len(failures)} PSD check(s) failed")
    print("PSD cross-check passed")


if __name__ == "__main__":
    if len(sys.argv) != 3 or sys.argv[1] not in ("make", "check"):
        sys.exit(__doc__)
    target = Path(sys.argv[2])
    target.mkdir(parents=True, exist_ok=True)
    make(target) if sys.argv[1] == "make" else check(target)
