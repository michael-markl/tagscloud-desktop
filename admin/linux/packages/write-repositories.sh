#!/bin/bash
# SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
# SPDX-License-Identifier: GPL-2.0-or-later
#
# Writes an apt and an rpm package repository with the packages of one release, to be served as
# static files from GitHub Pages next to the update feeds.
#
# Every distribution release gets its own repository, because each needs its own build of the
# Dolphin integration. The client package is the same everywhere and stored only once.
#
#   tagscloud.asc                      the public key that signs the repositories
#   apt/pool/main/                     the client package
#   apt/pool/<suite>/                  the Dolphin integration for one suite, e.g. ubuntu26.04
#   apt/dists/<suite>/                 the signed package index of that suite
#   apt/<suite>.sources                the apt source for that suite
#   rpm/packages/                      the client package and the Dolphin integrations
#   rpm/<release>/repodata/            the signed metadata for one release, e.g. fc45 or el10
#   rpm/<release>/tagscloud.repo       the repository file for dnf or zypper
#
# Signing the index (InRelease, repomd.xml.asc) covers the packages through their checksums, so the
# packages themselves stay unsigned and identical to the release assets.
#
# Usage: write-repositories.sh <packages directory> <output directory> <base URL>
# The packages directory holds the .deb and .rpm files of the release. GnuPG must hold the secret
# key of the public key in tagscloud-packages.asc next to this script.
set -euo pipefail

packages=$(realpath "$1")
output=$(realpath -m "$2")
base_url=${3%/}
public_key=$(dirname "$(realpath "$0")")/tagscloud-packages.asc

fail() { echo "$1" >&2; exit 1; }

[ -s "$public_key" ] || fail "$public_key is missing, so the repositories cannot be signed."
fingerprint=$(gpg --show-keys --with-colons "$public_key" | awk -F: '$1 == "fpr" { print $10; exit }')
gpg --batch --list-secret-keys "$fingerprint" > /dev/null 2>&1 \
    || fail "GnuPG holds no secret key for $fingerprint, the key in $public_key."
sign() { gpg --batch --yes --local-user "$fingerprint" "$@"; }

mkdir -p "$output"
cp "$public_key" "$output/tagscloud.asc"

shopt -s nullglob
client_debs=("$packages"/tagscloud_*_amd64.deb)
client_rpms=("$packages"/tagscloud-[0-9]*.x86_64.rpm)
[ ${#client_debs[@]} = 1 ] || fail "Expected one client .deb in $packages, found ${#client_debs[@]}."
[ ${#client_rpms[@]} = 1 ] || fail "Expected one client .rpm in $packages, found ${#client_rpms[@]}."

# apt: one suite for each Dolphin package, named after the release in its version.
apt=$output/apt
install -D -m 0644 "${client_debs[0]}" "$apt/pool/main/$(basename "${client_debs[0]}")"
suites=()
for deb in "$packages"/dolphin-tagscloud_*_amd64.deb; do
    version=$(dpkg-deb --field "$deb" Version)
    suite=${version##*~}
    [ "$suite" != "$version" ] || fail "$deb has no release in its version $version."
    suites+=("$suite")
    install -D -m 0644 "$deb" "$apt/pool/$suite/$(basename "$deb")"
done
[ ${#suites[@]} -gt 0 ] || fail "No Dolphin .deb in $packages."

for suite in "${suites[@]}"; do
    index=$apt/dists/$suite/main/binary-amd64
    mkdir -p "$index"
    # Run from the repository's root, so the packages' file names are relative to it.
    (cd "$apt" && apt-ftparchive packages pool/main && apt-ftparchive packages "pool/$suite") > "$index/Packages"
    gzip -9 --keep --no-name "$index/Packages"
    xz --keep "$index/Packages"
    apt-ftparchive \
        -o APT::FTPArchive::Release::Origin=Tagscloud \
        -o APT::FTPArchive::Release::Label=Tagscloud \
        -o APT::FTPArchive::Release::Suite="$suite" \
        -o APT::FTPArchive::Release::Codename="$suite" \
        -o APT::FTPArchive::Release::Architectures=amd64 \
        -o APT::FTPArchive::Release::Components=main \
        release "$apt/dists/$suite" > "$apt/dists/$suite/Release.tmp"
    mv "$apt/dists/$suite/Release.tmp" "$apt/dists/$suite/Release"
    sign --clearsign --output "$apt/dists/$suite/InRelease" "$apt/dists/$suite/Release"
    sign --armor --detach-sign --output "$apt/dists/$suite/Release.gpg" "$apt/dists/$suite/Release"
    cat > "$apt/$suite.sources" << EOF
Types: deb
URIs: $base_url/apt
Suites: $suite
Components: main
Architectures: amd64
Signed-By: /etc/apt/keyrings/tagscloud.asc
EOF
done

# rpm: one repository for each Dolphin package, named after the release in its release field.
rpm_root=$output/rpm
install -D -m 0644 "${client_rpms[0]}" "$rpm_root/packages/$(basename "${client_rpms[0]}")"
releases=0
for package in "$packages"/tagscloud-dolphin-*.x86_64.rpm; do
    release=$(rpm --query --package --queryformat '%{RELEASE}' "$package" 2> /dev/null)
    release=${release#*.}
    # The client needs glibc 2.34, which Enterprise Linux 8 does not have.
    [ "$release" != el8 ] || continue
    install -m 0644 "$package" "$rpm_root/packages/"
    # createrepo_c reads the packages from a directory of its own; the metadata points one level
    # up to the shared packages directory.
    staging=$(mktemp -d)
    ln "${client_rpms[0]}" "$package" "$staging/" 2> /dev/null || cp "${client_rpms[0]}" "$package" "$staging/"
    mkdir -p "$rpm_root/$release"
    createrepo_c --quiet --location-prefix ../packages/ --outputdir "$rpm_root/$release" "$staging"
    rm -r "$staging"
    sign --armor --detach-sign --output "$rpm_root/$release/repodata/repomd.xml.asc" "$rpm_root/$release/repodata/repomd.xml"
    {
        echo "[tagscloud]"
        echo "name=Tagscloud"
        echo "baseurl=$base_url/rpm/$release/"
        echo "enabled=1"
        echo "gpgkey=$base_url/tagscloud.asc"
        # The packages are unsigned; the signed metadata covers them through their checksums.
        case "$release" in
            lp* | tw) echo "type=rpm-md"; echo "autorefresh=1"; echo "repo_gpgcheck=1"; echo "pkg_gpgcheck=0" ;;
            *) echo "gpgcheck=0"; echo "repo_gpgcheck=1" ;;
        esac
    } > "$rpm_root/$release/tagscloud.repo"
    releases=$((releases + 1))
done
[ $releases -gt 0 ] || fail "No Dolphin .rpm in $packages."

echo "Wrote apt suites ${suites[*]} and $releases rpm repositories to $output"
