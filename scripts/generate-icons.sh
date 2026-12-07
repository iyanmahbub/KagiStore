#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BRAND_FILE="$ROOT/config/Brand.xcconfig"
ENVIRONMENT=""

usage() {
  echo "Usage: $0 [--env dev|beta]" >&2
}

if [[ "${1:-}" == "--env" ]]; then
  [[ $# -eq 2 && ( "$2" == "dev" || "$2" == "beta" ) ]] || { usage; exit 2; }
  ENVIRONMENT="$2"
elif [[ $# -gt 0 ]]; then
  usage
  exit 2
fi

# Reads a single key from the xcconfig brand layer and trims surrounding noise.
brand_value() {
  local key="$1"
  [[ -f "$BRAND_FILE" ]] || return 0
  sed -nE "s/^[[:space:]]*${key}[[:space:]]*=[[:space:]]*//p" "$BRAND_FILE" \
    | head -n 1 \
    | sed -E 's#//.*$##; s/^[[:space:]]+//; s/[[:space:]]+$//; s/^"(.*)"$/\1/'
}

# Repository identity comes from GitHub at runtime, then git, then the checkout name.
repository_name() {
  if [[ -n "${GITHUB_REPOSITORY:-}" ]]; then
    printf '%s\n' "${GITHUB_REPOSITORY##*/}"
    return
  fi
  local remote
  remote="$(git -C "$ROOT" config --get remote.origin.url 2>/dev/null || true)"
  if [[ -n "$remote" ]]; then
    remote="${remote%.git}"
    printf '%s\n' "${remote##*/}"
  else
    basename "$ROOT"
  fi
}

DISPLAY_NAME="$(brand_value APP_DISPLAY_NAME)"
BRAND_SOURCE="config/Brand.xcconfig"

if [[ -z "$DISPLAY_NAME" || "$DISPLAY_NAME" == *'$('* ]]; then
  DISPLAY_NAME="$(repository_name)"
  BRAND_SOURCE="repository name"
fi

[[ -n "$DISPLAY_NAME" ]] || { echo "Unable to resolve a brand display name." >&2; exit 1; }

ICON_DIR="$ROOT/KagiStore/Resources/Assets.xcassets/AppIcon.appiconset"
MASTER_ICON="$ROOT/KagiStore/Resources/MasterIcon.png"
FAVICON="$ROOT/docs/website/assets/favicon.png"
BANNER="$ROOT/docs/website/assets/release-banner.png"
mkdir -p "$ICON_DIR" "$(dirname "$FAVICON")"

# Deterministic, dependency-free rendering so CI hosts and laptops agree byte for byte.
python3 - "$DISPLAY_NAME" "$MASTER_ICON" "$ICON_DIR" "$FAVICON" "$BANNER" "$ENVIRONMENT" <<'PY'
import colorsys
import hashlib
import json
import math
import struct
import sys
import zlib
from pathlib import Path

display_name, master_path, icon_dir, favicon_path, banner_path, environment = sys.argv[1:]
icon_dir = Path(icon_dir)
master_path, favicon_path, banner_path = Path(master_path), Path(favicon_path), Path(banner_path)
environment = environment.strip().lower()

# Geometric stroke font on a 6 x 8 grid; every glyph is a set of polylines.
GLYPHS = {
    "A": (((0, 8), (3, 0), (6, 8)), ((1.15, 5.2), (4.85, 5.2))),
    "B": (((0, 8), (0, 0), (3.8, 0), (5.4, 1.4), (5.4, 2.6), (3.8, 4), (0, 4)),
          ((0, 4), (4.2, 4), (5.8, 5.2), (5.8, 6.6), (4.4, 8), (0, 8))),
    "C": (((6, 1.2), (4.4, 0), (1.6, 0), (0, 1.6), (0, 6.4), (1.6, 8), (4.4, 8), (6, 6.8)),),
    "D": (((0, 0), (0, 8), (3.4, 8), (5.8, 6.2), (5.8, 1.8), (3.4, 0), (0, 0)),),
    "E": (((6, 0), (0, 0), (0, 8), (6, 8)), ((0, 4), (4.6, 4))),
    "F": (((0, 8), (0, 0), (6, 0)), ((0, 4), (4.6, 4))),
    "G": (((6, 1.2), (4.4, 0), (1.6, 0), (0, 1.6), (0, 6.4), (1.6, 8), (4.4, 8), (6, 6.8), (6, 4.4), (3.2, 4.4)),),
    "H": (((0, 0), (0, 8)), ((6, 0), (6, 8)), ((0, 4), (6, 4))),
    "I": (((1.2, 0), (4.8, 0)), ((3, 0), (3, 8)), ((1.2, 8), (4.8, 8))),
    "J": (((5.4, 0), (5.4, 6.4), (4, 8), (1.4, 8), (0, 6.6)),),
    "K": (((0, 0), (0, 8)), ((6, 0), (0, 4.6)), ((2.2, 3.4), (6, 8))),
    "L": (((0, 0), (0, 8), (6, 8)),),
    "M": (((0, 8), (0, 0), (3, 4.6), (6, 0), (6, 8)),),
    "N": (((0, 8), (0, 0), (6, 8), (6, 0)),),
    "O": (((1.6, 0), (4.4, 0), (6, 1.6), (6, 6.4), (4.4, 8), (1.6, 8), (0, 6.4), (0, 1.6), (1.6, 0)),),
    "P": (((0, 8), (0, 0), (4, 0), (6, 1.4), (6, 3.2), (4, 4.6), (0, 4.6)),),
    "Q": (((1.6, 0), (4.4, 0), (6, 1.6), (6, 6.4), (4.4, 8), (1.6, 8), (0, 6.4), (0, 1.6), (1.6, 0)),
          ((3.4, 5.6), (6.4, 8.4))),
    "R": (((0, 8), (0, 0), (4, 0), (6, 1.4), (6, 3.2), (4, 4.6), (0, 4.6)), ((2.8, 4.6), (6, 8))),
    "S": (((6, 1.2), (4.4, 0), (1.6, 0), (0, 1.4), (0, 2.8), (1.4, 3.9), (4.6, 4.1), (6, 5.2), (6, 6.6), (4.4, 8), (1.6, 8), (0, 6.8)),),
    "T": (((0, 0), (6, 0)), ((3, 0), (3, 8))),
    "U": (((0, 0), (0, 6.4), (1.6, 8), (4.4, 8), (6, 6.4), (6, 0)),),
    "V": (((0, 0), (3, 8), (6, 0)),),
    "W": (((0, 0), (1.4, 8), (3, 4), (4.6, 8), (6, 0)),),
    "X": (((0, 0), (6, 8)), ((6, 0), (0, 8))),
    "Y": (((0, 0), (3, 4.2), (6, 0)), ((3, 4.2), (3, 8))),
    "Z": (((0, 0), (6, 0), (0, 8), (6, 8)),),
    "0": (((1.6, 0), (4.4, 0), (6, 1.6), (6, 6.4), (4.4, 8), (1.6, 8), (0, 6.4), (0, 1.6), (1.6, 0)),),
    "1": (((1.6, 1.4), (3.2, 0), (3.2, 8)), ((1.8, 8), (4.8, 8))),
    "2": (((0, 1.4), (1.6, 0), (4.4, 0), (6, 1.6), (6, 2.6), (0, 8), (6, 8)),),
    "3": (((0, 1.2), (1.6, 0), (4.4, 0), (6, 1.4), (6, 2.6), (4.4, 3.9), (2.2, 3.9)),
          ((4.4, 3.9), (6, 5.2), (6, 6.6), (4.4, 8), (1.6, 8), (0, 6.8))),
    "4": (((5, 8), (5, 0), (0, 5.6), (6, 5.6)),),
    "5": (((6, 0), (0.6, 0), (0.2, 3.4), (4.4, 3.4), (6, 4.8), (6, 6.4), (4.4, 8), (1.6, 8), (0, 6.8)),),
    "6": (((5.4, 0.8), (4, 0), (1.6, 0), (0, 1.6), (0, 6.4), (1.6, 8), (4.4, 8), (6, 6.6), (6, 5.2), (4.4, 3.8), (1.8, 3.8), (0, 4.8)),),
    "7": (((0, 0), (6, 0), (2.6, 8)),),
    "8": (((1.6, 0), (4.4, 0), (5.8, 1.4), (5.8, 2.6), (4.4, 3.9), (1.6, 3.9), (0, 2.6), (0, 1.4), (1.6, 0)),
          ((1.6, 3.9), (0, 5.2), (0, 6.6), (1.6, 8), (4.4, 8), (6, 6.6), (6, 5.2), (4.4, 3.9))),
    "9": (((0.6, 7.2), (2, 8), (4.4, 8), (6, 6.4), (6, 1.6), (4.4, 0), (1.6, 0), (0, 1.4), (0, 2.8), (1.6, 4.2), (4.2, 4.2), (6, 3.2)),),
    "-": (((1, 4), (5, 4)),),
    ".": (((3, 7.1), (3, 7.5)),),
    " ": (),
}
MISSING_GLYPH = (((0.4, 0.4), (5.6, 0.4), (5.6, 7.6), (0.4, 7.6), (0.4, 0.4)),)
GRID_W, GRID_H = 6.0, 8.0


def brand_palette(name):
    """Derive a stable two-tone palette from the display name."""
    digest = hashlib.sha256(name.encode("utf-8")).digest()
    hue = 0.52 + (digest[0] / 255.0) * 0.26               # teal -> indigo band
    top = colorsys.hls_to_rgb(hue, 0.20, 0.66)
    bottom = colorsys.hls_to_rgb((hue + 0.06) % 1.0, 0.42, 0.72)
    ink = colorsys.hls_to_rgb((hue + 0.02) % 1.0, 0.965, 0.30)
    return tuple(int(c * 255) for c in top), tuple(int(c * 255) for c in bottom), \
        tuple(int(c * 255) for c in ink)


def to_rgb(color):
    return tuple(max(0, min(255, int(round(c)))) for c in color)


class Canvas:
    """RGB canvas with a diagonal gradient backfill and alpha compositing."""

    def __init__(self, width, height, top, bottom):
        self.width, self.height = width, height
        ramp = bytearray(3 * (width + height))
        span = max(1, width + height - 2)
        for i in range(width + height):
            t = i / span
            color = tuple(top[c] + (bottom[c] - top[c]) * t for c in range(3))
            ramp[3 * i:3 * i + 3] = bytes(to_rgb(color))
        self.rows = [bytearray(ramp[3 * y:3 * (y + width)]) for y in range(height)]

    def blend(self, x, y, color, alpha):
        if alpha <= 0:
            return
        row = self.rows[y]
        i = 3 * x
        inv = 1.0 - alpha
        row[i] = int(row[i] * inv + color[0] * alpha)
        row[i + 1] = int(row[i + 1] * inv + color[1] * alpha)
        row[i + 2] = int(row[i + 2] * inv + color[2] * alpha)

    def capsule(self, p0, p1, radius, color, alpha=1.0):
        x0, y0 = p0
        x1, y1 = p1
        lo_x = max(0, int(math.floor(min(x0, x1) - radius - 1)))
        hi_x = min(self.width, int(math.ceil(max(x0, x1) + radius + 1)) + 1)
        lo_y = max(0, int(math.floor(min(y0, y1) - radius - 1)))
        hi_y = min(self.height, int(math.ceil(max(y0, y1) + radius + 1)) + 1)
        if lo_x >= hi_x or lo_y >= hi_y:
            return
        dx, dy = x1 - x0, y1 - y0
        length_sq = dx * dx + dy * dy
        edge = radius + 0.5
        for y in range(lo_y, hi_y):
            cy = y + 0.5
            for x in range(lo_x, hi_x):
                cx = x + 0.5
                if length_sq > 0.0:
                    t = ((cx - x0) * dx + (cy - y0) * dy) / length_sq
                    t = 0.0 if t < 0.0 else 1.0 if t > 1.0 else t
                else:
                    t = 0.0
                px, py = x0 + t * dx - cx, y0 + t * dy - cy
                coverage = edge - math.hypot(px, py)
                if coverage > 0.0:
                    self.blend(x, y, color, min(1.0, coverage) * alpha)

    def polyline(self, points, radius, color, alpha=1.0):
        if len(points) == 1:
            self.capsule(points[0], points[0], radius, color, alpha)
            return
        for p0, p1 in zip(points, points[1:]):
            self.capsule(p0, p1, radius, color, alpha)

    def rounded_rect(self, origin, size, radius, stroke, color, fill=None, fill_alpha=None, steps=24):
        x0, y0 = origin
        x1, y1 = x0 + size, y0 + size
        if fill is not None:
            for y in range(max(0, int(y0)), min(self.height, int(math.ceil(y1)))):
                for x in range(max(0, int(x0)), min(self.width, int(math.ceil(x1)))):
                    cx, cy = x + 0.5, y + 0.5
                    qx = min(max(cx, x0 + radius), x1 - radius)
                    qy = min(max(cy, y0 + radius), y1 - radius)
                    if math.hypot(cx - qx, cy - qy) <= radius:
                        self.blend(x, y, fill, fill_alpha if fill_alpha is not None else 1.0)
        corners = ((x1 - radius, y0 + radius, -90, 0), (x1 - radius, y1 - radius, 0, 90),
                   (x0 + radius, y1 - radius, 90, 180), (x0 + radius, y0 + radius, 180, 270))
        points = []
        for cx, cy, a0, a1 in corners:
            for step in range(steps + 1):
                angle = math.radians(a0 + (a1 - a0) * step / steps)
                points.append((cx + radius * math.cos(angle), cy + radius * math.sin(angle)))
        points.append(points[0])
        self.polyline(points, stroke / 2.0, color)

    def write_png(self, path):
        raw = b"".join(b"\x00" + bytes(row) for row in self.rows)

        def chunk(tag, data):
            return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)

        header = struct.pack(">IIBBBBB", self.width, self.height, 8, 2, 0, 0, 0)
        Path(path).write_bytes(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header)
                               + chunk(b"IDAT", zlib.compress(raw, 9)) + chunk(b"IEND", b""))

    def planes(self):
        planes = [bytearray(self.width * self.height) for _ in range(3)]
        for y, row in enumerate(self.rows):
            offset = y * self.width
            for channel in range(3):
                planes[channel][offset:offset + self.width] = row[channel::3]
        return planes

    def resize(self, size):
        planes = self.planes()
        result = [bytearray(size * size) for _ in range(3)]
        fx, fy = self.width / size, self.height / size
        for ty in range(size):
            y0 = int(ty * fy)
            y1 = max(y0 + 1, min(self.height, int(math.ceil((ty + 1) * fy))))
            for tx in range(size):
                x0 = int(tx * fx)
                x1 = max(x0 + 1, min(self.width, int(math.ceil((tx + 1) * fx))))
                area = (y1 - y0) * (x1 - x0)
                index = ty * size + tx
                for channel in range(3):
                    plane = planes[channel]
                    total = sum(sum(plane[row * self.width + x0:row * self.width + x1])
                                for row in range(y0, y1))
                    result[channel][index] = total // area
        rows = []
        for y in range(size):
            row = bytearray(3 * size)
            for channel in range(3):
                row[channel::3] = result[channel][y * size:(y + 1) * size]
            rows.append(row)
        return rows


def text_width(text, cap_height, tracking):
    scale = cap_height / GRID_H
    units = sum(GRID_W + tracking for _ in text) - tracking
    return max(0.0, units * scale)


def draw_text(canvas, text, left, top, cap_height, weight, color, tracking=0.0, alpha=1.0):
    scale = cap_height / GRID_H
    radius = cap_height * weight
    cursor = left
    for char in text:
        glyph = GLYPHS.get(char, MISSING_GLYPH)
        for polyline in glyph:
            points = [(cursor + gx * scale, top + gy * scale) for gx, gy in polyline]
            canvas.polyline(points, radius, color, alpha)
        cursor += (GRID_W + tracking) * scale


def monogram(name):
    for char in name.strip():
        if char.isalnum():
            return char.upper()
    return "#"


def render_icon(name, size, top, bottom, ink):
    canvas = Canvas(size, size, top, bottom)
    letter = monogram(name)
    cap = size * 0.46
    scale = cap / GRID_H
    glyph_width = (GRID_W + 0.6) * scale
    ink_color = to_rgb(tuple(min(255, c * 0.12 + 245) for c in ink))
    canvas.rounded_rect((size * 0.062, size * 0.062,), size * 0.876, size * 0.145,
                        size * 0.009, to_rgb((255, 255, 255)), None, None)
    draw_text(canvas, letter, (size - glyph_width) / 2.0 + scale * 0.3,
              (size - cap) / 2.0, cap, 0.072, ink_color)
    if environment:
        badge = size * 0.17
        origin = size * 0.705
        tint = to_rgb((35, 180, 115) if environment == "dev" else (234, 156, 35))
        canvas.rounded_rect((origin, size * 0.128), badge, badge * 0.3, size * 0.006,
                            to_rgb((255, 255, 255)), tint, 1.0)
        tag = "D" if environment == "dev" else "B"
        cap = badge * 0.52
        draw_text(canvas, tag, origin + (badge - text_width(tag, cap, 0.0)) / 2.0,
                  size * 0.128 + (badge - cap) / 2.0, cap, 0.09, to_rgb((255, 255, 255)))
    return canvas


def render_banner(name, width, height, top, bottom, ink):
    canvas = Canvas(width, height, top, bottom)
    ink_color = to_rgb(tuple(min(255, c * 0.12 + 245) for c in ink))
    badge = height * 0.42
    margin = height * 0.14
    canvas.rounded_rect((margin, (height - badge) / 2.0), badge, badge * 0.26, badge * 0.012,
                        to_rgb((255, 255, 255)), to_rgb((255, 255, 255)), 0.12)
    letter = monogram(name)
    cap = badge * 0.56
    draw_text(canvas, letter, margin + badge * 0.5 - text_width(letter, cap, 0.0) / 2.0,
              (height - cap) / 2.0, cap, 0.078, ink_color)

    wordmark = "".join(c if (c.isalnum() or c in "- .") else " " for c in name).upper().strip()
    left = margin + badge + height * 0.09
    available = width - left - margin
    cap = height * 0.155
    tracking = 0.55
    if text_width(wordmark, cap, tracking) > available:
        cap = cap * available / text_width(wordmark, cap, tracking)
    draw_text(canvas, wordmark, left, (height - cap) / 2.0, cap, 0.082, ink_color, tracking)
    return canvas


top, bottom, ink = brand_palette(display_name)
master = render_icon(display_name, 1024, top, bottom, ink)
master.write_png(master_path)

sizes = (20, 29, 40, 58, 60, 76, 80, 87, 120, 152, 167, 180, 1024)
# Drop icons left behind by an earlier size list so the asset catalog stays exact.
for stale in icon_dir.glob("icon-*.png"):
    if stale.stem.split("-", 1)[1].isdigit() and int(stale.stem.split("-", 1)[1]) not in sizes:
        stale.unlink()
for size in sizes:
    if size == 1024:
        Path(icon_dir, "icon-1024.png").write_bytes(master_path.read_bytes())
        continue
    scaled = Canvas(size, size, top, bottom)
    scaled.rows = master.resize(size)
    scaled.write_png(Path(icon_dir, f"icon-{size}.png"))

favicon = Canvas(64, 64, top, bottom)
favicon.rows = master.resize(64)
favicon.write_png(favicon_path)

banner = render_banner(display_name, 1600, 800, top, bottom, ink)
banner.write_png(banner_path)

entries = [
    ("iphone", "20x20", "2x", 40), ("iphone", "20x20", "3x", 60),
    ("iphone", "29x29", "2x", 58), ("iphone", "29x29", "3x", 87),
    ("iphone", "40x40", "2x", 80), ("iphone", "40x40", "3x", 120),
    ("iphone", "60x60", "2x", 120), ("iphone", "60x60", "3x", 180),
    ("ipad", "20x20", "1x", 20), ("ipad", "20x20", "2x", 40),
    ("ipad", "29x29", "1x", 29), ("ipad", "29x29", "2x", 58),
    ("ipad", "40x40", "1x", 40), ("ipad", "40x40", "2x", 80),
    ("ipad", "76x76", "1x", 76), ("ipad", "76x76", "2x", 152),
    ("ipad", "83.5x83.5", "2x", 167),
    ("ios-marketing", "1024x1024", "1x", 1024),
]
contents = {
    "images": [{"filename": f"icon-{pixels}.png", "idiom": idiom, "scale": scale, "size": size}
               for idiom, size, scale, pixels in entries],
    "info": {"author": "xcode", "version": 1},
}
Path(icon_dir, "Contents.json").write_text(json.dumps(contents, indent=2) + "\n")
print(f"Rendered brand assets for {display_name!r}: icon, {len(sizes)} app icons, favicon, banner")
PY

echo "Brand assets generated from ${BRAND_SOURCE}."
