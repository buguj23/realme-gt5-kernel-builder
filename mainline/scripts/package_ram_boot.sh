#!/usr/bin/env bash
set -euo pipefail

KERNEL_IMG="${1:?Usage: $0 <Image.gz> <dtb> <initramfs-dir> <out-dir>}"
DTB_IMG="${2:?}"
INITRAMFS_DIR="${3:?}"
OUT_DIR="${4:?}"
mkdir -p "$OUT_DIR"

CMDLINE="console=ttynull panic=30 oops=panic softlockup_panic=1 hung_task_panic=1"

for variant in probe ncm; do
  mkbootimg \
    --header_version 2 \
    --kernel "$KERNEL_IMG" \
    --ramdisk "$INITRAMFS_DIR/initramfs-${variant}.cpio.gz" \
    --dtb "$DTB_IMG" \
    --cmdline "$CMDLINE" \
    --pagesize 4096 \
    --base 0x00000000 \
    --kernel_offset 0x00008000 \
    --ramdisk_offset 0x01000000 \
    --dtb_offset 0x01f00000 \
    --tags_offset 0x00000100 \
    -o "$OUT_DIR/${variant}-ram-v2.img"
  echo "Packaged $OUT_DIR/${variant}-ram-v2.img ($(du -h "$OUT_DIR/${variant}-ram-v2.img" | awk '{print $1}'))"
done
