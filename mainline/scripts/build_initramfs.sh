#!/usr/bin/env bash
set -euo pipefail

# Build two minimal arm64 BusyBox initramfs images:
# 1) probe: timestamp marker + 25s auto-reboot to stock Android
# 2) ncm:   read-only blockdev + USB NCM gadget (172.16.42.1) + telnetd + 180s watchdog
#           + optional PID 1 switch_root into RAM Debian SquashFS + OverlayFS

BUSYBOX_BIN="$(cd "$(dirname "${1:?Usage: $0 <arm64-busybox-static> <out-dir>}")" && pwd)/$(basename "$1")"
OUT_DIR="${2:?Usage: $0 <arm64-busybox-static> <out-dir>}"
mkdir -p "$OUT_DIR"
OUT_DIR="$(cd "$OUT_DIR" && pwd)"

build_cpio() {
  local root_dir="$1"
  local out_cpio="$2"
  (cd "$root_dir" && find . | cpio -o -H newc --quiet | gzip -9 > "$out_cpio")
  echo "Built $out_cpio ($(du -h "$out_cpio" | awk '{print $1}'))"
}

# --- 1. Probe initramfs ---
PROBE_ROOT="$(mktemp -d)"
mkdir -p "$PROBE_ROOT"/{bin,dev,proc,sys,tmp}
cp "$BUSYBOX_BIN" "$PROBE_ROOT/bin/busybox"
chmod +x "$PROBE_ROOT/bin/busybox"
for app in sh echo sleep reboot mount dmesg cat; do
  ln -s busybox "$PROBE_ROOT/bin/$app"
done

cat > "$PROBE_ROOT/init" <<'EOF'
#!/bin/sh
export PATH=/bin
mount -t devtmpfs devtmpfs /dev
mount -t proc proc /proc
mount -t sysfs sysfs /sys

echo "=== RMX3820 MAINLINE PROBE ALIVE ===" > /dev/kmsg
cat /proc/uptime > /dev/kmsg
cat /proc/device-tree/compatible > /dev/kmsg 2>/dev/null || true

sleep 25
echo "=== RMX3820 PROBE AUTO-REBOOT ===" > /dev/kmsg
reboot -f
EOF
chmod +x "$PROBE_ROOT/init"
build_cpio "$PROBE_ROOT" "$OUT_DIR/initramfs-probe.cpio.gz"
rm -rf "$PROBE_ROOT"

# --- 2. USB NCM + RAM Debian switch_root initramfs ---
NCM_ROOT="$(mktemp -d)"
mkdir -p "$NCM_ROOT"/{bin,sbin,dev,proc,sys,run,tmp,etc,config,mnt,newroot}
cp "$BUSYBOX_BIN" "$NCM_ROOT/bin/busybox"
chmod +x "$NCM_ROOT/bin/busybox"
for app in sh echo sleep reboot mount umount dmesg cat ls ip ifconfig udhcpd telnetd blockdev mkdir ln seq grep awk wget tar gunzip losetup switch_root killall kill rm touch cp; do
  ln -s busybox "$NCM_ROOT/bin/$app"
done

cat > "$NCM_ROOT/etc/udhcpd.conf" <<'EOF'
start 172.16.42.2
end 172.16.42.10
interface usb0
lease_file /tmp/udhcpd.leases
option subnet 255.255.255.0
option lease 3600
EOF

cat > "$NCM_ROOT/init" <<'EOF'
#!/bin/sh
export PATH=/bin:/sbin
/bin/busybox --install -s /bin 2>/dev/null || true
mount -t devtmpfs devtmpfs /dev
mount -t proc proc /proc
mount -t sysfs sysfs /sys
mount -t tmpfs -o size=64M tmpfs /run
mkdir -p /dev/pts /sys/kernel/config
mount -t devpts devpts /dev/pts
mount -t configfs none /sys/kernel/config

# Safety first: set any visible internal UFS block devices read-only
for blk in /dev/sd[a-z] /dev/sd[a-z][0-9]*; do
  [ -b "$blk" ] && blockdev --setro "$blk" 2>/dev/null || true
done

# Auto-reboot watchdog (180s unless /run/keepalive exists)
(
  sleep 180
  if [ ! -f /run/keepalive ]; then
    echo "=== RMX3820 WATCHDOG TIMEOUT, REBOOTING ===" > /dev/kmsg
    reboot -f
  fi
) &
WATCHDOG_PID=$!

# Setup USB NCM gadget (wait up to 15s for UDC to finish async probe)
UDC=""
for i in $(seq 1 15); do
  for u in /sys/class/udc/*; do
    if [ -e "$u" ]; then
      UDC="${u##*/}"
      break
    fi
  done
  [ -n "$UDC" ] && break
  sleep 1
done

if [ -n "$UDC" ]; then
  G=/sys/kernel/config/usb_gadget/g1
  mkdir -p "$G/strings/0x409" "$G/configs/c.1/strings/0x409" "$G/functions/ncm.usb0"
  echo 0x1d6b > "$G/idVendor"
  echo 0x0104 > "$G/idProduct"
  echo "rmx3820-mainline" > "$G/strings/0x409/serialnumber"
  echo "realme" > "$G/strings/0x409/manufacturer"
  echo "RMX3820 Mainline" > "$G/strings/0x409/product"
  echo "NCM" > "$G/configs/c.1/strings/0x409/configuration"
  echo "02:00:00:00:00:01" > "$G/functions/ncm.usb0/dev_addr"
  echo "02:00:00:00:00:02" > "$G/functions/ncm.usb0/host_addr"
  ln -s "$G/functions/ncm.usb0" "$G/configs/c.1/"
  echo "$UDC" > "$G/UDC" 2>/dev/kmsg || echo "=== FAILED TO WRITE UDC: $UDC ===" > /dev/kmsg

  sleep 1
  ip link set usb0 up 2>/dev/null || ifconfig usb0 172.16.42.1 up
  ip addr add 172.16.42.1/24 dev usb0 2>/dev/null || true
  udhcpd /etc/udhcpd.conf &
  UDHCPD_PID=$!
  telnetd -l /bin/sh &
  TELNETD_PID=$!
else
  echo "=== RMX3820 DIAG: NO UDC FOUND ===" > /dev/kmsg
  sleep 3
  reboot -f
fi

# PID 1 event loop: stay in initramfs shell until /run/switch_root.ready is created
while true; do
  if [ -f /run/switch_root.ready ] && [ -x /newroot/sbin/init ]; then
    echo "=== RMX3820 SWITCHING ROOT TO RAM DEBIAN ===" > /dev/kmsg
    kill "$TELNETD_PID" "$UDHCPD_PID" "$WATCHDOG_PID" 2>/dev/null || true
    killall telnetd udhcpd 2>/dev/null || true
    sleep 1

    mkdir -p /newroot/dev /newroot/proc /newroot/sys /newroot/run
    # Mask Gunyah /hypervisor node so systemd-detect-virt reports "none"
    if [ -d /sys/firmware/devicetree/base/hypervisor ]; then
      mkdir -p /run/empty-hypervisor
      mount --bind /run/empty-hypervisor /sys/firmware/devicetree/base/hypervisor 2>/dev/kmsg || true
    fi

    mount --move /dev /newroot/dev
    mount --move /proc /newroot/proc
    mount --move /sys /newroot/sys
    mount --move /run /newroot/run

    exec switch_root /newroot /sbin/init
    echo "=== SWITCH_ROOT FAILED, REBOOTING ===" > /dev/kmsg
    reboot -f
  fi
  sleep 1
done
EOF
chmod +x "$NCM_ROOT/init"
build_cpio "$NCM_ROOT" "$OUT_DIR/initramfs-ncm.cpio.gz"
rm -rf "$NCM_ROOT"
