#!/usr/bin/env bash
# Pre-compile verification gate: validates expanded .config after `make defconfig`.
set -euo pipefail

CFG="${1:-.config}"
[ -f "$CFG" ] || { echo "FATAL: config file '$CFG' not found" >&2; exit 1; }

REQUIRED=(
  "CONFIG_TARGET_mediatek_filogic_DEVICE_qihoo_360t7=y"
  "CONFIG_PACKAGE_firewall4=y"
  "CONFIG_PACKAGE_nftables-json=y"
  "CONFIG_PACKAGE_kmod-nft-core=y"
  "CONFIG_PACKAGE_kmod-nft-nat=y"
  "CONFIG_PACKAGE_kmod-nft-connlimit=y"
  "CONFIG_PACKAGE_kmod-nf-conncount=y"
  "CONFIG_PACKAGE_kmod-wireguard=y"
  "CONFIG_PACKAGE_wireguard-tools=y"
  "CONFIG_PACKAGE_luci-proto-wireguard=y"
  "CONFIG_PACKAGE_ddns-scripts=y"
  "CONFIG_PACKAGE_ddns-scripts-cloudflare=y"
  "CONFIG_PACKAGE_luci-app-ddns=y"
  "CONFIG_PACKAGE_curl=y"
  "CONFIG_PACKAGE_ca-bundle=y"
  "CONFIG_PACKAGE_dnsmasq=y"
  "CONFIG_PACKAGE_dropbear=y"
  "CONFIG_PACKAGE_luci=y"
  "CONFIG_PACKAGE_kmod-conninfra=y"
  "CONFIG_MTK_CONNINFRA_APSOC_MT7981=y"
  "CONFIG_PACKAGE_kmod-warp=y"
  "CONFIG_WARP_VERSION=2"
  'CONFIG_WARP_CHIPSET="mt7981"'
  "CONFIG_PACKAGE_kmod-mt_wifi=y"
  "CONFIG_MTK_CHIP_MT7981=y"
  "CONFIG_MTK_FIRST_IF_MT7981=y"
  "CONFIG_PACKAGE_mtwifi-cfg=y"
  "CONFIG_PACKAGE_luci-app-mtwifi-cfg=y"
)

FORBIDDEN=(
  "CONFIG_PACKAGE_luci-app-passwall=y"
  "CONFIG_PACKAGE_sing-box=y"
  "CONFIG_PACKAGE_ddns-go=y"
  "CONFIG_PACKAGE_luci-app-ddns-go=y"
  "CONFIG_PACKAGE_ttyd=y"
  "CONFIG_PACKAGE_luci-app-ttyd=y"
  "CONFIG_PACKAGE_vlmcsd=y"
  "CONFIG_PACKAGE_luci-app-vlmcsd=y"
  "CONFIG_PACKAGE_luci-app-turboacc-mtk=y"
  "CONFIG_PACKAGE_kmod-ipt-fullconenat=y"
  "CONFIG_PACKAGE_mtwifi-wapp=y"
  "CONFIG_PACKAGE_luci-app-wrtbwmon=y"
  "CONFIG_PACKAGE_wrtbwmon=y"
  "CONFIG_PACKAGE_luci-app-eqos-mtk=y"
  "CONFIG_PACKAGE_miniupnpd=y"
  "CONFIG_PACKAGE_luci-app-upnp=y"
  "CONFIG_PACKAGE_openssh-sftp-server=y"
  "CONFIG_PACKAGE_dnsmasq-full=y"
)

fail=0
echo "=== Checking required .config symbols ==="
for sym in "${REQUIRED[@]}"; do
  if ! grep -Fxq "$sym" "$CFG"; then
    echo "MISSING REQUIRED: $sym" >&2
    fail=1
  fi
done

echo "=== Checking forbidden bloat/risk .config symbols ==="
for sym in "${FORBIDDEN[@]}"; do
  if grep -Fxq "$sym" "$CFG"; then
    echo "FORBIDDEN ENABLED: $sym" >&2
    fail=1
  fi
done

if [ "$fail" -ne 0 ]; then
  echo "FATAL: .config verification failed." >&2
  exit 1
fi

echo "SUCCESS: .config passed all required & forbidden checks."
