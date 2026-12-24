#!/usr/bin/env bash
# Installs what DroneLab needs on Linux, or says what's missing.
#
#   install-deps.sh           install what's missing (asks for sudo)
#   install-deps.sh --check   only say what's missing; exit 1 if anything is
#   install-deps.sh --yes     don't ask before installing (for scripts)
#
# One list, for apt (Debian, Ubuntu, Raspberry Pi OS), dnf (Fedora) and
# pacman (Arch). The app names the same packages when it finds a program
# missing (lib/platform/linux_tools.dart): change both together.
set -u

check_only=0
assume_yes=0
for a in "$@"; do
    case "$a" in
        --check) check_only=1 ;;
        --yes|-y) assume_yes=1 ;;
        -h|--help) sed -n '2,10p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) echo "Unknown option: $a" >&2; exit 2 ;;
    esac
done

# what: package names, per manager; "-" where the distribution has none
#       what it's for
#   apt | dnf | pacman | for
DEPS='
libgtk-3-0t64 libgtk-3-0 | gtk3               | gtk3          | the window
libopus0         | opus               | opus          | voice
libsecret-1-0    | libsecret          | libsecret     | keeping your identity
libx11-6         | libX11             | libx11        | the window
bluez            | bluez              | bluez         | Bluetooth, to your unit
pulseaudio-utils | pulseaudio-utils   | libpulse      | talking from the computer'"'"'s microphone
ffmpeg           | ffmpeg-free        | ffmpeg        | HiveSight: video, trimming, exports
network-manager  | NetworkManager     | networkmanager| joining a unit'"'"'s hotspot
xdg-utils        | xdg-utils          | xdg-utils     | opening folders and pages
'

if command -v apt-get >/dev/null; then mgr=apt; col=1
elif command -v dnf >/dev/null; then mgr=dnf; col=2
elif command -v pacman >/dev/null; then mgr=pacman; col=3
else echo "No apt, dnf or pacman here: install what's in the list at the top of this file yourself." >&2; exit 2
fi

# Whether a package is in, by any of the names it's had (Ubuntu 24.04 made
# libgtk-3-0 libgtk-3-0t64, for one)
installed() {
    for p in $1; do
        case "$mgr" in
            apt) dpkg -s "$p" >/dev/null 2>&1 ;;
            dnf) rpm -q "$p" >/dev/null 2>&1 ;;
            pacman) pacman -Q "$p" >/dev/null 2>&1 ;;
        esac && return 0
    done
    return 1
}

# The name to install: the first the distribution has
installable() {
    for p in $1; do
        [ "$mgr" != apt ] || apt-cache show "$p" >/dev/null 2>&1 && { echo "$p"; return; }
    done
    echo "${1%% *}"
}

missing=()
while IFS='|' read -r apt dnf pac why; do
    [ -z "${apt// }" ] && continue
    pkgs=("$apt" "$dnf" "$pac")
    pkg=$(echo "${pkgs[$((col-1))]}" | sed 's/^ *//; s/ *$//')
    why=$(echo "$why" | sed 's/^ *//')
    if installed "$pkg"; then
        echo "  ok       ${pkg%% *}"
    else
        echo "  MISSING  ${pkg%% *}  ($why)"
        missing+=("$(installable "$pkg")")
    fi
done <<< "$DEPS"

[ ${#missing[@]} -eq 0 ] && { echo "Everything's here."; exit 0; }
[ "$check_only" = 1 ] && exit 1

case "$mgr" in
    apt) cmd=(apt-get install); [ "$assume_yes" = 1 ] && cmd=(apt-get install -y) ;;
    dnf) cmd=(dnf install); [ "$assume_yes" = 1 ] && cmd=(dnf install -y) ;;
    pacman) cmd=(pacman -S --needed); [ "$assume_yes" = 1 ] && cmd=(pacman -S --needed --noconfirm) ;;
esac
[ "$(id -u)" = 0 ] || cmd=(sudo "${cmd[@]}")
echo "Installing: ${missing[*]}"
exec "${cmd[@]}" "${missing[@]}"
