#!/system/bin/sh
cmd overlay disable com.android.shell:gt5_exact_hole >/dev/null 2>&1 || true
cmd overlay disable com.android.shell:gt5_sharp_qnn_fmt >/dev/null 2>&1 || true
cmd overlay disable com.android.shell:gt5_sharp_qnn_fmt_zh >/dev/null 2>&1 || true
cmd overlay erase com.android.shell:gt5_sharp_qnn_fmt >/dev/null 2>&1 || true
cmd overlay erase com.android.shell:gt5_sharp_qnn_fmt_zh >/dev/null 2>&1 || true
WP_UID="$(pm list packages -U com.google.android.apps.wallpaper 2>/dev/null | sed -n 's/^package:com\.google\.android\.apps\.wallpaper uid://p' | tr -d '\r\n ')"
if [ -n "$WP_UID" ]; then
  iptables -w 5 -D OUTPUT -m owner --uid-owner "$WP_UID" ! -o tun+ -p tcp -j REJECT --reject-with tcp-reset 2>/dev/null || true
  ip6tables -w 5 -D OUTPUT -m owner --uid-owner "$WP_UID" ! -o tun+ -p tcp -j REJECT --reject-with tcp-reset 2>/dev/null || true
fi
rm -rf /data/adb/gt5_system_fix
rm -f /data/resource-cache/odm@overlay@android_framework_res_overlay.display.product.22635.apk@idmap
rm -f /data/adb/modules/zygisk_vector/.resource-cache/odm@overlay@android_framework_res_overlay.display.product.22635.apk@idmap
exit 0
