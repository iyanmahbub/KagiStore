#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SOURCE="$ROOT/KagiStore/Resources/MasterIcon.png"
OUTPUT="$ROOT/KagiStore/Resources/Assets.xcassets/AppIcon.appiconset"
ENVIRONMENT=""
if [[ "${1:-}" == "--env" ]]; then
  [[ $# -eq 2 && ( "$2" == "dev" || "$2" == "beta" ) ]] || { echo "Usage: $0 [--env dev|beta]" >&2; exit 2; }
  ENVIRONMENT="$2"
elif [[ $# -gt 0 ]]; then echo "Usage: $0 [--env dev|beta]" >&2; exit 2; fi
mkdir -p "$OUTPUT" "$ROOT/docs/website/assets"
if [[ -f "$SOURCE" && -x "$(command -v sips || true)" && -z "$ENVIRONMENT" ]]; then
  sizes=(20 29 40 60 76 83 87 120 152 167 180 1024)
  images='['
  for size in "${sizes[@]}"; do
    filename="icon-${size}.png"
    sips -z "$size" "$size" "$SOURCE" --out "$OUTPUT/$filename" >/dev/null
    images+="{\"filename\":\"$filename\",\"idiom\":\"universal\",\"platform\":\"ios\",\"size\":\"${size}x${size}\"},"
  done
  images="${images%,}]"
  printf '{"images":%s,"info":{"author":"xcode","version":1}}\\n' "$images" > "$OUTPUT/Contents.json"
  sips -z 64 64 "$SOURCE" --out "$ROOT/docs/website/assets/favicon.png" >/dev/null
  exit 0
fi
python3 - "$SOURCE" "$OUTPUT" "$ROOT/docs/website/assets/favicon.png" "$ENVIRONMENT" <<'PY'
import json, math, struct, sys, zlib
from pathlib import Path
source, output, favicon, environment = map(str, sys.argv[1:])

def png(path, width, height, badge=False):
    rows=[]
    for y in range(height):
        row=bytearray([0])
        for x in range(width):
            # Brand gradient base with a simple center glyph and optional corner ribbon.
            t=y/max(1,height-1)
            r,g,b=int(25+25*t),int(42+20*t),int(90+70*t)
            dx,dy=abs(x-width*.5),abs(y-height*.5)
            if dx < width*.08 and dy < height*.27 or dy < height*.08 and dx < width*.23:
                r,g,b=238,242,255
            if badge and x > width*.67 and y < height*.24:
                r,g,b=(35,180,115) if environment=='dev' else (234,156,35)
            row.extend((r,g,b,255))
        rows.append(bytes(row))
    raw=b''.join(rows)
    def chunk(tag,data): return struct.pack('>I',len(data))+tag+data+struct.pack('>I',zlib.crc32(tag+data)&0xffffffff)
    Path(path).write_bytes(b'\x89PNG\r\n\x1a\n'+chunk(b'IHDR',struct.pack('>IIBBBBB',width,height,8,6,0,0,0))+chunk(b'IDAT',zlib.compress(raw))+chunk(b'IEND',b''))
# The generated fallback is deterministic and does not require third-party packages.
if not Path(source).exists():
    png(source,1024,1024,False)
sizes=[20,29,40,58,60,76,80,87,120,152,167,180,1024]
for size in sizes:
    png(Path(output)/f'icon-{size}.png',size,size,bool(environment))
images=[]
def entry(idiom, size, scale, pixels):
    images.append({'filename':f'icon-{pixels}.png','idiom':idiom,'scale':scale,'size':size})
for idiom, size in [('iphone','20x20'),('iphone','29x29'),('iphone','40x40'),('iphone','60x60')]:
    for scale in ('2x','3x'):
        pixels=int(float(size.split('x')[0])*int(scale[0]))
        entry(idiom,size,scale,pixels)
for size in ('20x20','29x29','40x40'):
    for scale in ('1x','2x'):
        pixels=int(float(size.split('x')[0])*int(scale[0]))
        entry('ipad',size,scale,pixels)
for scale,pixels in (('1x',76),('2x',152)):
    entry('ipad','76x76',scale,pixels)
entry('ipad','83.5x83.5','2x',167)
entry('ios-marketing','1024x1024','1x',1024)
Path(output,'Contents.json').write_text(json.dumps({'images':images,'info':{'author':'xcode','version':1}},indent=2)+'\n')
png(favicon,64,64,False)
PY
