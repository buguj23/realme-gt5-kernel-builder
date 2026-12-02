#!/system/bin/sh
# Late-start service for GT5 System Fix (v1.2.0):
# 1. One-time migration off workaround cutout overlays & grant WallpaperPicker media permissions.
# 2. Ensure exact 68px circular punch-hole overlay (586,40:654,108) & symmetrical statusbar padding.
# 3. Fast-fail non-VPN TCP connections from WallpaperPicker (Google Backdrop) via tcp-reset so
#    Wallpaper picker opens in <0.5s instead of hanging 23s when VPN is off, while preserving
#    online Backdrop wallpapers whenever VPN (tun+) is active.
# 4. Fix SHARP QNN v1.2.1 batch-compile toast IllegalFormatConversionException (%d -> %s).
# 5. Disable broken IconifyComponentAMGC overlay (causes EIO in unmounted app namespaces).
# 6. Mirror Gt5WallpaperEffects.apk into /data/app for YukiSU umount_modules resilience.

MODDIR="${0%/*}"
STATE_DIR="/data/adb/gt5_system_fix"
MIGRATE_MARK="$STATE_DIR/.migrated_v1"
MIGRATE_V11="$STATE_DIR/.migrated_v110"
CUTOUT_SPEC="M 0,40 a 34,34 0 1 0 0,68 a 34,34 0 1 0 0,-68 Z"

# --- 0. Early sync of FuseHide lsp_scope_enabled (runs after post-fs-data, before MediaProvider) ---
# Infinity-X GSI omits /system/bin/sqlite3 so zygisk_fusehide/post-fs-data.sh cannot detect Vector's
# MediaProvider scope on its own; mirror the flag here when Vector DB has FuseHide scoped to MediaProvider.
FH_MOD="/data/adb/modules/zygisk_fusehide"
LSPD_DB="/data/adb/lspd/config/modules_config.db"
if [ -d "$FH_MOD" ] && [ ! -f "$FH_MOD/disable" ] && [ -f "$LSPD_DB" ] && [ ! -f "$FH_MOD/lsp_scope_enabled" ]; then
  if grep -aq 'io\.github\.xiaotong6666\.fusehide' "$LSPD_DB" 2>/dev/null && \
     grep -aqE 'com\.(android|google)\.providers\.media\.module' "$LSPD_DB" 2>/dev/null; then
    : > "$FH_MOD/lsp_scope_enabled" 2>/dev/null || true
    chmod 600 "$FH_MOD/lsp_scope_enabled" 2>/dev/null || true
  fi
fi

# Wait for boot completion
i=0
while [ "$(getprop sys.boot_completed)" != "1" ] && [ "$i" -lt 60 ]; do
  sleep 2
  i=$((i + 1))
done
sleep 3

mkdir -p "$STATE_DIR" 2>/dev/null

# --- 1. One-time v1.0.0 migration ---
if [ ! -f "$MIGRATE_MARK" ]; then
  cmd overlay disable com.android.internal.display.cutout.emulation.notchbarkillerleft >/dev/null 2>&1 || true
  cmd overlay disable com.android.internal.display.cutout.emulation.notchbarkiller >/dev/null 2>&1 || true
  pm grant com.google.android.apps.wallpaper android.permission.READ_MEDIA_IMAGES >/dev/null 2>&1 || true
  pm grant com.google.android.apps.wallpaper android.permission.READ_MEDIA_VISUAL_USER_SELECTED >/dev/null 2>&1 || true
  touch "$MIGRATE_MARK" 2>/dev/null
fi

# --- 2. Exact 68px circular cutout & symmetrical statusbar padding ---
if ! cmd overlay list 2>/dev/null | grep -q '\[x\] com.android.shell:gt5_exact_hole'; then
  cmd overlay fabricate --target android --name gt5_exact_hole \
    android:string/config_mainBuiltInDisplayCutout 0x03 "$CUTOUT_SPEC" >/dev/null 2>&1 || true
  cmd overlay enable com.android.shell:gt5_exact_hole >/dev/null 2>&1 || true
  cmd overlay set-priority com.android.shell:gt5_exact_hole highest >/dev/null 2>&1 || true
fi

if [ ! -f "$MIGRATE_V11" ]; then
  cmd overlay disable com.android.shell:gt5_center_cutout >/dev/null 2>&1 || true
  cmd overlay disable com.android.shell:gt5_exact_hole_rect >/dev/null 2>&1 || true
  # Symmetrical margins (L=74px, R=76px) and vertical center co-axial with physical hole (y=74px)
  settings put system statusbar_extra_padding_start 18 >/dev/null 2>&1 || true
  settings put system statusbar_extra_padding_end 4 >/dev/null 2>&1 || true
  settings put system statusbar_extra_padding_top 6 >/dev/null 2>&1 || true
  touch "$MIGRATE_V11" 2>/dev/null
fi

# Trigger LocalDisplayAdapter cutout reload only if not already active on boot
if ! dumpsys display 2>/dev/null | grep -q 'cutoutSpec={M 0,40 a 34,34'; then
  cmd overlay enable com.android.internal.display.cutout.emulation.hole >/dev/null 2>&1 || true
  sleep 1.5
  cmd overlay disable com.android.internal.display.cutout.emulation.hole >/dev/null 2>&1 || true
fi

# --- 3. WallpaperPicker instant load without VPN (preserve online Backdrop over tun+) ---
WP_UID="$(pm list packages -U com.google.android.apps.wallpaper 2>/dev/null | sed -n 's/^package:com\.google\.android\.apps\.wallpaper uid://p' | tr -d '\r\n ')"
if [ -n "$WP_UID" ]; then
  iptables -w 5 -C OUTPUT -m owner --uid-owner "$WP_UID" ! -o tun+ -p tcp -j REJECT --reject-with tcp-reset 2>/dev/null || \
    iptables -w 5 -I OUTPUT 1 -m owner --uid-owner "$WP_UID" ! -o tun+ -p tcp -j REJECT --reject-with tcp-reset 2>/dev/null || true
  ip6tables -w 5 -C OUTPUT -m owner --uid-owner "$WP_UID" ! -o tun+ -p tcp -j REJECT --reject-with tcp-reset 2>/dev/null || \
    ip6tables -w 5 -I OUTPUT 1 -m owner --uid-owner "$WP_UID" ! -o tun+ -p tcp -j REJECT --reject-with tcp-reset 2>/dev/null || true
fi

# --- 4. Fix SHARP QNN v1.2.1 batch-compile toast IllegalFormatConversionException (%d vs String[]) ---
if pm path com.sharp.qnn >/dev/null 2>&1; then
  if ! cmd overlay list com.sharp.qnn 2>/dev/null | grep -q '\[x\] com.android.shell:gt5_sharp_qnn_fmt_zh'; then
    cmd overlay fabricate --target com.sharp.qnn --name gt5_sharp_qnn_fmt \
      com.sharp.qnn:string/models_compile_all_done 0x03 'Compilation done: %1$s success, %2$s failed' >/dev/null 2>&1 || true
    cmd overlay fabricate --target com.sharp.qnn --name gt5_sharp_qnn_fmt_zh --config zh \
      com.sharp.qnn:string/models_compile_all_done 0x03 '编译完成: %1$s 成功, %2$s 失败' >/dev/null 2>&1 || true
    cmd overlay enable com.android.shell:gt5_sharp_qnn_fmt >/dev/null 2>&1 || true
    cmd overlay enable com.android.shell:gt5_sharp_qnn_fmt_zh >/dev/null 2>&1 || true
    cmd overlay set-priority com.android.shell:gt5_sharp_qnn_fmt highest >/dev/null 2>&1 || true
    cmd overlay set-priority com.android.shell:gt5_sharp_qnn_fmt_zh highest >/dev/null 2>&1 || true
  fi
fi

# --- 5. Disable IconifyComponentAMGC overlay if Iconify module is present ---
if [ -d /data/adb/modules/Iconify ] && [ ! -f /data/adb/modules/Iconify/disable ]; then
  cmd overlay disable IconifyComponentAMGC.overlay >/dev/null 2>&1 || true
  (
    sleep 22
    cmd overlay disable IconifyComponentAMGC.overlay >/dev/null 2>&1 || true
  ) </dev/null >/dev/null 2>&1 &
fi

# --- 6. Mirror Gt5WallpaperEffects.apk into /data/app (YukiSU umount_modules resilience) ---
WE_PKG="com.gt5.wallpapereffects"
WE_APK="$MODDIR/system/system_ext/app/Gt5WallpaperEffects/Gt5WallpaperEffects.apk"
if [ -f "$WE_APK" ]; then
  cur_path="$(pm path "$WE_PKG" 2>/dev/null | head -n 1)"
  case "$cur_path" in
    package:/data/app/*)
      apk_hash="$(md5sum "$WE_APK" 2>/dev/null | awk '{print $1}')"
      prev_hash="$(cat "$STATE_DIR/we_apk.md5" 2>/dev/null)"
      if [ -n "$apk_hash" ] && [ "$apk_hash" != "$prev_hash" ]; then
        pm install -r -g "$WE_APK" >/dev/null 2>&1 && printf '%s\n' "$apk_hash" > "$STATE_DIR/we_apk.md5"
      fi
      ;;
    *)
      pm install -r -g "$WE_APK" >/dev/null 2>&1 && md5sum "$WE_APK" 2>/dev/null | awk '{print $1}' > "$STATE_DIR/we_apk.md5"
      ;;
  esac
fi

# --- 7. Align mapped persist.sys.usb.config / sys.usb.config & clear boot-only vold isolation prop ---
# Infinity-X bionic custom_rom_hide returns "mtp" for persist.sys.usb.config & sys.usb.config;
# align mapped /dev/__properties__ in-place (skip-svc, zero ADB disruption) so mapped area == libc.
# Also delete boot-only in-memory persist.sys.vold_app_data_isolation_enabled once user 0 CE storage
# is ready (vold/StorageManagerService/ProcessList already cached true; Zygote defaults to true).
j=0
while [ "$(getprop sys.user.0.ce_available)" != "true" ] && [ "$j" -lt 30 ]; do
  sleep 1
  j=$((j + 1))
done

RP="/data/adb/ksu/bin/resetprop"
if [ -x "$RP" ]; then
  NEED_COMPACT=0
  if [ "$("$RP" persist.sys.usb.config 2>/dev/null)" != "mtp" ]; then
    "$RP" -n persist.sys.usb.config mtp >/dev/null 2>&1 || true
    "$RP" -c -Z persist.sys.usb.config >/dev/null 2>&1 || true
  fi
  if [ "$("$RP" sys.usb.config 2>/dev/null)" != "mtp" ]; then
    "$RP" -n sys.usb.config mtp >/dev/null 2>&1 || true
    "$RP" -c -Z sys.usb.config >/dev/null 2>&1 || true
  fi
  if [ -n "$("$RP" persist.sys.vold_app_data_isolation_enabled 2>/dev/null)" ]; then
    "$RP" -n -d persist.sys.vold_app_data_isolation_enabled >/dev/null 2>&1 || true
    NEED_COMPACT=1
  fi
  if [ "$NEED_COMPACT" = "1" ]; then
    "$RP" -c >/dev/null 2>&1 || true
  fi
fi

# --- 8. Register Kasumi maps_spoof rule for VFS-redirected libandroid_runtime.so ---
# Keeps /proc/self/maps (path, dev, inode) 100% consistent with unprivileged stat(/system/lib64/libandroid_runtime.so).
if [ -x /data/adb/ksud ] && /data/adb/ksud kagami kasumi list 2>/dev/null | grep -q 'libandroid_runtime\.so'; then
  ZP="$(pidof zygote64 2>/dev/null | awk '{print $1}')"
  MAP_LINE=""
  [ -n "$ZP" ] && MAP_LINE="$(grep -m1 'gt5_system_fix/system/lib64/libandroid_runtime\.so' "/proc/${ZP}/maps" 2>/dev/null || true)"
  if [ -n "$MAP_LINE" ]; then
    T_DEV_HEX="$(printf '%s\n' "$MAP_LINE" | awk '{print $4}')"
    T_INO="$(printf '%s\n' "$MAP_LINE" | awk '{print $5}')"
    T_MAJ=$((0x${T_DEV_HEX%:*}))
    T_MIN=$((0x${T_DEV_HEX#*:}))
    T_DEV=$(( (T_MAJ << 20) | T_MIN ))

    ORIG_STAT="$(cat "$STATE_DIR/libandroid_runtime.orig" 2>/dev/null || true)"
    if [ -n "$ORIG_STAT" ]; then
      S_STDEV="$(printf '%s\n' "$ORIG_STAT" | awk '{print $1}')"
      S_INO="$(printf '%s\n' "$ORIG_STAT" | awk '{print $2}')"
      S_MAJ=$(( (S_STDEV >> 8) & 4095 ))
      S_MIN=$(( (S_STDEV & 255) | ((S_STDEV >> 12) & 1048320) ))
      S_DEV=$(( (S_MAJ << 20) | S_MIN ))
      /data/adb/ksud kagami kasumi maps add "$T_INO" "$T_DEV" "$S_INO" "$S_DEV" /system/lib64/libandroid_runtime.so >/dev/null 2>&1 || true
    fi
  fi
fi

exit 0
