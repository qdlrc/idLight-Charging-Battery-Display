#!/bin/sh
# ============================================================
# soc_welcome.sh —— 电量条提醒（静态绿灯 5 秒，不呼吸）
#
# v6（2026-12-08 按实测标定结果重写）
#
# 四个触发，命中就亮 5 秒然后关灯：
#   park     车辆「可行驶(ready)」ON -> 非ON，且上一轮确实在可行驶状态
#            ＝ 档位在 D/B/R 时按 P 停车（实测按 P 后 1 秒 ready 由 ON 变 OFF/IDLE）
#   belt_off 安全带 isFastent -> isNotFastend，且本次行程真的开过车(seen_ready)
#            ＝ 停车解安全带。加 seen_ready 是因为上车瞬间安全带会先报 isFastent
#              再报 isNotFastend（实测 03:34:07），不加就会每次上车都误闪一次
#   boot     车机刚开机（uptime<300s）且驾驶座已有人
#            ＝ 锁车后重新开门上车。实测锁车约 4 分钟车机会彻底重启，
#              用户开门时车机才开始启动，程序起来时人往往已坐好甚至已踩过刹车，
#              跳变抓不到，只能靠这个兜底
#   poweron  ignition OFF -> ON，且驾驶座有人，且车机已运行 >300s
#            ＝ 车机一直开着的情况下熄火再上电。加 uptime 门槛是为了不和 boot 重复亮
#
# 不亮（硬性让位，一条都不让步）：
#   · 充电枪插着（不论充没充）——原厂充电灯效优先
#   · 队列非空或播放器正在播任何东西——导航/语音/CarPlay 灯效优先
#   · 距离上次亮灯不足 COOL 秒（同一个停车动作只亮一次：
#     按 P 之后紧接着解带，不会再闪第二次）
#
# 关灯方式（2026-12-08 实测修正）：
#   先删自己那条队列条目，再投 standby(0) 让它渲染成暗屏，2 秒后删掉 standby。
#   只删条目是不行的：灯带会锁住最后一帧，一直亮着。
#
# 用法：
#   sh soc_welcome.sh            守护（正常跑）
#   sh soc_welcome.sh test       立刻亮一次（验观感）
#   sh soc_welcome.sh once       只打印当前信号，不亮
#   touch welcome.off            临时关闭（文件在=关）
# ============================================================

DIR=/data/soc_probe
LOG=$DIR/welcome.log
PIDF=$DIR/welcome.pid
OFF=$DIR/welcome.off

SL='http://[fd53:7cb8:383:3::73]:49520/smartlight'
CM='http://[fd53:7cb8:383:3::106]:29738/ChargingManagementCore'
BELT='http://[fd53:7cb8:383:3::73]:49565/safetybeltwarning/seats/'
VD='http://[fd53:7cb8:383:3::73]:49525/vehicledynamics'
SP='http://[fd53:7cb8:383:3::73]:29721/DisplaySpeed/speeds/'
PLAYER='http://[fd53:7cb8:383:3::73]:49520/smartlight/players/c89df8e9-1c54-59b4-9993-5c1db7f721f8'

HOLD=5          # 亮灯秒数
INTERVAL=2      # 轮询间隔(秒)：车机扛不住高频轮询，别往下调
COOL=15         # 防抖间隔。「按P + 解带」只亮一次靠 seen_ready 保证，不靠这个时间
LOGCAP=262144

# 档位表（用户 2026-12-08 确定，按 ceil 分段）：
#   33 = 1 格 = 0–16%      34 = 2 格 = 17–33%    35 = 3 格 = 34–50%
#   36 = 4 格 = 51–67%     37 = 5 格 = 68–83%    38 = 6 格 = 84–100%
#   即 bars = ceil(SoC*6/100)
U33=2f0f9253-6fcb-55ba-863e-0f4395dde970
U34=2d95da9c-5a74-52e8-9f9d-d44799287f27
U35=4e27a95a-7e2f-538c-9dde-e77fe77225a8
U36=aa9b916f-09d2-5967-ae2a-d108cb0ac120
U37=a2b31505-03ed-51f9-8f98-577ce115790b
U38=ed908b2c-4d20-5b22-8609-0389ca7047f6
U0=ea2d4bdb-7f37-5a43-9e21-64f3049ffa29   # standby，原厂「关灯/待机」档（暗屏）

log() { echo "$(date +%H:%M:%S) $*" >> "$LOG"; }

# ---------- 信号采集 ----------
belt_state() {   # 驾驶座：isEmpty 没人 / isNotFastend 有人未系 / isFastent 已系
    curl -s -m 2 "$BELT" | tr -d '\n' | sed 's/{"columnNumber"/\n{"columnNumber"/g' \
        | grep '"type":"driverSide"' | sed -n 's/.*"state":"\([^"]*\)".*/\1/p' | head -1
}
vstates() {      # vehicleStates 这个接口约 1/5 概率返回空，空就重试一次
    v=$(curl -s -m 2 "$VD/vehicleStates/")
    if [ -z "$v" ]; then sleep 1; v=$(curl -s -m 2 "$VD/vehicleStates/"); fi
    echo "$v"
}
vs_get() {       # 从 vehicleStates 的 JSON 里取某个开关量，$1=JSON $2=名字
    echo "$1" | tr -d '\n' | sed 's/{"id"/\n{"id"/g' \
        | grep "\"name\":\"$2\"" | sed -n 's/.*"switchValue":"\([^"]*\)".*/\1/p' | head -1
}
user_state() {   # DriverPresent / DriverPresentVerified / DriverAbsent / DriverEntry / DriverExit
    # 这个接口偶尔会返回空，空值会导致误判“人不在座”，所以空就重试一次
    s=$(curl -s -m 2 "$VD/userPresence/" | sed -n 's/.*"userState":"\([^"]*\)".*/\1/p' | head -1)
    if [ -z "$s" ]; then
        sleep 1
        s=$(curl -s -m 2 "$VD/userPresence/" | sed -n 's/.*"userState":"\([^"]*\)".*/\1/p' | head -1)
    fi
    echo "$s"
}
speed_kmh() {
    curl -s -m 2 "$SP" | tr -d '\n' | sed 's/{"currentValue"/\n{"currentValue"/g' \
        | grep '"name":"velocityPrimary"' | sed -n 's/.*"currentValue":\([0-9.]*\).*/\1/p' | head -1
}
plugged() {      # 插枪（交流 GbtAc / 直流 GbtDc 任一）
    p=$(curl -s -m 2 "$CM/chargingPlugs/" | sed 's/{"flapLockState"/\n&/g')
    a=$(echo "$p" | sed -n 's/.*"plugConnectionState":"\([^"]*\)".*"plugType":"GbtAc".*/\1/p')
    d=$(echo "$p" | sed -n 's/.*"plugConnectionState":"\([^"]*\)".*"plugType":"GbtDc".*/\1/p')
    if [ "$a" = "connected" ] || [ "$d" = "connected" ]; then echo 1; else echo 0; fi
}
read_soc() {
    curl -s -m 3 "$CM/valueIndications/" | sed 's/},{/}\n{/g' \
        | sed -n 's/.*"currentValue":\([-0-9.]*\).*"type":"chargingProcessInformationCurrentSoc".*/\1/p' \
        | head -1
}
# 播放器是否真的在播：只认「队列里真实存在」的条目
# 踩坑：DELETE 掉队列条目后，player 的 currentlyPlayedPurpose 仍指向那条已删除的记录
#       （僵尸引用会一直挂着，实测挂了几分钟）。若只判断字段存在，就会永远误判“正忙”。
player_playing() {
    r=$(curl -s -m 2 "$PLAYER")
    case "$r" in *currentlyPlayedPurpose*) ;; *) return 1 ;; esac
    pid2=$(echo "$r" | tr -d '\n' | sed 's/.*currentlyPlayedPurpose//' \
           | sed -n 's/.*queuedpurposes\/\([^"]*\)".*/\1/p' | head -1)
    [ -z "$pid2" ] && return 1
    if qidmap | awk '{print $1}' | grep -qx "$pid2"; then
        nm=$(qidmap | awk -v i="$pid2" '$1==i{print $2}')
        case "$nm" in
            0|1|2|3|4) return 1 ;;   # 原厂基线（standby/engine_on/engine_off）常驻队列，
                                      # 不算占用：show 会先 qclear_base 清掉再投
            *) echo "$nm"; return 0 ;;
        esac
    fi
    return 1    # 僵尸引用：条目已不在队列，其实没在播
}
qidmap() {
    curl -s -m 1 "$SL/queuedpurposes/" | tr -d '\n' | sed 's/{"id"/\n{"id"/g' \
        | sed -n 's/^.*"id":"\([^"]*\)","name":"\([^"]*\)","purpose".*/\1 \2/p'
}
# 需要让位的条目数：排除原厂基线(0 standby/1/2 engine_on/3/4 engine_off)和我们自己的电量档
# 实测 engine_on(name 2) 会永久卡在队首播不完，不排除它的话后面什么都投不进去
qother() {
    c=0
    for nm in $(qidmap | awk '{print $2}'); do
        case "$nm" in
            0|1|2|3|4|33|34|35|36|37|38|47) ;;
            *) c=$((c+1)) ;;
        esac
    done
    echo $c
}
# 清掉卡住的原厂基线条目，返回清掉的名字
qclear_base() {
    out=""
    qidmap | while read i n; do
        case "$n" in
            0|1|2|3|4) curl -s -o /dev/null -m 2 -X DELETE "$SL/queuedpurposes/$i" && echo -n "$n " ;;
        esac
    done
}
present() {      # 驾驶座有人（Entry/Present/PresentVerified 都算）
    case "$1" in
        DriverEntry|DriverPresent|DriverPresentVerified) return 0 ;;
        *) return 1 ;;
    esac
}

# ---------- 是否允许亮 ----------
busy_why() {
    [ -f "$OFF" ] && { echo "开关关闭"; return 0; }
    [ "$(plugged)" = "1" ] && { echo "充电枪插着"; return 0; }
    n=$(qother)
    [ "$n" -gt 0 ] && { echo "有其它灯效在排($n)"; return 0; }
    pp=$(player_playing)
    [ -n "$pp" ] && { echo "播放器正忙(播 $pp)"; return 0; }
    return 1
}

# ---------- 亮 5 秒再关灯 ----------
lastshow=0
show() {
    why=$1
    [ -f "$OFF" ] && return 1     # 返回 1 = 没亮（调用方靠它决定要不要重试）
    now=$(date +%s)
    if [ "$lastshow" -gt 0 ]; then
        gap=$((now - lastshow))
        [ "$gap" -lt "$COOL" ] && { log "SKIP $why 冷却中(${gap}s)"; return 1; }
    fi
    w=$(busy_why) && { log "SKIP $why 非空闲：$w"; return 1; }
    cleared=$(qclear_base)
    [ -n "$cleared" ] && log "CLEAR 清掉卡住的基线条目[$cleared]"

    soc=$(read_soc)
    case "$soc" in
        ''|*[!0-9.]*) log "SKIP $why SoC 读不到[$soc]"; return 1 ;;
    esac
    bars=$(awk -v s="$soc" 'BEGIN{v=s*6/100; b=int(v); if(v>b)b++; if(b<1)b=1; if(b>6)b=6; print b}')
    case "$bars" in
        1) nm=33; uid=$U33 ;;
        2) nm=34; uid=$U34 ;;
        3) nm=35; uid=$U35 ;;
        4) nm=36; uid=$U36 ;;
        5) nm=37; uid=$U37 ;;
        6) nm=38; uid=$U38 ;;
    esac

    loc=$(curl -s -D - -o /dev/null -m 3 -X POST -H 'Content-Type: application/json' \
          -d "{\"name\":\"$nm\",\"purpose\":\"/smartlight/purposes/$uid\"}" \
          "$SL/queuedpurposes/" | tr -d '\r' | sed -n 's/^[Ll]ocation: *//p')
    id=${loc##*/}
    case "$id" in
        ''|*[!0-9a-f-]*) log "FAIL $why POST 无有效 Location[$loc]"; return 1 ;;
    esac
    lastshow=$now
    shown_run=1     # 本次运行已亮过：boot 补亮不要再补
    log "SHOW $why -> $nm 档($bars 格, soc=$soc) id=$id"

    i=0
    while [ $i -lt "$HOLD" ]; do
        sleep 1
        i=$((i+1))
        n=$(qother)
        [ "$n" -gt 0 ] && { log "YIELD 第 ${i}s 有其它灯效入队(n=$n)，提前让位"; break; }
    done
    dc=$(curl -s -o /dev/null -w '%{http_code}' -m 2 -X DELETE "$SL/queuedpurposes/$id")

    # 关灯：必须投 standby，光删条目灯带会锁住最后一帧（实测会一直亮着）
    if [ "$(qother)" -eq 0 ]; then
        lo=$(curl -s -D - -o /dev/null -m 3 -X POST -H 'Content-Type: application/json' \
             -d "{\"name\":\"0\",\"purpose\":\"/smartlight/purposes/$U0\"}" \
             "$SL/queuedpurposes/" | tr -d '\r' | sed -n 's/^[Ll]ocation: *//p')
        sid=${lo##*/}
        sleep 2
        ds=$(curl -s -o /dev/null -w '%{http_code}' -m 2 -X DELETE "$SL/queuedpurposes/$sid")
        log "OFF  ${i}s 后删自身 http=$dc；standby 关灯 http=$ds"
    else
        log "OFF  ${i}s 后删自身 http=$dc（队列有别的灯效，不投 standby）"
    fi
    # 已经给用户看过一次电量条了，开机窗口到此结束（否则手动重启程序会再补亮一次）
    [ "${bootwin:-0}" = "1" ] && { bootwin=0; : > "$DIR/bootshown"; }
    return 0
}

# ---------- 等占用消失后再亮 ----------
# 按 P 时原厂会立刻播一段白灯特效占住播放器，此时硬投会被顶掉（实测绿灯根本不亮）。
# 所以先让路：等 dly 秒，然后每 1 秒探一次，一旦播放器空闲立刻投，最多等 lim 秒。
# $1=原因  $2=最长等待秒数  $3=先等几秒
show_wait() {
    why=$1; lim=${2:-20}; dly=${3:-5}
    sleep "$dly"
    i=$dly; lastw=""
    while [ $i -lt "$lim" ]; do
        w=$(busy_why)
        if [ -z "$w" ]; then
            show "$why 等${i}s"
            return 0
        fi
        [ "$w" != "$lastw" ] && { log "WAIT $why ${i}s 阻塞=$w 队列=[$(qidmap | awk '{printf "%s ", $2}')]"; lastw=$w; }
        if [ $((i % 3)) -eq 0 ]; then
            case "$(user_state)" in
                DriverAbsent|'') log "ABORT $why 等待中人已离座"; return 0 ;;
            esac
        fi
        sleep 1; i=$((i+1))
    done
    log "SKIP $why 等满 ${lim}s 仍被占用：$(busy_why)"
}

# ---------- once / test 手动模式 ----------
if [ "$1" = "once" ]; then
    v=$(vstates)
    r=$(vs_get "$v" drivingReady); i2=$(vs_get "$v" ignition)
    log "ONCE ready=$r ign=$i2 user=$(user_state) spd=$(speed_kmh) belt=$(belt_state) plugged=$(plugged) soc=$(read_soc)"
    echo "ready=$r ign=$i2 user=$(user_state) spd=$(speed_kmh) belt=$(belt_state)"
    exit 0
fi
if [ "$1" = "test" ]; then
    log "TEST 手动触发"
    show "manual"
    exit 0
fi

# ---------- 单实例 ----------
if [ -f "$PIDF" ]; then
    old=$(cat "$PIDF" 2>/dev/null)
    if [ -n "$old" ] && [ -r "/proc/$old/cmdline" ]; then
        case "$(tr '\0' ' ' < "/proc/$old/cmdline" 2>/dev/null)" in
            *soc_welcome.sh*) exit 0 ;;
        esac
    fi
fi
me=$$
for p in /proc/[0-9]*/cmdline; do
    [ -r "$p" ] || continue
    pid=${p#/proc/}; pid=${pid%/cmdline}
    [ "$pid" = "$me" ] && continue
    case "$(tr '\0' ' ' < "$p" 2>/dev/null)" in
        "sh $DIR/soc_welcome.sh "*) exit 0 ;;
    esac
done
echo $$ > "$PIDF"
# sh 的 trap 对 INT/TERM 执行完处理器会继续跑，必须显式 exit
cleanup() { [ "$(cat "$PIDF" 2>/dev/null)" = "$$" ] && rm -f "$PIDF"; }
trap cleanup EXIT
trap 'cleanup; exit 0' INT TERM

# ---------- 主循环 ----------
v=$(vstates)
pr=$(vs_get "$v" drivingReady)
pi=$(vs_get "$v" ignition)
pb=$(belt_state)
seen_ready=0
case "$pr" in ON) seen_ready=1 ;; esac
log "==== start v15 (落座不亮,踩刹车才亮+基线不算占用+预热45s+启动自清理/belt_off/boot/poweron) ready=$pr ign=$pi belt=$pb seen=$seen_ready HOLD=$HOLD COOL=$COOL INT=$INTERVAL"

# 开机窗口（实测必需）：锁车约 4 分钟后车机彻底重启，用户开门时车机才开始启动。
# 本程序由开机钩子拉起约在开机第 12 秒，那时人往往还在车门外，只在启动瞬间查一次会漏掉
# 整个「上车」场景。所以改成：开机后 300 秒内持续盯着，一旦落座就亮一次（只亮一次）。
bootwin=0
up=$(cut -d. -f1 /proc/uptime 2>/dev/null)
if [ ! -f "$DIR/bootshown" ]; then
    case "$up" in ''|*[!0-9]*) ;; *) [ "$up" -lt 300 ] && bootwin=1 ;; esac
fi
bootok=0        # 连续确认次数
boot_at=""      # 本次运行中 boot 补亮的时间戳（用于压制 poweron 重复亮）
shown_run=0     # 本次运行是否已经亮过（boot 补亮只补一次）
BOOT_ON_SEAT=0  # 0=落座不亮、等踩刹车才亮（用户要的行为）；1=落座就亮
if [ "$bootwin" = "1" ]; then
    log "BOOT 开机窗口开启(uptime=${up}s)，等待落座（需座垫有人且连续确认）"
    # 不再用单次快照直接亮灯：实测开机 uptime=14s 时 userPresence 会报「有人在座」，
    # 而同一时刻安全带座垫明确报 isEmpty（人还在车门外）。这种首帧幽灵一旦亮灯，
    # 就会写掉 bootshown 把整个开机窗口用光，后面真落座就不再补亮。
fi

# 降负载：每 INTERVAL 秒只读 2 个接口（vehicleStates 一次拿全 ready+ignition，加安全带）
# 车速、驾驶员存在只在真发生跳变时补查，不进循环（高频轮询会把 weston 拖崩、屏幕闪）
# 启动清理：上一次若在「亮灯中」被 kill，5 秒后的删除动作没跑到，
# 那条电量条目会永远留在队首，灯带锁死那一帧不灭（实测踩到过）。
# 只清 33~38/47 这些本脚本专用的静态档，不碰原厂 standby(0) 与呼吸档(39~44)。
cleaned=""
if [ "$(plugged)" = "0" ]; then
    # 注意：这里不能用 cleaned=$(qidmap | while ... case ... esac) ——
    # busybox ash 对「$( ) 里嵌 case」会报 syntax error near ';;'（sh -n 查不出来，
    # 真跑时才炸，导致守护进程启动即退出）。改成 for 循环 + 普通 case。
    ql=$(qidmap)
    for qi in $(echo "$ql" | awk '{print $1}'); do
        qn=$(echo "$ql" | awk -v i="$qi" '$1==i{print $2}')
        case "$qn" in
            33|34|35|36|37|38|47)
                curl -s -o /dev/null -m 2 -X DELETE "$SL/queuedpurposes/$qi" && cleaned="$cleaned$qn "
                ;;
        esac
    done
fi
if [ -n "$cleaned" ]; then
    log "CLEAN 启动清理残留电量条目[$cleaned]"
    lo=$(curl -s -D - -o /dev/null -m 3 -X POST -H 'Content-Type: application/json' \
         -d "{\"name\":\"0\",\"purpose\":\"/smartlight/purposes/$U0\"}" \
         "$SL/queuedpurposes/" | tr -d '\r' | sed -n 's/^[Ll]ocation: *//p')
    csid=${lo##*/}
    sleep 2
    curl -s -o /dev/null -m 2 -X DELETE "$SL/queuedpurposes/$csid"
    log "CLEAN 已投 standby 复位，灯带熄灭"
fi

tick=0
started=$(date +%s)
WARM=45     # 启动预热：刚起来的头 45 秒不做 park 判定
            # 实测程序每次启动后 drivingReady 会先报一段 ON 再掉 OFF（服务刚就绪时的抖动），
            # 不加预热，每次重启都会在启动 10 秒后凭空亮一次绿灯
while :; do
    el=$(( $(date +%s) - started ))
    v=$(vstates)
    r=$(vs_get "$v" drivingReady)
    i2=$(vs_get "$v" ignition)
    b=$(belt_state)

    # ① 按 P 停车：可行驶 ON -> 非 ON（实测按 P 后 ready 变 OFF 或 IDLE）
    #    原厂会同时播一段白灯特效，所以这里改成「等它播完再投」，不硬抢
    if [ "$pr" = "ON" ] && [ -n "$r" ] && [ "$r" != "ON" ] && [ "$el" -ge "$WARM" ]; then
        log "事件 ready ON->$r (按P)"
        show_wait "park(按P停车)" 25 5
        seen_ready=0
    fi

    # ② 解安全带：只认「本次行程真在 D/B/R 开过」之后的解带，补查一次车速
    if [ "$pb" = "isFastent" ] && [ "$b" = "isNotFastend" ]; then
        if [ "$seen_ready" = "1" ]; then
            sp=$(speed_kmh)
            case "$sp" in ''|*[!0-9.]*) sp=0 ;; esac
            if awk -v s="$sp" 'BEGIN{exit !(s<=3)}'; then
                log "事件 解带 isFastent->isNotFastend spd=$sp"
                show "belt_off(解安全带 spd=$sp)"
                seen_ready=0
            else
                log "SKIP belt_off 车速 $sp km/h"
            fi
        else
            log "SKIP belt_off 本次未开过车(seen_ready=0)"
        fi
    fi

    # ③ 熄火后再上电（踩刹车）—— 「上车亮灯」的唯一主路径
    #    实测：锁车后回来，人坐好再踩刹车的跳变（ign OFF->ON）时间点很宽裕
    #    （程序开机第 12 秒起来，用户通常 40~60 秒后才踩），所以不需要 boot 抢着亮。
    #    这里不再有任何 uptime / bootwin 闸门：只要看到 OFF->ON 且人在座就亮。
    if [ "$pi" = "OFF" ] && [ "$i2" = "ON" ]; then
        if [ -n "$boot_at" ] && [ $(( $(date +%s) - boot_at )) -lt 60 ]; then
            log "SKIP poweron boot 补亮过 $(( $(date +%s) - boot_at ))s，不重复"
        else
            u=$(user_state)
            if present "$u"; then
                log "事件 上电 OFF->ON (踩刹车, user=$u)"
                show "poweron(上车踩刹车)"
            else
                case "$b" in
                    ''|isEmpty) log "SKIP poweron 座垫无人(belt=$b user=$u)" ;;
                    *) show "poweron(上车踩刹车 belt=$b)" ;;
                esac
            fi
        fi
    fi

    # ④ 开机窗口：只补「被漏掉的踩刹车」，不再在落座那一刻抢着亮
    #    原因：用户要的是「坐进驾驶座、踩一脚刹车后亮 5 秒」。
    #    如果落座就亮，亮完 90 秒内踩刹车会被压制，用户会以为踩刹车没反应
    #    （2026-12-08 04:52 / 04:54 两次实测都是这个感受）。
    #    所以这里只在「ign 已经 ON（踩过刹车）+ 本次运行还没亮过」时补亮，
    #    对应场景是：程序启动晚于踩刹车，poweron 的跳变被漏掉。
    if [ "$bootwin" = "1" ]; then
        upn=$(cut -d. -f1 /proc/uptime 2>/dev/null)
        case "$upn" in ''|*[!0-9]*) upn=999 ;; esac
        if [ "$upn" -ge 300 ]; then
            bootwin=0; log "BOOT 窗口结束(uptime=${upn}s)，未再检测到落座"
        elif [ $((tick % 3)) -eq 0 ]; then
            if [ "$(plugged)" = "1" ]; then
                bootwin=0; log "BOOT 插枪中，窗口关闭（不干扰充电灯效）"
            elif [ "$pr" != "ON" ] && [ "$shown_run" = "0" ]; then
                u=$(user_state)
                # 座垫信号是硬事实，先用它排除「车机首帧残留的在座状态」
                case "$b" in
                    ''|isEmpty)
                        [ "$bootok" -gt 0 ] && log "BOOT 座垫为空，重置确认计数"
                        bootok=0
                        ;;
                    *)
                        ok=0
                        if present "$u"; then
                            # 默认必须已上电（踩过刹车）才补亮；BOOT_ON_SEAT=1 可改回落座就亮
                            [ "$i2" = "ON" ] && ok=1
                            [ "$BOOT_ON_SEAT" = "1" ] && ok=1
                        fi
                        if [ "$ok" = "1" ]; then
                            bootok=$((bootok+1))
                        else
                            bootok=0
                        fi
                        # 开机 90 秒内首帧不可信，要求连续 2 次（约 12 秒）确认；
                        # 之后单次即亮，免得让人坐着干等。
                        need=1
                        [ "$upn" -lt 90 ] && need=2
                        if [ "$bootok" -ge "$need" ]; then
                            log "BOOT 确认(user=$u belt=$b ign=$i2 uptime=${upn}s 连续${bootok}次) 补踩刹车"
                            show "boot(踩刹车漏捕补亮)"
                            boot_at=$(date +%s)
                            bootwin=0; bootok=0
                        fi
                        ;;
                esac
            fi
        fi
    fi

    # 基线只在读到合法值时更新，防服务返回空导致误判（drivingReady 实测有 ON/OFF/IDLE 三值）
    if [ "$el" -lt "$WARM" ]; then
        pr=OFF; seen_ready=0        # 预热期：丢弃 ready 的抖动读数
    else
        case "$r" in
            '') : ;;
            ON) pr=ON; seen_ready=1 ;;
            *)  pr=$r ;;
        esac
    fi
    case "$i2" in ON|OFF) pi=$i2 ;; esac
    [ -n "$b" ] && pb=$b

    tick=$((tick+1))
    if [ $((tick % 300)) -eq 0 ] && [ -f "$LOG" ] && [ "$(wc -c < "$LOG")" -ge "$LOGCAP" ]; then
        tail -1500 "$LOG" > "$LOG.tmp" 2>/dev/null && mv -f "$LOG.tmp" "$LOG"
    fi
    sleep "$INTERVAL"
done
