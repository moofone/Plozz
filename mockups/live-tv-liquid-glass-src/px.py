# Minimal PNG reader (8-bit RGB/RGBA, non-interlaced): px.py file x,y [x,y ...]  or  px.py file row Y x0 x1 step
import sys, zlib, struct
def load(p):
    b = open(p, 'rb').read(); i = 8; idat = b''; W = H = 0
    while i < len(b):
        n, t = struct.unpack('>I4s', b[i:i+8]); d = b[i+8:i+8+n]
        if t == b'IHDR': W, H, bd, ct = struct.unpack('>IIBB', d[:10])
        if t == b'IDAT': idat += d
        i += 12 + n
    ch = {2:3, 6:4}[ct]; raw = zlib.decompress(idat); st = W*ch; rows = []; prev = bytearray(st); o = 0
    for y in range(H):
        f = raw[o]; o += 1; cur = bytearray(raw[o:o+st]); o += st
        for x in range(st):
            a = cur[x-ch] if x >= ch else 0; up = prev[x]; c = prev[x-ch] if x >= ch else 0
            if f == 1: cur[x] = (cur[x] + a) & 255
            elif f == 2: cur[x] = (cur[x] + up) & 255
            elif f == 3: cur[x] = (cur[x] + (a + up)//2) & 255
            elif f == 4:
                pa, pb, pc = abs(up - c), abs(a - c), abs(a + up - 2*c)
                cur[x] = (cur[x] + (a if pa <= pb and pa <= pc else up if pb <= pc else c)) & 255
        rows.append(cur); prev = cur
    return W, H, ch, rows
W, H, ch, R = load(sys.argv[1])
px = lambda x, y: tuple(R[y][x*ch:x*ch+3])
if sys.argv[2] == 'row':
    y, x0, x1, s = map(int, sys.argv[3:7]); print(' '.join('%d:%02x%02x%02x' % ((x,) + px(x, y)) for x in range(x0, x1, s)))
elif sys.argv[2] == 'col':
    x, y0, y1, s = map(int, sys.argv[3:7]); print(' '.join('%d:%02x%02x%02x' % ((y,) + px(x, y)) for y in range(y0, y1, s)))
else:
    for a in sys.argv[2:]: x, y = map(int, a.split(',')); print(a, '%02x%02x%02x' % px(x, y))
