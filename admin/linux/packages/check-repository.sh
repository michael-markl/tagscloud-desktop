#!/bin/bash
# SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
# SPDX-License-Identifier: GPL-2.0-or-later
#
# Adds the Tagscloud package repository for the distribution release this runs on, the way the
# README describes it, then installs the client and the Dolphin integration from it with the
# repository's signature checked and checks their versions.
#
# Usage: check-repository.sh <base URL> <version>
# The version is the release version, for example 35.0.7-tagscloud.1. Runs as root in a container.
set -euo pipefail

base_url=${1%/}
version=$2
package_version=${version//-/+}

# shellcheck source=distribution-release.sh
. "$(dirname "$0")/distribution-release.sh"
echo "Installing from $base_url on $PRETTY_NAME ($release)"

if command -v apt-get > /dev/null; then
    export DEBIAN_FRONTEND=noninteractive
    apt-get update -qq
    apt-get install -y -qq --no-install-recommends curl ca-certificates > /dev/null
    install -d -m 0755 /etc/apt/keyrings
    curl -fsSL -o /etc/apt/keyrings/tagscloud.asc "$base_url/tagscloud.asc"
    curl -fsSL -o /etc/apt/sources.list.d/tagscloud.sources "$base_url/apt/$release.sources"
    apt-get update -qq
    apt-get install -y -qq tagscloud dolphin-tagscloud > /dev/null
    installed() { dpkg-query --show --showformat '${Version}' "$1"; }
    client=$(installed tagscloud)
    dolphin=$(installed dolphin-tagscloud)
    [ "$dolphin" = "$package_version~$release" ] || { echo "dolphin-tagscloud is $dolphin, expected $package_version~$release" >&2; exit 1; }
elif command -v zypper > /dev/null; then
    zypper --non-interactive --gpg-auto-import-keys addrepo "$base_url/rpm/$release/tagscloud.repo"
    zypper --non-interactive --gpg-auto-import-keys --quiet install --no-recommends tagscloud tagscloud-dolphin
    installed() { rpm --query --queryformat '%{VERSION}-%{RELEASE}' "$1"; }
    client=$(installed tagscloud)
    dolphin=$(installed tagscloud-dolphin)
    [ "$dolphin" = "$package_version-1.$release" ] || { echo "tagscloud-dolphin is $dolphin, expected $package_version-1.$release" >&2; exit 1; }
else
    if [[ " ${ID_LIKE:-} " == *" rhel "* ]]; then
        # The Dolphin integration needs Dolphin, which comes from EPEL, which in turn needs CRB.
        dnf install -y -q epel-release dnf-plugins-core
        dnf config-manager --set-enabled crb
    fi
    curl -fsSL -o /etc/yum.repos.d/tagscloud.repo "$base_url/rpm/$release/tagscloud.repo"
    dnf install -y -q --setopt=install_weak_deps=False tagscloud tagscloud-dolphin
    installed() { rpm --query --queryformat '%{VERSION}-%{RELEASE}' "$1"; }
    client=$(installed tagscloud)
    dolphin=$(installed tagscloud-dolphin)
    [ "$dolphin" = "$package_version-1.$release" ] || { echo "tagscloud-dolphin is $dolphin, expected $package_version-1.$release" >&2; exit 1; }
fi
case "$client" in
    "$package_version" | "$package_version-1") ;;
    *) echo "tagscloud is $client, expected $package_version" >&2; exit 1 ;;
esac
/usr/bin/tagscloudcmd --version
echo "Installed tagscloud $client and the Dolphin integration $dolphin from the repository"
