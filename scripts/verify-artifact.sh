#!/usr/bin/env bash
# Post-build artifact verification gate & SHA256SUMS generator.
set -euo pipefail

BIN_DIR="${1:?Usage: verify-artifact.sh <bin/targets/mediatek/filogic>}"
cd "$BIN_DIR"

FW_FILE=$(ls -1 *-qihoo_360t7-squashfs-sysupgrade.bin 2>/dev/null | head -n 1 || true)
MANIFEST_FILE=$(ls -1 *-qihoo_360t7.manifest 2>/dev/null | head -n 1 || true)

[ -n "$FW_FILE" ] && [ -f "$FW_FILE" ] || { echo "FATAL: sysupgrade.bin not found in $BIN_DIR" >&2; exit 1; }
[ -n "$MANIFEST_FILE" ] && [ -f "$MANIFEST_FILE" ] || { echo "FATAL: manifest not found in $BIN_DIR" >&2; exit 1; }

echo "=== [1/4] Verify ustar tar magic & internal structure ($FW_FILE) ==="
MAGIC=$(dd if="$FW_FILE" bs=1 skip=257 count=5 2>/dev/null)
[ "$MAGIC" = "ustar" ] || { echo "FATAL: expected ustar tar magic, got '$MAGIC'" >&2; exit 1; }
tar -tf "$FW_FILE" | grep -Fxq "sysupgrade-qihoo_360t7/CONTROL"
tar -tf "$FW_FILE" | grep -Fxq "sysupgrade-qihoo_360t7/kernel"
tar -tf "$FW_FILE" | grep -Fxq "sysupgrade-qihoo_360t7/root"

echo "=== [2/4] Verify embedded DTB has mediatek,nmbm & 108M ubi (0x0580000 0x6c00000) ==="
python3 - "$FW_FILE" <<'PY'
import sys, tarfile, struct

def parse_fdt(data):
    magic, totalsize, off_struct, off_strings, _, _, _, _, size_strings, size_struct = struct.unpack_from(">10I", data, 0)
    assert magic == 0xd00dfeed
    pos, end = off_struct, off_struct + size_struct
    strings = data[off_strings:off_strings + size_strings]
    def gstr(o): return strings[o:strings.find(b'\x00', o)].decode('latin1')
    stack, nodes = [], {}
    while pos < end:
        tok, = struct.unpack_from(">I", data, pos); pos += 4
        if tok == 1:
            z = data.find(b'\x00', pos)
            stack.append(data[pos:z].decode('latin1'))
            pos = (z + 4) & ~3
            nodes["/" + "/".join(x for x in stack if x)] = {}
        elif tok == 2:
            stack.pop()
        elif tok == 3:
            plen, noff = struct.unpack_from(">2I", data, pos); pos += 8
            val = data[pos:pos + plen]
            pos = (pos + plen + 3) & ~3
            nodes["/" + "/".join(x for x in stack if x)][gstr(noff)] = val
        elif tok == 9:
            break
    return nodes

with tarfile.open(sys.argv[1], "r:") as tf:
    kdata = tf.extractfile("sysupgrade-qihoo_360t7/kernel").read()

fit = parse_fdt(kdata)
dtb = parse_fdt(fit["/images/fdt-1"]["data"])

nand = dtb["/soc/spi@1100a000/spi_nand@0"]
assert "mediatek,nmbm" in nand, "FATAL: mediatek,nmbm missing in compiled DTB"

ubi = dtb["/soc/spi@1100a000/spi_nand@0/partitions/partition@580000"]
assert ubi["label"].rstrip(b"\x00") == b"ubi", f"Unexpected label: {ubi['label']}"
reg = struct.unpack(">2I", ubi["reg"])
assert reg == (0x580000, 0x6c00000), f"FATAL: unexpected ubi reg {[hex(x) for x in reg]}"
print("Compiled DTB verified: mediatek,nmbm present, ubi = 0x580000 + 0x6c00000 (108M).")
PY

echo "=== [3/4] Verify manifest required & forbidden packages ==="
PKG_COUNT=$(wc -l < "$MANIFEST_FILE")
echo "Total packages in manifest: $PKG_COUNT"
for pkg in firewall4 kmod-nft-core kmod-nft-connlimit kmod-nf-conncount kmod-wireguard wireguard-tools luci-proto-wireguard ddns-scripts ddns-scripts-cloudflare luci-app-ddns curl ca-bundle dnsmasq dropbear kmod-mt_wifi mtwifi-cfg luci-app-mtwifi-cfg; do
  grep -Eq "^${pkg} - " "$MANIFEST_FILE" || { echo "FATAL: required package '$pkg' missing in manifest" >&2; exit 1; }
done
for bad in passwall sing-box ddns-go ttyd vlmcsd turboacc fullconenat mtwifi-wapp wrtbwmon eqos-mtk miniupnpd openssh-sftp-server; do
  if grep -Eqi "$bad" "$MANIFEST_FILE"; then
    echo "FATAL: forbidden package matching '$bad' found in manifest!" >&2
    grep -Ei "$bad" "$MANIFEST_FILE" >&2
    exit 1
  fi
done

echo "=== [4/4] Generate SHA256SUMS ==="
sha256sum "$FW_FILE" "$MANIFEST_FILE" > SHA256SUMS
ls -lh "$FW_FILE" "$MANIFEST_FILE" SHA256SUMS
cat SHA256SUMS
