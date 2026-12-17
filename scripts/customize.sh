#!/usr/bin/env bash
# Pre-build customization for CWRT (Qihoo 360 T7, 108M hanwckf U-Boot)
# Must be executed inside the cloned padavanonly/immortalwrt-mt798x-6.6 tree.
# Designed to be idempotent across repeated invocations.
set -euo pipefail

LAN_IP="${LAN_IP:-192.168.10.1}"
BUILD_DATE="${BUILD_DATE:-$(TZ='Asia/Shanghai' date +'%Y%m%d')}"

echo "=== [0/5] Pre-validate inputs (LAN_IP strict RFC1918 & BUILD_DATE) before touching tree ==="
python3 - "$LAN_IP" "$BUILD_DATE" <<'PY'
import re, sys
from ipaddress import IPv4Address, IPv4Network

raw_ip = sys.argv[1].strip()
bdate = sys.argv[2].strip()
if not re.fullmatch(r"[0-9]{8}", bdate):
    raise SystemExit(f"FATAL: invalid BUILD_DATE '{bdate}'")
try:
    addr = IPv4Address(raw_ip)
except ValueError as e:
    raise SystemExit(f"FATAL: invalid LAN_IP '{raw_ip}': {e}")

rfc1918_nets = (
    IPv4Network("10.0.0.0/8"),
    IPv4Network("172.16.0.0/12"),
    IPv4Network("192.168.0.0/16"),
)
if not any(addr in net for net in rfc1918_nets):
    raise SystemExit(f"FATAL: LAN_IP '{addr}' must be strictly within RFC1918 (10/8, 172.16/12, 192.168/16)")
net24 = IPv4Network(f"{addr}/24", strict=False)
if addr in (net24.network_address, net24.broadcast_address):
    raise SystemExit(f"FATAL: LAN_IP '{addr}' cannot be a /24 network or broadcast address")
if addr in IPv4Network("192.168.1.0/24"):
    raise SystemExit(f"FATAL: LAN_IP '{addr}' conflicts with modem/U-Boot recovery subnet 192.168.1.0/24")
print(f"Inputs validated OK: LAN_IP={addr}, BUILD_DATE={bdate}")
PY

echo "=== [1/5] Safety check: verify 360T7 108M NMBM DTS & sysupgrade.bin recipe ==="
DTS="target/linux/mediatek/dts/mt7981b-qihoo-360t7.dts"
MK="target/linux/mediatek/image/filogic.mk"
grep -Fq 'mediatek,nmbm;' "$DTS" || { echo "FATAL: mediatek,nmbm missing in $DTS" >&2; exit 1; }
grep -Fq 'reg = <0x0580000 0x6c00000>;' "$DTS" || { echo "FATAL: 108M ubi partition (0x0580000 0x6c00000) changed in $DTS" >&2; exit 1; }
awk '/^define Device\/qihoo_360t7$/{flag=1} flag{print} flag && /^endef$/{exit}' "$MK" \
  | grep -Fq 'IMAGE/sysupgrade.bin := sysupgrade-tar | append-metadata' \
  || { echo "FATAL: qihoo_360t7 image recipe changed in $MK" >&2; exit 1; }
echo "DTS and image recipe verified OK."

echo "=== [2/5] Precisely trim known bloat packages from target DEFAULT_PACKAGES (idempotent) ==="
python3 - <<'PY'
from pathlib import Path
import re

def remove_tokens_from_default_packages(path: Path, to_remove: list[str], must_keep: list[str]) -> None:
    text = path.read_text()
    pattern = re.compile(r"(?m)^DEFAULT_PACKAGES \+= (?:[^\n]*\\\n)*[^\n]*$")
    matches = list(pattern.finditer(text))
    if len(matches) != 1:
        raise SystemExit(f"FATAL: expected exactly 1 DEFAULT_PACKAGES += block in {path}, found {len(matches)}")
    m = matches[0]
    block = m.group(0)
    body = block[len("DEFAULT_PACKAGES +="):]
    tokens = [tok for tok in re.split(r"[\\\s]+", body) if tok]
    remove_set = set(to_remove)
    removed = [tok for tok in tokens if tok in remove_set]
    kept = [tok for tok in tokens if tok not in remove_set]
    missing_keep = [k for k in must_keep if k not in kept]
    if missing_keep:
        raise SystemExit(f"FATAL: expected core packages missing from {path}: {missing_keep}")
    if not removed:
        print(f"{path}: already trimmed (kept {len(kept)} pkgs: {kept})")
        return
    lines = ["DEFAULT_PACKAGES += \\"]
    for idx in range(0, len(kept), 5):
        chunk = " ".join(kept[idx:idx + 5])
        suffix = " \\" if idx + 5 < len(kept) else ""
        lines.append(f"\t{chunk}{suffix}")
    new_block = "\n".join(lines)
    path.write_text(text[:m.start()] + new_block + text[m.end():])
    print(f"{path}: removed {len(removed)} pkgs, kept {len(kept)} pkgs: {kept}")

remove_tokens_from_default_packages(
    Path("target/linux/mediatek/Makefile"),
    [
        "kmod-nft-socket", "kmod-nft-tproxy", "kmod-inet-diag",
        "kmod-ipt-nat6", "kmod-ipt-nat", "kmod-dummy",
        "kmod-ipt-physdev", "kmod-nf-ipvs", "kmod-veth",
        "kmod-ipt-fullconenat", "kmod-fs-btrfs", "luci-app-ttyd",
        "automount", "blkid", "blockdev", "fdisk",
        "kmod-nls-cp437", "kmod-nls-iso8859-1", "kmod-usb2", "kmod-usb3",
        "kmod-usb-net-rndis", "usbutils",
    ],
    must_keep=["kmod-leds-gpio", "kmod-gpio-button-hotplug", "kmod-nft-nat", "kmod-wireguard"],
)
remove_tokens_from_default_packages(
    Path("target/linux/mediatek/filogic/target.mk"),
    ["kmod-phy-aquantia"],
    must_keep=["fitblk", "wpad-openssl", "uboot-envtools"],
)
PY

echo "=== [3/5] Validate LAN_IP strictly (RFC1918 only) and update config_generate (idempotent) ==="
CFG_GEN="package/base-files/files/bin/config_generate"
python3 - "$CFG_GEN" "$LAN_IP" <<'PY'
import sys
from ipaddress import IPv4Address, IPv4Network
from pathlib import Path

p = Path(sys.argv[1])
raw_ip = sys.argv[2].strip()
try:
    addr = IPv4Address(raw_ip)
except ValueError as e:
    raise SystemExit(f"FATAL: invalid LAN_IP '{raw_ip}': {e}")

rfc1918_nets = (
    IPv4Network("10.0.0.0/8"),
    IPv4Network("172.16.0.0/12"),
    IPv4Network("192.168.0.0/16"),
)
if not any(addr in net for net in rfc1918_nets):
    raise SystemExit(f"FATAL: LAN_IP '{addr}' must be strictly within RFC1918 (10/8, 172.16/12, 192.168/16)")

net24 = IPv4Network(f"{addr}/24", strict=False)
if addr in (net24.network_address, net24.broadcast_address):
    raise SystemExit(f"FATAL: LAN_IP '{addr}' cannot be a /24 network or broadcast address")

if addr in IPv4Network("192.168.1.0/24"):
    raise SystemExit(f"FATAL: LAN_IP '{addr}' conflicts with modem/U-Boot recovery subnet 192.168.1.0/24")

lan_ip = str(addr)
target_stmt = f'ipad=${{ipaddr:-"{lan_ip}"}}'
text = p.read_text()

if text.count(target_stmt) == 1:
    print(f"{p}: default LAN IP already set to {lan_ip}")
else:
    candidates = ['ipad=${ipaddr:-"192.168.6.1"}', 'ipad=${ipaddr:-"192.168.1.1"}']
    total_hits = sum(text.count(c) for c in candidates)
    if total_hits != 1:
        raise SystemExit(f"FATAL: expected exactly 1 default LAN IP occurrence in {p}, found {total_hits}")
    for old in candidates:
        if old in text:
            text = text.replace(old, target_stmt, 1)
    p.write_text(text)
    print(f"Updated {p} default LAN IP -> {lan_ip} (1 exact replacement)")
PY
sh -n "$CFG_GEN"

echo "=== [4/5] Disable unencrypted default Wi-Fi (device + iface) in mtwifi.sh (idempotent) ==="
MTWIFI_SH="package/mtk/applications/mtwifi-cfg/files/mtwifi.sh"
python3 - "$MTWIFI_SH" <<'PY'
import sys
from pathlib import Path

p = Path(sys.argv[1])
text = p.read_text()
dev_needle = "set wireless.${dev}.serialize=1"
vif_needle = "set wireless.default_${dev}.encryption=none"
if text.count(dev_needle) != 1 or text.count(vif_needle) != 1:
    raise SystemExit(f"FATAL: unexpected structure in {p} (dev={text.count(dev_needle)}, vif={text.count(vif_needle)})")

if "set wireless.${dev}.disabled=1" not in text:
    text = text.replace(dev_needle, dev_needle + "\n\t\t\t\t\tset wireless.${dev}.disabled=1", 1)
if "set wireless.default_${dev}.disabled=1" not in text:
    text = text.replace(vif_needle, vif_needle + "\n\t\t\t\t\tset wireless.default_${dev}.disabled=1", 1)
p.write_text(text)
print("Patched mtwifi.sh: both wifi-device and wifi-iface default to disabled=1.")
PY
sh -n "$MTWIFI_SH"

echo "=== [5/5] Tag output image prefix (idempotent across dates) ==="
python3 - "$BUILD_DATE" <<'PY'
import sys, re
from pathlib import Path

bdate = sys.argv[1].strip()
if not re.fullmatch(r"[0-9]{8}", bdate):
    raise SystemExit(f"FATAL: invalid BUILD_DATE '{bdate}'")

p = Path("include/image.mk")
text = p.read_text()
prefix = f"cwrt-{bdate}-"
matches = re.findall(r'^IMG_PREFIX:=.*$', text, flags=re.MULTILINE)
if len(matches) != 1:
    raise SystemExit(f"FATAL: expected 1 IMG_PREFIX:= line in {p}, found {len(matches)}")

new_text, count = re.subn(
    r'^IMG_PREFIX:=(?:cwrt-[0-9]{8}-)?',
    f'IMG_PREFIX:={prefix}',
    text,
    count=1,
    flags=re.MULTILINE,
)
if count != 1:
    raise SystemExit("FATAL: failed to update IMG_PREFIX:=")
p.write_text(new_text)
for line in new_text.splitlines():
    if line.startswith("IMG_PREFIX:="):
        print(line)
        break
PY
