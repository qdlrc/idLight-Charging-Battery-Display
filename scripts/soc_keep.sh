#!/bin/sh
# ============================================================
# soc_keep v9 —— 让充电全程绿灯呼吸（低断口版，交直流通用）
# 实测修订（v9）：队列是「逐条消费、播完移除」，不是整队定时清空。
#       播空即灭，所以唯一可行路径是高频巡检、空了立刻补回来。
# v3 改动：巡检 1s -> 0.3s；状态查询降频到每 3 秒；断口用毫秒计量。
# v4 改动：carplay 服务自动切换（插枪停、拔枪启）。
# v5 改动：切换条件改为"充电中停、充满/拔枪启"；日志超 256KB 自截断。
# v6 改动：插枪判定同时看 GbtAc 与 GbtDc（快充也要停服务）。
# v7 改动：投灯不再区分交直流，快充同样补投（实测快充复用同一套 39~44 呼吸条）。
# v8 改动：档位公式改为 floor(SoC*6/100)+1（实测原厂在 50.0% 就用 4 格，ceil 会少一格）；补 1 格档 39。
# v10 修正：trap 显式退出（kill 才真的能停）
# v9 改动：清掉队列里的旧档位条目（否则播完当前档会回落上一档）；
#           清理仅限电量灯 UUID 白名单，不碰其它应用投的条目。
# 行为：不投 engine_off、不碰 name=15（导航）及其它应用的条目。
# ============================================================

DIR=/data/soc_probe
LOG=$DIR/keep.log
PIDF=$DIR/keep.pid
SL='http://[fd53:7cb8:383:3::73]:49520/smartlight'
CM='http://[fd53:7cb8:383:3::106]:29738/ChargingManagementCore'
SVC=smartlight-carplay.service   # 插枪停、拔枪启（它每 2 秒投灯效，会顶掉电量灯）

P39=85589969-4645-5c17-9fc1-199322af7d29   # 1 格
P40=5cb4a37e-dcc6-561a-bb27-4c6edb52cfa3   # 2 格
P41=6c4061c0-5c03-56c1-95de-d2b0e58c13f3   # 3 格
P42=438eb0c2-ddd7-5743-9144-057e71f8b027   # 4 格
P43=39b8882b-834c-5408-a05d-a086ed920002   # 5 格
P44=5dad5f4c-5c7f-5f1d-a703-5e8eb8db7121   # 6 格

# 电量灯全部 purpose UUID（呼吸档 39~44 + 静态档 33~38 / 47）
# 只用来识别"这是电量灯条目"，清理旧档时绝不碰其它应用投的条目
SOCUUID="85589969-4645-5c17-9fc1-199322af7d29 5cb4a37e-dcc6-561a-bb27-4c6edb52cfa3
6c4061c0-5c03-56c1-95de-d2b0e58c13f3 438eb0c2-ddd7-5743-9144-057e71f8b027
39b8882b-834c-5408-a05d-a086ed920002 5dad5f4c-5c7f-5f1d-a703-5e8eb8db7121
2f0f9253-6fcb-55ba-863e-0f4395dde970 2d95da9c-5a74-52e8-9f9d-d44799287f27
4e27a95a-7e2f-538c-9dde-e77fe77225a8 aa9b916f-09d2-5967-ae2a-d108cb0ac120
a2b31505-03ed-51f9-8f98-577ce115790b ed908b2c-4d20-5b22-8609-0389ca7047f6
450b53db-ab98-5d03-90c7-ddb404bc5fd8"

INTERVAL=1       # 队列巡检间隔（秒），按用户要求保持 1 秒
STATE_EVERY=5    # 每 5 轮（约 5 秒）查一次插枪/充电/SoC，让每轮只剩 1 次请求
MINGAP_MS=2000   # 两次投放最小间隔，仅防重复提交

log() { echo "$(date +%H:%M:%S) $*" >> "$LOG"; }
mill() { date +%s%3N; }

# ---- 单实例保护：PID 文件 + /proc 兜底扫描 ----
# 注意：只删自己的 PID 文件，否则"被挡掉而退出"的实例会把存活实例的 pidfile 删掉，
#       导致下一次启动时保护完全失效（这个坑已经踩过一次）。
if [ -f "$PIDF" ]; then
    old=$(cat "$PIDF" 2>/dev/null)
    if [ -n "$old" ] && [ -r "/proc/$old/cmdline" ]; then
        oc=$(tr '\0' ' ' < "/proc/$old/cmdline" 2>/dev/null)
        case "$oc" in
            *soc_keep.sh*) log "已有实例 pid=$old（pidfile），本实例退出"; exit 0 ;;
        esac
    fi
fi
me=$$
for p in /proc/[0-9]*/cmdline; do
    [ -r "$p" ] || continue
    pid=${p#/proc/}; pid=${pid%/cmdline}
    [ "$pid" = "$me" ] && continue
    c=$(tr '\0' ' ' < "$p" 2>/dev/null)
    case "$c" in
        "sh $DIR/soc_keep.sh "*) log "扫到已有实例 pid=$pid，本实例退出"; exit 0 ;;
    esac
done
echo $$ > "$PIDF"
# v10 修正：sh 对 INT/TERM 的 trap 执行完会继续跑，必须显式 exit，
#           否则 kill 只会删掉 pidfile、进程依然活着（rollback stop 会失败）。
cleanup() { [ "$(cat "$PIDF" 2>/dev/null)" = "$$" ] && rm -f "$PIDF"; }
trap cleanup EXIT
trap 'cleanup; exit 0' INT TERM

# 自检：purpose ID 是否还对得上（换固件后 ID 变了就停手，不乱投）
chk=$(curl -s -m 4 "$SL/purposes/$P41" | sed -n 's/.*"name":"\([0-9]*\)".*/\1/p')
if [ "$chk" != "41" ]; then
    log "!! 自检失败：P41 返回 name=$chk，ID 可能已变，退出"
    exit 1
fi

log "==== start v9 (交直流通用, floor+1, 旧档清理)"

pick() {
    soc=$1
    bars=$(awk -v s="$soc" 'BEGIN{b=int(s*6/100)+1; if (b<1) b=1; if (b>6) b=6; print b}')
    case "$bars" in
        1) echo "39 $P39" ;;
        2) echo "40 $P40" ;;
        3) echo "41 $P41" ;;
        4) echo "42 $P42" ;;
        5) echo "43 $P43" ;;
        6) echo "44 $P44" ;;
    esac
}

lastpost=0
curtarget=""
soc=""
ac=""
dcp=""
plugged=""
cst=""
tick=0
svcstate=""
charging=0

while :; do
    now=$(mill)

    # ---- 状态每 5 秒才查一次（这三项不是每轮都必须）----
    if [ $((tick % STATE_EVERY)) -eq 0 ]; then
        plugs=$(curl -s -m 2 "$CM/chargingPlugs/" | sed 's/{"flapLockState"/\n&/g')
        ac=$(echo "$plugs" | sed -n 's/.*"plugConnectionState":"\([^"]*\)".*"plugType":"GbtAc".*/\1/p')
        dcp=$(echo "$plugs" | sed -n 's/.*"plugConnectionState":"\([^"]*\)".*"plugType":"GbtDc".*/\1/p')
        cst=$(curl -s -m 2 "$CM/chargingProcessInformation" | sed -n 's/.*"currentChargeState":"\([^"]*\)".*/\1/p')
        # 任一枪插上（交流慢充 GbtAc / 直流快充 GbtDc）都算"已插枪"
        plugged=""
        if [ "$ac" = "connected" ] || [ "$dcp" = "connected" ]; then plugged=1; fi
        case "$cst" in charging*) ;; *) soc="" ;; esac
        if [ "$plugged" = "1" ] && case "$cst" in charging*) true ;; *) false ;; esac; then
            soc=$(curl -s -m 2 "$CM/valueIndications/" | sed 's/},{/}\n{/g' \
                  | sed -n 's/.*"currentValue":\([-0-9.]*\).*"type":"chargingProcessInformationCurrentSoc".*/\1/p' | head -1)
        fi

        # ---- carplay 服务自动切换：充电中停、其它情况启 ----
        # 该服务每 2 秒投一次灯效并清队列，充电期间留着会顶掉电量灯；
        # 充满或拔枪后恢复，原车灯光联动照常工作。
        # 注意：交流枪(GbtAc)和直流快充枪(GbtDc)任一插上都算"插枪"，
        #       否则快充时该服务会继续投它自己的灯，盖掉原厂快充灯效。
        want=""; why=""
        if [ "$ac" = "connected" ] || [ "$dcp" = "connected" ]; then
            if [ -n "$cst" ]; then
                case "$cst" in
                    charging*) want=stop;  why="充电中 -> stop $SVC（避免顶掉电量灯）" ;;
                    *)         want=start; why="充电结束 -> start $SVC（恢复原车灯光联动）" ;;
                esac
            fi   # cst 为空 = 充电态未知，不动作，避免误启/误停
        elif [ "$ac" = "disconnected" ] || [ "$dcp" = "disconnected" ]; then
            want=start; why="拔枪 -> start $SVC（恢复原车灯光联动）"
        fi
        if [ -n "$want" ] && [ "$svcstate" != "$want" ]; then
            systemctl "$want" "$SVC" 2>/dev/null
            svcstate=$want
            log "$why"
        fi

        charging=0
        case "$cst" in charging*) charging=1 ;; esac
    fi
    tick=$((tick+1))

    if [ "$plugged" = "1" ] && [ "$charging" = "1" ] && [ -n "$soc" ]; then
        set -- $(pick "$soc")
        tname=$1; turi=$2
        if [ "$tname" != "$curtarget" ]; then
            curtarget=$tname
            log "目标档 -> $tname (soc=$soc)"
        fi

        # ---- 每轮必查队列（只有 9ms，很轻）----
        qraw=$(curl -s -m 1 "$SL/queuedpurposes/")
        qn=$(echo "$qraw" | grep -o '"name":"[0-9]*"' | sed 's/"name":"//;s/"//' | tr '\n' ' ')
        has=0
        for x in $qn; do [ "$x" = "$tname" ] && has=1; done

        if [ "$has" = "1" ]; then
            seen=$now
        else
            gap=$((now - ${seen:-$now}))
            if [ $((now - lastpost)) -ge "$MINGAP_MS" ]; then
                code=$(curl -s -m 2 -o /dev/null -w '%{http_code}' -X POST -H 'Content-Type: application/json' \
                       -d "{\"name\":\"$tname\",\"purpose\":\"/smartlight/purposes/$turi\"}" "$SL/queuedpurposes/")
                lastpost=$(mill)
                log "RECOVER -> 补投 $tname (http=$code, 检测断口=${gap}ms, soc=$soc)"
            fi
        fi

        # ---- 清掉队列里的"旧档位"条目 ----
        # 队列是逐条消费、播完移除（不是整队定时清空），旧档位排在后面会被接着播，
        # 灯就会从当前档回落上一档。只删白名单内的电量灯 purpose，绝不碰别的应用投的条目。
        echo "$qraw" | grep -o '{"id":"[^"]*","name":"[0-9]*","purpose":{"id":"[^"]*"' \
        | sed 's/{"id":"\([^"]*\)","name":"\([0-9]*\)","purpose":{"id":"\([^"]*\)"/\1 \2 \3/' \
        | while read -r eid enm epid; do
            [ -n "$eid" ] || continue
            [ "$enm" = "$tname" ] && continue
            hit=0
            for u in $SOCUUID; do [ "$u" = "$epid" ] && hit=1; done
            [ "$hit" = "1" ] || continue
            dcode=$(curl -s -m 2 -o /dev/null -w '%{http_code}' -X DELETE "$SL/queuedpurposes/$eid")
            log "CLEAN -> 删旧档 $enm (http=$dcode, 当前档=$tname)"
        done
    else
        curtarget=""; seen=""
    fi

    # ---- 日志自截断：超过 256KB 只保留最后 1500 行（约 5 天的记录），防止无限增长 ----
    if [ $((tick % 300)) -eq 0 ] && [ -f "$LOG" ] && [ "$(wc -c < "$LOG")" -ge 262144 ]; then
        tail -1500 "$LOG" > "$LOG.tmp" 2>/dev/null && mv -f "$LOG.tmp" "$LOG"
    fi

    sleep $INTERVAL
done
