#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""生成深蓝色版本 movieBundle：只改 seq33~38(电量条) 的颜色时相，灯珠数与时长不变。

规则：每个 4 字节 = (H, S, V, A)
  只对 V>20 的（真正点亮的）灯珠改写：
    H -> 170 (240° 深蓝)
    S -> 255
    V -> 原值*0.72（略压暗，做出"深蓝"而不是亮蓝）
  灯珠数、段结构、字节长度一律不动。
"""
import struct, shutil, hashlib, sys

SRC = "movieBundle_orig.bin"
DST = "movieBundle_blue.bin"
H_BLUE = 170          # 240°
V_SCALE = 0.72
V_MIN_ALIVE = 20

d = bytearray(open(SRC, "rb").read())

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

changed = 0
seg_info = []

for seq in (33, 34, 35, 36, 37, 38):
    o = heads.get(seq)
    if o is None:
        print("!! seq %d 未找到" % seq)
        continue
    p = o + 24
    nseg = 0
    while p + 4 <= len(d) and d[p:p + 2] == b"\x48\x00":
        cnt = struct.unpack("<H", d[p + 2:p + 4])[0]
        if cnt == 0 or p + 4 + cnt * 4 > len(d):
            break
        for k in range(cnt):
            q = p + 4 + k * 4
            h, s, v, a = d[q], d[q + 1], d[q + 2], d[q + 3]
            if v <= V_MIN_ALIVE:
                continue
            nv = min(int(round(v * V_SCALE)), 220)
            if nv < V_MIN_ALIVE:
                nv = V_MIN_ALIVE
            d[q] = H_BLUE
            d[q + 1] = 255
            d[q + 2] = nv
            changed += 1
        nseg += 1
        p += 4 + cnt * 4
        if cnt == 1 and d[p - 4:p] == b"\x00\x00\x00\x00":
            break
    seg_info.append((seq, nseg))

open(DST, "wb").write(bytes(d))

print("改写字节点数(LED 帧): %d" % changed)
print("每档段数:", seg_info)
print("原大小 %d  新大小 %d  (必须相同)" % (len(open(SRC, 'rb').read()), len(d)))
print("原 md5 %s" % hashlib.md5(open(SRC, 'rb').read()).hexdigest())
print("新 md5 %s" % hashlib.md5(bytes(d)).hexdigest())

# 差异范围检查
a = open(SRC, "rb").read()
diff = [k for k in range(len(a)) if a[k] != d[k]]
print("差异字节数 %d, 范围 0x%x..0x%x" % (len(diff), diff[0], diff[-1]) if diff else "无差异")
