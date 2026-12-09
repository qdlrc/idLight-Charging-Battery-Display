#!/bin/sh
# ============================================================
# 开机自启入口（安装位置：/data/soc_probe/autostart.sh）
# 由 /lge/app_rw/ssh/smartlight-agl/autostart.sh 在开机时调用：
#   [ -f /data/soc_probe/autostart.sh ] && ( sleep 8; sh /data/soc_probe/autostart.sh ) >/dev/null 2>&1 &
#
# v2：同时拉起两个守护
#   soc_keep.sh     充电全程呼吸电量灯（插枪时）
#   soc_welcome.sh  迎宾电量条（解安全带/落座时亮 5 秒静态档）
# 两者互不干扰：soc_welcome 只要看到插枪就完全不动。
#
# 关闭自启（任选其一，都不需要碰原厂文件）：
#   1) mv /data/soc_probe/autostart.sh /data/soc_probe/autostart.sh.off
#      调用方的 [ -f ] 判断立刻失效
#   2) touch /data/soc_probe/autostart.off
#      本脚本自己看到标记就退出（留着文件方便随时恢复）
# 只关迎宾、保留充电灯：touch /data/soc_probe/welcome.off
# ============================================================

DIR=/data/soc_probe

# 总开关
[ -f "$DIR/autostart.off" ] && exit 0

# start_one <脚本名> <pid文件名>
# 脚本不在就跳过；已经在跑就不重复启动（脚本内部也有单实例保护）
start_one() {
    s=$1; pf=$2
    [ -f "$DIR/$s" ] || return 0
    if [ -f "$DIR/$pf" ]; then
        p=$(cat "$DIR/$pf" 2>/dev/null)
        if [ -n "$p" ] && [ -r "/proc/$p/cmdline" ]; then
            case "$(tr '\0' ' ' < "/proc/$p/cmdline" 2>/dev/null)" in
                *"$s"*) return 0 ;;
            esac
        fi
    fi
    setsid nohup sh "$DIR/$s" </dev/null >/dev/null 2>&1 &
    return 0
}

# 每次真开机都清掉引导标记，让 soc_welcome 允许补亮一次
rm -f "$DIR/bootshown"

start_one soc_keep.sh keep.pid
start_one soc_welcome.sh welcome.pid

# 标定用（默认关闭）：有 sig_probe.on 标记时，开机自动记录一遍车辆信号
[ -f "$DIR/sig_probe.on" ] && setsid nohup sh "$DIR/sig_probe.sh" 600 </dev/null >/dev/null 2>&1 &

exit 0
