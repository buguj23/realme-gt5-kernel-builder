#!/system/bin/sh
# Post-fs-data hook for Realme GT5 (RMX3820 / 22635) System Fixes (v1.1.0):
# 1. Replace stale /odm/overlay/android_framework_res_overlay.display.product.22635.apk
#    (1440x3216 top-left cutout) with official Oplus-signed 22635 center punch-hole overlay.
# 2. Byte-verified surgical patch for vendor/odm camera HAL libraries before class hal starts:
#    - /vendor/lib64/hw/com.qti.chi.override.so & /vendor/lib64/libchifeature2.so:
#      NOP double-free of ChiStream* at 0xe59bc (ChiFeature2Base::DestroyFeatureData+1740),
#      hidden by ColorOS 15 jemalloc but fatal under Android 16 Scudo.
#    - /odm/lib64/camera/components/com.oplus.node.sstabrealt.so:
#      NOP uninitialized pointer frees at 0x4b828 & 0x4b83c (JsonUtils::FreeConfiguration)
#      that trigger Scudo tagged-pointer aborts on EIS video teardown.

MODDIR="${0%/*}"
STATE_DIR="/data/adb/gt5_system_fix"
CAM_CACHE="$MODDIR/.cam_patch"
mkdir -p "$STATE_DIR" "$CAM_CACHE" 2>/dev/null
rm -rf "$STATE_DIR/cam_patch" "$STATE_DIR/sys_patch" 2>/dev/null || true

# --- 1. Display cutout base RRO replacement ---
SRC_RRO="/mnt/vendor/my_product/overlay/u.android_framework_res_overlay.display.product.22635.apk"
DST_RRO="/odm/overlay/android_framework_res_overlay.display.product.22635.apk"
IDMAP_MARK="$STATE_DIR/.idmap_refreshed_v1"

if [ -f "$SRC_RRO" ] && [ -f "$DST_RRO" ]; then
  if ! grep -q " $DST_RRO " /proc/mounts 2>/dev/null; then
    mount -o bind "$SRC_RRO" "$DST_RRO" 2>/dev/null || true
    mount -o remount,ro,bind "$DST_RRO" 2>/dev/null || true
  fi
  if [ ! -f "$IDMAP_MARK" ]; then
    rm -f /data/resource-cache/odm@overlay@android_framework_res_overlay.display.product.22635.apk@idmap 2>/dev/null
    rm -f /data/adb/modules/zygisk_vector/.resource-cache/odm@overlay@android_framework_res_overlay.display.product.22635.apk@idmap 2>/dev/null
    touch "$IDMAP_MARK" 2>/dev/null
  fi
fi

# --- 2. Byte-verified Camera HAL patches (Scudo crashes + GSI compatibility under RMX3820 props) ---
read_hex4() {
  /system/bin/od -An -tx1 -N4 -j "$2" "$1" 2>/dev/null | tr -d ' \t\r\n'
}

# patch_and_bind_so_raw <src> <cache_name> <patch_hex4> <patch_octal4> <off1> <exp1> [<off2> <exp2> ...]
patch_and_bind_so_raw() {
  src="$1"
  name="$2"
  rep_hex="$3"
  rep_oct="$4"
  shift 4
  [ -f "$src" ] || return 0
  # Skip if already bind-mounted
  grep -q " $src " /proc/mounts 2>/dev/null && return 0

  dst="$CAM_CACHE/$name"
  stamp_file="$CAM_CACHE/${name}.stamp"
  cur_stamp="$(/system/bin/stat -c '%s_%Y' "$src" 2>/dev/null)"
  old_stamp="$(cat "$stamp_file" 2>/dev/null)"

  if [ ! -f "$dst" ] || [ -z "$cur_stamp" ] || [ "$cur_stamp" != "$old_stamp" ]; then
    # Verify all expected original 4-byte opcodes before patching
    ok=1
    set -- "$@"
    i=1
    n=$#
    while [ "$i" -le "$n" ]; do
      eval off=\$$i
      j=$((i + 1))
      eval exp=\$$j
      got="$(read_hex4 "$src" "$off")"
      if [ "$got" != "$exp" ]; then
        ok=0
        break
      fi
      i=$((i + 2))
    done
    [ "$ok" -eq 1 ] || return 0

    tmp="${dst}.tmp"
    cp "$src" "$tmp" 2>/dev/null || return 0
    i=1
    while [ "$i" -le "$n" ]; do
      eval off=\$$i
      /system/bin/printf "$rep_oct" | /system/bin/dd of="$tmp" bs=1 seek="$off" count=4 conv=notrunc 2>/dev/null
      if [ "$(read_hex4 "$tmp" "$off")" != "$rep_hex" ]; then
        rm -f "$tmp"
        return 0
      fi
      i=$((i + 2))
    done
    chmod 644 "$tmp"
    chown 0:0 "$tmp" 2>/dev/null || true
    chcon u:object_r:vendor_file:s0 "$tmp" 2>/dev/null || true
    mv -f "$tmp" "$dst"
    printf '%s\n' "$cur_stamp" > "$stamp_file"
  fi

  chmod 644 "$dst" 2>/dev/null || true
  chcon u:object_r:vendor_file:s0 "$dst" 2>/dev/null || true
  mount -o bind "$dst" "$src" 2>/dev/null || true
  mount -o remount,ro,bind "$src" 2>/dev/null || true
  [ -x /data/adb/ksud ] && /data/adb/ksud umount add "$src" -f 2 >/dev/null 2>&1 || true
}

patch_and_bind_so() {
  src="$1"
  name="$2"
  shift 2
  patch_and_bind_so_raw "$src" "$name" "1f2003d5" '\037\040\003\325' "$@"
}

# 0xe59bc = 940476: bl 0x472858 <free@plt> (a7330e94) -> nop (1f2003d5)
patch_and_bind_so "/vendor/lib64/hw/com.qti.chi.override.so" "com.qti.chi.override.so" 940476 "a7330e94"
patch_and_bind_so "/vendor/lib64/libchifeature2.so" "libchifeature2.so" 940476 "a7330e94"
# 0x4b828 = 309288 (46420094), 0x4b83c = 309308 (41420094) -> nop (1f2003d5)
patch_and_bind_so "/odm/lib64/camera/components/com.oplus.node.sstabrealt.so" "com.oplus.node.sstabrealt.so" 309288 "46420094" 309308 "41420094"
# Keep Oplus camera HAL GSI mode active after ro.product.* brand alignment to realme (prevents NULL OrmsClient crash):
# ExtensionLayer::checkGSIbuildfirst() 0x57180 (356736) & CamX checkGSIbuildfirst 0x1abf324 (28046116):
# cset w8, eq (e8179f1a) -> mov w8, #1 (28008052)
patch_and_bind_so_raw "/odm/lib64/libextensionlayer.so" "libextensionlayer.so" "28008052" '\050\000\200\122' 356736 "e8179f1a"
patch_and_bind_so_raw "/vendor/lib64/hw/camera.qcom.so" "camera.qcom.so" "28008052" '\050\000\200\122' 28046116 "e8179f1a"

# --- 3. Byte-verified libandroid_runtime.so patches (app_zygote FD detach + boot-clean vold isolation) ---
# (a) 0x26b544 (2536772): ldrb w8, [x20, #0x88] (88224239) -> b 0x26b4ac (daffff17)
#     When app_zygote (uid >= 10000, e.g. com.android.chrome_zygote) forks an isolated child,
#     FileDescriptorInfo::ReopenOrDetach() opens inherited /system/framework/org.lineageos.platform-res.apk;
#     if hidden by bionic custom_rom_hide (ENOENT), AOSP calls JNI FatalError. Branch to DetachSocket() (/dev/null).
# (b) 0x25cb9c (2476956): mov w1, wzr (e1031f2a) -> mov w1, #1 (21008052)
#     Changes Zygote SpecializeCommon GetBoolProperty("persist.sys.vold_app_data_isolation_enabled", false)
#     default to true so per-app /Android/data tmpfs isolation keeps working after service.sh clears the
#     boot-only in-memory property (satisfying both FUSE isolation and property cleanliness).
# Staged under $MODDIR/system/lib64 for Kagami Kasumi VFS (zero overlay/bind mount + maps_spoof in service.sh).
patch_libandroid_runtime() {
  src="/system/lib64/libandroid_runtime.so"
  [ -f "$src" ] || return 0

  sys_dir="$MODDIR/system/lib64"
  dst="$sys_dir/libandroid_runtime.so"
  stamp_file="$STATE_DIR/libandroid_runtime.so.stamp"
  orig_file="$STATE_DIR/libandroid_runtime.orig"
  cur_stamp="v2_$(/system/bin/stat -c '%s_%Y' "$src" 2>/dev/null)"
  old_stamp="$(cat "$stamp_file" 2>/dev/null)"

  got_fd="$(read_hex4 "$src" 2536772)"
  got_vold="$(read_hex4 "$src" 2476956)"

  # Capture true unredirected /system st_dev & st_ino before Kagami enables Kasumi VFS
  if [ "$got_fd" = "88224239" ]; then
    orig_stat="$(/system/bin/stat -c '%d %i' "$src" 2>/dev/null)"
    orig_ino="$(printf '%s\n' "$orig_stat" | awk '{print $2}')"
    if [ -n "$orig_ino" ] && [ "$orig_ino" -lt 3221225472 ] 2>/dev/null; then
      printf '%s\n' "$orig_stat" > "$orig_file"
    fi
  fi

  if [ ! -f "$dst" ] || [ -z "$cur_stamp" ] || [ "$cur_stamp" != "$old_stamp" ]; then
    # Already fully patched (e.g. script re-run after Kasumi/overlay active): leave intact
    if [ "$got_fd" = "daffff17" ] && [ "$got_vold" = "21008052" ]; then
      return 0
    fi
    if [ "$got_fd" != "88224239" ] || [ "$got_vold" != "e1031f2a" ]; then
      # Newer ROM binary with different layout: remove any stale copy
      rm -f "$dst" "$stamp_file" 2>/dev/null || true
      rmdir "$sys_dir" 2>/dev/null || true
      return 0
    fi
    mkdir -p "$sys_dir" 2>/dev/null || return 0
    chmod 755 "$sys_dir" 2>/dev/null || true
    chown 0:0 "$sys_dir" 2>/dev/null || true
    chcon u:object_r:system_lib_file:s0 "$sys_dir" 2>/dev/null || true

    tmp="${dst}.tmp"
    cp "$src" "$tmp" 2>/dev/null || return 0
    /system/bin/printf '\332\377\377\027' | /system/bin/dd of="$tmp" bs=1 seek=2536772 count=4 conv=notrunc 2>/dev/null
    /system/bin/printf '\041\000\200\122' | /system/bin/dd of="$tmp" bs=1 seek=2476956 count=4 conv=notrunc 2>/dev/null
    if [ "$(read_hex4 "$tmp" 2536772)" != "daffff17" ] || [ "$(read_hex4 "$tmp" 2476956)" != "21008052" ]; then
      rm -f "$tmp"
      return 0
    fi
    chmod 644 "$tmp"
    chown 0:0 "$tmp" 2>/dev/null || true
    chcon u:object_r:system_lib_file:s0 "$tmp" 2>/dev/null || true
    mv -f "$tmp" "$dst"
    printf '%s\n' "$cur_stamp" > "$stamp_file"
  fi

  if [ -f "$dst" ]; then
    chmod 755 "$sys_dir" 2>/dev/null || true
    chown 0:0 "$sys_dir" 2>/dev/null || true
    chcon u:object_r:system_lib_file:s0 "$sys_dir" 2>/dev/null || true
    chmod 644 "$dst" 2>/dev/null || true
    chown 0:0 "$dst" 2>/dev/null || true
    chcon u:object_r:system_lib_file:s0 "$dst" 2>/dev/null || true
  fi
}

patch_libandroid_runtime

# --- 4. Align GSI generic/infinity build properties to RMX3820 before Zygote starts ---
RP="/data/adb/ksu/bin/resetprop"
# Runs in post-fs-data before zygote64 initializes android.os.Build.* so Java Build constants,
# native libc, and mapped /dev/__properties__ areas are 100% consistent (zero generic tokens).
if [ -x "$RP" ]; then
  # Enable boot-only in-memory vold app data isolation (not persisted on disk):
  # vold EmulatedVolume, StorageManagerService, and ProcessList cache this once at boot;
  # Zygote uses patched default=true (0x25cb9c), and service.sh deletes the property post-boot.
  "$RP" -n persist.sys.vold_app_data_isolation_enabled 1 >/dev/null 2>&1 || true

  REL="$("$RP" ro.build.version.release 2>/dev/null)"
  BID="$("$RP" ro.build.id 2>/dev/null)"
  INC="$("$RP" ro.build.version.incremental 2>/dev/null)"
  [ -n "$REL" ] || REL="16"
  [ -n "$BID" ] || BID="BP4A.251205.006"
  [ -n "$INC" ] || INC="1795694685"
  FP="realme/RMX3820/RE5C33:${REL}/${BID}/${INC}:user/release-keys"
  DESC="RMX3820-user ${REL} ${BID} ${INC} release-keys"

  align_prop() {
    cur="$("$RP" "$1" 2>/dev/null)"
    [ "$cur" = "$2" ] || "$RP" -n "$1" "$2" >/dev/null 2>&1 || true
  }

  align_prop ro.product.brand realme
  align_prop ro.product.system.brand realme
  align_prop ro.product.system_ext.brand realme
  align_prop ro.product.product.brand realme

  align_prop ro.product.system.device RE5C33
  align_prop ro.product.system_ext.device RE5C33
  align_prop ro.product.product.device RE5C33

  align_prop ro.product.system.name RMX3820
  align_prop ro.product.system_ext.name RMX3820
  align_prop ro.product.product.name RMX3820

  align_prop ro.product.system.manufacturer realme
  align_prop ro.product.system_ext.manufacturer realme
  align_prop ro.product.product.manufacturer realme

  align_prop ro.product.system.model RMX3820
  align_prop ro.product.system_ext.model RMX3820
  align_prop ro.product.product.model RMX3820

  align_prop ro.build.flavor RMX3820-user
  align_prop ro.build.description "$DESC"

  align_prop ro.build.fingerprint "$FP"
  align_prop ro.system.build.fingerprint "$FP"
  align_prop ro.system_ext.build.fingerprint "$FP"
  align_prop ro.product.build.fingerprint "$FP"

  # Rebuild/compact modified property areas so layout, serials, and residual values stay clean
  "$RP" -c >/dev/null 2>&1 || true
fi

# --- 5. Keep Thanox off public tv_input binder service (uses built-in data/u/0/tv flag) ---
# ThanoxServicePublisher checks data/u/0/tv and skips ServiceManager.addService("tv_input", IThanos)
# while remaining 100% active through ClipboardService + AppWidgetService.
for d in /data/system/thanos_*/data/u/0; do
  if [ -d "$d" ] && [ ! -f "$d/tv" ]; then
    touch "$d/tv" 2>/dev/null || true
    chown 1000:1000 "$d/tv" 2>/dev/null || true
    chmod 644 "$d/tv" 2>/dev/null || true
    chcon u:object_r:system_data_file:s0 "$d/tv" 2>/dev/null || true
  fi
done

exit 0
