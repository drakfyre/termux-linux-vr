#!/data/data/com.termux/files/usr/bin/bash
# Builds the HeadLink pieces that patch-termux-x11.sh adds with HEADLINK=1:
#   out/classes.dex, out/lib/arm64-v8a/{libheadlink.so,libopenxr_loader.so}
# Needs: javac, d8, clang, and the Khronos OpenXR loader AAR unpacked at $XR_LOADER_AAR
# (prefab headers in prefab/modules/headers/include, libs in jni/arm64-v8a).
set -euo pipefail
cd "$(dirname "$0")"
ANDROID_JAR=${ANDROID_JAR:-$HOME/android-sdk/platforms/android-34/android.jar}
XR=${XR_LOADER_AAR:-$HOME/ClaudeProjects/tekki-controller/third_party/openxr_loader/aar}
rm -rf out && mkdir -p out/classes out/lib/arm64-v8a
javac -source 8 -target 8 -Xlint:-options -cp "$ANDROID_JAR" -d out/classes $(find src -name '*.java')
d8 --lib "$ANDROID_JAR" --min-api 24 --output out $(find out/classes -name '*.class')
clang -shared -fPIC -O2 -Wall -I "$XR/prefab/modules/headers/include" native/headtrack.c \
  -L "$XR/jni/arm64-v8a" -lopenxr_loader -Wl,-soname,libheadlink.so -o out/lib/arm64-v8a/libheadlink.so
cp "$XR/jni/arm64-v8a/libopenxr_loader.so" out/lib/arm64-v8a/
echo "built $(pwd)/out"
