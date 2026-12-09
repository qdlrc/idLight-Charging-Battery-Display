# 大众 MEB 车机：让充电灯带「全程呼吸」

原厂插枪后绿灯呼吸 **113 秒**就灭，之后一路黑着。这套东西每秒看一眼灯效队列，空了就补回去——**全程呼吸到拔枪**。

顺带解决另外两件事：**上车亮 5 秒的电量条**、**把绿色合成任意颜色**。

只操作灯效队列，不改固件、不写标定、不装 App、不联网。在 VW MEB（`VW310/6 CS`，ID. 系列同代）实测：慢充 + 快充各一轮、SoC 5%→87% 全档位穿越、6 次真实重启。

---

## 效果

| 场景 | 原厂行为 | 改造后 |
|---|---|---|
| 慢充插枪 | 绿灯呼吸约 113 秒后灭，之后全黑 | **全程呼吸**，直到拔枪 |
| 快充插枪 | 同上，91~118 秒后灭 | **全程呼吸** |
| 电量上升 | 6 档跳变（跳变本身是准的） | 一样，但**跳变不中断** |
| 拔枪 | 静态电量条 59 秒 | 不变（这段我们不管） |
| 车机重启 | — | **19 秒后自动接管** |
| 充满 / 停止充电 | — | 自动把 CarPlay 灯光联动放回去 |
| 上车 / 按 P / 解安全带 | 无 | 亮 **5 秒静态电量条**，看一眼就走 |

**三条做不到**（硬限制，不是没做）：

1. **改段数**——`purposes` 是只读资源，段数写死在预渲染动画里，只有 6 档（每档 16.7%）。
2. **只用现成 purpose 改颜色**——动画素材是固件里的，要做别的颜色只能改影片包（见第 3 节）。
3. **零断口**——队列空到补上有约 1 秒物理延迟（实测 1016~1091 ms）。落在呼吸暗相无感，落在亮峰会看到"暗一下"。

---

## 快速开始

```bash
git clone https://github.com/qdlrc/idLight-Charging-Battery-Display.git
cd idLight-Charging-Battery-Display
```

### 1. 换掉你自己的 IP 和 UUID

脚本里所有 `fd53:7cb8:383:3::73`（灯光服务）、`fd53:7cb8:383:3::106`（充电服务）和 `6c4061c0-…` 这类 UUID 都来自我这台车，**必须换成你的**，改完确认替换干净：

```bash
grep -rn "fd53:7cb8:383:3::" scripts/
```

> UUID 会随固件变。`soc_keep.sh` 启动时会先 `GET purposes/<P41>` 校验 `name` 是否还等于 `41`，不符就打印 `!! 自检失败` 并退出——**宁可不动，也不乱投**。

### 2. 传脚本 + 前台试跑

```bash
scp -r scripts tools root@<车机IP>:/data/soc_probe/
ssh root@<车机IP> "sh -n /data/soc_probe/scripts/soc_keep.sh && sh /data/soc_probe/scripts/soc_keep.sh"
ssh root@<车机IP> "tail -f /data/soc_probe/keep.log"
```

日志出现 `目标档 -> 41`、`RECOVER -> 补投 41` 就是成功。

### 3. 装开机自启

挂在**原厂钩子末尾**（只加一行，原文件不动）：

```bash
ssh root@<车机IP> "grep -q soc_probe /lge/app_rw/ssh/smartlight-agl/autostart.sh || \
  echo '[ -f /data/soc_probe/autostart.sh ] && ( sleep 8; sh /data/soc_probe/autostart.sh ) >/dev/null 2>&1 &' \
  >> /lge/app_rw/ssh/smartlight-agl/autostart.sh"
ssh root@<车机IP> "sh -n /lge/app_rw/ssh/smartlight-agl/autostart.sh && tail -3 /lge/app_rw/ssh/smartlight-agl/autostart.sh"
```

> 这个钩子同时负责拉起 `sshd`。**加行前先备份**，改完一定要 `sh -n` 语法检查；插错位置会把 SSH 一起带走（另一套灯光项目在这上面翻过车）。

### 4. 出事就回滚

```bash
sh /data/soc_probe/rollback.sh status          # 看状态
sh /data/soc_probe/rollback.sh stop            # 3 秒恢复原厂
sh /data/soc_probe/rollback.sh autostart-off   # 下次开机不启动
sh /data/soc_probe/rollback.sh restore         # 彻底卸载
```

细节、标定过程、20 条踩坑在 **[docs/完整教程.md](docs/完整教程.md)**（68 KB，都是实测值）。

---

## 原理：一句话

> 原厂的充电灯效是**一次性请求**，投进队列，播完就移除。队列空了灯就灭。
> 我们做的事：**每秒看一眼队列，空了就把它补回去。**

除此之外的正事只有一件——**看清原厂怎么投的**。

### 队列实测

| 类型 | 类别 | 时长 | 呼吸 |
|---|---|---|---|
| 充电呼吸条（绿） | `SOC+Status` | **113 秒** | 是 |
| 静态电量条（绿） | `SOC` | **59 秒** | 否 |

三轮独立实测零误差，而且**灭灯与充电状态无关**——灭灯那刻枪还插着、功率正常、SoC 没变，纯粹是队列播空了。

队列是**逐条消费**（一条播完才播下一条），不是整队定时清空。所以：

| 方案 | 结果 |
|---|---|
| 一次投 6 条想排 10 分钟 | ❌ 2 秒后整队被清（原厂 session 在管） |
| 按 85/60 秒周期续投 | ❌ 到期一起消失，赶不上 |
| **空队列即补**（每秒查，空了投 1 条） | ✅ 断口 ≤1 秒 |
| 投一条低档位当"垫子" | ❌ 播放器**后进先出**，新投的立刻接管，格数反而变了 |

`后进先出` 这条很反直觉：这个播放器不看 priority，**不能垫**。

还有一条来自原厂代码注释：

```
# Values below --interval 2 or --hold 3 may cause display flicker.
```

所以**只在队列里没有目标档时才投**，绝不每轮都投。正常情况每秒 1 次 GET（9 ms），只在断口那一下才 POST。

---

## 三个功能

### 1. 充电全程呼吸 · `scripts/soc_keep.sh`

| 项 | 做法 |
|---|---|
| 档位公式 | `floor(SoC × 6 / 100) + 1`，夹 1~6（`50.0%` 实测原厂就用 4 格，`ceil` 会少一格） |
| 呼吸档 | `39`(1格) `40`(2) `41`(3) `42`(4) `43`(5) `44`(6) |
| 插枪判定 | `plugConnectionState=connected`，**`GbtAc` 与 `GbtDc` 都要看**（快充也要接管） |
| 充电态 | `currentChargeState` = `charging*` |
| 抢显示的服务 | `smartlight-carplay.service` 每 2 秒投一次灯效并清队列 → 充电中停它，充满/拔枪恢复 |
| 巡检 | 队列 1 秒；插枪/充电态/SoC 每 5 秒（每轮只剩 1 个请求） |
| 清旧档 | 档位跳变后删掉队列里的旧档，否则播完会**回落上一档**；只删电量灯 UUID 白名单，不碰别的应用 |
| 日志 | 超过 256 KB 自动截断，留最后 1500 行 |
| 开销 | 内存 2.1 MB、1 线程、单核 0.15% CPU |

### 2. 迎宾 5 秒电量条 · `scripts/soc_welcome.sh`

熄火上车、按 P、解安全带时亮一条**静态**电量条 5 秒，然后自己灭。

| 触发 | 判定 | 真实动作 |
|---|---|---|
| `park` | `drivingReady` 由 `ON` 变非 `ON` | 档位在 D/B/R 时按 P |
| `belt_off` | `isFastent` → `isNotFastend`，且车速 ≤3，且本次真的开过车 | 停车解安全带 |
| `poweron` | `ignition` `OFF`→`ON` + 驾驶座有人 + 车机已运行 >300 秒 | 熄火状态踩刹车 |
| `boot` | 车机刚开机（`uptime`<300s）且驾驶座有人 | 锁车 4 分钟后再上车 |

参数：`HOLD=5` / `COOL=15` / `INTERVAL=2` / `WARM=45`（启动预热）。

**为什么"落座就亮"是错的**：落座亮 5 秒时人还在调座椅、系安全带，抬头看已经灭了；随后踩刹车不亮，用户以为坏了。原话是"第一次踩刹车亮了，第二次不亮"。所以改成**踩刹车才亮**。

三个必加的闸门：`seen_ready`（本次行程真开过车，否则上车必误闪）、插枪让位（不给原厂充电灯效添乱）、队列非空/正在播任何东西让位（导航、语音、CarPlay 优先）。

### 3. 把绿色合成任意颜色 · `tools/make_blue.py`

灯带是全彩 RGB——证据是原厂同一套灯珠能出 86° 绿（`33`~`38`）也能出 14° 红（`47`）。

影片包 `/lge/app_ro/sl_ivi/movies/movieBundle.bin`（**1,550,385 字节**，魔数 `MBTFEBSL`）：

| 结构 | 内容 |
|---|---|
| 头部 | 38 个效果 × 6 个车型组，片段头 24 字节 |
| 段 | `48 00 <cnt u16>` + `cnt × 4` 字节 |
| 每颗灯珠 | 4 字节 = **(H, S, V, A)** |
| 格数实现 | 靠 `cnt`（点亮灯珠数）：**12 / 20 / 29 / 42 / 51 / 58 = 1~6 格**，不是靠颜色区分 |
| 原厂绿 | H=61（86°）S=242 V=224 |
| 深蓝实测 | H=170（240°）S=255 V×0.72 → `RGB(0,0,161)` = `#0000A1` |

改色规则：只动 `V>20`（真正点亮）的灯珠，改 H/S、保留 V/A，**格数和呼吸节奏不变**；**文件长度必须一字节不差**（组头存的是绝对偏移，长度变了整包错位）。

部署用 `mount --bind` 盖单文件（`/lge/app_ro` 只读，别去 remount），再重启 `sl-updater`；还原 `umount` 即可。`tools/sl_bundle.py` 解析结构、`tools/verify_hsv.py` 解码验证。

> 本车是 `VW310 CS` 组（明文）。**`VW316` 组的偏移是密文形态，改不动**；`VW310` 与 `VW310 CS` 是两个不重叠的组，选错不起作用。

---

## 服务清单（实测地址，换车要重测）

| 用途 | 服务 | 地址 | 关键字段 |
|---|---|---|---|
| 灯效 | SmartLight | `http://[灯光IP]:49520/smartlight/` | POST/DELETE `queuedpurposes/` |
| 充电 | ChargingManagementCore | `http://[充电IP]:29738/ChargingManagementCore/` | `chargingPlugs/`、`chargingProcessInformation`、`valueIndications/` |
| 车辆动力学 | vehicledynamics | `http://[灯光IP]:49525/vehicledynamics/` | `drivingReady`、`ignition`、`keyContact`、`userPresence`、`parkBrake` |
| 安全带 | safetybeltwarning | `http://[灯光IP]:49565/safetybeltwarning/seats/` | `isFastent`、`isNotFastend`（原厂就少个 e）、`isEmpty` |

投一条灯效：

```bash
curl -s -6 -i -X POST -H 'Content-Type: application/json' \
  -d '{"name":"41","purpose":"/smartlight/purposes/6c4061c0-5c03-56c1-95de-d2b0e58c13f3"}' \
  'http://[灯光IP]:49520/smartlight/queuedpurposes/'
```

`201 Created`，`Location` 头给出队列条目 id。**没有时长字段、没有循环标志、没有优先级参数**。

---

## 部署后的文件布局

```
/data/soc_probe/            ← 可写持久分区，重启不丢
├── soc_keep.sh             充电呼吸守护
├── soc_welcome.sh          迎宾电量条守护
├── autostart.sh            开机统一入口（拉起上面两个）
├── rollback.sh             回滚 / 运维
├── keep.log / welcome.log  运行日志（自截断）
└── movies/                 （可选）自定义颜色影片包
```

`autostart.sh` 还支持两个不碰原厂文件的开关：`touch /data/soc_probe/autostart.off`（全关）、`touch /data/soc_probe/welcome.off`（只关迎宾）。

---

## 验证

```bash
ssh root@<车机IP> "ps -ef | grep '[s]oc_'"
ssh root@<车机IP> "grep -E 'start|目标档|RECOVER|CLEAN' /data/soc_probe/keep.log | tail -20"
```

正常日志（实测）：

```
13:08  目标档 -> 42 (soc=50.0)      ← 50.0% 才跨档，旧公式会算错
13:20  RECOVER -> 补投 43 (检测断口=1017ms)
13:31  RECOVER -> 补投 44 (检测断口=1024ms)
```

迎宾四个动作分别应该出现：`SHOW park(按P停车)` / `SHOW belt_off(解安全带 spd=0)` / `SHOW poweron(上车踩刹车)` / `SHOW boot(...)`。

---

## 踩坑（挑最狠的 10 条，共 20 条在教程里）

| 现象 | 原因与解法 |
|---|---|
| `pkill -f 脚本名` 把 SSH 自己杀了 |  ssh 命令行里含同样的字符串，被模式匹配到。**按 PID 杀** |
| 删了队列条目灯还亮着 | 删条目 ≠ 关灯，灯会锁在最后一帧。**先投 `standby`(0) 播 2 秒再删** |
| 中控 + 仪表两个屏一起闪 | 轮询别超 2 秒 2 个请求。实测 10 请求/秒把 weston 顶到 106% CPU |
| 5 格"掉回" 4 格 | 队列里还堆着旧档，播完当前档会接着播旧档。**按白名单清旧档** |
| 投了"垫子"反而变格数 | 播放器后进先出，不看 priority，不能垫 |
| 闪屏 | 间隔 <2 秒连续投。只在队列无目标档时投 |
| `systemctl restart sl-updater` 后灯全黑 | `restart` 只重启 bash，`SmartLightUpdater` 子进程还活着，新实例报 `already running` 后退出。**先 stop 再按 PID 杀子进程** |
| 改影片包"没生效" | `/lge/app_ro` 只读，且改完没重启播放器。用 `mount --bind` + 重启 |
| 改了包灯全乱 | 长度变了，组头绝对偏移全错。**改前后字节数必须相同** |
| `purposes` 列表拉不全 | 分页陷阱，直接 GET 只给一页。要逐页拉或用 `data/purposes_all.json` 对照 |

---

## 风险与边界

- **会修改车机上一个系统文件**（开机钩子 `/lge/app_rw/ssh/smartlight-agl/autostart.sh` 末尾加 1 行），有备份、3 秒可回滚，但不是零风险。
- 需要 **root SSH**。理论上可能影响保修，是否影响取决于你的经销商，本文不评判。
- 依赖车内服务的**内部 HTTP 接口**，固件升级可能让整套失效；脚本有自检，失效会自动退出不乱投。
- 灯效队列是**内存态**，重启即清空，不会留下残留灯效。
- 段数、动效素材都不能改（只读预渲染资源），唯一能自己合成的是颜色（第 3 节）。
- `ID.Light` 是共享资源，车机按优先级仲裁。充电灯效优先级中等，遇到 HoD / 紧急接管会被抢占，属正常。
- **参数不要照抄**（附录 B 是我这台车的值）：`59` 分位的信号、`GbtAc/GbtDc` 的字段名、`purposes` 的 UUID，每台车、每个固件都要自己验一遍。

---

## 文件说明

```
idLight-Charging-Battery-Display/
├── README.md                    本文档
├── LICENSE                      MIT
├── docs/
│   └── 完整教程.md              68 KB 全流程：原理 / 标定 / 脚本 / 自启 / 验证 / 20 条踩坑
├── scripts/                     车机端脚本（拷到 /data/soc_probe/ 执行）
│   ├── soc_keep.sh              充电全程呼吸守护（队列巡检 + 补投 + 清旧档）
│   ├── soc_welcome.sh           迎宾 5 秒电量条守护（park/belt_off/poweron/boot）
│   ├── autostart.sh             开机统一入口（拉起上面两个，带开关标记）
│   ├── rollback.sh              回滚 / 运维（status/stop/restore/autostart-off…）
│   ├── soc_probe.sh             纯只读记录器：原厂插枪→呼吸→灭→拔枪全过程
│   ├── sig_probe.sh             信号标定器：P/解带/锁车/踩刹车对应的原始信号
│   ├── event_probe.sh           只读侦察器：熄火/开门/落座的可用信号
│   └── color_tour.sh            颜色巡展：22 档轮流点亮，人眼确认灯带能出几种色
├── tools/                       本地电脑运行
│   ├── sl_bundle.py             movieBundle.bin 结构解析（只读）
│   ├── make_blue.py             生成自定义颜色影片包（改 H_BLUE 即可换色）
│   ├── verify_hsv.py            HSV888 假设验证，解成 RGB 看是否合理
│   └── color_uuid.txt           实测 purpose 编号 → UUID 对照表
└── data/
    └── purposes_all.json        全部 purpose（含类别/优先级/UUID），25 KB
```

**未收录**：原厂 `movieBundle.bin`（1.5 MB 固件资源，请自己从车上 `base64` 拉回）、`backup/`（原厂钩子与各版本快照，含本车私有信息）。教程第 13 节写了怎么拉、怎么核对 md5。

---

## 许可与免责

MIT。供技术参考。

修改车辆电子系统存在风险，请自行评估；生产 / 运营 / 租赁车辆请先获得授权。作者不对任何直接或间接损失负责。

教程里所有数字都来自一台真实车的实测，**不是估算**——但也只代表那台车。换车请重新量一遍：`scripts/soc_probe.sh` 和 `sig_probe.sh` 就是为此准备的。

> **不要猜，去量。**
