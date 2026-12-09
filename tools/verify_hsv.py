#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""验证 HSV888 假设：把 seq33(1格绿)/seq47(0格红) 的颜色解成 RGB 看是否合理"""
import struct, colorsys

P = "movieBundle_orig.bin"
d = open(P, "rb").read()

pat = bytes.fromhex("01000100071d0000")
pos, i = [], 0
while True:
    j = d.find(pat, i)
    if j < 0:
        break
    pos.append(j - 4)
    i = j + 1
heads = {}
for p in pos:
    if p >= 0:
        heads[d[p + 1]] = p


def segs(o):
    """返回 [(tag, [4-byte colors])]"""
    p = o + 28
    out = []
    while p + 4 <= len(d):
        if d[p:p + 2] != b"\x48\x00":
            break
        cnt = struct.unpack("<H", d[p + 2:p + 4])[0]
        if cnt == 0 or p + 4 + cnt * 4 > len(d):
            break
        cols = [d[p + 4 + k * 4:p + 8 + k * 4] for k in range(cnt)]
        out.append((cnt, cols))
        p += 4 + cnt * 4
        if cnt == 1 and cols[0] == b"\x00\x00\x00\x00":
            break
    return out


def hsv2rgb(h, s, v):
    r, g, b = colorsys.hsv_to_rgb(h / 255.0, s / 255.0, v / 255.0)
    return (int(r * 255), int(g * 255), int(b * 255))


for seq in (33, 34, 35, 36, 37, 38, 47):
    o = heads.get(seq)
    if o is None:
        continue
    ss = segs(o)
    print("=== seq %d @0x%x  段数=%d" % (seq, o, len(ss)))
    for si, (cnt, cols) in enumerate(ss):
        # 取该段里 V 最大的那个 4 字节作为代表色
        best = max(cols, key=lambda c: c[2])
        h, s, v, a = best
        rgb = hsv2rgb(h, s, v)
        print("  seg%d cnt=%2d 代表=%s H=%3d(%5.1fdeg) S=%3d V=%3d A=%3d -> RGB%s"
              % (si, cnt, best.hex(" "), h, h / 255.0 * 360, s, v, a, rgb))
    print()
