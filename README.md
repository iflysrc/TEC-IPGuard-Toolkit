# TEC-IPGuard-Toolkit

针对 macOS 上 `TEC Guangzhou Solutions Limited`（溢信科技 IP-guard / OCular 终端管控客户端）的排查与通讯监控工具集。

- 打包日期：2026-12-15
- 适用对象：MacBookPro18,1 / macOS 15.8.1 / Apple Silicon
- 监控服务器：`ipgcore.iflytek.com` → `10.0.24.49:8237`（备用 `117.48.148.119`）

## 能力概览

- 排查：一键查看 launchd 服务（system/gui 域）、启动 plist、登录项与扩展（sfltool dumpbtm）、运行进程、到服务器的连接、系统/内核扩展、TCC 授权。
- 监控：按分钟（可 5 秒）采样代理与服务器之间的字节增量，判断每次通讯发生时间并统计间隔。
- 不修改客户端本身，纯观测；监控任务为当前用户级 LaunchAgent，卸载即恢复。

## 快速开始

```bash
cd ~/Downloads/TEC-IPGuard-Toolkit

./tec.sh inspect          # 一键排查，报告落盘到 reports/
./tec.sh watch            # 采样一次，追加到 logs/
./tec.sh summary          # 汇总通讯间隔
./tec.sh install          # 安装每 60 秒自动采样
./tec.sh status           # 查看监控任务状态与最近一条采样
./tec.sh logs             # 实时跟随今日日志
```

## 目录结构

```
TEC-IPGuard-Toolkit/
├── tec.sh                       # 统一入口（inspect/watch/loop/summary/logs/install/uninstall/status/report）
├── scripts/
│   ├── tec-inspect.sh           # 全套排查（launchd/后台项/进程/网络/kext/TCC），输出到 reports/
│   ├── tec-watch.sh             # 单次采样 / --loop [秒] 前台循环 / --summary [日志]
│   ├── install-monitor.sh       # 写入并加载 ~/Library/LaunchAgents/com.tecmon.watch.plist
│   ├── uninstall-monitor.sh     # 卸载监控 LaunchAgent
│   └── block-server.sh          # 方案 A：pf 封禁到服务器 IP（install/status/uninstall）
├── docs/
│   ├── TEC终端管控客户端排查手册.md   # 背景、组件清单、全套命令、处置建议
│   └── 操作说明-监控脚本.md           # 日志字段与脚本用法
├── logs/                        # tec-watch-YYYYMMDD.log / tec-watch-5s-YYYYMMDD.log
├── reports/                     # tec-report-YYYYmmdd-HHMMSS.txt
├── .last-sample                 # 单次采样状态（运行时生成）
└── README.md
```

## 统一入口命令

| 命令                        | 说明                                                                                         |
| --------------------------- | -------------------------------------------------------------------------------------------- |
| `./tec.sh inspect`        | 跑全套排查，同时保存报告到 `reports/`                                                      |
| `./tec.sh watch`          | 采样一次并写入当天日志                                                                       |
| `./tec.sh loop [秒]`      | 前台循环采样；`./tec.sh loop 5` 走独立的 `tec-watch-5s-<日期>.log`，状态文件也用独立一份 |
| `./tec.sh summary [日志]` | 按服务器连接字节增量统计通讯间隔（min/avg/max、逐次 gap）                                    |
| `./tec.sh logs`           | `tail -f` 当天采样日志                                                                     |
| `./tec.sh install`        | 安装/刷新 `com.tecmon.watch` LaunchAgent（每 60 秒采样，无需 sudo）                        |
| `./tec.sh uninstall`      | 卸载该 LaunchAgent                                                                           |
| `./tec.sh status`         | 查看 LaunchAgent 是否加载 + 最近一条采样                                                     |
| `./tec.sh report`         | 打印最新一份排查报告的路径                                                                   |
| `./tec.sh block install`  | (sudo) 用 pf 封禁到 `10.0.24.49`/`117.48.148.119` 的出站流量并设为开机持久          |
| `./tec.sh block status`   | 查看 pf 状态、规则与当前到服务器的连接                                                     |
| `./tec.sh block uninstall`| 完整回滚：移除 LaunchDaemon、恢复 pf.conf、删除 anchor                                     |

## 监控原理

- 到服务器的长连接由 `LAgent` 持有；`netstat -anv -p tcp` 可读取该 socket 累计 `rxbytes/txbytes`，相邻采样做差即得本周期收发增量。
- `nettop -P -L 1 -n -J bytes_in,bytes_out` 提供代理进程级字节计数（作辅助参考）。
- `sactive=1` 表示本次采样周期内与服务器有实际数据往来；`active=1` 还包括代理进程的其他流量。
- LaunchAgent 采样间隔 60 秒（分钟级精度）；要 5 秒精度用 `./tec.sh loop 5`（每次采样约耗时 1 秒，实际间隔 5–6 秒）。

## 2026-12-15 实测记录

- 5 秒精度采样 26 次（10:30:27–10:32:39），11 个采样点观测到与服务器通讯，间隔 5–26s、平均 12.1s，无超过 26s 的静默；合并相邻采样后交互间隔约 11/21/26/6/10/16/16/15 秒，表现为多个模块的定时上报叠加而非单一周期。
- 原始数据见 `logs/tec-watch-5s-20261215.log`、`logs/tec-watch-20261215.log`；排查报告见 `reports/tec-report-20261215-102756.txt`。

## 防火墙封禁（方案 A，pf）

脚本 `scripts/block-server.sh`（需 root，`./tec.sh block <cmd>` 会自动加 sudo）：

- `install`：备份 `/etc/pf.conf` 到 `/etc/pf.conf.ipgblock.bak`；写 `/etc/pf.anchors/com.user.ipgblock`（`table <ipg_servers> persist { 10.0.24.49, 117.48.148.119 }` + `block drop out quick proto { tcp udp icmp } from any to <ipg_servers>`）；挂 anchor 到 pf.conf；语法检查；`pfctl -E` + `pfctl -f /etc/pf.conf`；`pfctl -k` 杀掉旧连接；安装 `/Library/LaunchDaemons/com.user.ipgblock.plist` 开机自动启用。
- `status`：显示文件、pf 状态、生效规则、DNS 解析、到服务器的活动 socket。
- `uninstall`：卸载 LaunchDaemon → 用备份恢复 pf.conf → 删除 anchor/meta → 重载 pf.conf → 若安装前 pf 是 Disabled 则重新 `pfctl -d`，否则保持 Enabled → 校验规则已清。
- 说明：pf 只能按 IP/端口/协议匹配，**不能按进程名**，规则对全系统所有 App 生效；封禁期间客户端（含网络准入 `LNacAgent`）会连不上服务器，可能导致准入失败、断网或 IT 告警，随时可 `uninstall` 恢复。

## 注意

- 本套件不会停止或修改 IP-guard 客户端本身；仅做查看与观测。
- 监控 LaunchAgent 写在 `~/Library/LaunchAgents/com.tecmon.watch.plist`，卸载后即恢复。
- 修改本工具脚本后，如已安装 LaunchAgent，无需重装（plist 直接调用 `scripts/tec-watch.sh`）；若移动了项目目录，需重新执行 `./tec.sh install`。
