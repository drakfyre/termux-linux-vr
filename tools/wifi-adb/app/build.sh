#!/data/data/com.termux/files/usr/bin/bash
# Builds the Wireless Debug Toggle helper app (com.example.wifiadb) on the device, no Gradle
# and no Android SDK: javac (against stubs/) -> d8 -> aapt (with the device's own
# framework-res.apk) -> zipalign -> apksigner.
#   build.sh [OUT.apk]            build (default: ~/.cache/wifi-adb/wifi-adb.apk)
#   build.sh [OUT.apk] install    + install over adb and grant WRITE_SECURE_SETTINGS
# Needs: pkg install openjdk-21 d8 aapt apksigner
# Signing key: ~/.config/wifi-adb/wifi-adb.keystore (made on first build; keep it, or you'll
# have to uninstall the app before installing a rebuild). ANDROID_JAR=... uses a real SDK jar.
set -euo pipefail
HERE=$(cd "$(dirname "$(readlink -f "$0")")" && pwd)
OUT=${1:-$HOME/.cache/wifi-adb/wifi-adb.apk}
KS=$HOME/.config/wifi-adb/wifi-adb.keystore
B=$(mktemp -d); trap 'rm -rf "$B"' EXIT
mkdir -p "$B/stubs" "$B/classes" "$B/dex" "$(dirname "$OUT")" "$(dirname "$KS")"
[ -f "$KS" ] || keytool -genkeypair -keystore "$KS" -storepass android -keypass android \
  -alias wifiadb -keyalg RSA -keysize 2048 -validity 36500 -dname CN=wifiadb >/dev/null 2>&1
JDK=$(dirname "$(dirname "$(readlink -f "$(command -v javac)")")")
if [ -n "${ANDROID_JAR:-}" ]; then
  LIB=$ANDROID_JAR; RES=$ANDROID_JAR
else
  javac -source 8 -target 8 -Xlint:-options -d "$B/stubs" $(find "$HERE/stubs" -name '*.java')
  (cd "$B/stubs" && jar cf ../stubs.jar .)
  LIB=$B/stubs.jar; RES=/system/framework/framework-res.apk
fi
javac -source 8 -target 8 -Xlint:-options -cp "$LIB" -d "$B/classes" $(find "$HERE/src" -name '*.java')
d8 --lib "$LIB" --lib "$JDK" --min-api 29 --output "$B/dex" $(find "$B/classes" -name '*.class')
aapt package -f -M "$HERE/AndroidManifest.xml" -S "$HERE/res" -I "$RES" -F "$B/unsigned.apk" 2>/dev/null
(cd "$B/dex" && aapt add ../unsigned.apk classes.dex >/dev/null 2>&1)
zipalign -f 4 "$B/unsigned.apk" "$B/aligned.apk"
apksigner sign --ks "$KS" --ks-pass pass:android --out "$OUT" "$B/aligned.apk"
rm -f "$OUT.idsig"
echo "built $OUT"
if [ "${2:-}" = install ]; then
  ADB=$HOME/bin/adb-quest; [ -x "$ADB" ] || ADB=adb
  "$ADB" install -r "$OUT"
  "$ADB" shell pm grant com.example.wifiadb android.permission.WRITE_SECURE_SETTINGS
  echo "installed and granted"
fi
