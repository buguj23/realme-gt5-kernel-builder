#!/system/bin/sh
# Late-start service for GT5 System Fix:
# Ensures one-time migration off workaround cutout overlays & grants WallpaperPicker media permission.

STATE_DIR="/data/adb/gt5_system_fix"
MIGRATE_MARK="$STATE_DIR/.migrated_v1"

# Wait for boot completion
i=0
while [ "$(getprop sys.boot_completed)" != "1" ] && [ "$i" -lt 60 ]; do
  sleep 2
  i=$((i + 1))
done
sleep 3

mkdir -p "$STATE_DIR" 2>/dev/null

if [ ! -f "$MIGRATE_MARK" ]; then
  # Switch cutout from notchbarkillerleft workaround back to fixed Device Default (22635 center hole)
  cmd overlay disable com.android.internal.display.cutout.emulation.notchbarkillerleft >/dev/null 2>&1 || true
  cmd overlay disable com.android.internal.display.cutout.emulation.notchbarkiller >/dev/null 2>&1 || true
  # Ensure WallpaperPicker has READ_MEDIA_IMAGES for My Photos selection
  pm grant com.google.android.apps.wallpaper android.permission.READ_MEDIA_IMAGES >/dev/null 2>&1 || true
  pm grant com.google.android.apps.wallpaper android.permission.READ_MEDIA_VISUAL_USER_SELECTED >/dev/null 2>&1 || true
  touch "$MIGRATE_MARK" 2>/dev/null
fi

exit 0
