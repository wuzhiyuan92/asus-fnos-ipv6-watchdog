# 不改光猫桥接：华硕路由器 + 飞牛 fnOS 的 IPv6 自动恢复方案

适用于光猫拨号、华硕路由器使用原厂固件 Native（DHCPv6-PD），飞牛 NAS 通过局域网连接华硕的场景。解决路由器 IPv6 前缀偶发丢失、NAS 公网 IPv6 访问失败，以及路由器重启后自定义定时任务可能丢失的问题。

不需要改光猫桥接，不需要刷梅林固件，也不需要把光猫改为由路由器拨号。前提是运营商和光猫已经支持 IPv6，并能为下级路由器委派前缀（DHCP-PD）；本方案不能让不支持 IPv6/PD 的线路获得公网 IPv6。

## 原理与实际排查经历

在华硕 ZenWiFi BD4 原厂固件的一次实际排查中：

- WAN 口获取了 IPv6 地址、默认路由存在，但 LAN 口只有 fe80:: 链路本地地址，`nvram get ipv6_prefix` 返回空值。
- 原来的 watchdog 每 5 分钟检测一次，反复执行 `killall -USR1 odhcp6c`，未能恢复前缀；单独调用 `service restart_ipv6` 也没有恢复。
- 在华硕后台将 IPv6 从 Native 改为 Disabled，应用后再切换回 Native（保留 DHCP-PD），重新获得前缀。飞牛有线公网连接恢复，手机连接 Wi-Fi 的 IPv6 测试为 10/10。
- 在固件网页源码和系统日志里确认，后台应用 IPv6 设置实际调用了 `restart_net`，随后启动 DHCPv6 客户端。该操作可能短暂中断 IPv4、IPv6 和 Wi-Fi。
- 华硕的脚本存储在 /jffs（闪存），而 cru 定时任务位于 tmpfs，重启后可能丢失。用飞牛通过局域网 IPv4、SSH 密钥每小时检查并补充路由器任务，已实测模拟删除任务后成功补回。

注意：没有主动制造网络故障来实测 SSH 自动关闭、再开启 IPv6 的完整过程；其他型号和固件也未验证。飞牛公网入站还取决于 NAS 地址、DDNS、端口和防火墙，路由器能 ping 公网不等于 NAS 公网一定可达。

## 架构

```mermaid
flowchart TD
    A["光猫：原拨号方式不变"] --> B["华硕：Native + DHCP-PD"]
    B --> C["飞牛 fnOS：有线连接"]
    C -->|"每小时 :55 局域网 IPv4 + SSH"| D["检查并补充华硕 cron"]
    D --> E["华硕每小时 :00 检测 IPv6"]
    E --> F{"LAN 前缀 + 公网连通性正常？"}
    F -->|是| G["不操作"]
    F -->|否| H["等待 60 秒复检，再尝试 DHCPv6 续租"]
    H --> I{"是否恢复？"}
    I -->|是| G
    I -->|否| J["记录故障；若已主动启用高级恢复，关闭再启用 Native"]
    J --> K["等待网络恢复并复检；失败则记录"]
```

## 文件

| 文件 | 安装位置 | 作用 |
|---|---|---|
| [ipv6-watchdog.sh](ipv6-watchdog.sh) | 华硕 /jffs/ | 每小时检测和分级恢复 |
| [asus-ipv6-keeper.sh](asus-ipv6-keeper.sh) | 飞牛 ~/scripts/ | 检查并自动补充华硕 cron |

## 1. 检查华硕 IPv6 和 SSH

在华硕管理后台设置：

- IPv6 连接类型：Native，DHCP-PD 启用。
- 自动配置：Stateless；RA 启用；DNS 自动获取。
- 系统管理 → 系统设置 → SSH：仅 LAN，保持已有端口，暂时允许密码登录。

不需要关闭防火墙，也不要为了公网访问开放 WAN SSH。保护 NAS 的公网服务，仅按需放行必要端口。

在已有的华硕 SSH 会话执行：

```sh
nvram get ipv6_service
nvram get ipv6_dhcp_pd
nvram get ipv6_prefix
ip -6 addr show br0
ip -6 route show default
pidof odhcp6c
df -h /jffs /var/spool/cron/crontabs
```

预期 Native 对应 dhcp6，DHCP-PD 为 1。连接正常时 br0 有全球单播 IPv6 地址，前缀非空。

**用 LAN 公网源地址测试，不要仅用 WAN 地址或 -I br0：**

```sh
ping6 -c 3 -W 5 -I "$(nvram get ipv6_rtr_addr)" 2400:3200::1
ping6 -c 3 -W 5 -I "$(nvram get ipv6_rtr_addr)" 2606:4700:4700::1111
```

若参数不支持或接口不同，先调整脚本，不能直接启用自动恢复。如果前缀丢失，先通过网页后台手动关闭再重新开启 Native，等待数分钟，确认 NAS 实际可以通过外部 IPv6 网络连接。

## 2. 安装路由器 watchdog

从本仓库下载两个脚本到本地电脑。在脚本所在目录的终端执行以下命令（示例使用用户名 admin、管理地址 192.168.50.1、默认 SSH 端口；按实际情况修改，非默认端口使用 -p）：

```sh
ssh admin@192.168.50.1 'if [ -f /jffs/ipv6-watchdog.sh ]; then cp /jffs/ipv6-watchdog.sh /jffs/ipv6-watchdog.sh.bak; fi'
ssh admin@192.168.50.1 'cat > /jffs/ipv6-watchdog.sh' < ipv6-watchdog.sh
```

Windows PowerShell 如不支持上述输入重定向，可用 CMD 执行，或直接在路由器 SSH 中用 vi 粘贴脚本。

进入华硕 SSH：

```sh
chmod 755 /jffs/ipv6-watchdog.sh
sh -n /jffs/ipv6-watchdog.sh
sh /jffs/ipv6-watchdog.sh --check
```

`--check` 只检测，不恢复网络；预期输出 OK。

脚本默认只允许 DHCPv6 续租。**高级恢复（restart_net）须主动开启**：先确认本机固件的网页操作确实调用该服务，且能够接受网络短时中断。

```sh
grep -n 'action_script' /www/Advanced_IPv6_Content.asp
grep -Ei 'notify_rc.*(restart_net|start_dhcp6c)' /tmp/syslog.log | tail -n 30
```

核实后，如需启用关闭/重新开启 Native 的高级恢复，在路由器上执行：

```sh
sed -i 's/^ALLOW_RESTART_NET=0$/ALLOW_RESTART_NET=1/' /jffs/ipv6-watchdog.sh
sh -n /jffs/ipv6-watchdog.sh
```

高级恢复前脚本会记录待恢复标记；如果网络重启打断脚本，后续执行会尝试恢复 Native。没有执行 nvram commit，不主动重启路由器。标记属于额外安全保护，并不能保证所有固件或断电情况下恢复成功。首次使用请在现场测试，不要只依赖远程接入。

注册每小时整点运行：

```sh
cru d IPv6Watchdog
cru a IPv6Watchdog "0 * * * * /bin/sh /jffs/ipv6-watchdog.sh"
cru l
```

## 3. 飞牛 SSH 密钥连接华硕

登录飞牛 SSH（不是路由器），以当前普通用户操作：

```sh
whoami
which ssh ssh-keygen crontab
systemctl is-active cron
echo "$HOME"
```

若 HOME 不存在，先确认路径确实属于当前用户，再由有权限的管理员创建；已有目录不要随意改权：

```sh
sudo mkdir -p "$HOME/.ssh"
sudo chown "$(id -u):$(id -g)" "$HOME" "$HOME/.ssh"
chmod 700 "$HOME" "$HOME/.ssh"
```

若 HOME 已存在，只需：

```sh
mkdir -p "$HOME/.ssh"
chmod 700 "$HOME/.ssh"
```

生成专用密钥（如果同名文件已存在，不要覆盖）：

```sh
ssh-keygen -t ed25519 -f "$HOME/.ssh/asus_ipv6" -N "" -C "fnos-ipv6-watchdog"
cat "$HOME/.ssh/asus_ipv6.pub"
```

将公钥完整一行添加至华硕后台 SSH 设置的 Authorized Keys，保留已有密钥。私钥不上传、不分享。因为密钥无口令，需限制飞牛账户和私钥文件访问，且路由器 SSH 仅允许 LAN。

首次连接前，通过已信任的路由器会话核对主机指纹，再确认：

```sh
ssh -o IdentitiesOnly=yes -i "$HOME/.ssh/asus_ipv6" admin@192.168.50.1 "cru l"
ssh -o BatchMode=yes -o StrictHostKeyChecking=yes -o ConnectTimeout=10 -o IdentitiesOnly=yes -i "$HOME/.ssh/asus_ipv6" admin@192.168.50.1 "cru l"
```

使用实际路由器用户名、地址和端口。第二条不需要密码并能显示 cron 才算成功。

## 4. 安装飞牛维护脚本

在飞牛创建目录，把下载的 asus-ipv6-keeper.sh 放进去（例如通过 SCP 或在飞牛 SSH 中用文本编辑器粘贴）：

```sh
mkdir -p "$HOME/scripts"
chmod 700 "$HOME/scripts"
```

编辑 ~/scripts/asus-ipv6-keeper.sh 中的 ROUTER 和 PORT，与上述 SSH 测试一致。然后执行：

```sh
chmod 700 "$HOME/scripts/asus-ipv6-keeper.sh"
sh -n "$HOME/scripts/asus-ipv6-keeper.sh"
/bin/sh "$HOME/scripts/asus-ipv6-keeper.sh"
```

OK 表示华硕任务已存在；RESTORED 表示已经自动补回。

设置飞牛每小时第 55 分钟执行（保留其他现有定时任务）：

```sh
(crontab -l 2>/dev/null | grep -v 'asus-ipv6-keeper.sh'; echo "55 * * * * /bin/sh $HOME/scripts/asus-ipv6-keeper.sh >/dev/null 2>&1") | crontab -
crontab -l
```

## 5. 验证与日常排查

在飞牛模拟华硕定时任务丢失，不会主动断网：

```sh
ssh -o BatchMode=yes -i "$HOME/.ssh/asus_ipv6" admin@192.168.50.1 "cru d IPv6Watchdog"
/bin/sh "$HOME/scripts/asus-ipv6-keeper.sh"
ssh -o BatchMode=yes -i "$HOME/.ssh/asus_ipv6" admin@192.168.50.1 "cru l"
```

预期分别看到 RESTORED 和整点 cron 任务。实际设备已验证免密登录与任务补回；尚未验证重启后授权密钥是否保留，建议在现场安排一次重启验证。

以后飞牛公网连接失败时，优先检查：

| 设备 | 命令 | 用途 |
|---|---|---|
| 飞牛 | `cat ~/scripts/asus-ipv6-lastcheck` | 最近的维护尝试 |
| 飞牛 | `cat ~/scripts/asus-ipv6-keeper.log` | 任务补回或 SSH 错误 |
| 华硕 | `cru l` | 是否有每小时任务 |
| 华硕 | `cat /tmp/ipv6-watchdog-lastcheck` | 最近 IPv6 检测开始时间 |
| 华硕 | `cat /jffs/ipv6-watchdog.log` | 故障与恢复日志 |
| 华硕 | `nvram get ipv6_service; nvram get ipv6_prefix` | Native 与 PD 前缀 |
| 华硕 | `sh /jffs/ipv6-watchdog.sh --check` | 无副作用连接测试 |

首次正常运行前，日志文件不存在属于正常现象；最近检测时间保存在内存，重启会清空。若新脚本检测正常而 NAS 公网不通，应另查飞牛 IPv6 地址、DDNS AAAA 记录和防火墙，不要反复重启华硕。

## 停用与回退

先在飞牛删除对应的维护计划，避免它再次补回：

```sh
crontab -e
```

仅删除包含 asus-ipv6-keeper.sh 的一行。随后在华硕执行：

```sh
cru d IPv6Watchdog
```

如高级恢复中断，应先通过网页确认 Native / DHCP-PD 已启用，必要时重新应用 IPv6 设置，并确认没有脚本仍在运行，再清除 /jffs/ipv6-watchdog-restore.pending。如果计划永久停用，移除华硕后台对应的飞牛专用公钥。

## 适用范围与风险

- 实际使用对象是华硕 ZenWiFi BD4 原厂固件和飞牛 fnOS，不代表所有 ASUS 路由器通用。
- 不能替代 DDNS 更新程序。本项目恢复的是 IPv6 地址、委派前缀及出站连通性；对 NAS 的公网直连需要另外验证。
- 完整网络初始化可能造成 IPv4、Wi-Fi、IPv6 暂时中断。仅启用 LAN SSH，保护私钥，不要关闭 IPv6 防火墙来解决访问问题。
- 公开版保留原来的恢复思路，新增只读检查、默认关闭高级恢复、待恢复标记等防误操作措施；新增逻辑经过 shell 语法检查，未在所有路由器上实测。
