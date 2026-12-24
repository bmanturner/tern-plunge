# Writes pkg/sprite.png: a 32x8 RGBA sheet of four 8x8 frames (red, green, blue, yellow),
# each with a 2x2 white dot in a different corner so cropping is visible.
import struct, zlib
W, H = 32, 8
cols = [(255,0,0),(0,200,0),(0,80,255),(255,220,0)]
dots = [(0,0),(6,0),(0,6),(6,6)]
rows = []
for y in range(H):
    r = b'\x00'
    for x in range(W):
        f = x // 8; lx, ly = x % 8, y % 8
        dx, dy = dots[f]
        c = (255,255,255) if dx <= lx < dx+2 and dy <= ly < dy+2 else cols[f]
        r += bytes(c) + b'\xff'
    rows.append(r)
def chunk(t, d): return struct.pack('>I', len(d)) + t + d + struct.pack('>I', zlib.crc32(t + d) & 0xffffffff)
png = b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', struct.pack('>IIBBBBB', W, H, 8, 6, 0, 0, 0)) + chunk(b'IDAT', zlib.compress(b''.join(rows))) + chunk(b'IEND', b'')
open('pkg/sprite.png', 'wb').write(png)
print(len(png))
