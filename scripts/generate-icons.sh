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
elif [[ "${CI:-false}" == "true" && ( "${KAGISTORE_CHANNEL:-}" == "dev" || "${KAGISTORE_CHANNEL:-}" == "beta" ) ]]; then
  ENVIRONMENT="$KAGISTORE_CHANNEL"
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

# Resolve the app target directory by name so the rebrander does not have to
# rewrite this script (it is running while that rewrite would happen).
APP_DIR=""
for candidate in "$ROOT"/*/Resources/Assets.xcassets; do
  [[ -d "$candidate" ]] && APP_DIR="$(dirname "$(dirname "$candidate")")" && break
done
if [[ -z "$APP_DIR" ]]; then
  APP_DIR="$ROOT/KagiStore"
  mkdir -p "$APP_DIR/Resources/Assets.xcassets"
fi
ICON_DIR="$APP_DIR/Resources/Assets.xcassets/AppIcon.appiconset"
# Overridable so `make icons ASSET_SOURCE=...` can point at a replacement master icon.
ASSET_SOURCE="${ASSET_SOURCE:-$ROOT/docs/assets/app-icon.png}"
[[ "$ASSET_SOURCE" = /* ]] || ASSET_SOURCE="$ROOT/$ASSET_SOURCE"
FAVICON="$ROOT/docs/website/assets/favicon.png"
BANNER="$ROOT/docs/assets/banner.png"
mkdir -p "$ICON_DIR" "$(dirname "$FAVICON")" "$(dirname "$ASSET_SOURCE")"

# Deterministic, dependency-free rendering so CI hosts and laptops agree byte for byte.
PRESERVE_MASTER="preserve"
python3 - "$DISPLAY_NAME" "$ASSET_SOURCE" "$ICON_DIR" "$FAVICON" "$BANNER" "$ENVIRONMENT" "$PRESERVE_MASTER" <<'PY'
import colorsys
import hashlib
import json
import math
import struct
import sys
import zlib
from pathlib import Path

display_name, master_path, icon_dir, favicon_path, banner_path, environment = sys.argv[1:7]
preserve_master = len(sys.argv) > 7 and sys.argv[7] == "preserve"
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

# Appearance palettes. The default surface is a deep sapphire-indigo gradient,
# dark is obsidian charcoal (#0B0D12), tinted is high-contrast grayscale, and
# clear is a translucent Liquid Glass layer with specular highlights.
DEFAULT_STOPS = [(0.0, (44, 58, 196)), (0.55, (22, 30, 120)), (1.0, (9, 12, 52))]
DARK_SURFACE = (11, 13, 18)          # #0B0D12
DARK_GLYPH = (216, 242, 249)         # luminous silver-cyan
DARK_GLOW = (128, 226, 255)
TINTED_STOPS = [(0.0, (36, 36, 38)), (0.55, (19, 19, 21)), (1.0, (8, 8, 10))]
WHITE = (255, 255, 255)

# Key/vault monogram emblem geometry, as fractions of the icon size.
PLATE_SIDE, PLATE_RADIUS, PLATE_STROKE = 0.66, 0.15, 0.032
LETTER_CAP, LETTER_TOP, LETTER_TRACKING, LETTER_WEIGHT = 0.26, 0.299, 0.5, 0.075
KEYHOLE_CY, KEYHOLE_R = 0.649, 0.028
SLOT_TOP, SLOT_BOTTOM, SLOT_TOP_HALF, SLOT_BOTTOM_HALF = 0.631, 0.719, 0.019, 0.033


def brand_palette(name):
    """Derive a stable two-tone palette from the display name (release banner)."""
    digest = hashlib.sha256(name.encode("utf-8")).digest()
    hue = 0.52 + (digest[0] / 255.0) * 0.26               # teal -> indigo band
    top = colorsys.hls_to_rgb(hue, 0.20, 0.66)
    bottom = colorsys.hls_to_rgb((hue + 0.06) % 1.0, 0.42, 0.72)
    ink = colorsys.hls_to_rgb((hue + 0.02) % 1.0, 0.965, 0.30)
    return tuple(int(c * 255) for c in top), tuple(int(c * 255) for c in bottom), \
        tuple(int(c * 255) for c in ink)


def to_rgb(color):
    return tuple(max(0, min(255, int(round(c)))) for c in color)


def ramp_color(stops, t):
    if t <= stops[0][0]:
        return stops[0][1]
    for (p0, c0), (p1, c1) in zip(stops, stops[1:]):
        if t <= p1:
            u = 0.0 if p1 <= p0 else (t - p0) / (p1 - p0)
            return tuple(c0[c] + (c1[c] - c0[c]) * u for c in range(3))
    return stops[-1][1]


class Canvas:
    """RGBA canvas with source-over compositing and diagonal gradient backfill."""

    def __init__(self, width, height):
        self.width, self.height = width, height
        self.rows = [bytearray(4 * width) for _ in range(height)]

    @classmethod
    def gradient(cls, width, height, stops, alpha=255):
        canvas = cls(width, height)
        span = max(1, width + height - 2)
        ramp = bytearray(4 * (width + height))
        for i in range(width + height):
            r, g, b = ramp_color(stops, i / span)
            ramp[4 * i:4 * i + 4] = bytes((to_rgb((r, g, b)) + (alpha,)))
        for y in range(height):
            canvas.rows[y][:] = ramp[4 * y:4 * (y + width)]
        return canvas

    @classmethod
    def solid(cls, width, height, color, alpha=255):
        canvas = cls(width, height)
        pixel = bytes(to_rgb(color) + (alpha,))
        for y in range(height):
            canvas.rows[y][:] = pixel * width
        return canvas

    def blend(self, x, y, color, alpha):
        if alpha <= 0 or x < 0 or y < 0 or x >= self.width or y >= self.height:
            return
        row = self.rows[y]
        i = 4 * x
        sa = 1.0 if alpha > 1.0 else alpha
        da = row[i + 3] / 255.0
        oa = sa + da * (1.0 - sa)
        if oa <= 0.0:
            row[i + 3] = 0
            return
        if da >= 1.0 and sa >= 1.0:
            r, g, b = to_rgb(color)
            row[i], row[i + 1], row[i + 2] = r, g, b
            return
        inv = 1.0 - sa
        r, g, b = to_rgb(color)
        row[i] = int(round(255 * ((r / 255.0) * sa + (row[i] / 255.0) * da * inv) / oa))
        row[i + 1] = int(round(255 * ((g / 255.0) * sa + (row[i + 1] / 255.0) * da * inv) / oa))
        row[i + 2] = int(round(255 * ((b / 255.0) * sa + (row[i + 2] / 255.0) * da * inv) / oa))
        row[i + 3] = int(round(255 * oa))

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

    def filled_polygon(self, points, color, alpha=1.0):
        ys = [p[1] for p in points]
        lo_y = max(0, int(math.floor(min(ys))))
        hi_y = min(self.height, int(math.ceil(max(ys))) + 1)
        count = len(points)
        for y in range(lo_y, hi_y):
            cy = y + 0.5
            crossings = []
            for index in range(count):
                ax, ay = points[index]
                bx, by = points[(index + 1) % count]
                if (ay <= cy < by) or (by <= cy < ay):
                    t = (cy - ay) / (by - ay)
                    crossings.append(ax + t * (bx - ax))
            crossings.sort()
            for start, end in zip(crossings[0::2], crossings[1::2]):
                for x in range(max(0, int(math.floor(start + 0.5))),
                               min(self.width, int(math.floor(end + 0.5)))):
                    self.blend(x, y, color, alpha)

    def rounded_rect(self, origin, size, radius, stroke, color, fill=None,
                     fill_alpha=None, stroke_alpha=1.0, steps=24):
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
        self.polyline(points, stroke / 2.0, color, stroke_alpha)

    def resize(self, size):
        """Box-filter downscale with premultiplied alpha."""
        width, height = self.width, self.height
        result = [bytearray(4 * size) for _ in range(size)]
        fx, fy = width / size, height / size
        for ty in range(size):
            y0 = int(ty * fy)
            y1 = max(y0 + 1, min(height, int(math.ceil((ty + 1) * fy))))
            for tx in range(size):
                x0 = int(tx * fx)
                x1 = max(x0 + 1, min(width, int(math.ceil((tx + 1) * fx))))
                area = (y1 - y0) * (x1 - x0)
                sr = sg = sb = sa = 0
                for row_index in range(y0, y1):
                    row = self.rows[row_index]
                    for x in range(x0, x1):
                        i = 4 * x
                        weight = row[i + 3]
                        sr += row[i] * weight
                        sg += row[i + 1] * weight
                        sb += row[i + 2] * weight
                        sa += weight
                out = 4 * tx
                if sa > 0:
                    result[ty][out] = sr // sa
                    result[ty][out + 1] = sg // sa
                    result[ty][out + 2] = sb // sa
                result[ty][out + 3] = sa // area
        return result

    def write_png(self, path):
        write_png(path, self.width, self.height, self.rows)


def write_png(path, width, height, rows):
    raw = b"".join(b"\x00" + bytes(row) for row in rows)

    def chunk(tag, data):
        return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)

    header = struct.pack(">IIBBBBB", width, height, 8, 6, 0, 0, 0)
    Path(path).write_bytes(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header)
                           + chunk(b"IDAT", zlib.compress(raw, 9)) + chunk(b"IEND", b""))


def load_png_canvas(path):
    """Decode common 8-bit, non-interlaced PNG formats for lossless CI overlays."""
    data = Path(path).read_bytes()
    if not data.startswith(b"\x89PNG\r\n\x1a\n"):
        raise ValueError(f"Channel icon must be a PNG: {path}")
    width = height = bit_depth = color_type = interlace = None
    compressed, palette, transparency = bytearray(), None, None
    offset = 8
    while offset + 12 <= len(data):
        length = struct.unpack_from(">I", data, offset)[0]
        tag = data[offset + 4:offset + 8]
        chunk = data[offset + 8:offset + 8 + length]
        if tag == b"IHDR":
            width, height, bit_depth, color_type, _, _, interlace = struct.unpack(">IIBBBBB", chunk)
        elif tag == b"IDAT":
            compressed.extend(chunk)
        elif tag == b"PLTE":
            palette = chunk
        elif tag == b"tRNS":
            transparency = chunk
        elif tag == b"IEND":
            break
        offset += length + 12
    channel_counts = {0: 1, 2: 3, 3: 1, 4: 2, 6: 4}
    if not width or not height or bit_depth != 8 or interlace != 0 or color_type not in channel_counts:
        raise ValueError("Channel icon must be an 8-bit, non-interlaced PNG.")
    channels = channel_counts[color_type]
    stride = width * channels
    raw = zlib.decompress(compressed)
    previous = bytearray(stride)
    canvas = Canvas(width, height)

    def paeth(left, up, upper_left):
        estimate = left + up - upper_left
        distances = (abs(estimate - left), abs(estimate - up), abs(estimate - upper_left))
        return (left, up, upper_left)[distances.index(min(distances))]

    cursor = 0
    for y in range(height):
        filter_type = raw[cursor]
        encoded = raw[cursor + 1:cursor + 1 + stride]
        cursor += stride + 1
        decoded = bytearray(stride)
        for index, value in enumerate(encoded):
            left = decoded[index - channels] if index >= channels else 0
            up = previous[index]
            upper_left = previous[index - channels] if index >= channels else 0
            if filter_type == 1:
                value += left
            elif filter_type == 2:
                value += up
            elif filter_type == 3:
                value += (left + up) // 2
            elif filter_type == 4:
                value += paeth(left, up, upper_left)
            elif filter_type != 0:
                raise ValueError(f"Unsupported PNG row filter: {filter_type}")
            decoded[index] = value & 0xFF
        output = bytearray(width * 4)
        for x in range(width):
            source = x * channels
            target = x * 4
            if color_type == 6:
                output[target:target + 4] = decoded[source:source + 4]
            elif color_type == 2:
                output[target:target + 3] = decoded[source:source + 3]
                output[target + 3] = 255
            elif color_type == 3:
                palette_index = decoded[source]
                if palette is None or palette_index * 3 + 2 >= len(palette):
                    raise ValueError("PNG palette index is out of range.")
                output[target:target + 3] = palette[palette_index * 3:palette_index * 3 + 3]
                output[target + 3] = transparency[palette_index] if transparency and palette_index < len(transparency) else 255
            elif color_type == 0:
                gray = decoded[source]
                output[target:target + 3] = bytes((gray, gray, gray))
                output[target + 3] = 255 if not transparency or gray != transparency[-1] else 0
            elif color_type == 4:
                gray, alpha = decoded[source:source + 2]
                output[target:target + 3] = bytes((gray, gray, gray))
                output[target + 3] = alpha
        canvas.rows[y] = output
        previous = decoded
    return canvas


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


def diagonal_sheen(canvas, size, peak=0.08, span=0.5):
    """Soft top-left specular lift for Apple-grade gradient depth."""
    for y in range(size):
        row = canvas.rows[y]
        base = (y / size) * 0.38
        for x in range(size):
            t = (x / size) * 0.62 + base
            if t >= span:
                break
            if row[4 * x + 3] != 255:
                continue
            lift = peak * (1.0 - t / span) ** 2
            i = 4 * x
            row[i] += int((255 - row[i]) * lift)
            row[i + 1] += int((255 - row[i + 1]) * lift)
            row[i + 2] += int((255 - row[i + 2]) * lift)


def draw_emblem(canvas, size, color, alpha=1.0, stroke_alpha=None, dx=0.0, dy=0.0,
                weight_mult=1.0, fill=None, fill_alpha=None):
    """Geometric key/vault monogram: plate, monogram initial, keyhole."""
    if stroke_alpha is None:
        stroke_alpha = alpha
    side = PLATE_SIDE * size
    x0 = (size - side) / 2.0 + dx
    y0 = (size - side) / 2.0 + dy
    radius = PLATE_RADIUS * size
    stroke = PLATE_STROKE * size * weight_mult
    canvas.rounded_rect((x0, y0), side, radius, stroke, color, fill, fill_alpha, stroke_alpha)

    letter = monogram(display_name)
    cap = LETTER_CAP * size
    scale = cap / GRID_H
    glyph_width = (GRID_W + LETTER_TRACKING) * scale
    left = (size - glyph_width) / 2.0 + scale * (LETTER_TRACKING / 2.0) + dx
    draw_text(canvas, letter, left, LETTER_TOP * size + dy, cap,
              LETTER_WEIGHT * weight_mult, color, LETTER_TRACKING, alpha)

    cx = size / 2.0 + dx
    cy = KEYHOLE_CY * size + dy
    canvas.capsule((cx, cy), (cx, cy), KEYHOLE_R * size * weight_mult, color, alpha)
    top_half = SLOT_TOP_HALF * size * weight_mult
    bottom_half = SLOT_BOTTOM_HALF * size * weight_mult
    canvas.filled_polygon([
        (cx - top_half, SLOT_TOP * size + dy),
        (cx + top_half, SLOT_TOP * size + dy),
        (cx + bottom_half, SLOT_BOTTOM * size + dy),
        (cx - bottom_half, SLOT_BOTTOM * size + dy),
    ], color, alpha)


def frosted_noise(canvas, size, amount=0.035):
    """Deterministic alpha grain inside the glass plate."""
    side = PLATE_SIDE * size
    inset = PLATE_STROKE * size * 1.5
    x0 = (size - side) / 2.0 + inset
    y0 = x0
    side -= 2 * inset
    x1, y1 = x0 + side, y0 + side
    radius = max(1.0, PLATE_RADIUS * size - inset)
    for y in range(max(0, int(y0)), min(canvas.height, int(math.ceil(y1)))):
        row = canvas.rows[y]
        for x in range(max(0, int(x0)), min(canvas.width, int(math.ceil(x1)))):
            cx, cy = x + 0.5, y + 0.5
            qx = min(max(cx, x0 + radius), x1 - radius)
            qy = min(max(cy, y0 + radius), y1 - radius)
            if math.hypot(cx - qx, cy - qy) > radius:
                continue
            hashed = ((x * 73856093) ^ (y * 19349663)) & 0xFF
            jitter = hashed / 255.0 * 2.0 - 1.0
            i = 4 * x + 3
            value = row[i] + int(jitter * amount * 255)
            row[i] = 0 if value < 0 else (255 if value > 255 else value)


def draw_environment_badge(canvas, size):
    if environment not in {"dev", "beta"}:
        return
    ribbon_width, ribbon_height = size * 0.42, size * 0.14
    x0, y0 = size - ribbon_width - size * 0.015, size * 0.045
    x1, y1 = size - size * 0.015, y0 + ribbon_height
    outline = [(x0 + size * 0.035, y0), (x1, y0),
               (x1 - size * 0.035, y1), (x0, y1)]
    tint = to_rgb((25, 126, 91) if environment == "dev" else (164, 103, 27))
    canvas.filled_polygon(outline, tint, 0.94)
    canvas.polyline(outline + [outline[0]], size * 0.0025, WHITE, 0.75)
    tag = environment.upper()
    cap = size * 0.069
    left = (x0 + x1 - text_width(tag, cap, size * 0.003)) / 2.0
    top = y0 + (ribbon_height - cap) / 2.0
    draw_text(canvas, tag, left, top, cap, 0.095, WHITE, tracking=size * 0.003)


def render_default(size, with_badge=False):
    canvas = Canvas.gradient(size, size, DEFAULT_STOPS)
    diagonal_sheen(canvas, size)
    draw_emblem(canvas, size, WHITE)
    if with_badge:
        draw_environment_badge(canvas, size)
    return canvas


THEME_ICON_COLORS = {
    "SkyMint": (20, 184, 166),
    "BerrySunset": (217, 70, 239),
    "ObsidianFrost": (100, 116, 139),
    "Zeus": (244, 200, 74),
    "Midnight": (160, 146, 255),
}


def render_theme_icon(size, accent):
    """Render a matching alternate icon using the bundled KagiStore monogram."""
    top = tuple(min(255, int(channel * 1.12 + 12)) for channel in accent)
    middle = tuple(int(channel * 0.72) for channel in accent)
    bottom = tuple(int(channel * 0.30) for channel in accent)
    stops = [(0.0, top), (0.58, middle), (1.0, bottom)]
    canvas = Canvas.gradient(size, size, stops)
    diagonal_sheen(canvas, size, peak=0.07)
    draw_emblem(canvas, size, WHITE)
    return canvas


def render_dark(size):
    canvas = Canvas.solid(size, size, DARK_SURFACE)
    for weight_mult, glow_alpha in ((2.6, 0.05), (1.7, 0.10), (1.25, 0.16)):
        draw_emblem(canvas, size, DARK_GLOW, alpha=glow_alpha, weight_mult=weight_mult)
    draw_emblem(canvas, size, DARK_GLYPH)
    return canvas


def render_clear(size):
    canvas = Canvas(size, size)
    draw_emblem(canvas, size, (6, 8, 12), alpha=0.30,
                dx=size * 0.008, dy=size * 0.012)
    draw_emblem(canvas, size, WHITE, alpha=0.93, stroke_alpha=0.55,
                fill=(10, 12, 18), fill_alpha=0.14)
    frosted_noise(canvas, size)
    side = PLATE_SIDE * size
    x0 = (size - side) / 2.0
    y0 = x0
    radius = PLATE_RADIUS * size
    stroke = PLATE_STROKE * size
    specular = [(x0 + side * 0.32, y0)]
    for step in range(25):
        angle = math.radians(270 - 90 * step / 24)
        specular.append((x0 + radius + radius * math.cos(angle),
                         y0 + radius + radius * math.sin(angle)))
    specular.append((x0, y0 + side * 0.32))
    canvas.polyline(specular, stroke * 0.42, WHITE, 0.95)
    canvas.capsule((x0 + side * 0.13, y0 + side * 0.44),
                   (x0 + side * 0.47, y0 + side * 0.11),
                   size * 0.020, WHITE, 0.15)
    return canvas


def render_tinted(size):
    canvas = Canvas.gradient(size, size, TINTED_STOPS)
    draw_emblem(canvas, size, WHITE)
    return canvas


def render_favicon(size, supersample=4, exponent=4.4):
    big = size * supersample
    canvas = Canvas.gradient(big, big, DEFAULT_STOPS)
    diagonal_sheen(canvas, big)
    draw_emblem(canvas, big, WHITE)
    for y in range(big):
        row = canvas.rows[y]
        for x in range(big):
            inside = 0
            for sy in (0.25, 0.75):
                ny = abs(2 * (y + sy) / big - 1)
                for sx in (0.25, 0.75):
                    nx = abs(2 * (x + sx) / big - 1)
                    if nx ** exponent + ny ** exponent <= 1.0:
                        inside += 1
            if inside == 4:
                continue
            i = 4 * x
            row[i + 3] = row[i + 3] * inside // 4
            if inside == 0:
                row[i] = row[i + 1] = row[i + 2] = 0
    write_png(favicon_path, size, size, canvas.resize(size))


def render_banner(name, width, height, top, bottom, ink):
    canvas = Canvas.gradient(width, height, [(0.0, top), (1.0, bottom)])
    ink_color = to_rgb(tuple(min(255, c * 0.12 + 245) for c in ink))
    badge = height * 0.42
    margin = height * 0.14
    canvas.rounded_rect((margin, (height - badge) / 2.0), badge, badge * 0.26, badge * 0.012,
                        WHITE, WHITE, 0.12)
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
master = render_default(1024, with_badge=bool(environment))
master_path.parent.mkdir(parents=True, exist_ok=True)
# Preserve the existing logo's artwork and place a channel banner over it in CI.
if environment and master_path.exists():
    master = load_png_canvas(master_path)
    draw_environment_badge(master, master.width)
else:
    if preserve_master and master_path.exists():
        print(f"preserving supplied master artwork at {master_path.name}")
    else:
        master.write_png(master_path)

sizes = (20, 29, 40, 58, 60, 76, 80, 87, 120, 152, 167, 180, 1024)
# Drop icons left behind by an earlier size list so the asset catalog stays exact.
for stale in icon_dir.glob("icon-*.png"):
    tail = stale.stem.split("-", 1)[1]
    if tail.isdigit() and int(tail) not in sizes:
        stale.unlink()
for size in sizes:
    if size == 1024:
        Path(icon_dir, "icon-1024.png").write_bytes(master_path.read_bytes())
        continue
    write_png(Path(icon_dir, f"icon-{size}.png"), size, size, master.resize(size))

render_dark(1024).write_png(Path(icon_dir, "icon-dark-1024.png"))
render_clear(1024).write_png(Path(icon_dir, "icon-clear-1024.png"))
render_tinted(1024).write_png(Path(icon_dir, "icon-tinted-1024.png"))

resource_dir = icon_dir.parent.parent
asset_catalog = resource_dir / "Assets.xcassets"
for icon_name, accent in THEME_ICON_COLORS.items():
    icon_set = asset_catalog / f"{icon_name}.appiconset"
    icon_set.mkdir(parents=True, exist_ok=True)
    render_theme_icon(1024, accent).write_png(icon_set / "icon-1024.png")
    alternate_contents = {
        "images": [{
            "filename": "icon-1024.png",
            "idiom": "universal",
            "platform": "ios",
            "size": "1024x1024",
        }],
        "info": {"author": "xcode", "version": 1},
        "properties": {"pre-rendered": True},
    }
    (icon_set / "Contents.json").write_text(json.dumps(alternate_contents, indent=2) + "\n")

render_favicon(128)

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
]
contents = {
    "images": [{"filename": f"icon-{pixels}.png", "idiom": idiom, "scale": scale, "size": size}
               for idiom, size, scale, pixels in entries],
    "info": {"author": "xcode", "version": 1},
}
contents["images"].append({
    "filename": "icon-1024.png",
    "idiom": "ios-marketing",
    "scale": "1x",
    "size": "1024x1024",
})
# The clear artwork is the universal default app icon; Xcode applies the clear
# appearance as a system rendering mode rather than accepting a "clear" luminosity value.
contents["images"].append({
    "filename": "icon-clear-1024.png",
    "idiom": "universal",
    "platform": "ios",
    "size": "1024x1024",
})
for appearance, filename in (
    ("dark", "icon-dark-1024.png"),
    ("tinted", "icon-tinted-1024.png"),
):
    contents["images"].append({
        "appearances": [{"appearance": "luminosity", "value": appearance}],
        "filename": filename,
        "idiom": "universal",
        "platform": "ios",
        "size": "1024x1024",
    })
Path(icon_dir, "Contents.json").write_text(json.dumps(contents, indent=2) + "\n")
print(f"Rendered brand assets for {display_name!r}: default, dark, clear, and tinted "
      f"icons, {len(sizes)} app icon sizes, favicon, and banner")
PY

echo "Brand assets generated from ${BRAND_SOURCE}."
