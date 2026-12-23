#!/bin/bash
# SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
# SPDX-License-Identifier: GPL-2.0-or-later
#
# Checks the client package on the distribution this runs on: installs it with the system's
# package manager, which has to find every dependency, checks that each of its programs and
# libraries finds the libraries it links, then starts both clients and checks the version they
# report and that the client keeps running on a virtual display.
#
# Usage: check-client-package.sh <directory with the .deb and the .rpm> [expected version]
set -euo pipefail

packages=$(realpath "$1")
expected_version=${2:-}
executable=tagscloud
settle_seconds=20

. /etc/os-release
echo "Checking on $PRETTY_NAME"

if command -v apt-get > /dev/null; then
    export DEBIAN_FRONTEND=noninteractive
    apt-get update -qq
    apt-get install -y -qq --no-install-recommends xvfb dbus > /dev/null
    apt-get install -y -qq --no-install-recommends "$packages/${executable}"_*.deb
elif command -v zypper > /dev/null; then
    zypper --non-interactive --quiet install --no-recommends xorg-x11-server-Xvfb dbus-1-daemon findutils
    zypper --non-interactive --quiet install --no-recommends --allow-unsigned-rpm "$packages/${executable}"-[0-9]*.rpm
else
    if [[ " ${ID_LIKE:-} " == *" rhel "* ]]; then
        dnf install -y -q epel-release
    fi
    dnf install -y -q --setopt=install_weak_deps=False dbus-daemon
    # Enterprise Linux 10 has no X server that runs without a display.
    dnf install -y -q --setopt=install_weak_deps=False xorg-x11-server-Xvfb || true
    dnf install -y -q --setopt=install_weak_deps=False "$packages/${executable}"-[0-9]*.rpm
fi

# Plugins get the bundled libraries from the client that loads them, so ldd gets those too.
missing=$(LD_LIBRARY_PATH=/opt/$executable/usr/lib find /opt/$executable -type f \( -name '*.so*' -o -perm -u+x \) -exec sh -c 'file="$1"; ldd "$file" 2> /dev/null | sed -n "s|^\s*\(.*\) => not found|$file: \1|p"' _ {} \;)
if [ -n "$missing" ]; then
    echo "FAIL: libraries not found:" >&2
    echo "$missing" >&2
    exit 1
fi
echo "Every program and library finds the libraries it links."

# A desktop session has a display and a D-Bus session bus; the client needs both.
virtual_display=no
if command -v Xvfb > /dev/null; then
    Xvfb :99 -screen 0 1280x800x24 > /dev/null 2>&1 &
    export DISPLAY=:99
    virtual_display=yes
fi
DBUS_SESSION_BUS_ADDRESS=$(dbus-daemon --session --fork --print-address)
export DBUS_SESSION_BUS_ADDRESS
export LC_ALL=C.UTF-8
export XDG_RUNTIME_DIR=$(mktemp -d)
chmod 700 "$XDG_RUNTIME_DIR"
sleep 2

check_version() {
    local output
    output=$("$@" --version 2>&1) || { echo "FAIL: $* --version failed: $output" >&2; exit 1; }
    echo "$output"
    grep -q Tagscloud <<< "$output" || { echo "FAIL: $* does not report Tagscloud" >&2; exit 1; }
    if [ -n "$expected_version" ] && ! grep -qF "$expected_version" <<< "$output"; then
        echo "FAIL: $* does not report $expected_version" >&2
        exit 1
    fi
}
check_version ${executable}cmd
if [ "$virtual_display" = no ]; then
    echo "SKIPPED: no virtual display on $PRETTY_NAME, so the client itself is not started."
    exit 0
fi
check_version $executable

log=$(mktemp)
$executable --logfile "$log" --logdebug &
client=$!
sleep "$settle_seconds"
if ! kill -0 "$client" 2> /dev/null; then
    wait "$client" || true
    tail -n 50 "$log" >&2
    echo "FAIL: the client stopped within $settle_seconds seconds" >&2
    exit 1
fi
kill "$client"
echo "The client keeps running."
