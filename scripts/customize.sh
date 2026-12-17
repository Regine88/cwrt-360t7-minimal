#!/usr/bin/env bash
# Pre-build customization for CWRT (Qihoo 360 T7, 108M hanwckf U-Boot)
# Must be executed inside the cloned padavanonly/immortalwrt-mt798x-6.6 tree.
set -euo pipefail

LAN_IP="${LAN_IP:-192.168.10.1}"
BUILD_DATE="${BUILD_DATE:-$(TZ='Asia/Shanghai' date +'%Y%m%d')}"

echo "=== [1/5] Safety check: verify 360T7 108M NMBM DTS & sysupgrade.bin format ==="
DTS="target/linux/mediatek/dts/mt7981b-qihoo-360t7.dts"
MK="target/linux/mediatek/image/filogic.mk"
grep -q 'mediatek,nmbm;' "$DTS" || { echo "FATAL: mediatek,nmbm missing in $DTS" >&2; exit 1; }
grep -q 'reg = <0x0580000 0x6c00000>;' "$DTS" || { echo "FATAL: 108M ubi partition (0x0580000 0x6c00000) changed in $DTS" >&2; exit 1; }
awk '/define Device\/qihoo_360t7/,/^endef/' "$MK" | grep -q 'IMAGE/sysupgrade.bin := sysupgrade-tar | append-metadata' \
  || { echo "FATAL: qihoo_360t7 image recipe changed in $MK" >&2; exit 1; }
echo "DTS and image recipe verified OK."

echo "=== [2/5] Trim bloat from target DEFAULT_PACKAGES so make defconfig does not force-select them ==="
python3 - <<'PY'
from pathlib import Path
import re

mtk_mk = Path("target/linux/mediatek/Makefile")
text = mtk_mk.read_text()
pattern = re.compile(r"DEFAULT_PACKAGES \+= \\(?:\n[^\n]*\\)*\n[^\n]*")
m = pattern.search(text)
if not m:
    raise SystemExit("FATAL: DEFAULT_PACKAGES += block not found in target/linux/mediatek/Makefile")
clean_block = (
    "DEFAULT_PACKAGES += \\\n"
    "\tkmod-leds-gpio kmod-gpio-button-hotplug autocore-arm ethtool \\\n"
    "\tkmod-nft-nat kmod-wireguard"
)
mtk_mk.write_text(text[:m.start()] + clean_block + text[m.end():])

filogic_mk = Path("target/linux/mediatek/filogic/target.mk")
ftext = filogic_mk.read_text()
ftext = re.sub(r'(?<![A-Za-z0-9_-])kmod-phy-aquantia(?![A-Za-z0-9_-])', '', ftext)
filogic_mk.write_text(ftext)
print("Trimmed target/linux/mediatek/Makefile and filogic/target.mk cleanly.")
PY

echo "=== [3/5] Set default LAN IP to ${LAN_IP} in config_generate ==="
CFG_GEN="package/base-files/files/bin/config_generate"
python3 - "$CFG_GEN" "$LAN_IP" <<'PY'
import sys
from pathlib import Path

p = Path(sys.argv[1])
lan_ip = sys.argv[2]
text = p.read_text()
replaced = 0
for old in ['ipad=${ipaddr:-"192.168.6.1"}', 'ipad=${ipaddr:-"192.168.1.1"}']:
    if old in text:
        text = text.replace(old, f'ipad=${{ipaddr:-"{lan_ip}"}}')
        replaced += 1
if replaced == 0:
    raise SystemExit("FATAL: default LAN IP assignment not found in config_generate")
p.write_text(text)
print(f"Updated config_generate default LAN IP -> {lan_ip} ({replaced} match)")
PY

echo "=== [4/5] Disable unencrypted default Wi-Fi on first boot in mtwifi.sh ==="
MTWIFI_SH="package/mtk/applications/mtwifi-cfg/files/mtwifi.sh"
python3 - "$MTWIFI_SH" <<'PY'
import sys
from pathlib import Path

p = Path(sys.argv[1])
text = p.read_text()
needle = "set wireless.default_${dev}.encryption=none"
if needle not in text:
    raise SystemExit(f"FATAL: expected '{needle}' not found in {p}")
if "wireless.default_${dev}.disabled=1" not in text:
    text = text.replace(needle, needle + "\n\t\t\t\t\tset wireless.default_${dev}.disabled=1", 1)
    p.write_text(text)
    print("Patched mtwifi.sh: default Wi-Fi APs start disabled=1 until configured.")
PY

echo "=== [5/5] Tag output image prefix ==="
python3 - "$BUILD_DATE" <<'PY'
import sys, re
from pathlib import Path

p = Path("include/image.mk")
text = p.read_text()
prefix = f"cwrt-24.10-6.6-{sys.argv[1]}-"
new_text, count = re.subn(r'^IMG_PREFIX:=', f'IMG_PREFIX:={prefix}', text, count=1, flags=re.MULTILINE)
if count != 1:
    raise SystemExit("FATAL: IMG_PREFIX:= not found in include/image.mk")
p.write_text(new_text)
for line in new_text.splitlines():
    if line.startswith("IMG_PREFIX:="):
        print(line)
        break
PY
