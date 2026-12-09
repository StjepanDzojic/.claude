#!/usr/bin/env python3
"""
Strip any baked-in border/mat from a source property photo, then crop-to-aspect,
resize, and sharpen it for each target Prismic image field size.

Usage:
    python3 process_property_image.py <source_image> <output_dir> <w1>x<h1> [<w2>x<h2> ...]

Example:
    python3 process_property_image.py image23.png final_images 1120x1600 800x640 1920x1040

Writes <output_dir>/image_<w>x<h>.jpg for each target size, using a naming
convention that matches Prismic's `image` / `card_image` / `featured_image`
fields when the sizes correspond (1120x1600 -> image, 800x640 -> card_image,
1920x1040 -> featured_image) — otherwise just names files by dimensions.
"""
import sys
from pathlib import Path

import numpy as np
from PIL import Image, ImageFilter

FIELD_NAME_BY_SIZE = {
    (1120, 1600): "image",
    (800, 640): "card_image",
    (1920, 1040): "featured_image",
}


def auto_crop_border(im, std_thresh=15, run=5, strip_frac=0.2):
    """Detect and strip a solid-color frame/mat baked into the image pixels.

    Samples a thin central strip near each edge (not the full row/column,
    which would be contaminated by the perpendicular border) and walks
    inward until several consecutive rows/columns show real photo-level
    variance rather than a solid border/mat color.
    """
    arr = np.asarray(im.convert("RGB")).astype(np.int16)
    h, w, _ = arr.shape
    cx0, cx1 = int(w * (0.5 - strip_frac)), int(w * (0.5 + strip_frac))
    cy0, cy1 = int(h * (0.5 - strip_frac)), int(h * (0.5 + strip_frac))

    def row_std(y):
        return arr[y, cx0:cx1].std()

    def col_std(x):
        return arr[cy0:cy1, x].std()

    top = 0
    while top < h // 3:
        if all(row_std(y) > std_thresh for y in range(top, top + run)):
            break
        top += 1
    bottom = h - 1
    while bottom > 2 * h // 3:
        if all(row_std(y) > std_thresh for y in range(bottom - run + 1, bottom + 1)):
            break
        bottom -= 1
    left = 0
    while left < w // 3:
        if all(col_std(x) > std_thresh for x in range(left, left + run)):
            break
        left += 1
    right = w - 1
    while right > 2 * w // 3:
        if all(col_std(x) > std_thresh for x in range(right - run + 1, right + 1)):
            break
        right -= 1
    return (left, top, right + 1, bottom + 1)


def crop_to_ratio_and_resize(im, target_w, target_h, out_path):
    src_w, src_h = im.size
    target_ratio = target_w / target_h
    src_ratio = src_w / src_h
    if src_ratio > target_ratio:
        new_w = int(src_h * target_ratio)
        left = (src_w - new_w) // 2
        box = (left, 0, left + new_w, src_h)
    else:
        new_h = int(src_w / target_ratio)
        top = (src_h - new_h) // 2
        box = (0, top, src_w, top + new_h)
    cropped = im.crop(box)
    resized = cropped.resize((target_w, target_h), Image.LANCZOS)
    resized = resized.filter(ImageFilter.UnsharpMask(radius=1.3, percent=70, threshold=2))
    resized.save(out_path, format="JPEG", quality=95, optimize=True, progressive=True)
    return resized.size


def main():
    if len(sys.argv) < 4:
        print(__doc__)
        sys.exit(1)

    src_path = sys.argv[1]
    out_dir = Path(sys.argv[2])
    out_dir.mkdir(parents=True, exist_ok=True)
    sizes = []
    for spec in sys.argv[3:]:
        w, h = spec.lower().split("x")
        sizes.append((int(w), int(h)))

    src = Image.open(src_path).convert("RGB")
    print(f"source size: {src.size}")

    box = auto_crop_border(src)
    stripped_amount = (box[0], box[1], src.size[0] - box[2], src.size[1] - box[3])
    if any(v > 3 for v in stripped_amount):
        print(f"stripped border: left={stripped_amount[0]} top={stripped_amount[1]} "
              f"right={stripped_amount[2]} bottom={stripped_amount[3]}")
    clean = src.crop(box)
    print(f"clean (border-stripped) size: {clean.size}")

    for w, h in sizes:
        field = FIELD_NAME_BY_SIZE.get((w, h), f"{w}x{h}")
        out_path = out_dir / f"{field}_{w}x{h}.jpg"
        upscale_w = w / clean.size[0]
        upscale_h = h / clean.size[1]
        if max(upscale_w, upscale_h) > 1.5:
            print(f"NOTE: {out_path.name} requires ~{max(upscale_w, upscale_h):.2f}x upscale "
                  "from source — will be noticeably softer than a native-resolution asset.")
        size = crop_to_ratio_and_resize(clean, w, h, out_path)
        print(f"wrote {out_path} ({size[0]}x{size[1]})")


if __name__ == "__main__":
    main()
