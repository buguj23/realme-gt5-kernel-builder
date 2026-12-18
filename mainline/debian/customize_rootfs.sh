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
i2c_qcom_geni
i2c_dev
ath12k
hci_uart
qcom_pd_mapper
qcom_q6v5_pas
pmic_glink
qcom_battmgr
q6prm
q6prm_clocks
snd_q6apm
q6apm_dai
q6apm_lpass_dais
pinctrl_sm8550_lpass_lpi
snd_soc_lpass_rx_macro
snd_soc_lpass_tx_macro
snd_soc_lpass_va_macro
soundwire_qcom
snd_soc_wcd938x_sdw
snd_soc_wcd938x
snd_soc_tfa9873
snd_soc_sc8280xp
qcom_iris
fastrpc
nxp_nci_i2c
leds_qcom_flash
ir_spi
pmic_glink_altmode
ucsi_glink
qcom_pmic_tcpm
EOF

# Configure WCN7850 Bluetooth public address cleanly once firmware download completes
cat > "$ROOTFS/usr/local/sbin/rmx3820-bt-init.sh" <<'EOF'
#!/bin/sh
for i in $(seq 1 30); do
  if hciconfig hci0 2>/dev/null | grep -q "00:00:00:00:5A:AD"; then
    true | btmgmt --index 0 public-addr 02:85:50:38:20:01 >/dev/null 2>&1 || true
    sleep 3
    true | btmgmt --index 0 power on >/dev/null 2>&1 || true
    exit 0
  fi
  if hciconfig hci0 2>/dev/null | grep -q "UP RUNNING"; then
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

# Configure default ALSA AudioReach + WCD9385 RX/TX routes once card 0 registers
cat > "$ROOTFS/usr/local/sbin/rmx3820-audio-init.sh" <<'EOF'
#!/bin/sh
for i in $(seq 1 30); do
  if [ -d /proc/asound/card0 ]; then
    amixer -c 0 cset name="SECONDARY_MI2S_RX Audio Mixer MultiMedia1" 1 >/dev/null 2>&1 || true
    amixer -c 0 cset name="Left Speaker Playback Volume" 8 >/dev/null 2>&1 || true
    amixer -c 0 cset name="Right Speaker Playback Volume" 8 >/dev/null 2>&1 || true
    amixer -c 0 cset name="RX_CODEC_DMA_RX_0 Audio Mixer MultiMedia1" 0 >/dev/null 2>&1 || true
    amixer -c 0 cset name="TX DEC0 MUX" "SWR_MIC" >/dev/null 2>&1 || true
    amixer -c 0 cset name="TX SMIC MUX0" "SWR_MIC0" >/dev/null 2>&1 || true
    amixer -c 0 cset name="TX_AIF1_CAP Mixer DEC0" 1 >/dev/null 2>&1 || true
    amixer -c 0 cset name="TX_DEC0 Volume" 84 >/dev/null 2>&1 || true
    amixer -c 0 cset name="ADC1_MIXER Switch" 1 >/dev/null 2>&1 || true
    amixer -c 0 cset name="ADC1 Volume" 12 >/dev/null 2>&1 || true
    amixer -c 0 cset name="MultiMedia3 Mixer TX_CODEC_DMA_TX_3" 1 >/dev/null 2>&1 || true
    exit 0
  fi
  sleep 1
done
EOF
chmod +x "$ROOTFS/usr/local/sbin/rmx3820-audio-init.sh"

cat > "$ROOTFS/etc/systemd/system/rmx3820-audio-init.service" <<'EOF'
[Unit]
Description=RMX3820 AudioReach default mixer route initialization
After=systemd-modules-load.service

[Service]
Type=simple
ExecStart=/usr/local/sbin/rmx3820-audio-init.sh

[Install]
WantedBy=multi-user.target
EOF

# ALSA UCM2 profile for RMX3820 (dedicated board namespace: SM8550-RMX3820)
mkdir -p "$ROOTFS/usr/share/alsa/ucm2/Qualcomm/sm8550/RMX3820" "$ROOTFS/usr/share/alsa/ucm2/conf.d/sm8550"
cat > "$ROOTFS/usr/share/alsa/ucm2/Qualcomm/sm8550/RMX3820/SM8550-RMX3820.conf" <<'EOF'
Syntax 4

SectionUseCase."HiFi" {
	File "/Qualcomm/sm8550/RMX3820/HiFi.conf"
	Comment "HiFi quality Music."
}

BootSequence [
	cset "name='RX_CODEC_DMA_RX_0 Audio Mixer MultiMedia1' 0"
	cset "name='SECONDARY_MI2S_RX Audio Mixer MultiMedia1' 1"
	cset "name='Left Speaker Playback Volume' 7"
	cset "name='Right Speaker Playback Volume' 7"
	cset "name='MultiMedia3 Mixer TX_CODEC_DMA_TX_3' 1"
]
EOF

cat > "$ROOTFS/usr/share/alsa/ucm2/Qualcomm/sm8550/RMX3820/HiFi.conf" <<'EOF'
SectionVerb {
	EnableSequence [
		cset "name='RX_CODEC_DMA_RX_0 Audio Mixer MultiMedia1' 0"
		cset "name='MultiMedia3 Mixer TX_CODEC_DMA_TX_3' 1"
	]

	Value {
		TQ "HiFi"
	}
}

SectionDevice."Speaker" {
	Comment "Built-in Stereo Speakers (TFA9873)"

	EnableSequence [
		cset "name='RX_CODEC_DMA_RX_0 Audio Mixer MultiMedia1' 0"
		cset "name='SECONDARY_MI2S_RX Audio Mixer MultiMedia1' 1"
		cset "name='Left Speaker Playback Volume' 7"
		cset "name='Right Speaker Playback Volume' 7"
	]

	DisableSequence [
		cset "name='SECONDARY_MI2S_RX Audio Mixer MultiMedia1' 0"
	]

	Value {
		PlaybackChannels 2
		PlaybackPriority 300
		PlaybackPCM "hw:${CardId},0"
	}
}

SectionDevice."Mic1" {
	Comment "Internal Microphone"

	EnableSequence [
		cset "name='ADC1 Switch' on"
		cset "name='TX DEC0 MUX' 'SWR_MIC'"
		cset "name='TX SMIC MUX0' 'SWR_MIC0'"
		cset "name='TX_AIF1_CAP Mixer DEC0' 1"
		cset "name='TX_DEC0 Volume' 84"
		cset "name='ADC1_MIXER Switch' 1"
		cset "name='ADC1 Volume' 14"
		cset "name='MultiMedia3 Mixer TX_CODEC_DMA_TX_3' 1"
	]

	DisableSequence [
		cset "name='ADC1 Switch' off"
		cset "name='TX_AIF1_CAP Mixer DEC0' 0"
	]

	Value {
		CaptureChannels 1
		CapturePriority 200
		CapturePCM "hw:${CardId},2"
		CaptureMixerElem "ADC1"
	}
}
EOF
ln -sf ../../Qualcomm/sm8550/RMX3820/SM8550-RMX3820.conf "$ROOTFS/usr/share/alsa/ucm2/conf.d/sm8550/SM8550-RMX3820.conf"

# PipeWire open-source micro-speaker protection filter chain (250 Hz 4th-order HPF + headroom cap)
mkdir -p "$ROOTFS/etc/pipewire/pipewire.conf.d"
cat > "$ROOTFS/etc/pipewire/pipewire.conf.d/50-rmx3820-speaker-protect.conf" <<'EOF'
context.modules = [
    {   name = libpipewire-module-filter-chain
        args = {
            node.description = "Built-in Stereo Speakers (Protected)"
            media.name       = "Built-in Stereo Speakers (Protected)"
            filter.graph = {
                nodes = [
                    { type = builtin name = hpf_l1 label = bq_highpass control = { "Freq" = 250.0 "Q" = 0.5412 } }
                    { type = builtin name = hpf_l2 label = bq_highpass control = { "Freq" = 250.0 "Q" = 1.3066 } }
                    { type = builtin name = hs_l   label = bq_highshelf control = { "Freq" = 6000.0 "Q" = 0.707 "Gain" = -2.0 } }
                    { type = builtin name = gain_l label = linear control = { "Mult" = 0.707 "Add" = 0.0 } }
                    { type = builtin name = hpf_r1 label = bq_highpass control = { "Freq" = 250.0 "Q" = 0.5412 } }
                    { type = builtin name = hpf_r2 label = bq_highpass control = { "Freq" = 250.0 "Q" = 1.3066 } }
                    { type = builtin name = hs_r   label = bq_highshelf control = { "Freq" = 6000.0 "Q" = 0.707 "Gain" = -2.0 } }
                    { type = builtin name = gain_r label = linear control = { "Mult" = 0.707 "Add" = 0.0 } }
                ]
                links = [
                    { output = "hpf_l1:Out" input = "hpf_l2:In" }
                    { output = "hpf_l2:Out" input = "hs_l:In" }
                    { output = "hs_l:Out"   input = "gain_l:In" }
                    { output = "hpf_r1:Out" input = "hpf_r2:In" }
                    { output = "hpf_r2:Out" input = "hs_r:In" }
                    { output = "hs_r:Out"   input = "gain_r:In" }
                ]
                inputs  = [ "hpf_l1:In" "hpf_r1:In" ]
                outputs = [ "gain_l:Out" "gain_r:Out" ]
            }
            audio.channels = 2
            audio.position = [ FL FR ]
            capture.props = {
                node.name        = "rmx3820_protected_speakers"
                media.class      = Audio/Sink
                priority.session = 1500
                priority.driver  = 1500
            }
            playback.props = {
                node.name     = "rmx3820_protected_speakers.out"
                node.passive  = true
                target.object = "alsa_output.platform-sound.HiFi__Speaker__sink"
            }
        }
    }
]
EOF

# Let Denial handle the power key (panel blank/wake) instead of systemd-logind powering off
mkdir -p "$ROOTFS/etc/systemd/logind.conf.d"
cat > "$ROOTFS/etc/systemd/logind.conf.d/10-rmx3820-pwrkey.conf" <<'EOF'
[Login]
HandlePowerKey=ignore
EOF

# Denial Wayland compositor + Droidloom ARM64 runtime installation
DENIAL_VER="0.7.4"
DROIDLOOM_REL="0.1.0-67"
echo "=== Fetching Denial v${DENIAL_VER} (arm64 .deb) & Droidloom runtime ${DROIDLOOM_REL} (aarch64) ==="
curl -fSL --retry 5 --retry-delay 3 -o "$ROOTFS/tmp/denial-flutter-engine.deb" \
  "https://github.com/denialwm/denial/releases/download/v${DENIAL_VER}/denial-flutter-engine_${DENIAL_VER}-1_arm64.deb"
curl -fSL --retry 5 --retry-delay 3 -o "$ROOTFS/tmp/denial.deb" \
  "https://github.com/denialwm/denial/releases/download/v${DENIAL_VER}/denial_${DENIAL_VER}-1_arm64.deb"
curl -fSL --retry 5 --retry-delay 3 -o "$ROOTFS/tmp/droidloom-runtime.pkg.tar.zst" \
  "https://github.com/denialwm/droidloom/releases/download/packages/droidloom-runtime-${DROIDLOOM_REL}-aarch64.pkg.tar.zst"

chmod 644 "$ROOTFS/tmp/denial-flutter-engine.deb" "$ROOTFS/tmp/denial.deb" "$ROOTFS/tmp/droidloom-runtime.pkg.tar.zst"

# Ensure DNS works inside chroot during apt-get
RESOLV_COPIED=0
if [ ! -s "$ROOTFS/etc/resolv.conf" ] && [ -f /etc/resolv.conf ]; then
  cp -L /etc/resolv.conf "$ROOTFS/etc/resolv.conf"
  RESOLV_COPIED=1
fi

chroot "$ROOTFS" /bin/bash -euo pipefail -c '
  export DEBIAN_FRONTEND=noninteractive
  apt-get purge -y phosh-core phosh phoc squeekboard || true
  apt-get autoremove -y || true
  mkdir -p /etc/apt/sources.list.d
  echo "deb http://deb.debian.org/debian trixie-backports main contrib non-free non-free-firmware" > /etc/apt/sources.list.d/trixie-backports.list
  apt-get update
  apt-get install -y --no-install-recommends \
    /tmp/denial-flutter-engine.deb \
    /tmp/denial.deb \
    nftables iptables e2fsprogs adb zstd tar rsync \
    polkitd pkexec libpipewire-0.3-0t64 libwayland-server0 \
    xdg-desktop-portal xdg-desktop-portal-gtk xdg-desktop-portal-wlr \
    power-profiles-daemon zenity \
    v4l-utils ffmpeg gstreamer1.0-tools gstreamer1.0-plugins-good \
    gstreamer1.0-plugins-bad gstreamer1.0-libav lm-sensors ir-keytable \
    iio-sensor-proxy
  apt-get install -y --no-install-recommends -t trixie-backports fastrpc-support
  tar --zstd -xf /tmp/droidloom-runtime.pkg.tar.zst -C / \
    --exclude=.BUILDINFO --exclude=.MTREE --exclude=.PKGINFO --exclude="usr/share/libalpm*"
  ldconfig
  rm -f /tmp/denial-flutter-engine.deb /tmp/denial.deb /tmp/droidloom-runtime.pkg.tar.zst
'

if [ "$RESOLV_COPIED" -eq 1 ]; then
  rm -f "$ROOTFS/etc/resolv.conf"
fi

# Denial display scaling for RMX3820 built-in 1240x2772 DSI-1 mobile panel
mkdir -p "$ROOTFS/etc/denial"
cat > "$ROOTFS/etc/denial/outputs.conf" <<'EOF'
# realme GT5 (RMX3820) built-in 1240x2772 Tianma NT37705 panel
# Denial automatically enables Mobile Shell on DSI-* connectors and picks native resolution.
scale=DSI-1,3
EOF

# Dedicated systemd graphical session for Denial on TTY7 (replaces Phosh)
cat > "$ROOTFS/etc/systemd/system/denial.service" <<'EOF'
[Unit]
Description=Denial Wayland Compositor (RMX3820 Mobile Session)
After=systemd-user-sessions.service systemd-modules-load.service systemd-udevd.service NetworkManager.service upower.service polkit.service rtkit-daemon.service
Conflicts=getty@tty7.service phosh.service

[Service]
Type=simple
User=debian
PAMName=login
TTYPath=/dev/tty7
TTYReset=yes
TTYVHangup=yes
TTYVTDisallocate=yes
StandardInput=tty
StandardOutput=journal
StandardError=journal
UtmpIdentifier=tty7
UtmpMode=user
Environment=LANG=zh_CN.UTF-8
Environment=LANGUAGE=zh_CN:zh
Environment=LC_ALL=zh_CN.UTF-8
Environment=XDG_SESSION_TYPE=wayland
Environment=XDG_CURRENT_DESKTOP=Denial
Environment=DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1000/bus
Environment=DENIAL_DISPLAY_WAIT=30
ExecStartPre=+/bin/sh -c 'for i in $(seq 1 60); do [ -e /dev/dri/card0 ] && break; sleep 0.5; done; chvt 7 || true'
ExecStart=/usr/bin/denial-session
Restart=on-failure
RestartSec=2

[Install]
WantedBy=multi-user.target
EOF

# Ensure NetworkManager does not interfere with USB NCM debug interface usb0
mkdir -p "$ROOTFS/etc/NetworkManager/conf.d"
cat > "$ROOTFS/etc/NetworkManager/conf.d/10-unmanaged-usb0.conf" <<'EOF'
[keyfile]
unmanaged-devices=interface-name:usb0
EOF

# Ensure firmware and Droidloom runtime mountpoints exist for RAM overlay injection
mkdir -p "$ROOTFS/lib/firmware" "$ROOTFS/lib/modules" "$ROOTFS/var/lib/droidloom/images" "$ROOTFS/var/lib/droidloom/users"

# Configure users, SSH host keys, locales, and systemd services inside chroot
chroot "$ROOTFS" /bin/bash -euo pipefail -c '
  echo "root:rmx3820" | chpasswd
  if ! id -u debian >/dev/null 2>&1; then
    useradd -m -s /bin/bash -G sudo,video,render,input,audio,netdev debian
  fi
  echo "debian:rmx3820" | chpasswd
  echo "debian ALL=(ALL) NOPASSWD:ALL" > /etc/sudoers.d/90-debian-nopasswd
  chmod 0440 /etc/sudoers.d/90-debian-nopasswd
  grep -q "^debian:" /etc/subuid 2>/dev/null || echo "debian:300000:100000" >> /etc/subuid
  grep -q "^debian:" /etc/subgid 2>/dev/null || echo "debian:300000:100000" >> /etc/subgid

  ssh-keygen -A

  systemctl enable systemd-networkd.service
  systemctl enable NetworkManager.service || true
  systemctl enable ssh.service
  systemctl disable seatd.service || true
  systemctl disable phosh.service || true
  systemctl mask phosh.service || true
  systemctl enable denial.service
  systemctl enable bluetooth.service || true
  systemctl enable rmx3820-bt-init.service
  systemctl enable rmx3820-audio-init.service
  systemctl enable upower.service || true
  systemctl enable rtkit-daemon.service || true
  systemctl enable power-profiles-daemon.service || true
  systemctl enable rmx3820-watchdog.service
  systemctl mask systemd-networkd-wait-online.service || true
  systemctl mask systemd-resolved.service || true

  sed -i "s/^# *en_US.UTF-8/en_US.UTF-8/" /etc/locale.gen || true
  sed -i "s/^# *zh_CN.UTF-8/zh_CN.UTF-8/" /etc/locale.gen || true
  locale-gen || true
  printf "LANG=zh_CN.UTF-8\nLANGUAGE=zh_CN:zh\n" > /etc/default/locale
  printf "LANG=zh_CN.UTF-8\nLANGUAGE=zh_CN:zh\n" > /etc/environment
  ln -sf /usr/share/zoneinfo/Asia/Shanghai /etc/localtime
  echo "Asia/Shanghai" > /etc/timezone

  rm -rf /var/lib/apt/lists/* /var/cache/apt/archives/*.deb /tmp/*
'

echo "=== Debian ARM64 RAM rootfs customization complete ==="
