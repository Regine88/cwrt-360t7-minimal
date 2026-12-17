# CWRT 360 T7 极简固件刷后迁移与验收指南

> 适用前提：已通过本仓库构建并校验 `SHA256SUMS`，且已完成本地 MTD 分区与 `sysupgrade -b` 离线备份。

## 一、固件刷入（不动 BL2 / U-Boot）

1. 在本地核对下载产物的校验和：
   ```sh
   shasum -a 256 -c SHA256SUMS
   ```
2. 将 `cwrt-24.10-6.6-*-qihoo_360t7-squashfs-sysupgrade.bin` 上传至当前路由器 `/tmp/`，在路由器端再次核对 `sha256sum` 后执行清空配置刷写：
   ```sh
   sysupgrade -n -F /tmp/cwrt-24.10-6.6-*-qihoo_360t7-squashfs-sysupgrade.bin
   ```
   - `-n`：不保留 21.02 旧配置（跨内核 5.4 → 6.6 与 `fw3` → `fw4` 必须清配置）。
   - `-F`：跳过旧版 `board_name`（`360,t7`）与新版（`qihoo,360t7`）的元数据名称差异检查。
3. 等待约 90–120 秒重启。因新固件默认 LAN 已是 `192.168.10.1`，Mac `en0` 会在以太网链路重新协商后自动获得 `192.168.10.x` 地址，无需切到 `192.168.6.1`。

## 二、首次接入与安全基线恢复

1. 清理本机旧的 `192.168.10.1` SSH 主机指纹并核对新指纹，首次通过 LAN 接入 `root@192.168.10.1`（新固件首次启动 LAN 侧无密码，Wi-Fi 默认 `disabled=1`）。
2. 立即恢复：
   - 原 `root` 密码哈希（来自离线备份的 `/etc/shadow`）
   - 本机 `~/.ssh/cwrt_ed25519.pub` 至 `/etc/dropbear/authorized_keys`（权限 `0600`）
3. 验证 `cwrt-hnat-off` 已生效且内核未开 FullCone：
   ```sh
   cat /sys/kernel/debug/hnat/hook_toggle   # 应为 0
   lsmod | grep -E 'mt_wifi|nft_connlimit|wireguard'
   ```

## 三、网络、DNS、DDNS、WireGuard 与无线恢复

1. **DSA 接口映射差异（关键）**：
   - 21.02 中光猫接在 `eth1`；24.10-6.6 改为 DSA 架构，LAN 为 `br-lan`（成员 `lan1` `lan2` `lan3`），光猫所在 WAN 物理口为 **`wan`**（无 `eth1`）。
   - 将 `network.unicom.device`、`network.wan.device`、`network.wan6.device` 均指向 **`wan`**。
   - 保留 `wan.defaultroute='0'`、`wan.peerdns='0'`、`wan6.peerdns='0'`。
2. **Mac 静态租约**：恢复 `dhcp.minewex` 将 Mac `en0` MAC 地址固定为 `192.168.10.248`；完成后建议在路由器上 `reboot` 一次（或短暂 `down/up` 对应 LAN 口），确保 Mac `en0` 自动重新 DHCP 拿到 `192.168.10.248`，并复核访问光猫 `192.168.1.1` 的主机路由。
3. **dnsmasq**：恢复 `noresolv='1'`，上游 `2408:8888::8`、`2408:8899::8`，以及 `/web.minewex.com/2400:3200::1`、`/web.minewex.com/2606:4700:4700::1111`。
4. **无线**：从离线备份恢复 `CWRT-2.4G` / `CWRT-5G` 的 SSID、加密方式与密码后，将 `disabled` 改为 `0` 并 `wifi reload`。
5. **DDNS 与 WireGuard**：所需软件包已全部内置，直接从离线备份恢复 `ddns.home_cf`（含内存读取 Cloudflare 令牌，切勿打印日志）与 `network.wg0` + `wgvpn` 防火墙区域即可，无需 `opkg install`。

## 四、`firewall4` (`nftables`) 端口转发、回包与原生限流配置

1. **UCI 端口转发（保留内网回环）**：
   - `firewall.minewex`：`wan` TCP `8443` → `lan` `192.168.10.248:18443`（`reflection='1'`）。
   - `firewall.allow_wg`：`wan` UDP `51820` IPv4 `ACCEPT`。
   - **不再使用** 21.02 的 `firewall.minewex_return` / `minewex_ratelimit` / `minewex_connlimit`（它们的 `option extra` 在 `fw4` 中无效）。

2. **原生 `nftables` 规则文件 `/etc/nftables.d/10-minewex.nft`**（由 `fw4` 自动包含在 `table inet fw4` 内，并随 `sysupgrade` 自动保留）：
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
       iifname "pppoe-unicom" ip daddr 192.168.10.248 tcp dport 18443 tcp flags & (fin | syn | rst | ack) == syn ct state new add @minewex_syn_rate { ip saddr limit rate over 30/minute burst 20 packets } counter drop comment "!cwrt: Minewex-RateLimit"
       iifname "pppoe-unicom" ip daddr 192.168.10.248 tcp dport 18443 tcp flags & (fin | syn | rst | ack) == syn ct state new add @minewex_conn_cnt { ip saddr ct count over 20 } counter drop comment "!cwrt: Minewex-ConnLimit"
   }

   chain minewex_srcnat_return {
       type nat hook postrouting priority srcnat + 1; policy accept;
       iifname "pppoe-unicom" oifname "br-lan" ip daddr 192.168.10.248 tcp dport 18443 ct status dnat counter masquerade comment "!cwrt: Minewex-Return"
   }
   ```
   > 说明：
   > - `minewex_forward_guard` 位于 `priority filter - 1`，严格早于 `fw4` 的 `ct status dnat accept` 与 `postrouting` `MASQUERADE`，按**真实外网源 IPv4** 生效。
   > - `minewex_srcnat_return` 仅针对从 `pppoe-unicom` 入站并被 DNAT 至 `192.168.10.248:18443` 的连接做回包 `MASQUERADE`（防止 Mac 经 `en1` Wi-Fi 回包），不干扰 `fw4` 的内网回环 `SNAT`。
   > - 写入后用 `fw4 check` 预检，通过后 `fw4 reload`，并用 `nft list chain inet fw4 minewex_forward_guard` 与 `nft list chain inet fw4 minewex_srcnat_return` 核验。

## 五、全链路验收

1. 在本机执行 CWRT 维护目录的 `./check.sh --ssh`。
2. 重载本机 `launchctl kickstart -k "gui/$(id -u)/com.minewex.direct"` 验证 Caddy 通过新路由器 SSH 读取 DDNS 令牌正常启动。
3. 分别经 `en1`（外网）与 `en0`（内网回环）访问 `https://web.minewex.com:8443/health` 与 `/`，并确认 `nft list set inet fw4 minewex_syn_rate` 记录到了 `en1` 的真实公网源 IP 且 `minewex_srcnat_return` 计数器递增。
4. 核对 `ddns` 进程、`wg show` 状态、光猫 `192.168.1.1` 路由与 Wi-Fi 连接，最后更新 `AGENTS.md`。
