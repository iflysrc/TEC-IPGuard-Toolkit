# macOS 终端管控客户端排查手册 —— TEC Guangzhou Solutions Limited（IP-guard / OCular）

- 整理日期：2026-12-15
- 适用机型：MacBookPro18,1 / macOS 15.8.1 (24H32) / Apple Silicon（arm64e）
- 适用对象：登录项与扩展里出现的 `TEC Guangzhou Solutions Limited`，进程名 `LMonitor` / `LAgent` / `LNacAgent` 等

---

## 一、这套东西是什么（本机实查结论）

| 项目 | 结果 |
|---|---|
| 开发者主体 | TEC Guangzhou Solutions Limited = 广州市溢信科技股份有限公司（溢信科技，Guangzhou TEC Solutions），产品线 IP-guard 终端安全管理系统 |
| 产品代号 | OCular，标识前缀 `com.teclink.*`、`com.tec-development.*` |
| 代码签名 | Team ID `UR4L299Z38`，bundle `com.tec-development.OCular`，签名时间 2026-09-20 |
| 安装信息 | pkg ID `com.tec.pkg.agent` v1.0，安装时间 2026-12-15 09:13:36，落点 `/usr/local/.TecAgentStaple` |
| 管理服务器 | `ipgcore.iflytek.com`（配置见 `/etc/.OCular/Agent.xml`、`ServerAddr.ini`），客户端版本 `4.90.1135.0` |
| MDM 状态 | 未注册 MDM / 非 DEP（`profiles status -type enrollment` → No） |
| 程序目录 | `/usr/local/.OCular/`、`/usr/local/.OCular/OCular.app/`、`/usr/local/OCularApp/` |

### 本机 launchd 注册情况

| 域 | 服务标签 | 类型 | 状态 |
|---|---|---|---|
| `system` | `com.teclink.LMonitor` | LaunchDaemon | running，PID 38931，KeepAlive=1，RunAtLoad=1，runs=1，forks=282 |
| `system` | `com.teclink.LArmMonitor` | LaunchDaemon | 已注册，未运行（KeepAlive=0） |
| `gui/501` | `com.TEC.LSDHelper`、`com.teclink.agentuser.peruser`、`com.teclink.agentuser.prelogin` | LaunchAgent plist | **只在 disabled 数据库里 enabled，未在 launchd 中注册为活跃 job** |

> 关键点：`LAgent`、`LSDConfig`、`LMonitor2`、`LSGTransmit`、`LNacConfig`、`OCular`、`LVnctransfer`、`LWatchDog` 等进程**全部是 LMonitor（38931）fork 出来的子进程**（PID 连号 38975~38988），不是独立的 launchd job。因此 `launchctl bootout gui/...` 找不到它们（报 `3: No such process`），对它们无效。

### 防篡改 / 自恢复机制（本地禁用会被还原）

- `/etc/.OCular/data/Integrity`、`ProgramBackup`：保存 plist 与二进制备份，用于完整性校验与自动还原
- `LWatchDog`（PID 95097）常驻看护
- 本地策略与 `ipgcore.iflytek.com` 周期性同步，`Agent.xml`、`SDCfg_run.xml` 等会被覆盖
- `SDCfg_run.xml` 内含 `TCCStat` 字段，说明客户端会自行维护 TCC 授权（清掉也会被写回）
- 内核扩展（文档加密）位于 `/usr/local/.OCular/ko/`（如 `LSDEfs2600_arm.kext`），当前 `systemextensionsctl list` 为 0、`kmutil showloaded` 无 LSDEfs → **加密 kext 尚未加载**

---

## 二、为什么活动监视器里看不到

1. 活动监视器只列**正在运行的进程**；已注册但未运行的 launchd 服务（如 `LArmMonitor`、`agentuser.*`）没有 PID，不会出现。
2. 默认可能只显示当前用户的进程，需「显示 → 所有进程」；添加「种类」列可看到 LaunchDaemon / Agent / App 的区分。
3. launchd 服务注册表、登录项与后台项（BTM）、系统扩展批准情况，活动监视器本身都不展示，要用下面的 `launchctl` / `sfltool` / `systemextensionsctl` 查。
4. 注意：`ps` 在部分受限环境下会被拒绝（`operation not permitted`），请在正常交互式终端里执行。

---

## 三、排查命令手册（直接复制到终端执行）

### 1. launchd 服务（最关键）

```bash
# 系统域（root）所有服务：PID + 上次退出码 + 标签
sudo launchctl list

# 系统域完整详情（含已注册但未运行的服务，输出很大，建议配 grep/less）
sudo launchctl print system | less

# 只看 TEC / IP-guard 相关
sudo launchctl print system | grep -iE 'teclink|ocular|tec\.'

# 查看单个服务完整信息
sudo launchctl print system/com.teclink.LMonitor

# 用户域（当前登录用户）
launchctl list
launchctl print gui/$(id -u) | grep -iE 'teclink|tec\.'

# 哪些服务被"禁用"过（enabled/disabled 数据库）
launchctl print-disabled system | grep -iE 'teclink|tec'
launchctl print-disabled gui/$(id -u) | grep -iE 'teclink|tec'
```

### 2. 登录项与后台项（活动监视器完全不显示的）

```bash
# 后台任务管理库完整 dump（开发者、Team ID、可执行路径、是否允许）
sfltool dumpbtm | less
sfltool dumpbtm | grep -iB4 -A14 'guangzhou\|teclink\|ocular'

# 所有可能存放自启项的位置
ls -la /Library/LaunchDaemons /Library/LaunchAgents ~/Library/LaunchAgents /Library/PrivilegedHelperTools
```

### 3. 进程与父子关系

```bash
pgrep -fl 'OCular|OCularApp'
ps -axo pid,ppid,user,stat,lstart,command | grep -iE 'OCular|OCularApp' | grep -v grep
# 第二列 PPID 即为父进程，可见 LAgent/LSDConfig/LNacConfig 的 PPID 均为 38931(LMonitor)
```

### 4. 系统扩展 / 内核扩展 / Finder 插件

```bash
systemextensionsctl list                                # 系统扩展批准情况
kmutil showloaded | grep -iE 'LSDEfs|teclink|tec'       # 已加载的内核扩展
pluginkit -m -v | grep -iE 'teclink|LSDHelper|FinderSync'   # Finder 扩展启用状态
```

### 5. 端口、外连与隐私授权

```bash
sudo lsof -nP -iTCP -sTCP:LISTEN                       # 本机监听端口
sudo lsof -nP -i | grep -iE 'LMonitor|OCular|LNac|LSDHelper'   # 这些进程的外连

# 隐私授权（读取需终端有"完全磁盘访问权限"）
sudo sqlite3 "/Library/Application Support/com.apple.TCC/TCC.db" \
  "select service,client,auth_value from access where client like '%tec%' or client like '%OCular%' or client like '%teclink%';"
sqlite3 ~/Library/Application\ Support/com.apple.TCC/TCC.db \
  "select service,client,auth_value from access where client like '%tec%' or client like '%OCular%';"
```

### 6. 一键总览

```bash
echo '--- launchd system ---'; sudo launchctl print system | grep -iE 'teclink|tec\.'
echo '--- disabled db ---'; launchctl print-disabled system | grep -iE 'teclink|tec'
echo '--- btm ---'; sfltool dumpbtm | grep -iB2 -A12 'TEC Guangzhou'
echo '--- procs ---'; ps -axo pid,ppid,user,command | grep -iE 'OCular|OCularApp' | grep -v grep
echo '--- kext/ext ---'; systemextensionsctl list; kmutil showloaded | grep -i lsdefs
```

---

## 四、组件与功能对照（来自二进制命名）

| 组件 | 可能功能 |
|---|---|
| `LMonitor`（主）/ `LMonitor2` | 总控守护进程，拉起全部子模块 |
| `LAgent` / `LAgentUser` | 终端代理、用户登录会话上报 |
| `LSDConfig` / `LSDHelper` / `LSDFinderSync` | 策略配置 / Finder 扩展（`com.tec-development.LSDHelper.FinderSync`） |
| `LNacAgent` / `LNacConfig` | 网络准入（NAC） |
| `LSensitive` / `LOCRHelper` | 敏感内容识别 / OCR |
| `LVncMac` / `LVnctransfer` | 远程查看、远程协助 |
| `LWatchDog` / `LArmMonitor` | 防篡改看护 |
| `ko/LSDEfs*.kext` | 文档加密内核扩展（当前未加载） |

---

## 五、处置建议与风险

- **唯一稳妥做法**：由 IT 在 IP-guard 控制台（`ipgcore.iflytek.com`）对该终端修改策略，只勾选"网络准入"，关闭文档加密、敏感内容识别、行为审计、远程协助、外设管控、水印。控制台取消后客户端会在下一次策略同步时停止对应模块，网络准入保留。
- **本地硬停不可行/不彻底**：
  - `LNacAgent` / `LNacConfig` 由 `LMonitor` 拉起，`sudo launchctl bootout system/com.teclink.LMonitor` 会连网络准入一起停掉。
  - `KeepAlive=1`、`LWatchDog`、`/etc/.OCular/data/Integrity` 备份还原、服务器策略同步会将其恢复，并可能产生违规告警。
  - 用户域 `com.TEC.LSDHelper` 等并非活跃 job，bootout 报 `3: No such process` 属正常。
- **隐私提示**：该套件按策略具备文件审计、外设管控、远程查看能力，公司电脑上不建议处理私人敏感数据。

---

## 六、本次排查中可见的版本/路径快照（留档）

- `/usr/libexec` 无关；实际路径在 `/usr/local/.OCular/OCular.app/Contents/MacOS/`
- `/Library/LaunchDaemons/com.teclink.LMonitor.plist`：Label `com.teclink.LMonitor`，Program `/usr/local/.OCular/OCular.app/Contents/MacOS/LMonitor`，KeepAlive 1，RunAtLoad 1
- `/Library/LaunchDaemons/com.teclink.LArmMonitor.plist`：Program `.../LArmMonitor`，KeepAlive 0，RunAtLoad 1
- `/Library/LaunchAgents/com.TEC.LSDHelper.plist`：Label `com.TEC.LSDHelper`，Program `/usr/local/OCularApp/LSDHelper.app/Contents/MacOS/LSDHelper`，LimitLoadToSessionType Aqua
- `/Library/LaunchAgents/com.teclink.LAgentUser.peruser.plist` / `.prelogin.plist`：ProgramArguments `.../LAgentUser`（prelogin 带 `-login`）
- `sfltool dumpbtm`：#35 developer `TEC Guangzhou Solutions Limited`（disabled, allowed, visible）；#36/#37 `16.com.teclink.LMonitor` / `16.com.teclink.LArmMonitor`（enabled, disallowed, visible）
