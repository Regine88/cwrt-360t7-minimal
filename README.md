# CWRT 360 T7 极简自编译固件（ImmortalWrt 24.10 / Linux 6.6）

为 **Qihoo 360 T7（hanwckf 108M NMBM U-Boot）** 定制的极简、低攻击面边界路由固件构建仓库。全程不改动 `BL2`/`FIP`，保留 `192.168.1.1` 不死 U-Boot Web 救砖能力。

## 相比第三方打包固件的改进
- **供应链纯净**：仅拉取 `padavanonly/immortalwrt-mt798x-6.6`（`openwrt-24.10-6.6`）及其官方 `feeds.conf.default`（ImmortalWrt / OpenWrt 24.10 官方源），不引入 `kenzok8/golang`、Passwall 等第三方未知依赖。
- **剔除冗余与高风险组件**：彻底移除 `passwall`、`sing-box`、`ddns-go`、`ttyd`、`vlmcsd`、`luci-app-turboacc-mtk`、`kmod-ipt-fullconenat`、`mtwifi-wapp`（含 EOL OpenSSL 1.1）、`wrtbwmon`、`eqos-mtk`、`miniupnpd`、`openssh-sftp-server` 以及 360 T7 无硬件对应的 USB/btrfs 驱动。
- **按需内置，刷后零 `opkg`**：直接编入 `kmod-nft-connlimit`（原生支持 `nftables` `ct count over` 并发上限）、`wireguard-tools`、`luci-proto-wireguard`、`ddns-scripts-cloudflare`、`luci-app-ddns`、`curl`、`ca-bundle`、`dnsmasq`、`kmod-mt_wifi`、`mtwifi-cfg`、`luci-app-mtwifi-cfg`。
- **默认安全与防踩坑**：
  - 默认 LAN 直接设为 `192.168.10.1`，避免刷后经 `192.168.6.1` 中转导致 Mac `en0` 切换失联；
  - 首次启动默认关闭未加密无线（`disabled=1`），恢复密码后再启用；
  - 内置 `/etc/init.d/cwrt-hnat-off` 关闭 `mtkhnat` 硬件转发钩子，确保 `fw4` DNAT / `MASQUERADE` / 限流规则不被绕过；
  - 编译前（`scripts/verify-config.sh`）与编译后（`scripts/verify-artifact.sh`）双门禁校验，自动核查 `.config`、编译产物的 `ustar` 结构、内嵌 DTB（`mediatek,nmbm` + `0x0580000` 108M `ubi`）、manifest 软件包清单，并生成 `SHA256SUMS` 与 `BUILD_INFO.txt`。

## 使用步骤（GitHub Actions 云编译）

1. 在你的 GitHub 账号下新建一个仓库（**私有或公开均可**；私有仓库免费额度每月 2000 分钟，单次编译约 35–45 分钟；本仓库不含任何凭据、密钥或个人信息）。
2. 将本目录推送到该仓库的 `main` 分支：
   ```sh
   git remote add origin <你的仓库地址>
   git push -u origin main
   ```
3. 打开 GitHub 仓库 → **Actions** → 选择 **Build CWRT 360T7 Minimal (24.10-6.6)** → 点击 **Run workflow**：
   - `lan_ip`：保持默认 `192.168.10.1`
   - `upstream_ref`：默认 `openwrt-24.10-6.6`（如需完全锁定版本，可填入具体 commit SHA）
   - `create_release`：默认 `false`（仅下载 Actions Artifact，无需额外配置写权限；若需发布 Release 可勾 `true`）
4. 等待编译完成后，下载 Artifact 压缩包（含 `*-qihoo_360t7-squashfs-sysupgrade.bin`、`.manifest`、`SHA256SUMS`、`BUILD_INFO.txt`、`build.config`），校验 `SHA256SUMS` 后按 [docs/post-flash-migration.md](docs/post-flash-migration.md) 执行刷机与验收。

## 目录结构
- `config/360t7-minimal.config`：极简种子配置
- `scripts/customize.sh`：构建前裁剪默认膨胀包、修改默认 LAN、关闭默认开放 Wi-Fi、校验 360 T7 DTS
- `scripts/verify-config.sh`：编译前 `.config` 必选/禁用项门禁
- `scripts/verify-artifact.sh`：编译后镜像/DTB/manifest 校验与 `SHA256SUMS` 生成
- `files/etc/init.d/cwrt-hnat-off`：开机关闭 `mtkhnat` 硬件转发钩子
- `files/etc/uci-defaults/99-cwrt-defaults`：首次启动主机名、时区、国内 NTP、中文 LuCI 设置
- `.github/workflows/build-360t7-minimal.yml`：GitHub Actions 编译工作流
- `docs/post-flash-migration.md`：刷机、配置迁移、`fw4`/`nftables` 规则与全链路验收手册
