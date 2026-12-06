#!/data/data/com.termux/files/usr/bin/bash
# Install the optional tool groups from this repo into ~/bin.
#
#   install-extras.sh                  ask about each group (y/n)
#   install-extras.sh claude quest     install just these groups, no questions
#   install-extras.sh --list           show the groups
#
# The main setup script calls this too. Safe to run again: it overwrites the
# tools with the repo's copies and never adds the same PATH line twice.
# Groups:
#   claude  Claude Code helpers: c, claude-remote, claude-done
#   quest   Quest/adb tools (Quest only): adb-quest, adb-port, wireless-debug-settings,
#           vrshell-restart, apk-install, quest-push, adb-mirror, adb-mirror-gui
#   x11     Desktop helpers: x11-kick-window, x11-toggle-keybar, quest-app-menu
#   gpu     GPU launchers: godot-gpu (+ EGL fix library), blender-gpu
#   vault   Encrypted folder in the file manager: vault (needs XFCE/Thunar)
#   wifiadb Turn Wireless debugging on/off without adb (Quest only): wifi-adb + its
#           helper app, built on this device and installed over adb

HERE=$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)
BIN=$HOME/bin
LIB=$HOME/.local/lib
APPS=$HOME/.local/share/applications
GROUPS_ALL="claude quest x11 gpu vault wifiadb"

GREEN='\033[0;32m'; YELLOW='\033[1;33m'; CYAN='\033[0;36m'; NC='\033[0m'
ok()   { echo -e "  ${GREEN}[+]${NC} $*"; }
warn() { echo -e "  ${YELLOW}[!]${NC} $*"; }

is_quest() {
    local m b
    m=$(getprop ro.product.manufacturer 2>/dev/null); b=$(getprop ro.product.brand 2>/dev/null)
    [[ "${m,,}" == oculus || "${m,,}" == meta || "${b,,}" == oculus || "$(getprop ro.product.model)" == *Quest* ]]
}

describe() {
    case $1 in
        claude) echo "Claude Code helpers: c (Claude in tmux, detach/reattach), claude-remote (Remote Control in the background), claude-done (finished-task notification)" ;;
        quest)  echo "Quest/adb tools: working adb on Quest, find the wireless-debugging port, restart a sluggish Quest home, APK install from the file manager, mirror other devices (scrcpy)" ;;
        x11)    echo "Desktop helpers: fix invisible new windows, toggle the Termux:X11 key bar, Quest apps in the Applications menu" ;;
        gpu)    echo "GPU launchers: godot-gpu (Godot on the GPU), blender-gpu (Blender 5 on the GPU; needs extra setup, see README)" ;;
        wifiadb) echo "Wireless debugging switch: wifi-adb on|off|toggle and a Quest app that turns Wireless debugging on/off without adb, so adb-port can switch it on by itself (installs a Java compiler, ~250 MB)" ;;
        vault)  echo "Vault: a password-protected encrypted folder that opens in Thunar (rclone, nothing decrypted on disk)" ;;
    esac
}

pkgs() {  # install packages that aren't installed yet
    local need=() p
    for p in "$@"; do dpkg -s "$p" >/dev/null 2>&1 || need+=("$p"); done
    [ ${#need[@]} -eq 0 ] && return 0
    echo -e "  [*] Installing packages: ${need[*]}"
    DEBIAN_FRONTEND=noninteractive pkg install -y "${need[@]}" >/dev/null 2>&1 \
        || warn "Some packages failed to install: ${need[*]}"
}

put() {  # put SRC_REL DEST [mode]
    install -D -m "${3:-755}" "$HERE/$1" "$2" && ok "Installed ${2/#$HOME/~}"
}

bashrc_line() {  # add a line to ~/.bashrc once
    touch ~/.bashrc
    grep -qxF "$1" ~/.bashrc || printf '\n# Added by termux-linux-vr install-extras\n%s\n' "$1" >> ~/.bashrc
}

desktop_icon() {  # desktop_icon FILE NAME EXEC ICON COMMENT
    [ -d "$HOME/Desktop" ] || return 0
    cat > "$HOME/Desktop/$1" <<EOF
[Desktop Entry]
Version=1.0
Type=Application
Name=$2
Comment=$5
Exec=$3
Icon=$4
Terminal=false
StartupNotify=false
EOF
    chmod +x "$HOME/Desktop/$1"
    ok "Desktop icon: $2"
}

base() {  # ~/bin on PATH; x11-kick-window (other GUI tools use it)
    mkdir -p "$BIN"
    bashrc_line 'export PATH="$HOME/bin:$PATH"'
    [ -n "$BASE_DONE" ] && return; BASE_DONE=1
    pkgs xdotool
    put x11/x11-kick-window "$BIN/x11-kick-window"
}

install_claude() {
    pkgs tmux termux-api
    put claude/c "$BIN/c"
    put claude/claude-remote "$BIN/claude-remote"
    put claude/claude-done "$BIN/claude-done"
    [ -f "$HOME/.config/c/tmux.conf" ] || put claude/tmux.conf "$HOME/.config/c/tmux.conf" 644
    put claude/fake-hostname.js "$LIB/fake-hostname.js" 644
    command -v claude >/dev/null \
        || warn "Claude Code itself isn't installed yet; these helpers need the 'claude' command."
    warn "claude-done's Android notifications need the Termux:API app (F-Droid / GitHub)."
}

install_quest() {
    if ! is_quest; then warn "Skipping the Quest/adb tools: this isn't a Quest."; return; fi
    pkgs android-tools python scrcpy zenity
    local f
    for f in adb-quest adb-port adb-notify adb-mirror adb-mirror-gui apk-install quest-push vrshell-restart wireless-debug-settings; do
        put "quest-adb/$f" "$BIN/$f"
    done
    # Plain `adb` = the Quest-patched one (Termux's own adb crashes on Quest before it starts).
    mkdir -p "$LIB/adb-quest/bin"
    printf '#!/data/data/com.termux/files/usr/bin/sh\nexec "$HOME/bin/adb-quest" "$@"\n' > "$LIB/adb-quest/bin/adb"
    chmod +x "$LIB/adb-quest/bin/adb"
    bashrc_line 'export PATH="$HOME/.local/lib/adb-quest/bin:$PATH"'
    ok "\`adb\` now runs the Quest-patched copy (new shells)"
    # Double-clicking an APK in the file manager installs it via Android's Files app.
    mkdir -p "$APPS"
    cat > "$APPS/apk-install.desktop" <<EOF
[Desktop Entry]
Type=Application
Version=1.0
Name=Install APK (via Files)
Comment=Move the APK to Download and open Android's Files app
Exec=$BIN/apk-install %f
Icon=package-x-generic
Terminal=false
NoDisplay=true
MimeType=application/vnd.android.package-archive;
EOF
    command -v xdg-mime >/dev/null && xdg-mime default apk-install.desktop application/vnd.android.package-archive 2>/dev/null
    ok "APK files open with apk-install"
    desktop_icon restart-quest-home.desktop "Restart Quest Home" "$BIN/vrshell-restart" view-refresh \
        "Force-stop the Quest home shell over adb when the headset gets sluggish"
    desktop_icon adb-mirror.desktop "Mirror Device" "$BIN/adb-mirror-gui" video-display \
        "Mirror and control an Android device with Wireless debugging on this Wi-Fi (scrcpy)"
    desktop_icon wireless-debugging.desktop "Wireless Debugging" "$BIN/wireless-debug-settings" preferences-system-network \
        "Open Android's Wireless debugging settings page"
    echo -e "  ${CYAN}Wireless debugging must be on (Developer options) and this device paired with itself once:${NC}"
    echo -e "  ${CYAN}  adb pair 127.0.0.1:<pairing port> <code>, then adb connect 127.0.0.1:\$(adb-port)${NC}"
}

install_x11() {
    pkgs aapt aapt2 imagemagick librsvg
    put x11/x11-toggle-keybar "$BIN/x11-toggle-keybar"
    put x11/quest-app-menu "$BIN/quest-app-menu"
    desktop_icon toggle-keybar.desktop "Toggle Button Bar" "$BIN/x11-toggle-keybar" input-keyboard \
        "Show or hide the Termux:X11 extra-keys bar"
    if is_quest; then
        echo -e "  [*] Building the Quest apps menu (quest-app-menu; run it again after installing apps)..."
        "$BIN/quest-app-menu" >/dev/null 2>&1 && ok "Applications > Quest menu built" \
            || warn "quest-app-menu didn't finish; run it later from a terminal."
    fi
}

install_gpu() {
    pkgs clang patchelf
    put gpu/godot-gpu "$BIN/godot-gpu"
    put gpu/blender-gpu "$BIN/blender-gpu"
    # Stand-in libEGL for Godot 4.7 (Mesa 26.3 dropped GLES1 configs). It must NEED
    # libEGL_real.so (a link to the real libEGL), not libEGL.so.1, or it would load itself.
    local d="$LIB/egl-es-fix"
    mkdir -p "$d"
    cp -f "$HERE/gpu/egl_es_fix.c" "$d/"
    ln -sf "$PREFIX/lib/libEGL.so.1" "$d/libEGL_real.so"
    if (cd "$d" && clang -shared -fPIC -O2 -Wl,-soname,libEGL.so.1 -o libEGL.so.1.new egl_es_fix.c \
            -L. -l:libEGL_real.so -ldl 2>/dev/null \
        && patchelf --replace-needed libEGL.so.1 libEGL_real.so libEGL.so.1.new \
        && mv -f libEGL.so.1.new libEGL.so.1); then
        ok "Built ~/.local/lib/egl-es-fix/libEGL.so.1 (Godot EGL fix)"
    else
        rm -f "$d/libEGL.so.1.new"; warn "Couldn't build the Godot EGL fix; godot-gpu may find no EGL configs."
    fi
    command -v godot >/dev/null || warn "Godot isn't installed: pkg install godot"
    command -v blender-5.2 >/dev/null || command -v blender >/dev/null \
        || warn "Blender isn't installed; blender-gpu needs TUR's blender5 + the Vulkan wrapper (see README)."
}

install_vault() {
    pkgs rclone gvfs libnotify zenity python
    put vault/vault "$BIN/vault"
    put vault/vault-shim.py "$BIN/vault-shim.py"
    desktop_icon vault-open.desktop "Open Vault" "$BIN/vault open --gui" folder-remote \
        "Encrypted folder, opens in Thunar (nothing decrypted on disk)"
    desktop_icon vault-close.desktop "Close Vault" "$BIN/vault close --gui" media-eject \
        "Close the encrypted folder"
    echo -e "  ${CYAN}Run 'vault init' once to set its password. Back up ~/.vault (data AND salt).${NC}"
}

install_wifiadb() {
    if ! is_quest; then warn "Skipping the Wireless debugging switch: this isn't a Quest."; return; fi
    pkgs openjdk-21 d8 aapt apksigner termux-api
    put wifi-adb/wifi-adb "$BIN/wifi-adb"
    local keep="$HOME/.local/share/termux-linux-vr/tools/wifi-adb/app" apk="$HOME/.cache/wifi-adb/wifi-adb.apk"
    if [ "$(cd "$HERE/wifi-adb/app" && pwd -P)" != "$(cd "$keep" 2>/dev/null && pwd -P)" ]; then
        rm -rf "$keep" && mkdir -p "$(dirname "$keep")" && cp -r "$HERE/wifi-adb/app" "$keep"
    fi
    echo -e "  [*] Building the helper app..."
    if ! bash "$keep/build.sh" "$apk" >/dev/null 2>&1; then
        warn "Building the helper app failed; try: bash $keep/build.sh"; return
    fi
    ok "Built ${apk/#$HOME/~}"
    desktop_icon toggle-wireless-debugging.desktop "Toggle Wireless Debugging" "env WIFI_ADB_NOTIFY=1 $BIN/wifi-adb toggle" \
        preferences-system-network "Turn Android's Wireless debugging on or off"
    # Installing + granting WRITE_SECURE_SETTINGS needs a working adb connection to this device.
    local ADB="$HOME/bin/adb-quest"; [ -x "$ADB" ] || ADB=adb
    local dev port
    dev=$("$ADB" devices 2>/dev/null | awk '$2=="device" && $1 ~ /^127\.0\.0\.1:/ {print $1; exit}')
    if [ -z "$dev" ] && [ -x "$BIN/adb-port" ]; then
        for port in $("$BIN/adb-port" -n 2>/dev/null); do
            "$ADB" connect "127.0.0.1:$port" >/dev/null 2>&1
            [ "$("$ADB" -s "127.0.0.1:$port" get-state 2>/dev/null)" = device ] && { dev=127.0.0.1:$port; break; }
        done
    fi
    if [ -n "$dev" ] && "$ADB" -s "$dev" install -r "$apk" >/dev/null 2>&1 \
        && "$ADB" -s "$dev" shell pm grant com.example.wifiadb android.permission.WRITE_SECURE_SETTINGS >/dev/null 2>&1; then
        ok "Installed the helper app and gave it permission (wifi-adb status: $("$BIN/wifi-adb" status 2>/dev/null))"
    else
        warn "Couldn't reach this device over adb, so the helper app isn't installed yet."
        echo -e "  ${CYAN}Turn on Wireless debugging, pair once (adb pair 127.0.0.1:<port> <code>), then run:${NC}"
        echo -e "  ${CYAN}  bash $keep/build.sh $apk install${NC}"
    fi
}

install_group() {
    case $1 in
        claude|quest|x11|gpu|vault|wifiadb) ;;
        *) warn "Unknown group: $1 (groups: $GROUPS_ALL)"; return 1 ;;
    esac
    echo -e "${CYAN}== $1: $(describe "$1" | cut -d: -f1)${NC}"
    base
    "install_$1"
}

if [ "$1" = --list ]; then
    for g in $GROUPS_ALL; do printf '%-7s %s\n' "$g" "$(describe "$g")"; done; exit 0
fi

chosen=()
if [ $# -gt 0 ]; then
    chosen=("$@")
else
    for g in $GROUPS_ALL; do
        [[ "$g" == quest || "$g" == wifiadb ]] && ! is_quest && continue
        echo -e "${CYAN}$(describe "$g")${NC}"
        read -r -p "Install the $g tools? (y/N): " a
        [[ "$a" =~ ^[Yy] ]] && chosen+=("$g")
    done
fi
for g in "${chosen[@]}"; do install_group "$g"; done
[ ${#chosen[@]} -gt 0 ] && echo -e "${GREEN}Done. Open a new terminal (or run: source ~/.bashrc) to use them.${NC}"
exit 0
