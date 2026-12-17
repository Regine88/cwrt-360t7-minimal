# CWRT 360 T7 极简固件刷后迁移与验收指南

> 适用前提：已通过本仓库构建产物，并完成本地 `SHA256SUMS` 校验与路由器离线备份（关键 MTD 分区 + `sysupgrade -b` 配置归档）。文中占位符如 `<YOUR_DOMAIN>`、`<LAN_HOST_IP>`、`<YOUR_SSID_2G>` 请替换为你的实际环境值；若依赖外部维护脚本（如 `./check.sh`、`AGENTS.md` 或本机 `launchd` 服务），请提前确认其路径与状态。

## 一、刷前强制只读核验与固件刷入（不动 BL2 / U-Boot）

1. **校验下载产物完整性**：
   ```sh
   shasum -a 256 -c SHA256SUMS
   cat BUILD_INFO.txt
   ```
2. **在当前路由器执行只读前置检查**（确认分区布局、内存余量与旧系统升级脚本）：
   ```sh
   ubus call system board
   cat /tmp/sysinfo/board_name
   cat /proc/mtd
   cat /proc/cmdline
   ubinfo -a
   df -h /tmp
   free
   grep -nE '360|CI_UBIPART|nand_do_upgrade' /lib/upgrade/platform.sh
   ```
   确认 `ubi` 为 `0x06c00000`（108 MiB）、`/tmp` 剩余空间远大于镜像体积，且旧系统对当前 `board_name` 走 `nand_do_upgrade`。
3. **上传唯一、明确文件名的镜像至 `/tmp/` 并核对 `sha256sum`**，先执行测试模式（不实际写入）：
   ```sh
   IMAGE="/tmp/<完整镜像文件名>.bin"
   sha256sum "$IMAGE"
   sysupgrade -T "$IMAGE"
   ```
4. **刷入决策**：
   - 若 `sysupgrade -T "$IMAGE"` 通过，直接执行常规清空配置刷写：
     ```sh
     sysupgrade -n "$IMAGE"
     ```
   - 若 `sysupgrade -T` 失败，**立即停止并检查失败原因**。仅当你已独立核实唯一差异是旧版 `21.02` 的 `board_name`（`360,t7`）与新版 `24.10`（`qihoo,360t7`）名称别名差异，且上述分区、UBI 卷名（`kernel`/`rootfs`）、`nand_do_upgrade` 与 U-Boot 启动方式全部兼容时，才可经人工确认后追加 `-F` 执行跨大版本清配置刷写。

## 二、隔离首次启动与管理安全基线恢复

1. **最小暴露接入**：首次重启期间建议先断开 WAN 口与其他非管理 LAN 客户端，仅保留可信管理主机直连路由器 LAN（默认 LAN 为 `192.168.10.1`）。
2. **本机确认有线网卡状态**（不盲目假设自动拿到目标静态地址）：
   ```sh
   networksetup -listallhardwareports
   ifconfig en0
   ipconfig getifaddr en0
   ```
3. **验证无开放无线广播**：使用手机或电脑扫描确认没有未加密的默认 SSID（`mtwifi.sh` 已对 `wifi-device` 和 `wifi-iface` 双层设置 `disabled=1`）。
4. **清理旧指纹并建立安全认证**：
   - 清除旧 `192.168.10.1` 的 `known_hosts` 条目后经直连 LAN 接入（首次启动默认无密码）；
   - **立即设置强 root 密码**（不建议直接整份覆盖旧 `/etc/shadow`；若需保留旧密码，仅迁移已验证算法兼容的 `root` 哈希行）；
   - 导入本机管理员公钥至 `/etc/dropbear/authorized_keys`（权限 `0600`），**另开一个新 SSH 会话验证公钥登录成功**；
   - 核查 `dropbear` 与 `uhttpd` 仅监听 LAN 侧且 `wan` 区域 `input='REJECT'` 后，再接入 WAN 网线。
5. **核验 HNAT 与流量卸载已关闭**（未通过前勿开放公网转发）：
   ```sh
   mount | grep debugfs
   cat /sys/kernel/debug/hnat/hook_toggle           # 必须为 0
   logread | grep -i cwrt-hnat-off
   lsmod | grep -Ei 'mt_wifi|nft_connlimit|wireguard|fullcone|hnat|flow'
   uci show firewall | grep -Ei 'fullcone|flow_offloading'
   ```
   确认 `firewall.@defaults[0].flow_offloading='0'`、`flow_offloading_hw='0'`，且无任何 FullCone 模块加载。

## 三、DSA 网络、DNS、DDNS、WireGuard 与无线恢复

1. **DSA 端口与防火墙区域归属（关键）**：
   - 24.10-6.6 改为 DSA 架构，LAN 桥接 `br-lan`（成员 `lan1` `lan2` `lan3`），光猫所在物理 WAN 口为 **`wan`**（无 `eth1`）。
   - 恢复 `network.unicom`（`proto='pppoe'`，`device='wan'`，`ipv6='auto'`）、`network.wan`（仅用于访问光猫管理网：`proto='dhcp'`，`device='wan'`，`defaultroute='0'`，`peerdns='0'`）与 `network.wan6`（`peerdns='0'`）。
   - **务必确认 `wan` 防火墙区域包含 `unicom`（以及 `unicom_6` 如适用）**（先查 `wan` 区域的实际索引，勿硬编码下标）：
     ```sh
     WAN_ZONE="$(uci show firewall | sed -n "s/^firewall\.\([^.]*\)\.name='wan'$/\1/p" | head -n 1)"
     [ -n "$WAN_ZONE" ] && uci add_list "firewall.${WAN_ZONE}.network=unicom" && uci commit firewall
     ```
     恢复后执行 `ubus call network.interface dump`、`ip -4 route`、`ip -6 route`、`fw4 print` 确认拨号、默认路由与区域归属一致。
2. **静态 DHCP 租约与双网卡路由核验**：
   - 恢复 `dhcp` 静态租约将后端主机 MAC 固定为 `<LAN_HOST_IP>`（如 `192.168.10.248`），提交后建议在路由器执行一次 `reboot`（或短暂 `down/up` 对应 LAN 口），促使管理机 `en0` 重新走 DHCP 获取固定地址；
   - 在双网卡 macOS 上逐条核对实际路由与目标接口：
     ```sh
     netstat -rn -f inet
     route -n get default
     route -n get 192.168.10.1
     route -n get 192.168.1.1
     route -n get <当前公网IPv4>
     ```
     确保 `192.168.10.1` 与光猫 `192.168.1.1` 经 `en0`，外网测试路径经独立备用出口（如 `en1`）。
3. **DNS 配置与故障预案**：
   - 恢复 `dnsmasq`：`noresolv='1'`，显式配置 IPv6 上游（用于规避本线路 IPv4 UDP 53 被运营商/光猫劫持的问题）及目标域名的分域解析。
   - 每次冷启动或 PPPoE 重连后核验：
     ```sh
     date
     ip -6 route
     nslookup <YOUR_DOMAIN> 127.0.0.1
     logread | grep -Ei 'dnsmasq|ntp|ddns'
     ```
   - 若某次故障导致 IPv6 不可用，需临时切至可信加密 DNS 或应急解析方案，避免 NTP / DDNS / TLS 校验连环失败。
4. **无线恢复**：
   - 先写入 `<YOUR_SSID_2G>` / `<YOUR_SSID_5G>` 的强加密（WPA2/WPA3-PSK）与密码，再同时解除 `wifi-device` 与 `wifi-iface` 的 `disabled=1`，执行 `wifi reload` 后再次确认无残留开放 SSID，并复核 `hook_toggle` 仍为 `0`。
5. **DDNS 与 WireGuard 恢复**（全部软件包已内置，无需 `opkg install`）：
   - 恢复 `ddns` 配置并启用自启（Cloudflare Token 仅经内存读取写入，严禁打印日志或命令行参数）。
   - 完整恢复 WireGuard：包含 `network.wg0`（`listen_port='51820'`、私钥、隧道网段）与全部 `wireguard_wg0` peer 段（公钥、必要预共享密钥、`allowed_ips`、`route_allowed_ips`）；新建 `wgvpn` 防火墙区域，默认策略设为 `input='REJECT'`、`output='ACCEPT'`、`forward='REJECT'`，按最小权限显式放行必要管理与内网访问；在 `wan` 区域添加 **INPUT** 规则放行 IPv4 UDP `51820`（不要配成 LAN DNAT）。
   - **架构安全建议**：公网主机上的 Caddy 与路由器 DDNS 建议使用**彼此独立的最小权限 Cloudflare API Token**，避免公网服务进程持有通用路由器 `root` SSH 密钥。

## 四、`firewall4`（`nftables`）端口转发、回包与原生限流

1. **UCI 转发规则与 IPv6 策略**：
   - 配置 `wan` TCP `8443` → `lan` `<LAN_HOST_IP>:18443` 的 DNAT 转发（开启 `reflection='1'`）。
   - **明确 IPv6 策略**：若仅对外提供 IPv4 直连，确保 DNS 无目标站点 AAAA 记录、防火墙无 WAN→LAN 的 IPv6 `8443`/`18443` 放行规则，且后端 Caddy 仅监听 IPv4，防止流量经 IPv6 绕过 IPv4 限流链路。
2. **原生 `nftables` 文件 `/etc/nftables.d/10-minewex.nft`**（由 `fw4` 自动包含于 `table inet fw4` 内；注意 `sysupgrade -n` 会清空所有配置，需离线保留并在升级前用 `sysupgrade -l` 确认备份列表）：
   ```nft
   set minewex_syn_rate {
       type ipv4_addr
       size 4096
       flags dynamic, timeout
       timeout 1m
   }

   set minewex_conn_cnt {
       type ipv4_addr
       size 4096
       flags dynamic
   }

   chain minewex_forward_guard {
       type filter hook forward priority filter - 1; policy accept;
       iifname != "br-lan" ct status dnat ip daddr <LAN_HOST_IP> tcp dport 18443 ct original proto-dst 8443 tcp flags & (fin | syn | rst | ack) == syn ct state new update @minewex_syn_rate { ip saddr limit rate over 30/minute burst 20 packets } counter drop comment "!cwrt: Minewex-RateLimit"
       iifname != "br-lan" ct status dnat ip daddr <LAN_HOST_IP> tcp dport 18443 ct original proto-dst 8443 tcp flags & (fin | syn | rst | ack) == syn ct state new add @minewex_conn_cnt { ip saddr ct count over 20 } counter drop comment "!cwrt: Minewex-ConnLimit"
       iifname != "br-lan" ct status dnat ip daddr <LAN_HOST_IP> tcp dport 18443 ct original proto-dst 8443 tcp flags & (fin | syn | rst | ack) == syn ct state new limit rate over 300/minute burst 60 packets counter drop comment "!cwrt: Minewex-GlobalCap"
   }

   chain minewex_srcnat_return {
       type nat hook postrouting priority srcnat + 1; policy accept;
       iifname != "br-lan" oifname "br-lan" ct status dnat ip daddr <LAN_HOST_IP> tcp dport 18443 ct original proto-dst 8443 counter masquerade comment "!cwrt: Minewex-Return"
   }
   ```
   > 关键说明：
   > - `update @minewex_syn_rate` 会在持续发包时刷新元素过期时间，避免攻击者每 60 秒重置突发额度；并发计数 `add @minewex_conn_cnt` 按官方规范不设 `timeout`。
   > - `Minewex-GlobalCap` 不依赖动态集合分配，防止 `size 4096` 满载返回 `NFT_BREAK` 时限流穿透。
   > - 使用 `iifname != "br-lan"` 配合 `ct status dnat` + `ct original proto-dst 8443`，避免拨号接口改名导致转发可用但限流静默失配，同时排除 LAN 内网回环流量。
   > - **`MASQUERADE` 信任边界提醒**：`Minewex-Return` 会将公网来源 IPv4 改写为路由器 LAN IP（`192.168.10.1`）以防止双网卡主机经备用 Wi-Fi 回包；后端 Caddy 与应用**绝不可将私有 IP 或路由器 IP 视为可信内网访客**，亦不得盲信未认证的 `X-Forwarded-For`。
   > - 每次修改后执行 `fw4 check && fw4 reload`，并用**全新 TCP 连接**核验 `nft list chain inet fw4 minewex_forward_guard`、`nft list chain inet fw4 minewex_srcnat_return`、`nft list chain inet fw4 srcnat` 及 `srcnat_lan`（旧连接复用 conntrack 不能证明新规则生效）。

## 五、正向与负向全链路验收矩阵

在独立外网路径（如蜂窝或未连本路由器的备用 Wi-Fi）与内网回环路径分别使用全新 TCP 连接验收（如 `curl -4 --http1.1 --resolve <YOUR_DOMAIN>:8443:<当前公网IPv4> https://<YOUR_DOMAIN>:8443/health`）：

| 验收项 | 预期结果 |
|---|---|
| WAN TCP `8443` → `/health`、`/` | 返回 HTTP 200，TLS 证书有效，非白名单路径 404 |
| 内网回环访问公网 IP:`8443` | HTTP 200，且 `fw4` reflection DNAT/SNAT 计数增长 |
| `minewex_syn_rate` / `minewex_srcnat_return` | 集合记录真实外网源 IP，`Minewex-Return` 计数增长 |
| 超限突发 / 并发测试与 GlobalCap（受控自测） | `Minewex-RateLimit` / `Minewex-ConnLimit` drop 计数增长；集合满载或高频突发时 `Minewex-GlobalCap` 生效 |
| WAN TCP `22`、`80`、`443`、`18443`、DNS `53` | **全部拒绝 / 超时**，不对外暴露管理口与递归 DNS |
| WAN UDP `51820` 与 `wg0` 边界测试 | 授权 peer 握手成功且流量计数增长；非授权 peer 无响应；`wg0` 直连内网受控，访问公网 `8443` 不绕过预期策略 |
| 冷启动与 PPPoE 重连复测 | 重启后 `hook_toggle=0`、无开放 Wi-Fi、DDNS 正常、规则与回包继续命中 |
