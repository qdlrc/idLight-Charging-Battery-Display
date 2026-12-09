#!/bin/sh
# ============================================================
# 回滚 / 运维工具（安装位置：/data/soc_probe/rollback.sh）
#   v2：同时管理 soc_keep（充电呼吸电量灯）和 soc_welcome（迎宾 5 秒电量条）
#
# 用法：sh /data/soc_probe/rollback.sh [命令]
#   status          查看当前状态（默认）
#   stop            立即停两个守护 + 恢复 CarPlay 服务（约 3 秒回原厂）
#   start           重新启动两个守护
#   autostart-off   关闭开机自启（下次开机不启动，原厂文件不动）
#   autostart-on    重新开启开机自启
#   restore         还原原厂开机钩子（彻底卸载，之后需手动启动）
#   backup          把当前所有文件备份一份到 backup/（带时间戳）
#   welcome-off     只关迎宾电量条（保留充电电量灯）
#   welcome-on      重新打开迎宾电量条
# ============================================================

DIR=/data/soc_probe
BAK=$DIR/backup
SVC=smartlight-carplay.service
HOOK=/lge/app_rw/ssh/smartlight-agl/autostart.sh
SL='http://[fd53:7cb8:383:3::73]:49520/smartlight'

# pidof_one <pid文件名> <脚本名>  —— 用 pidfile + /proc 校验，绝不扫命令行
pidof_one() {
    p=$(cat "$DIR/$1" 2>/dev/null)
    if [ -n "$p" ] && [ -r "/proc/$p/cmdline" ]; then
        case "$(tr '\0' ' ' < "/proc/$p/cmdline" 2>/dev/null)" in
            *"$2"*) echo "$p"; return 0 ;;
        esac
    fi
    return 1
}
pidof_keep()    { pidof_one keep.pid    soc_keep.sh; }
pidof_welcome() { pidof_one welcome.pid soc_welcome.sh; }

kill_one() {
    name=$1; pf=$2; pat=$3
    p=$(pidof_one "$pf" "$pat") || { echo "  $name 未在运行"; return; }
    kill "$p" 2>/dev/null
    sleep 2
    if [ -d "/proc/$p" ]; then kill -9 "$p" 2>/dev/null; sleep 1; fi
    if [ -d "/proc/$p" ]; then echo "  !! $name (pid=$p) 仍在，需人工 kill -9"
    else echo "  已停止 $name (pid=$p)"; fi
}
kill_keep()    { kill_one keep    keep.pid    soc_keep.sh; }
kill_welcome() { kill_one welcome welcome.pid soc_welcome.sh; }

do_status() {
    echo "===== 运行状态 ====="
    p=$(pidof_keep)    && echo "  充电灯 keep    : 运行中 (pid=$p)" || echo "  充电灯 keep    : 未运行"
    p=$(pidof_welcome) && echo "  迎宾条 welcome : 运行中 (pid=$p)" || echo "  迎宾条 welcome : 未运行"
    echo -n "  迎宾开关       : "
    [ -f "$DIR/welcome.off" ] && echo "已关闭 (welcome.off 存在)" || echo "已启用"

    echo "===== 自启与钩子 ====="
    echo -n "  开机自启       : "
    if [ -f "$DIR/autostart.off" ]; then echo "已关闭 (.off 标记存在)"
    elif [ -f "$DIR/autostart.sh" ] && grep -q 'soc_probe/autostart.sh' "$HOOK" 2>/dev/null; then echo "已启用"
    else echo "未安装"; fi
    echo -n "  原厂钩子       : "
    if [ -f "$HOOK.bak-soc" ]; then
        if [ "$(wc -c < "$HOOK" 2>/dev/null)" -gt "$(wc -c < "$HOOK.bak-soc" 2>/dev/null)" ]; then
            echo "已修改（原厂备份存在，$(wc -c < "$HOOK.bak-soc") 字节）"
        else
            echo "已还原为原厂版本"
        fi
    else echo "无备份"; fi

    echo "===== 灯带现场 ====="
    echo -n "  carplay        : "; systemctl is-active "$SVC" 2>/dev/null
    cur=$(curl -s -m 2 "$SL/players/c89df8e9-1c54-59b4-9993-5c1db7f721f8" \
        | sed -n 's/.*"currentlyPlayedPurpose":{[^}]*"name":"\([^"]*\)".*/\1/p' | head -1)
    [ -n "$cur" ] || cur="（无，灯灭）"
    echo "  当前灯         : $cur"
    echo -n "  队列条数       : "; curl -s -m 2 "$SL/queuedpurposes/" | sed 's/},{/}\n{/g' | grep -c queuePosition
    echo -n "  备份数量       : "; ls -1 "$BAK" 2>/dev/null | wc -l
}

do_backup() {
    ts=$(date +%Y%m%d-%H%M%S)
    mkdir -p "$BAK"
    for f in soc_keep.sh soc_welcome.sh autostart.sh soc_probe.sh rollback.sh; do
        [ -f "$DIR/$f" ] && cp -p "$DIR/$f" "$BAK/$f.$ts" && echo "  已备份 $f -> $f.$ts"
    done
    cp -p "$HOOK" "$BAK/hook.modified.$ts.sh" 2>/dev/null && echo "  已备份 钩子(改后) -> hook.modified.$ts.sh"
    [ -f "$HOOK.bak-soc" ] && { cp -p "$HOOK.bak-soc" "$BAK/hook.original.$ts.sh"; echo "  已备份 钩子(原厂) -> hook.original.$ts.sh"; }
    for f in soc_keep.sh soc_welcome.sh autostart.sh; do
        [ -f "$DIR/$f" ] && cp -p "$DIR/$f" "$BAK/${f%.sh}.latest.sh"
    done
    echo "  完成（latest 也同步更新）"
    echo -n "  备份目录占用: "; du -sh "$BAK" 2>/dev/null | cut -f1
}

case "$1" in
    stop)
        echo "===== 立即停止（回原厂）====="
        kill_keep
        kill_welcome
        systemctl start "$SVC" 2>/dev/null
        echo -n "  carplay 服务: "; systemctl is-active "$SVC" 2>/dev/null
        ;;
    start)
        echo "===== 启动守护 ====="
        if pidof_keep >/dev/null; then echo "  keep 已在运行"; else
            setsid nohup sh "$DIR/soc_keep.sh" </dev/null >/dev/null 2>&1 &
            sleep 3
            pidof_keep >/dev/null && echo "  keep 已启动 (pid=$(pidof_keep))" || echo "  !! keep 启动失败，看 $DIR/keep.log"
        fi
        if pidof_welcome >/dev/null; then echo "  welcome 已在运行"; else
            setsid nohup sh "$DIR/soc_welcome.sh" </dev/null >/dev/null 2>&1 &
            sleep 3
            pidof_welcome >/dev/null && echo "  welcome 已启动 (pid=$(pidof_welcome))" || echo "  !! welcome 启动失败，看 $DIR/welcome.log"
        fi
        ;;
    autostart-off)
        touch "$DIR/autostart.off"
        echo "  已关闭开机自启（下次开机两个守护都不会启动）"
        echo "  重新开启: sh $0 autostart-on"
        ;;
    autostart-on)
        rm -f "$DIR/autostart.off"
        echo "  已开启开机自启"
        ;;
    welcome-off)
        touch "$DIR/welcome.off"
        echo "  已关闭迎宾电量条（充电电量灯不受影响）"
        echo "  重新开启: sh $0 welcome-on"
        ;;
    welcome-on)
        rm -f "$DIR/welcome.off"
        echo "  已开启迎宾电量条"
        ;;
    restore)
        echo "===== 彻底卸载（还原原厂钩子）====="
        if [ -f "$HOOK.bak-soc" ]; then
            cp -p "$HOOK.bak-soc" "$HOOK" && echo "  钩子已还原为原厂版本"
            cat "$HOOK"
        else
            echo "  !! 原厂备份 $HOOK.bak-soc 不存在，未改动"; exit 1
        fi
        kill_keep
        kill_welcome
        systemctl start "$SVC" 2>/dev/null
        echo "  注意：脚本文件仍留在 $DIR，只是不再自启。"
        ;;
    backup)
        do_backup
        ;;
    status|"")
        do_status
        ;;
    *)
        echo "用法: sh $0 {status|stop|start|autostart-off|autostart-on|restore|backup|welcome-off|welcome-on}"
        exit 1
        ;;
esac
