#!/bin/bash
# SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
# SPDX-License-Identifier: GPL-2.0-or-later
#
# Packages the client from its AppImage as a .deb for Debian and Ubuntu and an .rpm for Fedora,
# openSUSE and Enterprise Linux. The client needs a newer Qt than most distributions have, so the
# packages hold the AppImage's contents, with Qt and the other libraries it bundles, in
# /opt/tagscloud. They depend only on the system libraries the AppImage expects from the system.
#
# Usage: package-client.sh <AppImage> <version> <output directory>
# The version is the release version, for example 35.0.7-tagscloud.1. Needs dpkg-deb and rpmbuild.
set -euo pipefail

appimage=$(realpath "$1")
version=$2
output=$(realpath -m "$3")

executable=tagscloud
application_id=de.michael_markl.tagscloud
prefix=/opt/$executable
homepage=https://github.com/michael-markl/tagscloud-desktop
summary="Tagscloud desktop synchronization client"
description="Tagscloud is an unofficial fork of the Nextcloud desktop client that also
synchronizes local file tags with tags on the server. It is not provided or supported by
Nextcloud GmbH. The package also holds the command-line client tagscloudcmd."

# A hyphen separates the Debian revision, so the release version uses a plus sign instead.
package_version=${version//-/+}

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p "$output"

(cd "$work" && "$appimage" --appimage-extract > /dev/null)
appdir=$work/squashfs-root

# The system libraries the AppImage needs: everything its programs and libraries link that it
# does not bundle.
# readelf also gets scripts and data files, and fails on them.
find "$appdir" -type f \( -name '*.so*' -o -perm -u+x \) -exec sh -c 'readelf -d "$@" 2> /dev/null || true' _ {} + \
    | sed -n 's/.*(NEEDED).*\[\(.*\)\]/\1/p' | sort -u > "$work/needed"
find "$appdir" -name '*.so*' -printf '%f\n' | sort -u > "$work/bundled"
mapfile -t system_libraries < <(comm -23 "$work/needed" "$work/bundled")
echo "System libraries the client links: ${system_libraries[*]}"

# Debian package names of those libraries; a library missing here stops the build, so that a
# change in what the AppImage bundles cannot go unnoticed.
declare -A debian_packages=(
    [ld-linux-x86-64.so.2]="libc6 (>= 2.34)" [libc.so.6]="libc6 (>= 2.34)" [libm.so.6]="libc6 (>= 2.34)"
    [libresolv.so.2]="libc6 (>= 2.34)" [libstdc++.so.6]=libstdc++6 [libgcc_s.so.1]=libgcc-s1
    [libX11.so.6]=libx11-6 [libX11-xcb.so.1]=libx11-xcb1 [libxcb.so.1]=libxcb1 [libfontconfig.so.1]=libfontconfig1
)
# Qt also loads these at run time: libdbus for D-Bus, and Mesa's EGL and GLX drivers behind the
# bundled GL dispatch libraries.
debian_depends=(libdbus-1-3 libegl-mesa0 libglx-mesa0)
rpm_requires=("libdbus-1.so.3()(64bit)" "libEGL_mesa.so.0()(64bit)" "libGLX_mesa.so.0()(64bit)")
for library in "${system_libraries[@]}"; do
    [ -n "${debian_packages[$library]:-}" ] || { echo "No Debian package known for $library" >&2; exit 1; }
    debian_depends+=("${debian_packages[$library]}")
    if [ "$library" = libc.so.6 ]; then
        rpm_requires+=("libc.so.6(GLIBC_2.34)(64bit)")
    elif [ "$library" != ld-linux-x86-64.so.2 ]; then
        rpm_requires+=("$library()(64bit)")
    fi
done
debian_depends=$(printf '%s\n' "${debian_depends[@]}" | sort -u | paste -sd, | sed 's/,/, /g')

# Stages the files both packages hold.
stage() {
    local root=$1
    mkdir -p "$root$prefix" "$root/usr/bin" "$root/usr/share/applications"
    cp -a "$appdir/usr" "$root$prefix/"
    chmod -R u+rwX,go+rX,go-w "$root$prefix"

    # APPIMAGE makes the client behave as in the AppImage: it looks for its data, such as the
    # OpenVFS configuration, next to its program rather than in /usr and /etc, and its autostart
    # entry and URL handler start it through this script.
    cat > "$root/usr/bin/$executable" << EOF
#!/bin/sh
APPIMAGE=/usr/bin/$executable exec $prefix/usr/bin/$executable "\$@"
EOF
    cat > "$root/usr/bin/${executable}cmd" << EOF
#!/bin/sh
exec $prefix/usr/bin/${executable}cmd "\$@"
EOF
    chmod 0755 "$root/usr/bin/$executable" "$root/usr/bin/${executable}cmd"

    grep -v '^X-AppImage-' "$appdir/$application_id.desktop" > "$root/usr/share/applications/$application_id.desktop"
    cp -a "$appdir/usr/share/icons" "$root/usr/share/"
}

# Debian and Ubuntu
deb_root=$work/deb
stage "$deb_root"
install -D -m 0644 "$(dirname "$0")/../../../COPYING" "$deb_root/usr/share/doc/$executable/copyright"
mkdir -p "$deb_root/DEBIAN"
{
    echo "Package: $executable"
    echo "Version: $package_version"
    echo "Architecture: amd64"
    echo "Maintainer: Tagscloud <$homepage>"
    echo "Section: net"
    echo "Priority: optional"
    echo "Depends: $debian_depends"
    echo "Suggests: dolphin-$executable"
    echo "Homepage: $homepage"
    echo "Installed-Size: $(du -sk --exclude=DEBIAN "$deb_root" | cut -f1)"
    echo "Description: $summary"
    sed 's/^/ /' <<< "$description"
} > "$deb_root/DEBIAN/control"
dpkg-deb -Zxz --root-owner-group --build "$deb_root" "$output/${executable}_${package_version}_amd64.deb"

# Fedora, openSUSE and Enterprise Linux
rpm_root=$work/rpm-root
stage "$rpm_root"
install -D -m 0644 "$(dirname "$0")/../../../COPYING" "$rpm_root/usr/share/licenses/$executable/COPYING"
{
    echo "Name: $executable"
    echo "Version: $package_version"
    echo "Release: 1"
    echo "Summary: $summary"
    echo "License: GPL-2.0-or-later"
    echo "URL: $homepage"
    echo "BuildArch: x86_64"
    echo "Suggests: $executable-dolphin"
    for requirement in "${rpm_requires[@]}"; do
        echo "Requires: $requirement"
    done
    # The bundled libraries are the client's own: rpm must neither offer them to other packages
    # nor require them from the system.
    echo "AutoReqProv: no"
    echo "%global debug_package %{nil}"
    echo "%global __os_install_post %{nil}"
    echo
    echo "%description"
    echo "$description"
    echo
    echo "%install"
    echo "cp -a \"$rpm_root/.\" \"%{buildroot}/\""
    echo
    echo "%files"
    echo "%license /usr/share/licenses/$executable/COPYING"
    echo "$prefix"
    echo "/usr/bin/$executable"
    echo "/usr/bin/${executable}cmd"
    echo "/usr/share/applications/$application_id.desktop"
    (cd "$rpm_root" && find usr/share/icons -type f -printf '/%p\n')
} > "$work/$executable.spec"
# xz rather than zstd, so the older rpm of openSUSE Leap and Enterprise Linux can read it.
rpmbuild --quiet -bb --target x86_64 \
    --define "_topdir $work/rpmbuild" \
    --define "_rpmdir $output" \
    --define "_binary_payload w6.xzdio" \
    --define "_build_id_links none" \
    --define "_build_name_fmt %%{NAME}-%%{VERSION}-%%{RELEASE}.%%{ARCH}.rpm" \
    "$work/$executable.spec"

ls -l "$output"
