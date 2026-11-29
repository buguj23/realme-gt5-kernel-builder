#!/system/bin/sh
# Post-fs-data hook for Realme GT5 (RMX3820 / 22635) System Fixes:
# 1. Replace stale /odm/overlay/android_framework_res_overlay.display.product.22635.apk
#    (1440x3216 top-left cutout M -720,0..L -500,128) with the official Oplus-signed
#    /mnt/vendor/my_product/overlay/u.android_framework_res_overlay.display.product.22635.apk
#    (1240x2772 exact center punch-hole M -58,0..L 58,138, identical packageName & V3 cert).

SRC="/mnt/vendor/my_product/overlay/u.android_framework_res_overlay.display.product.22635.apk"
DST="/odm/overlay/android_framework_res_overlay.display.product.22635.apk"
STATE_DIR="/data/adb/gt5_system_fix"
IDMAP_MARK="$STATE_DIR/.idmap_refreshed_v1"

if [ -f "$SRC" ] && [ -f "$DST" ]; then
  mount -o bind,ro "$SRC" "$DST" 2>/dev/null || mount --bind "$SRC" "$DST" 2>/dev/null || true

  mkdir -p "$STATE_DIR" 2>/dev/null
  if [ ! -f "$IDMAP_MARK" ]; then
    rm -f /data/resource-cache/odm@overlay@android_framework_res_overlay.display.product.22635.apk@idmap 2>/dev/null
    rm -f /data/adb/modules/zygisk_vector/.resource-cache/odm@overlay@android_framework_res_overlay.display.product.22635.apk@idmap 2>/dev/null
    touch "$IDMAP_MARK" 2>/dev/null
  fi
fi

exit 0
