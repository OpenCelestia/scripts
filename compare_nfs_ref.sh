#!/bin/bash
# SPDX-License-Identifier: Apache-2.0
# Compare anypi_luna_mi build output with a reference NFS runtime tree (vendor Xiaomi stack).
#
# Usage:
#   scripts/compare_nfs_ref.sh [NFS_BIN_DIR] [OUT_DIR]
#
# Defaults:
#   NFS_BIN_DIR=/home/lian/nfs/bin
#   OUT_DIR=./out/anypi_luna_mi

set -e

NFS="${1:-/home/lian/nfs/bin}"
OUT="${2:-./out/anypi_luna_mi}"
ROOT=$(cd "$(dirname "$0")/.." && pwd)
OUT="${OUT:-$ROOT/out/anypi_luna_mi}"

if [ ! -d "$NFS" ]; then
	echo "ERROR: NFS reference dir not found: $NFS" >&2
	exit 1
fi

echo "=== NFS reference: $NFS ==="
nfs_list=$(mktemp)
ls -1 "$NFS" | grep -v Zone.Identifier | sort > "$nfs_list"
echo "Files: $(wc -l < "$nfs_list")"

echo ""
echo "=== Celestia out: $OUT ==="
if [ ! -d "$OUT" ]; then
	echo "WARN: out dir missing — build with: ./build.sh --product-name anypi_luna_mi -a -p"
fi

check_out() {
	local name="$1"
	find "$OUT" -name "$name" 2>/dev/null | head -1
}

echo ""
printf "%-30s %-8s %-8s %s\n" "NAME" "NFS" "OUT" "NOTES"
printf "%-30s %-8s %-8s %s\n" "----" "---" "---" "-----"

compare_one() {
	local name="$1"
	local note="${2:-}"
	local nfs_ok=MISSING
	local out_ok=MISSING

	[ -e "$NFS/$name" ] && nfs_ok=OK
	if [ -n "$(check_out "$name")" ]; then
		out_ok=OK
	fi
	printf "%-30s %-8s %-8s %s\n" "$name" "$nfs_ok" "$out_ok" "$note"
}

# Reference vendor Xiaomi stack (NFS) vs Celestia MIKE integration
compare_one imi_mike                    "vendor main; Celestia uses luna_dev_main"
compare_one luna_dev_main               "Celestia entry"
compare_one libmike_cam_app.so          "Celestia MIKE wrapper SO"
compare_one libboardav.so               "vendor AV board lib"
compare_one libdevice_kitv2.so          "vendor device kit"
compare_one libimi_util.so              "vendor util"
compare_one libmiio_util.so             "miio util"
compare_one miio_client                 "miio daemon client"
compare_one mi_daemon                   "mi daemon"
compare_one mjtool                      "factory tool"
compare_one demo_mike                   "vendor demo"
compare_one cacert.pem                  "TLS CA bundle"
compare_one factory_config.txt          "factory triplet (MSC path skips)"
compare_one ak_crypto.ko                "crypto driver"
compare_one ak_hash.ko                  "hash driver"
compare_one cryptodev.ko                "crypto dev"
compare_one ak_mci.ko                   "SDIO/MCI"
compare_one ATBM6x6x_wifi_usb.ko       "6062-DU WiFi"
compare_one imi_helper_for_ble          "BLE helper dir"

echo ""
echo "=== Packaged usr.sqsh4 (if burntool present) ==="
USR_SQ="$OUT/burntool/usr.sqsh4"
if [ -f "$USR_SQ" ] && command -v unsquashfs >/dev/null 2>&1; then
	for f in luna_dev_main libmike_cam_app.so ak_crypto.ko ak_hash.ko cryptodev.ko ATBM6x6x_wifi_usb.ko cacert.pem; do
		if unsquashfs -ll "$USR_SQ" 2>/dev/null | grep -q "/$f$"; then
			printf "  usr.sqsh4: %s OK\n" "$f"
		else
			printf "  usr.sqsh4: %s MISSING\n" "$f"
		fi
	done
else
	echo "  (skip — no usr.sqsh4 or unsquashfs)"
fi

echo ""
echo "=== Architecture note ==="
echo "NFS tree = vendor imi_mike + libboardav/libdevice_kitv2 + miio_client/mi_daemon."
echo "Celestia = luna_dev_main + libmike_cam_app.so (MIKE linked via application/cloud/mike)."
echo "Missing NFS items are expected unless hybrid-packaging from NFS is added."

rm -f "$nfs_list"
