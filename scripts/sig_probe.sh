#!/bin/sh
# ============================================================
# sig_probe.sh —— 车辆信号变化记录器（只读，不改任何东西）
# 用途：标定「挂P / 解带 / 锁车 / 上车踩刹车」对应的原始信号
#
# 采的信号（全部只读 GET，每秒一次，只记变化）：
#   spd     DisplaySpeed/speeds            velocityPrimary (km/h)
#   ready   vehicledynamics/vehicleStates  drivingReady   ON/OFF
#   ign     vehicledynamics/vehicleStates  ignition       ON/OFF
#   key     vehicledynamics/vehicleStates  keyContact     ON/OFF
#   epb     vehicledynamics/vehicleStates  parkBrake      ON/OFF
#   doorFL  vehicledynamics/doorsStatus    frontLeft      isOpen
#   user    vehicledynamics/userPresence   userState
#   pwr     vehicledynamics/powermanagement powerstates
#   belt    safetybeltwarning/seats        driverSide state
#   c15     ClampControl/clamps            Clamp15
#   still   drivingstate/vehicleDynamics   vehicleIsStandingStill
# ============================================================
OUT=/data/soc_probe/sig_probe.log
VD='http://[fd53:7cb8:383:3::73]:49525/vehicledynamics'
SP='http://[fd53:7cb8:383:3::73]:29721/DisplaySpeed/speeds/'
BELT='http://[fd53:7cb8:383:3::73]:49565/safetybeltwarning/seats/'
CL='http://[fd53:7cb8:383:3::8:10]:29709/ClampControl/clamps'
DY='http://[::1]:49207/drivingstate/vehicleDynamics/'
N=${1:-1200}
INTERVAL=3   # 低频：每 3 秒一轮、每轮 5 个接口（高频会把 weston 拖死，屏幕闪）

# 把一行 JSON 拆成"每个对象一行"，方便 grep
split_obj() { tr -d '\n' | sed 's/{"id"/\n{"id"/g; s/{"columnNumber"/\n{"columnNumber"/g; s/{"currentValue"/\n{"currentValue"/g'; }

snap() {
    vd=$(curl -s -m 2 "$VD/vehicleStates/" | split_obj)
    rdy=$(echo "$vd" | grep '"name":"drivingReady"'   | sed -n 's/.*"switchValue":"\([^"]*\)".*/\1/p')
    ign=$(echo "$vd" | grep '"name":"ignition"'       | sed -n 's/.*"switchValue":"\([^"]*\)".*/\1/p')
    key=$(echo "$vd" | grep '"name":"keyContact"'     | sed -n 's/.*"switchValue":"\([^"]*\)".*/\1/p')
    epb=$(echo "$vd" | grep '"name":"parkBrake"'      | sed -n 's/.*"switchValue":"\([^"]*\)".*/\1/p')
    fl=$(curl -s -m 2 "$VD/doorsStatus/" | split_obj | grep '"name":"frontLeft"' | sed -n 's/.*"isOpen":\([a-z]*\).*/\1/p' | head -1)
    us=$(curl -s -m 2 "$VD/userPresence/"   | sed -n 's/.*"userState":"\([^"]*\)".*/\1/p' | head -1)
    pw=$(curl -s -m 2 "$VD/powermanagement/"| sed -n 's/.*"powerstates":"\([^"]*\)".*/\1/p' | head -1)
    bl=$(curl -s -m 2 "$BELT" | split_obj | grep '"type":"driverSide"' | sed -n 's/.*"state":"\([^"]*\)".*/\1/p' | head -1)
    echo "ready=$rdy ign=$ign key=$key epb=$epb belt=$bl user=$us doorFL=$fl pwr=$pw"
}

i=0; last=""
echo "==== start $(date +%H:%M:%S) N=$N INT=$INTERVAL" >> "$OUT"
while [ $i -lt "$N" ]; do
    cur=$(snap)
    if [ "$cur" != "$last" ]; then
        echo "$(date +%H:%M:%S) $cur" >> "$OUT"
        last="$cur"
    fi
    i=$((i+1))
    sleep "$INTERVAL"
done
echo "==== end $(date +%H:%M:%S)" >> "$OUT"
