# CWRT 360 T7 极简自编译固件（ImmortalWrt 24.10 / Linux 6.6）

为 **Qihoo 360 T7（hanwckf 108M NMBM U-Boot）** 定制的极简、低攻击面边界路由固件构建仓库。全程不改动 `BL2`/`FIP`，目标兼容现有 hanwckf 108M U-Boot 布局。

## 核心设计特点
- **供应链收敛与权限隔离**：
  - 仅从 `padavanonly/immortalwrt-mt798x-6.6`（`openwrt-24.10-6.6`）构建，并由工作流对 `feeds.conf.default` 做白名单校验（仅允许 ImmortalWrt / OpenWrt 官方 GitHub feeds），不引入 `kenzok8/golang`、Passwall 等第三方未知依赖；
  - GitHub Actions 拆分为最小权限双 Job：`build` Job 仅持 `contents: read` 且不持久化凭据，可选 `release` Job 在隔离环境中重新校验 `SHA256SUMS` 后才持 `contents: write` 发布；
  - 产物附带 `BUILD_INFO.txt`（记录主仓库、配置仓库及全部 feeds 实际检出 SHA）与覆盖全部产物的 `SHA256SUMS`。注：指定主仓库 40 位 SHA 可锁定主树，但默认 `feeds.conf.default` 指向 24.10 移动分支；如需 100% 字节级复现，可按 `BUILD_INFO.txt` 同步锁定各 feed 提交。
- **剔除冗余与高风险组件**：精准裁剪 `passwall`、`sing-box`、`ddns-go`、`ttyd`、`vlmcsd`、`luci-app-turboacc-mtk`、`kmod-ipt-fullconenat`、`default-settings-chn`、`mtwifi-wapp`（含 EOL OpenSSL 1.1）、`wrtbwmon`、`eqos-mtk`、`miniupnpd`、`openssh-sftp-server` 以及 360 T7 无硬件对应的 USB/btrfs 驱动。
- **按需内置，刷后零 `opkg`**：内置 `kmod-nft-connlimit`、`kmod-nf-conncount`、`wireguard-tools`、`luci-proto-wireguard`、`ddns-scripts-cloudflare`、`luci-app-ddns`、`curl`、`ca-bundle`、`dnsmasq`、`kmod-mt_wifi`、`mtwifi-cfg`、`luci-app-mtwifi-cfg` 以及无线运行时必需的 `wifi-scripts`、`wireless-tools`、`iwinfo`、`lua`、`lua-cjson`、`luci-lib-nixio`、`datconf-lua`、`wifi-dats`。
- **默认安全与双门禁**：
  - 默认 LAN 经严格私网 IPv4 校验后设为 `192.168.10.1`（避免与光猫 `192.168.1.0/24` 冲突及切网段失联）；
  - 首次启动对 `wifi-device` 和 `wifi-iface` 双层设置 `disabled=1`，避免开放未加密 AP；
  - 内置 `S18` 启动脚本 `/etc/init.d/cwrt-hnat-off`（早于防火墙 `S19` 与网络 `S20`）关闭 `mtkhnat` 硬件转发钩子并回读校验，失败会显式报错写日志；同时默认关闭 `fw4` `flow_offloading`；
  - 编译前门禁（`scripts/verify-config.sh`）核验完整必需/禁用 Kconfig（含 `=y`/`=m` 与 `CONFIG_KERNEL_DEBUG_FS`）；编译后门禁（`scripts/verify-artifact.sh`）核验唯一镜像与 manifest 配对、`ustar`/`CONTROL`/SquashFS/`fwtool` 元数据、FIT 默认配置与哈希、完整 8 分区 NMBM DTB，以及 rootfs 内关键运行时文件。

## 使用步骤（GitHub Actions 云编译）

1. 在 GitHub 新建空仓库（私有或公开均可；实际编译耗时与额度取决于账号套餐与 runner 状态；本仓库不含任何凭据、密钥或真实隐私配置）。
2. 将本目录推送到 `main` 分支：
   ```sh
   git remote add origin <你的仓库地址>
   git push -u origin main
   ```
3. 打开 GitHub 仓库 → **Actions** → **Build CWRT 360T7 Minimal (24.10-6.6)** → **Run workflow**：
   - `lan_ip`：默认 `192.168.10.1`（仅允许合法私有单播 IPv4，且禁止 `192.168.1.0/24`）
   - `upstream_ref`：默认 `openwrt-24.10-6.6`，或填入完整 40 位 commit SHA
   - `create_release`：默认 `false`（仅上传 Actions Artifact）；设为 `true` 时由独立 `release` Job 校验并发布 Release
4. 下载 Artifact，按 `SHA256SUMS` 校验完整产物并审阅 `BUILD_INFO.txt` 后，严格依照 [docs/post-flash-migration.md](docs/post-flash-migration.md) 执行刷前只读检查、刷机与正负向全链路验收。

## 目录结构
- `config/360t7-minimal.config`：极简种子配置
- `scripts/customize.sh`：构建前安全检查、按包名精准裁剪、`LAN_IP` 严格校验、无线双层默认禁用
- `scripts/verify-config.sh`：编译前 `.config` 必需与禁用项（`=y`/`=m`）门禁
- `scripts/verify-artifact.sh`：编译后唯一产物配对、FIT 哈希、完整 8 分区 DTB、SquashFS 运行时文件与 manifest 精确包名门禁
- `files/etc/init.d/cwrt-hnat-off`：`S18` 关闭并回读校验 `mtkhnat` 硬件转发钩子
- `files/etc/uci-defaults/99-cwrt-defaults`：首次启动基础配置、关闭 `fw4` flow offloading 与启用 `cwrt-hnat-off`
- `.github/workflows/build-360t7-minimal.yml`：最小权限双 Job GitHub Actions 工作流
- `docs/post-flash-migration.md`：刷前核验、隔离首次启动、DSA/WireGuard/DDNS、`fw4`/`nftables` 规则与正负向验收手册
