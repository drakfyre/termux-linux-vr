#!/data/data/com.termux/files/usr/bin/bash
# Patch the installed Termux:X11 so it opens in a larger panel on Meta Quest.
#
# Horizon OS opens 2D apps at 1024x640dp unless the manifest has a <layout>
# element. This adds one to MainActivity and MainActivity$MainActivityTagged,
# rebuilds and re-signs the APK with a local key, and copies it to Downloads.
#
# It also stops pointer events from releasing held Shift/Ctrl/Alt: Quest
# controller pointer MotionEvents report metaState 0, so TouchInputHandler's
# releaseStuckModifiers(event.getMetaState()) let go of Bluetooth-keyboard
# modifiers on every pointer move (Shift/Ctrl-click didn't work). Key events
# still clean up genuinely stuck modifiers.
#
#   patch-termux-x11.sh [WIDTHdp HEIGHTdp]    (default 1440 1000)
#   HEADLINK=1 patch-termux-x11.sh ...       (also add Quest head tracking, see headlink/)
#
# Run it again after every Termux:X11 update. Start X with termux-x11-patched,
# because the stock termux-x11 command rejects the re-signed app.
#
# Needs: apktool, zipalign, apksigner, keytool, aapt, python3
#   (pkg install apktool aapt apksigner openjdk-21 python)
# The first install of a patched build needs the official app uninstalled first
# (different signature). Later patched builds made with the same key install over it.
set -euo pipefail

W=${1:-1440}
H=${2:-1000}
KEY=${PATCH_KEYSTORE:-$HOME/.android-patch-key.jks}
if [ -z "${PATCH_OUT:-}" ]; then
  # Downloads if Termux has storage access (termux-setup-storage), else home.
  if [ -w /sdcard/Download ]; then PATCH_OUT=/sdcard/Download/termux-x11-quest-maxsize.apk
  else PATCH_OUT=$HOME/termux-x11-quest-maxsize.apk; fi
fi
OUT=$PATCH_OUT

APK=${PATCH_IN:-$(pm path com.termux.x11 | sed -n 's/^package://p' | head -1)}
[ -n "$APK" ] || { echo "Termux:X11 (com.termux.x11) is not installed." >&2; exit 1; }

WORK=$(mktemp -d "${TMPDIR:-/data/data/com.termux/files/usr/tmp}/x11patch.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
cp "$APK" "$WORK/orig.apk"

echo "Decoding $(aapt dump badging "$WORK/orig.apk" 2>/dev/null | sed -n "s/.*versionName='\([^']*\)'.*/\1/p")..."
apktool d -f "$WORK/orig.apk" -o "$WORK/dec" >/dev/null

python3 -I - "$WORK/dec/AndroidManifest.xml" "$W" "$H" <<'EOF'
import re, sys
path, w, h = sys.argv[1], sys.argv[2], sys.argv[3]
s = open(path).read()
# Undo an earlier patch so re-patching a patched install works.
s = re.sub(r'\s*<layout\b[^>]*/>', '', s)
s = re.sub(r'(<activity [^>]*[^/])>\s*</activity>', r'\1/>', s)
tag = f'<layout android:defaultWidth="{w}dp" android:defaultHeight="{h}dp"/>'
s, n1 = re.subn(r'(<activity [^>]*android:name="com\.termux\.x11\.MainActivity"[^>]*[^/]>)',
                r'\1\n            ' + tag, s, count=1)
s, n2 = re.subn(r'(<activity [^>]*MainActivity\$MainActivityTagged"[^>]*)/>',
                r'\1>\n            ' + tag + r'\n        </activity>', s, count=1)
if not (n1 and n2):
    sys.exit(f"Manifest layout changed upstream (main={n1}, tagged={n2}); patch needs updating.")
open(path, 'w').write(s)
EOF

python3 -I - "$WORK/dec/smali/com/termux/x11/input/TouchInputHandler.smali" <<'EOF'
import re, sys
path = sys.argv[1]
s = open(path).read()
marker = '# patched: pointer events no longer release held modifiers'
pat = (r'(\.method public handleTouchEvent\(Landroid/view/View;Landroid/view/View;Landroid/view/MotionEvent;\)Z.*?)'
       r'iget-object (v\d+), p0, Lcom/termux/x11/input/TouchInputHandler;->mInjector:Lcom/termux/x11/input/InputEventSender;\s*'
       r'invoke-virtual \{p3\}, Landroid/view/MotionEvent;->getMetaState\(\)I\s*'
       r'move-result (v\d+)\s*'
       r'invoke-virtual \{\2, \3\}, Lcom/termux/x11/input/InputEventSender;->releaseStuckModifiers\(I\)V')
s, n = re.subn(pat, lambda m: m.group(1) + marker, s, count=1, flags=re.S)
# Already patched? apktool drops smali comments, so look for the call itself being gone.
body = re.search(r'\.method public handleTouchEvent\(Landroid/view/View;Landroid/view/View;Landroid/view/MotionEvent;\)Z.*?\.end method', s, re.S)
already = body is not None and 'releaseStuckModifiers' not in body.group(0)
if not n and marker not in s and not already:
    sys.exit("TouchInputHandler.handleTouchEvent changed upstream; modifier patch needs updating.")
open(path, 'w').write(s)
EOF

# Optional (HEADLINK=1): head tracking for X programs (see tools/headlink/HeadLink.java).
# Off at runtime until something sends the com.termux.x11.HEADLINK broadcast.
HL=$(dirname "$(readlink -f "$0")")/headlink
if [ "${HEADLINK:-0}" = 1 ]; then
  echo "Adding HeadLink (OpenXR head tracking)..."
  [ -f "$HL/out/classes.dex" ] || "$HL/build.sh" >/dev/null
  # Re-patching a patched install: drop the old HeadLink classes, or the runtime would load
  # them (first dex wins) instead of the fresh ones added below.
  rm -rf "$WORK"/dec/smali*/com/termux/x11/headlink
  mkdir -p "$WORK/dec/lib/arm64-v8a"
  cp "$HL"/out/lib/arm64-v8a/*.so "$WORK/dec/lib/arm64-v8a/"
  python3 -I - "$WORK/dec/AndroidManifest.xml" "$WORK/dec/smali/com/termux/x11/MainActivity.smali" <<'EOF'
import re, sys
man, smali = sys.argv[1], sys.argv[2]
s = open(man).read()
if 'org.khronos.openxr.permission.OPENXR"' not in s:
    add = ('<uses-permission android:name="org.khronos.openxr.permission.OPENXR"/>\n'
           '    <uses-permission android:name="org.khronos.openxr.permission.OPENXR_SYSTEM"/>\n'
           '    <queries>\n'
           '        <provider android:authorities="org.khronos.openxr.runtime_broker;org.khronos.openxr.system_runtime_broker"/>\n'
           '        <intent><action android:name="org.khronos.openxr.OpenXRRuntimeService"/></intent>\n'
           '        <intent><action android:name="org.khronos.openxr.OpenXRApiLayerService"/></intent>\n'
           '    </queries>\n    ')
    s, n = re.subn(r'(<application\b)', lambda m: add + m.group(1), s, count=1)
    if not n: sys.exit("no <application> in manifest")
    open(man, 'w').write(s)
# HeadLink's OpenXR session makes Horizon treat X11 as an XR app: declare hand tracking so it
# doesn't ask for controllers (not required, controllers still work).
if 'com.oculus.permission.HAND_TRACKING"' not in s:
    add = ('<uses-permission android:name="com.oculus.permission.HAND_TRACKING"/>\n'
           '    <uses-feature android:name="oculus.software.handtracking" android:required="false"/>\n    ')
    s, n = re.subn(r'(<application\b)', lambda m: add + m.group(1), s, count=1)
    meta = ('\n        <meta-data android:name="com.oculus.handtracking.frequency" android:value="HIGH"/>'
            '\n        <meta-data android:name="com.oculus.handtracking.version" android:value="V2.0"/>')
    s, n2 = re.subn(r'(<application\b[^>]*[^/]>)', lambda m: m.group(1) + meta, s, count=1)
    if not (n and n2): sys.exit("hand tracking: no <application> in manifest")
    open(man, 'w').write(s)
s = open(smali).read()
hook = 'invoke-static {p0}, Lcom/termux/x11/headlink/HeadLink;->attach(Landroid/app/Activity;)V'
if hook not in s:
    pat = (r'(\.method protected onCreate\(Landroid/os/Bundle;\)V.*?'
           r'invoke-super \{p0, p1\}, L[^;]+;->onCreate\(Landroid/os/Bundle;\)V\n)')
    s, n = re.subn(pat, lambda m: m.group(1) + '\n    ' + hook + '\n', s, count=1, flags=re.S)
    if not n: sys.exit("MainActivity.onCreate changed upstream; HeadLink hook needs updating.")
    open(smali, 'w').write(s)
EOF
fi

echo "Rebuilding with ${W}x${H}dp default panel..."
apktool b "$WORK/dec" -o "$WORK/unsigned.apk" >/dev/null
if [ "${HEADLINK:-0}" = 1 ]; then
  n=$(unzip -Z1 "$WORK/unsigned.apk" | grep -c '^classes[0-9]*\.dex$')
  mkdir -p "$WORK/hl" && cp "$HL/out/classes.dex" "$WORK/hl/classes$((n + 1)).dex"
  (cd "$WORK/hl" && zip -q "$WORK/unsigned.apk" "classes$((n + 1)).dex")
fi
zipalign -f -p 4 "$WORK/unsigned.apk" "$WORK/aligned.apk"

if [ ! -f "$KEY" ]; then
  echo "Creating signing key $KEY"
  keytool -genkeypair -keystore "$KEY" -alias patch -keyalg RSA -keysize 2048 -validity 10000 \
    -storepass android -keypass android -dname "CN=Local Patch" >/dev/null 2>&1
fi
apksigner sign --ks "$KEY" --ks-pass pass:android --ks-key-alias patch --out "$WORK/signed.apk" "$WORK/aligned.apk"
apksigner verify "$WORK/signed.apk"
MANIFEST=$(aapt dump xmltree "$WORK/signed.apk" AndroidManifest.xml 2>/dev/null)
[ "$(grep -c 'E: layout' <<<"$MANIFEST")" = 2 ] \
  || { echo "Patched manifest has no <layout>; aborting." >&2; exit 1; }

cp "$WORK/signed.apk" "$OUT"
echo "Done: $OUT"
echo "Install it with: termux-open \"$OUT\""
echo "(Uninstall the official Termux:X11 first if it's still installed.)"
