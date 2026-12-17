#!/usr/bin/env bash
set -euo pipefail

ROOTFS="${1:?Usage: $0 <rootfs-dir>}"

echo "=== Customizing Debian ARM64 RAM rootfs for realme GT5 (RMX3820) ==="

echo "rmx3820-debian" > "$ROOTFS/etc/hostname"
cat > "$ROOTFS/etc/hosts" <<'EOF'
127.0.0.1 localhost
127.0.1.1 rmx3820-debian
::1       localhost ip6-localhost ip6-loopback
EOF

# Empty fstab: pure RAM rootfs, never touch internal UFS partitions
cat > "$ROOTFS/etc/fstab" <<'EOF'
# Pure RAM SquashFS+OverlayFS root - internal UFS intentionally unmounted
EOF

# Configure USB NCM gadget interface (usb0 -> 172.16.42.1/24 + DHCP server)
mkdir -p "$ROOTFS/etc/systemd/network"
cat > "$ROOTFS/etc/systemd/network/10-usb0-ncm.network" <<'EOF'
[Match]
Name=usb0

[Network]
Address=172.16.42.1/24
DHCPServer=yes
ConfigureWithoutCarrier=yes
KeepConfiguration=static

[DHCPServer]
PoolOffset=2
PoolSize=10
EmitDNS=no
EmitRouter=no
EOF

# SSH development configuration (restricted to USB NCM subnet 172.16.42.0/24)
mkdir -p "$ROOTFS/etc/ssh/sshd_config.d" "$ROOTFS/etc/systemd/system/ssh.service.d"
cat > "$ROOTFS/etc/ssh/sshd_config.d/90-rmx3820-dev.conf" <<'EOF'
PermitRootLogin yes
PasswordAuthentication yes
UseDNS no
EOF

cat > "$ROOTFS/etc/systemd/system/ssh.service.d/10-usb-ncm-only.conf" <<'EOF'
[Service]
IPAddressDeny=any
IPAddressAllow=127.0.0.0/8
IPAddressAllow=::1/128
IPAddressAllow=172.16.42.0/24
EOF

# Safety fallback watchdog: auto-reboot back to stock Android after 240s if SSH isn't confirmed
cat > "$ROOTFS/usr/local/sbin/rmx3820-watchdog.sh" <<'EOF'
#!/bin/sh
sleep 240
if [ ! -f /run/debian-ssh-ok ]; then
  echo "=== RMX3820 DEBIAN WATCHDOG TIMEOUT, REBOOTING ===" > /dev/kmsg
  /sbin/reboot -f
fi
EOF
chmod +x "$ROOTFS/usr/local/sbin/rmx3820-watchdog.sh"

cat > "$ROOTFS/etc/systemd/system/rmx3820-watchdog.service" <<'EOF'
[Unit]
Description=RMX3820 RAM boot safety reboot watchdog
DefaultDependencies=no
After=local-fs.target

[Service]
Type=simple
ExecStart=/usr/local/sbin/rmx3820-watchdog.sh

[Install]
WantedBy=multi-user.target
EOF

# Auto-load verified hardware modules cleanly on cold boot
mkdir -p "$ROOTFS/etc/modules-load.d"
cat > "$ROOTFS/etc/modules-load.d/rmx3820.conf" <<'EOF'
panel_tianma_nt37705
msm
spi_geni_qcom
synaptics_tcm_spi
ath12k
hci_uart
qcom_pd_mapper
qcom_q6v5_pas
pmic_glink
qcom_battmgr
EOF

# Configure WCN7850 Bluetooth public address cleanly on cold boot
cat > "$ROOTFS/usr/local/sbin/rmx3820-bt-init.sh" <<'EOF'
#!/bin/sh
for i in $(seq 1 20); do
  if [ -d /sys/class/bluetooth/hci0 ]; then
    sleep 1
    true | btmgmt --index 0 public-addr 02:85:50:38:20:01 >/dev/null 2>&1 || true
    sleep 2
    true | btmgmt --index 0 power on >/dev/null 2>&1 || true
    exit 0
  fi
  sleep 1
done
EOF
chmod +x "$ROOTFS/usr/local/sbin/rmx3820-bt-init.sh"

cat > "$ROOTFS/etc/systemd/system/rmx3820-bt-init.service" <<'EOF'
[Unit]
Description=RMX3820 WCN7850 Bluetooth address initialization
After=bluetooth.service

[Service]
Type=simple
ExecStart=/usr/local/sbin/rmx3820-bt-init.sh

[Install]
WantedBy=multi-user.target
EOF

# Weston desktop configuration for 1240x2772@60Hz (3x HiDPI scale) + touch
mkdir -p "$ROOTFS/etc/xdg/weston"
cat > "$ROOTFS/etc/xdg/weston/weston.ini" <<'EOF'
[core]
idle-time=0

[output]
name=DSI-1
scale=3

[shell]
locking=false
panel-position=top
EOF

# Ensure NetworkManager does not interfere with USB NCM debug interface usb0
mkdir -p "$ROOTFS/etc/NetworkManager/conf.d"
cat > "$ROOTFS/etc/NetworkManager/conf.d/10-unmanaged-usb0.conf" <<'EOF'
[keyfile]
unmanaged-devices=interface-name:usb0
EOF

# Ensure firmware directory exists for local overlay injection
mkdir -p "$ROOTFS/lib/firmware" "$ROOTFS/lib/modules"

# Configure users, SSH host keys, locales, and systemd services inside chroot
chroot "$ROOTFS" /bin/bash -euo pipefail -c '
  echo "root:rmx3820" | chpasswd
  if ! id -u debian >/dev/null 2>&1; then
    useradd -m -s /bin/bash -G sudo,video,render,input,audio,netdev debian
  fi
  echo "debian:rmx3820" | chpasswd
  echo "debian ALL=(ALL) NOPASSWD:ALL" > /etc/sudoers.d/90-debian-nopasswd
  chmod 0440 /etc/sudoers.d/90-debian-nopasswd

  ssh-keygen -A

  systemctl enable systemd-networkd.service
  systemctl enable NetworkManager.service || true
  systemctl enable ssh.service
  systemctl enable seatd.service || true
  systemctl enable bluetooth.service || true
  systemctl enable rmx3820-bt-init.service
  systemctl enable rmx3820-watchdog.service
  systemctl mask systemd-networkd-wait-online.service || true
  systemctl mask systemd-resolved.service || true

  sed -i "s/^# *en_US.UTF-8/en_US.UTF-8/" /etc/locale.gen || true
  locale-gen || true
  echo "LANG=en_US.UTF-8" > /etc/default/locale

  rm -rf /var/lib/apt/lists/* /var/cache/apt/archives/*.deb /tmp/*
'

echo "=== Debian ARM64 RAM rootfs customization complete ==="
