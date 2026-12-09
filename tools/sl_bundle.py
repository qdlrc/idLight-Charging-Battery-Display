#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""解析 movieBundle.bin 结构（只读，不修改）"""
import struct, sys, collections

P = "movieBundle_orig.bin"
d = open(P, "rb").read()
print("size=%d" % len(d))

magic = d[:8]
print("magic=%r" % magic)
ver = struct.unpack("<HHHH", d[8:16])
print("hdr[8:16]=%s" % (ver,))   # 1,1,38,6

N = struct.unpack("<H", d[12:14])[0]   # 38
M = struct.unpack("<H", d[14:16])[0]   # 6
print("N(effects)=%d M(models)=%d" % (N, M))

# 车型表：每项 16 字节 = 12B name + 2B flags + 4B offset
models = []
off = 0x10
for i in range(M):
    e = d[off + i * 16: off + (i + 1) * 16]
    name = e[:10].split(b"\x00")[0].decode("ascii", "replace")
    flags = struct.unpack("<H", e[10:12])[0]
    o = struct.unpack("<I", e[12:16])[0]
    models.append((name, flags, o))
    print("  model %-12s flags=0x%04x off=0x%x (%d)" % (name, flags, o, o))

# 组头：每项 12 字节，3 个 u32
print("\n== 组头 (12B each) ==")
for i, (name, _, o) in enumerate(models):
    a, b, c = struct.unpack("<III", d[o:o + 12])
    print("  %-12s @0x%x  %d %d %d (0x%x 0x%x 0x%x)" % (name, o, a, b, c, a, b, c))

# 尝试：组头 c 可能是该组块大小
pos = 0x10 + M * 16 + M * 12
print("\n组头结束于 0x%x" % pos)

# 从 pos 开始，逐个组：尝试 c 字节块
cur = pos
for i, (name, _, o) in enumerate(models):
    a, b, c = struct.unpack("<III", d[o:o + 12])
    blk = d[cur:cur + c] if c else b""
    print("\n--- %s block @0x%x len=%d(0x%x) ---" % (name, cur, len(blk), c))
    # 前 32 字节
    print("  head:", blk[:32].hex(" "))
    # 当作 u32 序列看前 12 个
    if len(blk) >= 48:
        u = struct.unpack("<12I", blk[:48])
        print("  u32[0:12] =", [hex(x) for x in u])
    cur += c
print("\n累计结束 0x%x / file 0x%x" % (cur, len(d)))
