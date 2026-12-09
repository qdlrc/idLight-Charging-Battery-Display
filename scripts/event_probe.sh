#!/bin/sh
# ============================================================
# event_probe.sh —— 只读侦察器：标定"熄火 / 开门 / 落座"的可用信号
# 每 1 秒采样一次，只在内容变化时记一行
# 用法: sh event_probe.sh [轮数]
# ============================================================
OUT=/data/soc_probe/event_probe.log
VI='http://[::1]:49207/vehicleinformation'
CM='http://[fd53:7cb8:383:3::106]:29738/ChargingManagementCore'
SL='http://[fd53:7cb8:383:3::73]:49520/smartlight'
N=${1:-300}

i=0
last=""
echo "==== start $(date +%F' '%H:%M:%S) rounds=$N" >> "$OUT"

while [ $i -lt $N ]; do
    t=$(date +%H:%M:%S)

    # 点火 / 钥匙状态
    ks=$(curl -s -m 2 "$VI/vehicleData" | sed -n 's/.*"keyState":\[\([^]]*\)\].*/\1/p')

    # 告警/报文列表（车门开很可能在这里出现）
    vs=$(curl -s -m 2 "$VI/vehicleStates" | sed 's/},{/}\n{/g' | grep -o '"name":"[^"]*"' | tr '\n' ',' )

    # 插枪
    pl=$(curl -s -m 2 "$CM/chargingPlugs/" | sed 's/{"flapLockState"/\n&/g' \
         | sed -n 's/.*"plugConnectionState":"\([^"]*\)".*"plugType":"\([^"]*\)".*/\2=\1/p' | tr '\n' ',')

    # 充电态
    cst=$(curl -s -m 2 "$CM/chargingProcessInformation" | sed -n 's/.*"currentChargeState":"\([^"]*\)".*/\1/p')

    # 灯 / 队列
    lt=$(curl -s -m 2 "$SL/players/" | grep -o '"name":"[0-9a-zA-Z]*"' | head -1 | sed 's/"name":"//;s/"//')
    q=$(curl -s -m 2 "$SL/queuedpurposes/" | grep -o '"name":"[0-9]*"' | sed 's/"name":"//;s/"//' | tr '\n' ',')

    cur="ks=[$ks] vs=[$vs] plugs=[$pl] cst=$cst light=$lt q=[$q]"
    if [ "$cur" != "$last" ]; then
        echo "$t $cur" >> "$OUT"
        last="$cur"
    fi

    i=$((i+1))
    sleep 1
done

echo "==== end $(date +%H:%M:%S)" >> "$OUT"
