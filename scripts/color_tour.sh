#!/bin/sh
# 灯光精灵「颜色巡展」：按类别挑 22 个代表档位依次点亮，用于人眼确认灯带到底能出几种颜色。
# 只读 purposes、只投队列，不改任何原厂数据。
# 用法：sh color_tour.sh [每档亮几秒，默认 2]

SL="http://[fd53:7cb8:383:3::73]:49520/smartlight"
U0=ea2d4bdb-7f37-5a43-9e21-64f3049ffa29     # standby（关灯）
OUT=/data/soc_probe/color_tour.log
HOLD=${1:-2}

post() {
    curl -s -D - -o /dev/null -m 3 -X POST -H 'Content-Type: application/json' \
         -d "{\"name\":\"$1\",\"purpose\":\"/smartlight/purposes/$2\"}" \
         "$SL/queuedpurposes/" | tr -d '\r' | sed -n 's/^[Ll]ocation: *//p'
}
del() { curl -s -o /dev/null -m 2 -X DELETE "$SL/queuedpurposes/$1"; }
qmap() {
    curl -s -m 2 "$SL/queuedpurposes/" | tr -d '\n' | sed 's/{"id"/\n{"id"/g' \
    | sed -n 's/^.*"id":"\([^"]*\)","name":"\([^"]*\)".*/\1 \2/p'
}
# 关灯：投 standby 让它渲染一帧暗屏，再删掉，避免灯带锁住上一帧
off() {
    lo=$(post 0 "$U0"); oid=${lo##*/}
    sleep 1
    del "$oid"
}

: > "$OUT"
echo "==== tour start $(date +%H:%M:%S) HOLD=$HOLD" >> "$OUT"

i=0
for n in 0 2 3 16 8 15 19 22 28 31 45 47 54 32 56 58 66 68 60 61 55 59; do
    case $n in
        0)  U=ea2d4bdb-7f37-5a43-9e21-64f3049ffa29 ; desc="standby 待机" ;;
        2)  U=c39ce753-b505-52bf-b5aa-196f97fe72ae ; desc="engine_on 上电" ;;
        3)  U=7b231bfd-4c27-52e3-90dc-70c9dca820cb ; desc="prepare_fault 故障预备" ;;
        16) U=ee30bcda-bd25-5fda-b8c6-95d299a87d75 ; desc="brake_warning 刹车预警" ;;
        8)  U=2955eb6b-1a87-5352-a3e1-839289518023 ; desc="nav_lane left 车道左" ;;
        15) U=8621453b-a2c1-5819-8869-16082fe79c6c ; desc="nav_turn left 转弯左" ;;
        19) U=9dd0a649-2416-52c3-9eb1-e40aa6a7f6a7 ; desc="assistant activation 唤醒" ;;
        22) U=ed8e0ed2-3bf6-5555-ae2f-804c30e4ebff ; desc="assistant think 思考" ;;
        28) U=04b6de3b-eb68-5af0-8af2-2c08508e1e62 ; desc="assistant speak 说话(右侧)" ;;
        31) U=aac14739-bb19-5a8d-baf2-38d2e71bb6dd ; desc="incoming_call 来电" ;;
        45) U=380dff14-3fd1-5357-b524-a0a75654c5dd ; desc="configuration 设置" ;;
        47) U=450b53db-ab98-5d03-90c7-ddb404bc5fd8 ; desc="SOC 0格 低电量" ;;
        54) U=dc9df7a3-174e-5a0d-a513-25e5270cfdc9 ; desc="turtlemode red 跛行红" ;;
        32) U=55a53ccd-81c5-5e74-bcd9-8ebb49cb6746 ; desc="turtlemode yellow 跛行黄" ;;
        56) U=d3b3b44e-30a2-574d-99df-785fd1eb4eca ; desc="HoD info 手扶方向盘提示" ;;
        58) U=12522bdd-a779-511b-a3f3-04b10444dfda ; desc="HoD critical 紧急" ;;
        66) U=61320916-e6d7-5f93-a603-f39efbd39d5f ; desc="DFB prewarn CIL 预碰撞" ;;
        68) U=2658a4b9-4992-57e3-9976-88acd3a418b6 ; desc="DFB block 制动" ;;
        60) U=b71063bf-ca21-5481-a41a-a7f02c175adb ; desc="LGW red 变道警示红" ;;
        61) U=3734b6aa-318e-5eae-a400-e2cc6d57932a ; desc="LGW yellow 变道警示黄" ;;
        55) U=3a6512ca-af11-5ce5-b2ec-b0ff3e14ab5e ; desc="ACC 自适应巡航" ;;
        59) U=fe33e60d-d087-5d06-b93c-453dafc1323e ; desc="PEA 泊车辅助" ;;
        *)  continue ;;
    esac

    # 播之前清空队列，否则排队轮不到
    for qid in $(qmap | awk '{print $1}'); do del "$qid"; done

    loc=$(post "$n" "$U"); id=${loc##*/}
    i=$((i+1))
    echo "$(date +%H:%M:%S) [$i/22] name=$n $desc" >> "$OUT"
    sleep "$HOLD"
    del "$id"
    off
done

for qid in $(qmap | awk '{print $1}'); do del "$qid"; done
echo "==== tour end $(date +%H:%M:%S)" >> "$OUT"
