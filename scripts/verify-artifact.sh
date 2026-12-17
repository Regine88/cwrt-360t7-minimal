#!/usr/bin/env bash
# Post-build artifact verification gate:
# - Ensures exactly one sysupgrade.bin and one matching manifest
# - Validates ustar tar structure, CONTROL, SquashFS rootfs, and fwtool trailer/metadata
# - Validates FIT default config, kernel/fdt hashes, and complete 108M NMBM DTB partition table
# - Inspects rootfs files via unsquashfs for Wi-Fi runtime (incl. Lua modules & DATs) & hardening
# - Validates exact package names in manifest (with constrained ABI match for libustream-openssl)
set -euo pipefail
shopt -s nullglob

REQUIRE_TOOLS=0
BIN_DIR=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --require-tools) REQUIRE_TOOLS=1 ;;
    -*) echo "Unknown option: $1" >&2; exit 2 ;;
    *) BIN_DIR="$1" ;;
  esac
  shift
done

[ -n "$BIN_DIR" ] || { echo "Usage: verify-artifact.sh [--require-tools] <bin/targets/mediatek/filogic>" >&2; exit 2; }
cd "$BIN_DIR"

IMAGES=( *-qihoo_360t7-squashfs-sysupgrade.bin )
MANIFESTS=( *-qihoo_360t7.manifest )

if (( ${#IMAGES[@]} != 1 )); then
  echo "FATAL: expected exactly 1 *-qihoo_360t7-squashfs-sysupgrade.bin, found ${#IMAGES[@]}" >&2
  exit 1
fi
if (( ${#MANIFESTS[@]} != 1 )); then
  echo "FATAL: expected exactly 1 *-qihoo_360t7.manifest, found ${#MANIFESTS[@]}" >&2
  exit 1
fi

FW_FILE="${IMAGES[0]}"
MANIFEST_FILE="${MANIFESTS[0]}"
FW_PREFIX="${FW_FILE%-squashfs-sysupgrade.bin}"
MAN_PREFIX="${MANIFEST_FILE%.manifest}"
if [[ "$FW_PREFIX" != "$MAN_PREFIX" ]]; then
  echo "FATAL: image/manifest prefix mismatch: '$FW_PREFIX' != '$MAN_PREFIX'" >&2
  exit 1
fi
echo "Verified single matching artifact pair: $FW_FILE + $MANIFEST_FILE"

TMP_WORK="$(mktemp -d)"
trap 'rm -rf "$TMP_WORK"' EXIT

echo "=== [1/4] Verify fwtool metadata, tar structure, CONTROL, SquashFS magic, FIT hashes & full DTB ==="
FWTOOL_BIN="${FWTOOL:-}"
if [ -z "$FWTOOL_BIN" ] && command -v fwtool >/dev/null 2>&1; then
  FWTOOL_BIN="$(command -v fwtool)"
fi

META_JSON_FILE=""
if [ -n "$FWTOOL_BIN" ] && [ -x "$FWTOOL_BIN" ]; then
  META_JSON_FILE="$TMP_WORK/fwtool-meta.json"
  "$FWTOOL_BIN" -i "$META_JSON_FILE" "$FW_FILE"
  echo "Extracted & CRC-verified metadata using real fwtool: $FWTOOL_BIN"
elif [ "$REQUIRE_TOOLS" -eq 1 ]; then
  echo "FATAL: --require-tools set but fwtool binary not found (set FWTOOL=...)" >&2
  exit 1
else
  echo "fwtool binary not installed locally; falling back to strict FWx0 trailer-chain validation."
fi

python3 - "$FW_FILE" "$META_JSON_FILE" <<'PY'
import hashlib
import json
import struct
import sys
import tarfile
import zlib

fw_path = sys.argv[1]
meta_json_path = sys.argv[2]

with open(fw_path, "rb") as f:
    raw = f.read()

if len(raw) < 1024 or raw[257:262] != b"ustar":
    raise SystemExit(f"FATAL: invalid ustar tar magic at offset 257: {raw[257:262]!r}")

# Validate OpenWrt fwtool metadata: prefer real fwtool output, plus strict FWx0 trailer chain walk
if meta_json_path:
    with open(meta_json_path, "r", encoding="utf-8") as mf:
        meta = json.load(mf)
else:
    pos = len(raw)
    meta = None
    for _ in range(8):
        if pos < 16:
            break
        tr = raw[pos - 16:pos]
        magic, _crc, ttype, size = struct.unpack(">4sIB3xI", tr)
        if magic != b"FWx0":
            break
        if size < 24 or size > pos:
            raise SystemExit(f"FATAL: malformed FWx0 trailer size={size} at pos={pos}")
        payload = raw[pos - size + 8:pos - 16]  # skip 8-byte fwimage_header
        if ttype == 1:  # FWIMAGE_INFO
            meta = json.loads(payload.rstrip(b"\x00").decode("utf-8", "strict"))
            break
        pos -= size
    if meta is None:
        raise SystemExit("FATAL: valid FWx0 FWIMAGE_INFO metadata trailer not found")

if "qihoo,360t7" not in meta.get("supported_devices", []):
    raise SystemExit(f"FATAL: qihoo,360t7 missing in fwtool metadata supported_devices: {meta}")
print("fwtool metadata verified:", meta.get("supported_devices"), meta.get("version"))

# Single-pass strict tar validation
with tarfile.open(fw_path, "r:") as tf:
    members = tf.getmembers()
    names = [m.name for m in members]
    if len(names) != len(set(names)):
        raise SystemExit(f"FATAL: duplicate tar entries found: {names}")
    expected_dir = "sysupgrade-qihoo_360t7"
    expected_files = {f"{expected_dir}/CONTROL", f"{expected_dir}/kernel", f"{expected_dir}/root"}
    for m in members:
        if m.name in (expected_dir, expected_dir + "/"):
            if not m.isdir():
                raise SystemExit(f"FATAL: {m.name} is not a directory")
        elif m.name in expected_files:
            if not m.isfile() or m.size <= 0:
                raise SystemExit(f"FATAL: {m.name} must be a non-empty regular file (size={m.size})")
        else:
            raise SystemExit(f"FATAL: unexpected tar entry '{m.name}'")
    present_files = {m.name for m in members if m.isfile()}
    if present_files != expected_files:
        raise SystemExit(f"FATAL: missing expected tar files: {expected_files - present_files}")

    control = tf.extractfile(f"{expected_dir}/CONTROL").read().decode("utf-8", "strict")
    if "BOARD=qihoo_360t7" not in control.splitlines():
        raise SystemExit(f"FATAL: unexpected CONTROL content: {control!r}")

    kdata = tf.extractfile(f"{expected_dir}/kernel").read()
    root_hdr = tf.extractfile(f"{expected_dir}/root").read(16)
    if root_hdr[:4] != b"hsqs":
        raise SystemExit(f"FATAL: rootfs is not little-endian SquashFS (magic={root_hdr[:4]!r})")
    print(f"tar & SquashFS verified: kernel={len(kdata)} B, CONTROL={control.strip()}")

def parse_fdt(data: bytes) -> dict:
    if len(data) < 40:
        raise SystemExit("FATAL: FDT truncated (<40 bytes)")
    magic, totalsize, off_struct, off_strings, _off_rsv, _version, _last_comp, _boot_cpu, size_strings, size_struct = struct.unpack_from(">10I", data, 0)
    if magic != 0xd00dfeed:
        raise SystemExit(f"FATAL: bad FDT magic {hex(magic)}")
    if totalsize < 40 or totalsize > len(data):
        raise SystemExit(f"FATAL: invalid FDT totalsize {totalsize} (buf={len(data)})")
    if off_struct + size_struct > totalsize or off_strings + size_strings > totalsize:
        raise SystemExit("FATAL: FDT struct/strings block exceeds totalsize")

    pos = off_struct
    end = off_struct + size_struct
    strings = data[off_strings:off_strings + size_strings]

    def gstr(soff: int) -> str:
        if soff < 0 or soff >= len(strings):
            raise SystemExit(f"FATAL: FDT string offset out of bounds: {soff}")
        z = strings.find(b"\x00", soff)
        if z == -1:
            raise SystemExit(f"FATAL: unterminated FDT string at {soff}")
        return strings[soff:z].decode("latin1")

    stack: list[str] = []
    nodes: dict[str, dict[str, bytes]] = {}
    saw_end = False
    while pos + 4 <= end:
        tok, = struct.unpack_from(">I", data, pos)
        pos += 4
        if tok == 1:  # FDT_BEGIN_NODE
            z = data.find(b"\x00", pos, end)
            if z == -1:
                raise SystemExit("FATAL: unterminated FDT node name")
            name = data[pos:z].decode("latin1")
            pos = (z + 4) & ~3
            stack.append(name)
            path = "/" + "/".join(x for x in stack if x)
            if path in nodes:
                raise SystemExit(f"FATAL: duplicate FDT node '{path}'")
            nodes[path] = {}
        elif tok == 2:  # FDT_END_NODE
            if not stack:
                raise SystemExit("FATAL: unbalanced FDT_END_NODE")
            stack.pop()
        elif tok == 3:  # FDT_PROP
            if pos + 8 > end or not stack:
                raise SystemExit("FATAL: malformed FDT_PROP")
            plen, noff = struct.unpack_from(">2I", data, pos)
            pos += 8
            if pos + plen > end:
                raise SystemExit("FATAL: FDT_PROP length exceeds struct block")
            val = data[pos:pos + plen]
            pos = (pos + plen + 3) & ~3
            path = "/" + "/".join(x for x in stack if x)
            nodes[path][gstr(noff)] = val
        elif tok == 4:  # FDT_NOP
            continue
        elif tok == 9:  # FDT_END
            saw_end = True
            break
        else:
            raise SystemExit(f"FATAL: unknown FDT token {tok}")

    if not saw_end or stack:
        raise SystemExit(f"FATAL: incomplete FDT (saw_end={saw_end}, stack={stack})")
    return nodes

def verify_fit_hashes(fit: dict, img_path: str) -> bytes:
    img = fit.get(img_path)
    if not img or "data" not in img:
        raise SystemExit(f"FATAL: FIT image '{img_path}' missing data")
    blob = img["data"]
    checked = 0
    for p, props in fit.items():
        if p.startswith(img_path + "/hash") and "algo" in props and "value" in props:
            algo = props["algo"].rstrip(b"\x00").decode("latin1")
            expected = props["value"]
            if algo == "crc32":
                actual = struct.pack(">I", zlib.crc32(blob) & 0xffffffff)
            elif algo == "sha1":
                actual = hashlib.sha1(blob).digest()
            elif algo == "sha256":
                actual = hashlib.sha256(blob).digest()
            else:
                continue
            if actual != expected:
                raise SystemExit(f"FATAL: FIT hash mismatch on {p} ({algo})")
            checked += 1
    if checked == 0:
        raise SystemExit(f"FATAL: no FIT hashes found for {img_path}")
    return blob

fit = parse_fdt(kdata)
cfgs = fit.get("/configurations")
if not cfgs or "default" not in cfgs:
    raise SystemExit("FATAL: FIT /configurations/default missing")
def_cfg_name = cfgs["default"].rstrip(b"\x00").decode("latin1")
def_cfg = fit.get(f"/configurations/{def_cfg_name}")
if not def_cfg or "kernel" not in def_cfg or "fdt" not in def_cfg:
    raise SystemExit(f"FATAL: FIT default config '{def_cfg_name}' incomplete")

kern_name = def_cfg["kernel"].rstrip(b"\x00").decode("latin1")
fdt_name = def_cfg["fdt"].rstrip(b"\x00").decode("latin1")
verify_fit_hashes(fit, f"/images/{kern_name}")
dtb_blob = verify_fit_hashes(fit, f"/images/{fdt_name}")
print(f"FIT verified: default={def_cfg_name}, kernel={kern_name}, fdt={fdt_name} (hashes OK)")

# Full DTB validation
dtb = parse_fdt(dtb_blob)
root_compat = [s for s in dtb["/"].get("compatible", b"").split(b"\x00") if s]
if b"qihoo,360t7" not in root_compat:
    raise SystemExit(f"FATAL: DTB root compatible missing qihoo,360t7: {root_compat}")

spi0 = dtb.get("/soc/spi@1100a000", {})
if spi0.get("status", b"").rstrip(b"\x00") != b"okay":
    raise SystemExit(f"FATAL: spi@1100a000 not enabled: {spi0.get('status')!r}")

nand = dtb.get("/soc/spi@1100a000/spi_nand@0")
if not nand or "mediatek,nmbm" not in nand:
    raise SystemExit("FATAL: spi_nand@0 missing mediatek,nmbm")
if struct.unpack(">I", nand.get("mediatek,bmt-max-ratio", b"\x00\x00\x00\x00"))[0] != 1:
    raise SystemExit("FATAL: unexpected mediatek,bmt-max-ratio")
if struct.unpack(">I", nand.get("mediatek,bmt-max-reserved-blocks", b"\x00\x00\x00\x00"))[0] != 64:
    raise SystemExit("FATAL: unexpected mediatek,bmt-max-reserved-blocks")

expected_parts = [
    ("bl2",        0x0000000, 0x0100000, True),
    ("u-boot-env", 0x0100000, 0x0080000, False),
    ("Factory",    0x0180000, 0x0200000, True),
    ("fip",        0x0380000, 0x0200000, True),
    ("ubi",        0x0580000, 0x6c00000, False),
    ("config",     0x7180000, 0x0100000, True),
    ("factory",    0x7280000, 0x0080000, True),
    ("log",        0x7300000, 0x0700000, True),
]
part_prefix = "/soc/spi@1100a000/spi_nand@0/partitions/"
actual_parts = []
for p, props in dtb.items():
    if p.startswith(part_prefix) and "/" not in p[len(part_prefix):]:
        label = props["label"].rstrip(b"\x00").decode("latin1")
        off, size = struct.unpack(">2I", props["reg"])
        ro = "read-only" in props
        actual_parts.append((label, off, size, ro))

actual_parts.sort(key=lambda x: x[1])
if actual_parts != expected_parts:
    raise SystemExit(f"FATAL: DTB partition table mismatch!\nExpected: {expected_parts}\nActual:   {actual_parts}")

for i in range(len(actual_parts) - 1):
    if actual_parts[i][1] + actual_parts[i][2] > actual_parts[i + 1][1]:
        raise SystemExit(f"FATAL: overlapping partitions {actual_parts[i]} and {actual_parts[i+1]}")

print("Full DTB partition table & NMBM parameters verified OK (8 partitions, 108M ubi).")
PY

echo "=== [2/4] dumpimage check ==="
if command -v dumpimage >/dev/null 2>&1; then
  tar -xOf "$FW_FILE" "sysupgrade-qihoo_360t7/kernel" > "$TMP_WORK/kernel.fit"
  dumpimage -l "$TMP_WORK/kernel.fit" | head -n 35
elif [ "$REQUIRE_TOOLS" -eq 1 ]; then
  echo "FATAL: --require-tools set but dumpimage not found" >&2
  exit 1
else
  echo "dumpimage not installed locally; skipped (covered by Python FIT parser)."
fi

echo "=== [3/4] Inspect compiled SquashFS rootfs runtime files ==="
if command -v unsquashfs >/dev/null 2>&1; then
  tar -xOf "$FW_FILE" "sysupgrade-qihoo_360t7/root" > "$TMP_WORK/root.sqsh"
  unsquashfs -lc "$TMP_WORK/root.sqsh" > "$TMP_WORK/filelist.txt"
  for req_file in \
    "squashfs-root/sbin/wifi" \
    "squashfs-root/sbin/mtwifi_cfg" \
    "squashfs-root/sbin/l1util" \
    "squashfs-root/lib/wifi/mtwifi.sh" \
    "squashfs-root/lib/netifd/wireless/mtwifi.sh" \
    "squashfs-root/etc/hotplug.d/net/10-mtwifi-detect" \
    "squashfs-root/etc/wireless/l1profile.dat" \
    "squashfs-root/usr/bin/lua" \
    "squashfs-root/etc/init.d/cwrt-hnat-off" \
    "squashfs-root/etc/uci-defaults/99-cwrt-defaults" \
    "squashfs-root/lib/firmware/WIFI_RAM_CODE_MT7981.bin" \
    "squashfs-root/lib/firmware/7981_WACPU_RAM_CODE_release.bin" \
    "squashfs-root/lib/firmware/mt7981_patch_e1_hdr.bin"; do
    grep -Fxq "$req_file" "$TMP_WORK/filelist.txt" \
      || { echo "FATAL: missing critical rootfs file: $req_file" >&2; exit 1; }
  done
  for req_pat in '/iwpriv$' '/nixio\.so$' '/cjson\.so$' '^squashfs-root/etc/wireless/mediatek/.*\.dat$'; do
    grep -Eq "$req_pat" "$TMP_WORK/filelist.txt" \
      || { echo "FATAL: missing runtime file matching '$req_pat' in rootfs" >&2; exit 1; }
  done
  for bad_file in 'libssl\.so\.1\.1' 'libcrypto\.so\.1\.1' '/ttyd$' '/vlmcsd$' '/ddns-go$' '/sing-box$'; do
    if grep -Eq "$bad_file" "$TMP_WORK/filelist.txt"; then
      echo "FATAL: forbidden binary/library matched '$bad_file' in rootfs!" >&2
      exit 1
    fi
  done
  unsquashfs -no-progress -d "$TMP_WORK/ext" "$TMP_WORK/root.sqsh" lib/wifi/mtwifi.sh >/dev/null
  grep -Fq 'set wireless.${dev}.disabled=1' "$TMP_WORK/ext/lib/wifi/mtwifi.sh" \
    || { echo "FATAL: wifi-device disabled=1 missing in compiled rootfs mtwifi.sh" >&2; exit 1; }
  grep -Fq 'set wireless.default_${dev}.disabled=1' "$TMP_WORK/ext/lib/wifi/mtwifi.sh" \
    || { echo "FATAL: wifi-iface disabled=1 missing in compiled rootfs mtwifi.sh" >&2; exit 1; }
  echo "SquashFS rootfs inspection passed (Wi-Fi tools, Lua modules, DATs, MT7981 firmware, cwrt-hnat-off, disabled AP)."
elif [ "$REQUIRE_TOOLS" -eq 1 ]; then
  echo "FATAL: --require-tools set but unsquashfs not found" >&2
  exit 1
else
  echo "unsquashfs not installed locally; rootfs inspection skipped in standalone mode."
fi

echo "=== [4/4] Verify exact package names in manifest ==="
PKG_NAMES="$(awk '{print $1}' "$MANIFEST_FILE")"
PKG_COUNT="$(wc -l < "$MANIFEST_FILE" | tr -d ' ')"
echo "Total packages in manifest: $PKG_COUNT"

REQ_PKGS=(
  base-files dropbear dnsmasq odhcp6c odhcpd-ipv6only ppp ppp-mod-pppoe
  curl ca-bundle firewall4 nftables-json
  kmod-nft-core kmod-nft-nat kmod-nft-fib kmod-nft-connlimit kmod-nf-conncount
  kmod-wireguard wireguard-tools luci-proto-wireguard
  ddns-scripts ddns-scripts-services ddns-scripts-cloudflare luci-app-ddns
  luci luci-base uhttpd uhttpd-mod-ubus wpad-openssl
  kmod-conninfra kmod-mediatek_hnat kmod-warp kmod-mt_wifi
  wifi-scripts wireless-tools iwinfo lua lua-cjson luci-lib-nixio datconf-lua wifi-dats
  mtwifi-cfg luci-app-mtwifi-cfg
)
for pkg in "${REQ_PKGS[@]}"; do
  printf '%s\n' "$PKG_NAMES" | grep -Fxq "$pkg" \
    || { echo "FATAL: required package '$pkg' missing in manifest" >&2; exit 1; }
done

# ABI-suffixed packages (e.g., libustream-openssl20201210)
printf '%s\n' "$PKG_NAMES" | grep -Eq '^libustream-openssl([0-9]+)?$' \
  || { echo "FATAL: required ABI package matching '^libustream-openssl([0-9]+)?$' missing in manifest" >&2; exit 1; }

FORBIDDEN_REGEX='^(default-settings|default-settings-chn|.*passwall.*|sing-box|.*ddns-go.*|.*ttyd.*|.*vlmcsd.*|.*turboacc.*|.*fullcone.*|mtwifi-wapp|.*wrtbwmon.*|.*eqos-mtk.*|miniupnpd|luci-app-upnp|openssh-sftp-server|dnsmasq-full|dnsmasq-dhcpv6|wpad-basic-.*|automount|kmod-fs-btrfs|kmod-usb2|kmod-usb3)$'
BAD_HITS="$(printf '%s\n' "$PKG_NAMES" | grep -Ei "$FORBIDDEN_REGEX" || true)"
if [ -n "$BAD_HITS" ]; then
  echo "FATAL: forbidden packages found in manifest:" >&2
  printf '%s\n' "$BAD_HITS" >&2
  exit 1
fi

echo "SUCCESS: all artifact, DTB, rootfs, and manifest gates passed."
