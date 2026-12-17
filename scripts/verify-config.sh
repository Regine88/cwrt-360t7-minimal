#!/usr/bin/env bash
# Pre-compile verification gate: validates expanded .config after `make defconfig`.
set -euo pipefail

CFG="${1:-.config}"
[ -f "$CFG" ] || { echo "FATAL: config file '$CFG' not found" >&2; exit 1; }

REQUIRED=(
  "CONFIG_TARGET_mediatek=y"
  "CONFIG_TARGET_mediatek_filogic=y"
  "CONFIG_TARGET_mediatek_filogic_DEVICE_qihoo_360t7=y"
  "CONFIG_TARGET_ROOTFS_SQUASHFS=y"
  "CONFIG_KERNEL_DEBUG_FS=y"
  "CONFIG_PACKAGE_base-files=y"
  "CONFIG_PACKAGE_dropbear=y"
  "CONFIG_PACKAGE_dnsmasq=y"
  "CONFIG_PACKAGE_odhcp6c=y"
  "CONFIG_PACKAGE_odhcpd-ipv6only=y"
  "CONFIG_PACKAGE_ppp=y"
  "CONFIG_PACKAGE_ppp-mod-pppoe=y"
  "CONFIG_PACKAGE_curl=y"
  "CONFIG_PACKAGE_ca-bundle=y"
  "CONFIG_PACKAGE_libustream-openssl=y"
  "CONFIG_PACKAGE_firewall4=y"
  "CONFIG_PACKAGE_nftables-json=y"
  "CONFIG_PACKAGE_kmod-nft-core=y"
  "CONFIG_PACKAGE_kmod-nft-nat=y"
  "CONFIG_PACKAGE_kmod-nft-fib=y"
  "CONFIG_PACKAGE_kmod-nft-connlimit=y"
  "CONFIG_PACKAGE_kmod-nf-conncount=y"
  "CONFIG_PACKAGE_kmod-wireguard=y"
  "CONFIG_PACKAGE_wireguard-tools=y"
  "CONFIG_PACKAGE_luci-proto-wireguard=y"
  "CONFIG_PACKAGE_ddns-scripts=y"
  "CONFIG_PACKAGE_ddns-scripts-services=y"
  "CONFIG_PACKAGE_ddns-scripts-cloudflare=y"
  "CONFIG_PACKAGE_luci-app-ddns=y"
  "CONFIG_PACKAGE_luci=y"
  "CONFIG_PACKAGE_luci-base=y"
  "CONFIG_PACKAGE_uhttpd=y"
  "CONFIG_PACKAGE_uhttpd-mod-ubus=y"
  "CONFIG_PACKAGE_wpad-openssl=y"
  "CONFIG_PACKAGE_kmod-conninfra=y"
  "CONFIG_MTK_CONNINFRA_APSOC_MT7981=y"
  "CONFIG_PACKAGE_kmod-ipt-nat=y"
  "CONFIG_PACKAGE_kmod-mediatek_hnat=y"
  "CONFIG_PACKAGE_kmod-warp=y"
  "CONFIG_WARP_VERSION=2"
  'CONFIG_WARP_CHIPSET="mt7981"'
  "CONFIG_PACKAGE_kmod-mt_wifi=y"
  "CONFIG_MTK_CHIP_MT7981=y"
  "CONFIG_MTK_FIRST_IF_MT7981=y"
  "CONFIG_MTK_FIRST_IF_EEPROM_FLASH=y"
  "CONFIG_MTK_MT7981_NEW_FW=y"
  "CONFIG_MTK_MT_WIFI=m"
  "CONFIG_MTK_WIFI_MODE_AP=m"
  "CONFIG_MTK_MT_AP_SUPPORT=m"
  "CONFIG_MTK_MGMT_TXPWR_CTRL=y"
  "CONFIG_MTK_WLAN_HOOK=y"
  "CONFIG_MTK_FAST_NAT_SUPPORT=y"
  "CONFIG_MTK_WHNAT_SUPPORT=m"
  "CONFIG_MTK_WARP_V2=y"
  'CONFIG_first_card_name="MT7981"'
  "CONFIG_PACKAGE_wifi-scripts=y"
  "CONFIG_PACKAGE_wireless-tools=y"
  "CONFIG_PACKAGE_iwinfo=y"
  "CONFIG_PACKAGE_lua=y"
  "CONFIG_PACKAGE_lua-cjson=y"
  "CONFIG_PACKAGE_luci-lib-nixio=y"
  "CONFIG_PACKAGE_datconf-lua=y"
  "CONFIG_PACKAGE_wifi-dats=y"
  "CONFIG_PACKAGE_mtwifi-cfg=y"
  "CONFIG_PACKAGE_luci-app-mtwifi-cfg=y"
)

# Forbidden symbols (neither =y nor =m allowed)
FORBIDDEN_PREFIXES=(
  "CONFIG_PACKAGE_default-settings"
  "CONFIG_PACKAGE_default-settings-chn"
  "CONFIG_PACKAGE_luci-app-passwall"
  "CONFIG_PACKAGE_sing-box"
  "CONFIG_PACKAGE_ddns-go"
  "CONFIG_PACKAGE_luci-app-ddns-go"
  "CONFIG_PACKAGE_ttyd"
  "CONFIG_PACKAGE_luci-app-ttyd"
  "CONFIG_PACKAGE_vlmcsd"
  "CONFIG_PACKAGE_luci-app-vlmcsd"
  "CONFIG_PACKAGE_luci-app-turboacc-mtk"
  "CONFIG_PACKAGE_kmod-ipt-fullconenat"
  "CONFIG_PACKAGE_kmod-nft-fullcone"
  "CONFIG_PACKAGE_mtwifi-wapp"
  "CONFIG_PACKAGE_luci-app-wrtbwmon"
  "CONFIG_PACKAGE_wrtbwmon"
  "CONFIG_PACKAGE_luci-app-eqos-mtk"
  "CONFIG_PACKAGE_miniupnpd"
  "CONFIG_PACKAGE_luci-app-upnp"
  "CONFIG_PACKAGE_openssh-sftp-server"
  "CONFIG_PACKAGE_dnsmasq-full"
  "CONFIG_PACKAGE_dnsmasq-dhcpv6"
  "CONFIG_PACKAGE_wpad-basic-mbedtls"
  "CONFIG_PACKAGE_wpad-basic-openssl"
  "CONFIG_PACKAGE_automount"
  "CONFIG_PACKAGE_kmod-fs-btrfs"
  "CONFIG_PACKAGE_kmod-usb2"
  "CONFIG_PACKAGE_kmod-usb3"
)

fail=0
echo "=== Checking required .config symbols (${#REQUIRED[@]}) ==="
for sym in "${REQUIRED[@]}"; do
  if ! grep -Fxq "$sym" "$CFG"; then
    echo "MISSING REQUIRED: $sym" >&2
    fail=1
  fi
done

echo "=== Checking forbidden bloat/risk .config symbols (${#FORBIDDEN_PREFIXES[@]}) ==="
for sym in "${FORBIDDEN_PREFIXES[@]}"; do
  if grep -Eq "^${sym}=(y|m)$" "$CFG"; then
    echo "FORBIDDEN ENABLED: $(grep -E "^${sym}=(y|m)$" "$CFG")" >&2
    fail=1
  fi
done

if grep -Eqi '^CONFIG_.*FULLCONE.*=(y|m)$' "$CFG"; then
  echo "FORBIDDEN FULLCONE SYMBOL ENABLED:" >&2
  grep -Ei '^CONFIG_.*FULLCONE.*=(y|m)$' "$CFG" >&2
  fail=1
fi

if [ "$fail" -ne 0 ]; then
  echo "FATAL: .config verification failed." >&2
  exit 1
fi

echo "SUCCESS: .config passed all required & forbidden checks."
