#!/system/bin/sh
# Adapt Specter (v2.0.0, /data/adb/modules/specter) on-device for:
#   - YukiSU v1.9.0+ (.ksurc, kagami, kernel_umount, unshare_mnt, selinux_hide, hide_bootloader)
#   - YukiZygisk v0.5.0+ (/data/adb/modules/yukizygisk, bin/yzctl, yzconfig.json)
#   - Non-destructive GT5 Infinity-X GSI policy (keeps prop_handler/rom_fingerprint/crom_props/adb_disabler OFF)
set -eu

SPECTER_DIR_MOD="/data/adb/modules/specter"
if [ ! -d "$SPECTER_DIR_MOD" ]; then
  echo "Specter module not found at $SPECTER_DIR_MOD; skipping."
  exit 0
fi

# 1. Patch lib/detect.sh: recognize YukiSU cleanly (while keeping ROOT_SOL=kernelsu)
DETECT="$SPECTER_DIR_MOD/lib/detect.sh"
if [ -f "$DETECT" ] && ! grep -q 'ROOT_TYPE="YukiSU"' "$DETECT"; then
  awk '
    /if \[ -f "\/data\/adb\/ksu\/\.dynamic_sign" \]; then/ {
      print "        if [ -f \"/data/adb/ksu/.ksurc\" ] || [ -d \"/data/adb/ksu/kagami\" ] || [ -f \"/data/adb/ksu/.yukisu_dynamic_manager.lock\" ]; then"
      print "            ROOT_TYPE=\"YukiSU\""
      print "        elif [ -f \"/data/adb/ksu/.dynamic_sign\" ]; then"
      next
    }
    { print }
  ' "$DETECT" > "${DETECT}.tmp" && mv -f "${DETECT}.tmp" "$DETECT"
  chmod 0644 "$DETECT"
fi

# 2. Patch features/zygisk_next.sh: support YukiZygisk (yzctl) alongside Zygisk Next
ZN="$SPECTER_DIR_MOD/features/zygisk_next.sh"
cat > "$ZN" <<'EOF'
#!/system/bin/sh
set -e
MODDIR=${0%/*}
. "$MODDIR/../lib/common.sh"
. "$MODDIR/../lib/constants.sh"

# --- YukiZygisk support (/data/adb/modules/yukizygisk) ---
YZ_MODULE_DIR="$MODULES_BASE/yukizygisk"
[ ! -d "$YZ_MODULE_DIR" ] && YZ_MODULE_DIR="${MODULES_BASE}_update/yukizygisk"
YZ_PROPFILE="$YZ_MODULE_DIR/module.prop"

if [ -f "$YZ_PROPFILE" ] && [ ! -f "$YZ_MODULE_DIR/disable" ]; then
  YZ_NAME=$(grep "^name=" "$YZ_PROPFILE" | cut -d= -f2)
  log_i "ZYGISK_NEXT" "Detected YukiZygisk: $YZ_NAME"
  YZCTL="$YZ_MODULE_DIR/bin/yzctl"
  [ -x "$YZCTL" ] || YZCTL="/data/adb/ksu/bin/yzctl"
  if [ -x "$YZCTL" ]; then
    "$YZCTL" config set anonymous_memory true yukilinker true denylist_mode 1 >/dev/null 2>&1
    log_d "ZYGISK_NEXT" "yzctl: anonymous_memory=true yukilinker=true denylist_mode=1"
    log_i "ZYGISK_NEXT" "Applied YukiZygisk config via yzctl"
    exit 0
  else
    log_e "ZYGISK_NEXT" "yzctl binary not found for YukiZygisk"
    exit 1
  fi
fi

# --- Zygisk Next fallback (/data/adb/modules/zygisksu) ---
ZN_DATA_DIR="/data/adb/zygisksu"
ZN_MODULE_DIR="$MODULES_BASE/zygisksu"
[ ! -d "$ZN_MODULE_DIR" ] && ZN_MODULE_DIR="${MODULES_BASE}_update/zygisksu"

ZN_PROPFILE="$ZN_MODULE_DIR/module.prop"

if [ ! -f "$ZN_PROPFILE" ]; then
  log_e "ZYGISK_NEXT" "Neither YukiZygisk nor Zygisk Next module found"
  exit 1
fi

ZN_NAME=$(grep "^name=" "$ZN_PROPFILE" | cut -d= -f2)
log_i "ZYGISK_NEXT" "Detected: $ZN_NAME"

case "$ZN_NAME" in
  *Zygisk*Next*)
    ;;
  *)
    log_e "ZYGISK_NEXT" "Unknown module '$ZN_NAME'"
    exit 1
    ;;
esac

ensure_dir "$ZN_DATA_DIR"

printf '2' > "$ZN_DATA_DIR/denylist_enforce" && log_d "ZYGISK_NEXT" "denylist_enforce → 2"

log_i "ZYGISK_NEXT" "Applied denylist config"
log_i "ZYGISK_NEXT" "Zygisk Next config complete"
exit 0
EOF
chmod 0644 "$ZN"

# 3. Patch features/setup_info_shell.sh: detect YukiZygisk + show YukiSU/Kasumi/YukiZygisk status cards
SIS="$SPECTER_DIR_MOD/features/setup_info_shell.sh"
if [ -f "$SIS" ]; then
  if ! grep -q 'yukizygisk' "$SIS"; then
    awk '
      /zygisk\) printf '\''%s'\'' "zygisksu" ;;/ {
        print "    zygisk)"
        print "      if [ -f \"$MODULES_BASE/yukizygisk/module.prop\" ] || [ -f \"${MODULES_BASE}_update/yukizygisk/module.prop\" ]; then"
        print "        printf '\''%s'\'' \"yukizygisk\""
        print "      else"
        print "        printf '\''%s'\'' \"zygisksu\""
        print "      fi"
        print "      ;;"
        next
      }
      /_emit_module "zygisk" "Zygisk Next" "\$_zn_version" "\$_rows"/ {
        print "  _zn_dir=$(_module_dir_for zygisk 2>/dev/null || true)"
        print "  _zn_title=$(_prop_value \"$_zn_dir/module.prop\" name 2>/dev/null || echo \"Zygisk Next\")"
        print "  if [ \"${_zn_dir##*/}\" = \"yukizygisk\" ] && [ -f /data/adb/yukizygisk/yzconfig.json ]; then"
        print "    _yz_cfg=$(cat /data/adb/yukizygisk/yzconfig.json 2>/dev/null || true)"
        print "    _yz_dl=$(printf '\''%s'\'' \"$_yz_cfg\" | grep -o '\''\"denylist_mode\"[[:space:]]*:[[:space:]]*[0-9]*'\'' | grep -o '\''[0-9]*$'\'')"
        print "    _yz_am=$(printf '\''%s'\'' \"$_yz_cfg\" | grep -o '\''\"anonymous_memory\"[[:space:]]*:[[:space:]]*[a-z]*'\'' | sed '\''s/.*:[[:space:]]*//'\'')"
        print "    _yz_yl=$(printf '\''%s'\'' \"$_yz_cfg\" | grep -o '\''\"yukilinker\"[[:space:]]*:[[:space:]]*[a-z]*'\'' | sed '\''s/.*:[[:space:]]*//'\'')"
        print "    _row \"Denylist mode\" \"$(_dash \"$_yz_dl\")\""
        print "    _row \"Anonymous memory\" \"$(_dash \"$_yz_am\")\""
        print "    _row \"YukiLinker\" \"$(_dash \"$_yz_yl\")\""
        print "    unset _yz_cfg _yz_dl _yz_am _yz_yl"
        print "  fi"
        print "  _emit_module \"zygisk\" \"$_zn_title\" \"$_zn_version\" \"$_rows\""
        print "  if [ \"$ROOT_TYPE\" = \"YukiSU\" ]; then"
        print "    _rows=\"\""
        print "    _emit_module \"yukisu\" \"YukiSU Runtime\" \"1.9.0\" \"$_rows\""
        print "  fi"
        print "  unset _zn_dir _zn_title"
        next
      }
      { print }
    ' "$SIS" > "${SIS}.tmp" && mv -f "${SIS}.tmp" "$SIS"
    chmod 0644 "$SIS"
  fi
  # Always refresh the YukiSU Runtime card block so Kasumi & boot-clean AppDataIsolation stay accurate
  awk '
    /^[[:space:]]*if \[ "\$ROOT_TYPE" = "YukiSU" \]; then$/ {
      print "  if [ \"$ROOT_TYPE\" = \"YukiSU\" ]; then"
      print "    _rows=\"\""
      print "    _yk_ks=$(grep -m1 '\''^kasumi='\'' /data/adb/ksu/.ksurc 2>/dev/null | cut -d= -f2)"
      print "    _yk_sc=$(grep -m1 '\''^kasumi_sucompat='\'' /data/adb/ksu/.ksurc 2>/dev/null | cut -d= -f2)"
      print "    _yk_um=$(grep -m1 '\''^kernel_umount='\'' /data/adb/ksu/.ksurc 2>/dev/null | cut -d= -f2)"
      print "    _yk_un=$(grep -m1 '\''^unshare_mnt='\'' /data/adb/ksu/.ksurc 2>/dev/null | cut -d= -f2)"
      print "    _yk_sh=$(grep -m1 '\''^selinux_hide='\'' /data/adb/ksu/.ksurc 2>/dev/null | cut -d= -f2)"
      print "    _yk_mb=$(sed -n '\''s/.*\"mount_backend\"[[:space:]]*:[[:space:]]*\"\\([^\"]*\\)\".*/\\1/p'\'' /data/adb/ksu/kagami/config.json 2>/dev/null | head -1)"
      print "    _yk_vd=$(getprop persist.sys.vold_app_data_isolation_enabled 2>/dev/null || true)"
      print "    if [ \"$_yk_vd\" = \"1\" ] || [ \"$_yk_vd\" = \"true\" ]; then"
      print "      _yk_vd_lbl=\"ON\""
      print "    elif [ \"$(/system/bin/od -An -tx1 -N4 -j 2476956 /system/lib64/libandroid_runtime.so 2>/dev/null | tr -d '\'' \\t\\r\\n'\'')\" = \"21008052\" ]; then"
      print "      _yk_vd_lbl=\"ON (boot-clean)\""
      print "    else"
      print "      _yk_vd_lbl=\"OFF\""
      print "    fi"
      print "    _row \"Kasumi VFS\" \"$(_onoff \"$_yk_ks\")\""
      print "    _row \"Kasumi sucompat\" \"$(_onoff \"$_yk_sc\")\""
      print "    _row \"Kagami backend\" \"$(_dash \"$_yk_mb\")\""
      print "    _row \"kernel_umount\" \"$(_onoff \"$_yk_um\")\""
      print "    _row \"unshare_mnt\" \"$(_onoff \"$_yk_un\")\""
      print "    _row \"selinux_hide\" \"$(_onoff \"$_yk_sh\")\""
      print "    _row \"AppDataIsolation\" \"$_yk_vd_lbl\""
      print "    _emit_module \"yukisu\" \"YukiSU Runtime\" \"$(/data/adb/ksud -V 2>/dev/null | awk '\''{print $3}'\'' || echo 1.9.0)\" \"$_rows\""
      print "    unset _yk_ks _yk_sc _yk_um _yk_un _yk_sh _yk_mb _yk_vd _yk_vd_lbl"
      print "  fi"
      skip = 1
      next
    }
    skip {
      if (/^[[:space:]]*fi$/) skip = 0
      next
    }
    { print }
  ' "$SIS" > "${SIS}.tmp" && mv -f "${SIS}.tmp" "$SIS"
  chmod 0644 "$SIS"
fi

# 4. Patch features/setup_info.sh: use adapted setup_info_shell.sh on YukiSU/YukiZygisk
#    so SetupProbe (compiled Java dex hardcoded for zygisksu/KernelSU) does not hide YukiSU/YukiZygisk.
SI="$SPECTER_DIR_MOD/features/setup_info.sh"
if [ -f "$SI" ] && ! grep -q 'yukizygisk' "$SI"; then
  awk '
    /if \[ -f "\$DEX" \] && command -v app_process/ {
      print "# On YukiSU / YukiZygisk, prefer adapted setup_info_shell.sh so YukiSU & YukiZygisk metadata are reported accurately"
      print "if [ ! -f /data/adb/ksu/.ksurc ] && [ ! -d /data/adb/modules/yukizygisk ] && [ -f \"$DEX\" ] && command -v app_process >/dev/null 2>&1; then"
      next
    }
    { print }
  ' "$SI" > "${SI}.tmp" && mv -f "${SI}.tmp" "$SI"
  chmod 0644 "$SI"
fi

# 5. Patch webroot JS so Zygisk config action is visible for yukizygisk as well as zygisksu
for js in "$SPECTER_DIR_MOD"/webroot/assets/index-*.js; do
  [ -f "$js" ] || continue
  if grep -q 'ek=\[`zygisksu`\]' "$js"; then
    sed -i 's/ek=\[`zygisksu`\]/ek=[`zygisksu`,`yukizygisk`]/g' "$js"
  fi
done

# 6. Patch features/target.sh: fallback gracefully on --merge-denylist when Magisk is absent (YukiSU)
TS="$SPECTER_DIR_MOD/features/target.sh"
if [ -f "$TS" ] && ! grep -q 'YukiSU default-umount fallback' "$TS"; then
  awk '
    /_raw_pkgs=\$\(magisk --denylist ls/ {
      print "  if command -v magisk >/dev/null 2>&1; then"
      print "    _raw_pkgs=$(magisk --denylist ls 2>/dev/null | awk -F'\''|'\'' '\''{print $1}'\'' | grep -v \"isolated\" || true)"
      print "  else"
      print "    # YukiSU default-umount fallback: include third-party user apps"
      print "    _raw_pkgs=$(pm list packages -3 2>/dev/null | sed -n '\''s/^package://p'\'' || true)"
      print "  fi"
      next
    }
    { print }
  ' "$TS" > "${TS}.tmp" && mv -f "${TS}.tmp" "$TS"
  chmod 0644 "$TS"
fi

# 7. Refresh Specter setup_info.json immediately
sh "$SPECTER_DIR_MOD/features/setup_info.sh" >/dev/null 2>&1 || true
echo "Specter adapted for YukiSU + YukiZygisk cleanly."
