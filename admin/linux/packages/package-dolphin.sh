#!/bin/bash
# SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
# SPDX-License-Identifier: GPL-2.0-or-later
#
# Builds the Dolphin plugin for the distribution this runs on, packages it as a .deb or an .rpm,
# installs that package and checks that Dolphin's plugin loading finds both plugins and that
# they talk to a stand-in for the client's socket.
#
# A plugin has to be built against the Qt and the KDE Frameworks of the release it runs on: Qt
# refuses plugins built against a newer Qt, and even the same Qt version from another
# distribution can be incompatible. So each distribution release gets its own package, named
# after it, for example dolphin-tagscloud_35.0.7+tagscloud.1~ubuntu26.04_amd64.deb.
#
# Usage: package-dolphin.sh <KDE Frameworks version: 5 or 6> <version> <output directory>
# The version is the release version, for example 35.0.7-tagscloud.1. Runs as root in a container.
set -euo pipefail

frameworks=$1
version=$2
output=$(realpath -m "$3")
repository=$(realpath "$(dirname "$0")/../../..")

executable=tagscloud
homepage=https://github.com/michael-markl/tagscloud-desktop
summary="Tagscloud integration for Dolphin"
description="Shows the sync state of files in Tagscloud folders as overlay icons in Dolphin and adds
Tagscloud's actions, such as sharing, to Dolphin's context menu, while the Tagscloud client is
running."
# A hyphen separates the Debian revision, so the release version uses a plus sign instead.
package_version=${version//-/+}

. /etc/os-release
case "$ID" in
    fedora) release=fc$VERSION_ID ;;
    almalinux | rhel | rocky | centos) release=el${VERSION_ID%%.*} ;;
    opensuse-leap) release=lp${VERSION_ID//./} ;;
    opensuse-tumbleweed) release=tw ;;
    *) release=$ID$VERSION_ID ;;
esac
echo "Building for $PRETTY_NAME with KDE Frameworks $frameworks"

if command -v apt-get > /dev/null; then
    export DEBIAN_FRONTEND=noninteractive
    if [ "$frameworks" = 6 ]; then
        build_dependencies=(libkf6kio-dev qt6-base-dev libgl-dev)
    else
        build_dependencies=(libkf5kio-dev qtbase5-dev)
    fi
    apt-get update -qq
    apt-get install -y -qq --no-install-recommends cmake make g++ extra-cmake-modules "${build_dependencies[@]}" dolphin > /dev/null
elif command -v zypper > /dev/null; then
    zypper --non-interactive --quiet install --no-recommends cmake make gcc-c++ extra-cmake-modules rpm-build \
        kf$frameworks-kio-devel "$([ "$frameworks" = 6 ] && echo qt6-base-devel || echo libqt5-qtbase-devel)" dolphin
else
    if [[ " ${ID_LIKE:-} " == *" rhel "* ]]; then
        dnf install -y -q epel-release dnf-plugins-core
        dnf config-manager --set-enabled powertools 2> /dev/null || dnf config-manager --set-enabled crb
    fi
    dnf install -y -q --setopt=install_weak_deps=False cmake make gcc-c++ extra-cmake-modules rpm-build \
        kf$frameworks-kio-devel qt$frameworks-qtbase-devel dolphin
fi

build=$(mktemp -d)
tree=$(mktemp -d)
cmake -S "$repository/admin/linux/dolphin" -B "$build" -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX=/usr -DBUILD_TESTING=ON
cmake --build "$build" --parallel
DESTDIR=$tree cmake --install "$build"
[ -n "$(find "$tree" -path "*/kf$frameworks/overlayicon/${executable}dolphinoverlayplugin.so")" ] \
    || { echo "The build is not for KDE Frameworks $frameworks" >&2; exit 1; }
license=$repository/COPYING
mkdir -p "$output"

if command -v dpkg-deb > /dev/null; then
    deb_name=dolphin-$executable
    install -D -m 0644 "$license" "$tree/usr/share/doc/$deb_name/copyright"
    mkdir -p "$tree/DEBIAN"
    {
        echo "Package: $deb_name"
        echo "Version: $package_version~$release"
        echo "Architecture: amd64"
        echo "Maintainer: Tagscloud <$homepage>"
        echo "Section: kde"
        echo "Priority: optional"
        echo "Depends: dolphin"
        echo "Homepage: $homepage"
        echo "Installed-Size: $(du -sk --exclude=DEBIAN "$tree" | cut -f1)"
        echo "Description: $summary"
        sed 's/^/ /' <<< "$description"
    } > "$tree/DEBIAN/control"
    package=$output/${deb_name}_${package_version}~${release}_amd64.deb
    dpkg-deb --root-owner-group --build "$tree" "$package"
    apt-get install -y -qq "$package"
else
    rpm_name=$executable-dolphin
    install -D -m 0644 "$license" "$tree/usr/share/licenses/$rpm_name/COPYING"
    work=$(mktemp -d)
    {
        echo "Name: $rpm_name"
        echo "Version: $package_version"
        echo "Release: 1.$release"
        echo "Summary: $summary"
        echo "License: GPL-2.0-or-later"
        echo "URL: $homepage"
        echo "Requires: dolphin"
        # The plugin's helper library is its own: rpm must neither offer it to other packages nor
        # look for it in other packages.
        echo "%global __provides_exclude ^lib${executable}dolphinpluginhelper"
        echo "%global __requires_exclude ^lib${executable}dolphinpluginhelper"
        echo "%global debug_package %{nil}"
        echo
        echo "%description"
        echo "$description"
        echo
        echo "%install"
        echo "cp -a \"$tree/.\" \"%{buildroot}/\""
        echo
        echo "%files"
        echo "%license /usr/share/licenses/$rpm_name/COPYING"
        (cd "$tree" && find . -type f ! -path ./usr/share/licenses/\* -printf '/%P\n')
    } > "$work/$rpm_name.spec"
    rpmbuild --quiet -bb \
        --define "_topdir $work" \
        --define "_rpmdir $output" \
        --define "_build_id_links none" \
        --define "_build_name_fmt %%{NAME}-%%{VERSION}-%%{RELEASE}.%%{ARCH}.rpm" \
        "$work/$rpm_name.spec"
    package=$(ls "$output/$rpm_name-$package_version-1.$release".*.rpm)
    rpm -qp --requires "$package"
    # Fedora 45 and newer refuse unsigned packages unless told otherwise.
    rpm -i --nosignature "$package"
fi
echo "Built $package"

export QT_QPA_PLATFORM=offscreen
export XDG_RUNTIME_DIR=$(mktemp -d)
chmod 700 "$XDG_RUNTIME_DIR"
"$build/test/$executable-dolphin-plugin-test"
