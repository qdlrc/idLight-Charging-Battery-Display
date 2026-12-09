#!/bin/sh
# ============================================================
# soc_probe.sh —— 纯只读记录器（绝不投放任何灯效）
# 目的：完整记录原厂「插枪 -> 绿灯呼吸 -> 自动熄灭 -> 停止充电 -> 拔枪」全过程
# 输出：/data/soc_probe/probe.log     逐秒时间线 + 事件边沿
#       /data/soc_probe/raw/*.json    每次启动的原始快照（用于跨重启对比 ID）
# ============================================================

DIR=/data/soc_probe
RAW=$DIR/raw
LOG=$DIR/probe.log
SL='http://[fd53:7cb8:383:3::73]:49520/smartlight'
CM='http://[fd53:7cb8:383:3::106]:29738/ChargingManagementCore'
INTERVAL=1
mkdir -p "$RAW"

# ---- 单实例保护（注意：PID 必须去掉 /cmdline 后缀）----
me=$$
for p in /proc/[0-9]*/cmdline; do
    [ -r "$p" ] || continue
    pid=${p#/proc/}; pid=${pid%/cmdline}
    [ "$pid" = "$me" ] && continue
    c=$(tr '\0' ' ' < "$p" 2>/dev/null)
    case "$c" in
        *"$DIR/soc_probe.sh"*) echo "$(date +%H:%M:%S) 已有实例 pid=$pid，本实例退出" >> "$LOG"; exit 0 ;;
    esac
done

BOOT=$(cut -c1-8 /proc/sys/kernel/random/boot_id 2>/dev/null)
UP=$(cut -d. -f1 /proc/uptime)
NOW=$(date '+%Y-%m-%d %H:%M:%S')

{
  echo ""
  echo "######## SESSION START $NOW"
  echo "######## boot_id=$BOOT  uptime=${UP}s  pid=$$"
} >> "$LOG"

# ---- 每次启动保存原始快照，用于对比 UUID 是否变化 ----
snap() { curl -s -m 5 "$2" > "$RAW/$1_$BOOT.json"; }
snap purposes         "$SL/purposes/"
snap valueindications "$CM/valueIndications/"
snap plugs            "$CM/chargingPlugs/"
snap chargeinfo       "$CM/chargingProcessInformation/"
snap configs          "$SL/configurations/"
echo "######## SNAPSHOT -> raw/*_$BOOT.json" >> "$LOG"

# 记录干扰服务状态（若在跑，会不停往灯带投东西，影响原厂行为观察）
svc=$(systemctl is-active smartlight-carplay.service 2>/dev/null)
echo "######## smartlight-carplay.service=$svc" >> "$LOG"

# ---- 初始状态 ----
prev_ac="init"; prev_dc="init"; prev_play="init"; prev_q="init"
prev_mode="init"; prev_cst="init"

ev() {
    echo "==== $(date +%H:%M:%S) EVENT $*" >> "$LOG"
}

n=0
while :; do
    T=$(date +%H:%M:%S)
    n=$((n+1))

    # --- 1. 充电口 ---
    P=$(curl -s -m 3 "$CM/chargingPlugs/")
    if [ -z "$P" ]; then
        echo "$T WARN plugs_read_fail" >> "$LOG"
    else
        PS=$(echo "$P" | sed 's/{"flapLockState"/\n&/g' \
             | sed -n 's/.*"plugConnectionState":"\([^"]*\)".*"plugType":"\([^"]*\)".*/\2=\1/p')
        ac=$(echo "$PS" | sed -n 's/^GbtAc=//p')
        dc=$(echo "$PS" | sed -n 's/^GbtDc=//p')
        infra=$(echo "$P" | sed 's/{"flapLockState"/\n&/g' \
             | sed -n 's/.*"infrastructureState":"\([^"]*\)".*"plugType":"GbtAc".*/\1/p')
    fi

    # --- 2. 充电过程信息 ---
    CI=$(curl -s -m 3 "$CM/chargingProcessInformation")
    mode=$(echo "$CI" | sed -n 's/.*"chargeMode":"\([^"]*\)".*/\1/p')
    cst=$(echo "$CI" | sed -n 's/.*"currentChargeState":"\([^"]*\)".*/\1/p')
    scen=$(echo "$CI" | sed -n 's/.*"chargingScenario":"\([^"]*\)".*/\1/p')

    # --- 3. 功率 / SoC ---
    VI=$(curl -s -m 3 "$CM/valueIndications/")
    VI1=$(echo "$VI" | sed 's/},{/}\n{/g')
    pw=$(echo "$VI1" | sed -n 's/.*"currentValue":\([-0-9.]*\).*"type":"chargingProcessInformationChargePower".*/\1/p' | head -1)
    soc=$(echo "$VI1" | sed -n 's/.*"currentValue":\([-0-9.]*\).*"type":"chargingProcessInformationCurrentSoc".*/\1/p' | head -1)
    [ -n "$pw" ] || pw="-"
    [ -n "$soc" ] || soc="-"

    # --- 4. 灯效队列 ---
    Q=$(curl -s -m 3 "$SL/queuedpurposes/")
    ql=$(echo "$Q" | grep -o '"name":"[0-9]*"' | sed 's/"name":"//;s/"//' | tr '\n' ',' | sed 's/,$//')
    [ -n "$ql" ] || ql="-"

    # --- 5. 正在播放 ---
    PL=$(curl -s -m 3 "$SL/players/")
    pn=$(echo "$PL" | sed -n 's/.*"currentlyPlayedPurpose":{"id":"\([a-f0-9-]*\)","name":"\([0-9]*\)".*/\2/p' | head -1)
    pi=$(echo "$PL" | sed -n 's/.*"currentlyPlayedPurpose":{"id":"\([a-f0-9-]*\)","name":"\([0-9]*\)".*/\1/p' | head -1)
    if [ -n "$pn" ]; then play="$pn"; pid8=$(echo "$pi" | cut -c1-8); else play="-"; pid8="-"; fi

    # --- 边沿事件 ---
    [ "$ac" != "$prev_ac" ]       && ev "PLUG  GbtAc  $prev_ac -> $ac"
    [ "$dc" != "$prev_dc" ]       && ev "PLUG  GbtDc  $prev_dc -> $dc"
    [ "$mode" != "$prev_mode" ]   && ev "MODE  $prev_mode -> $mode"
    [ "$cst" != "$prev_cst" ]     && ev "STATE $prev_cst -> $cst"
    [ "$ql" != "$prev_q" ]        && ev "QUEUE [$prev_q] -> [$ql]"
    [ "$play" != "$prev_play" ]   && ev "PLAY  $prev_play -> $play (id=$pid8)"

    prev_ac=$ac; prev_dc=$dc; prev_mode=$mode; prev_cst=$cst; prev_q=$ql; prev_play=$play

    # --- 时间线 ---
    echo "$T ac=$ac dc=$dc infra=$infra mode=$mode state=$cst scen=$scen pw=$pw soc=$soc q=[$ql] play=$play" >> "$LOG"

    # --- 日志体积控制 ---
    if [ $((n % 300)) -eq 0 ]; then
        L=$(wc -l < "$LOG")
        if [ "$L" -gt 60000 ]; then
            tail -30000 "$LOG" > "$LOG.tmp" && mv "$LOG.tmp" "$LOG"
        fi
    fi

    sleep $INTERVAL
done
