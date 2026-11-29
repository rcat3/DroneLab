#!/bin/sh
# Installs what the HiveSight sender needs on Debian, Ubuntu and Raspberry Pi OS.
# The app's "Set up this computer" button runs this (asking for your password
# in the system's own box); it can also be run by hand:
#
#     sudo sh install-dependencies.sh
#
# The package list lives in check_setup.py, which says what's missing.
set -eu
here=$(dirname "$0")
if [ "$(id -u)" != 0 ]; then
    echo "This needs administrator rights: run it as  sudo sh $0" >&2
    exit 1
fi
if ! command -v apt-get >/dev/null 2>&1; then
    echo "This computer doesn't use apt. Install the packages named in check_setup.py (PACKAGES) with its package manager." >&2
    exit 2
fi
packages=$(/usr/bin/python3 "$here/check_setup.py" --packages)
export DEBIAN_FRONTEND=noninteractive
echo "Updating the package list..."
apt-get update
echo "Installing: $packages"
# shellcheck disable=SC2086
apt-get install -y --no-install-recommends $packages
echo "Done."
