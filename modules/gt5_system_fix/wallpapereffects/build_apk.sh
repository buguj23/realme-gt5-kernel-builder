#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
MOD_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
SDK_DIR="${ANDROID_SDK_ROOT:-/opt/android-sdk}"
BUILD_TOOLS="${BUILD_TOOLS:-$SDK_DIR/build-tools/37.0.0}"
PLATFORM_JAR="${PLATFORM_JAR:-$SDK_DIR/platforms/android-37.0/android.jar}"

OUT_DIR="$SCRIPT_DIR/build"
APK_DST="$MOD_DIR/system/system_ext/app/Gt5WallpaperEffects/Gt5WallpaperEffects.apk"
KEYSTORE="${GT5_WE_KEYSTORE:-$HOME/.android/gt5_wallpapereffects_release.jks}"

rm -rf "$OUT_DIR"
mkdir -p "$OUT_DIR/stubs_classes" "$OUT_DIR/classes" "$OUT_DIR/dex" "$(dirname "$APK_DST")" "$(dirname "$KEYSTORE")"

if [ ! -f "$KEYSTORE" ]; then
  keytool -genkeypair -v \
    -keystore "$KEYSTORE" \
    -storepass gt5cinematic2026 \
    -keypass gt5cinematic2026 \
    -alias gt5cinematic \
    -keyalg RSA -keysize 2048 -validity 10000 \
    -dname "CN=GT5 WallpaperEffects,OU=InfinityX,O=RMX3820,L=CN,ST=CN,C=CN" >/dev/null 2>&1
fi

# 1. Link manifest -> base APK (no extra res needed)
"$BUILD_TOOLS/aapt2" link \
  -I "$PLATFORM_JAR" \
  --manifest "$SCRIPT_DIR/AndroidManifest.xml" \
  -o "$OUT_DIR/unaligned.apk"

# 2. Compile compile-only @SystemApi stubs (NEVER dexed!)
find "$SCRIPT_DIR/stubs" -name '*.java' > "$OUT_DIR/stubs.txt"
javac --release 17 -encoding UTF-8 -classpath "$PLATFORM_JAR" -d "$OUT_DIR/stubs_classes" @"$OUT_DIR/stubs.txt"

# 3. Compile real service sources against android.jar + stubs
find "$SCRIPT_DIR/src" -name '*.java' > "$OUT_DIR/sources.txt"
javac --release 17 -encoding UTF-8 \
  -classpath "$PLATFORM_JAR:$OUT_DIR/stubs_classes" \
  -d "$OUT_DIR/classes" @"$OUT_DIR/sources.txt"

# 4. DEX ONLY our app classes (stubs excluded -> binds to framework.jar at runtime!)
"$BUILD_TOOLS/d8" --min-api 34 \
  --lib "$PLATFORM_JAR" \
  --lib "$OUT_DIR/stubs_classes" \
  --output "$OUT_DIR/dex" \
  $(find "$OUT_DIR/classes" -name '*.class')

# 5. Package classes.dex into APK
cp "$OUT_DIR/unaligned.apk" "$OUT_DIR/with_dex.apk"
(cd "$OUT_DIR/dex" && zip -q -u "$OUT_DIR/with_dex.apk" classes.dex)

# 6. Align & sign (V2 + V3)
"$BUILD_TOOLS/zipalign" -f -p 4 "$OUT_DIR/with_dex.apk" "$OUT_DIR/aligned.apk"
"$BUILD_TOOLS/apksigner" sign \
  --ks "$KEYSTORE" \
  --ks-pass pass:gt5cinematic2026 \
  --key-pass pass:gt5cinematic2026 \
  --ks-key-alias gt5cinematic \
  --v1-signing-enabled true \
  --v2-signing-enabled true \
  --v3-signing-enabled true \
  --v4-signing-enabled false \
  --out "$APK_DST" \
  "$OUT_DIR/aligned.apk"

"$BUILD_TOOLS/apksigner" verify "$APK_DST"
chmod 0644 "$APK_DST"
ls -lh "$APK_DST"
echo "BUILT: $APK_DST"
