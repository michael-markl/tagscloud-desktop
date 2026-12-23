# shellcheck shell=bash
# SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
# SPDX-License-Identifier: GPL-2.0-or-later
#
# Sets release to the short name of the distribution release this runs on, for example
# ubuntu26.04, debian13, fc45, el10, lp160 or tw. The Dolphin packages and the package
# repositories are named after it. Sourced by the package scripts.

. /etc/os-release
# shellcheck disable=SC2034 # read by the scripts that source this file
case "$ID" in
    fedora) release=fc$VERSION_ID ;;
    almalinux | rhel | rocky | centos) release=el${VERSION_ID%%.*} ;;
    opensuse-leap) release=lp${VERSION_ID//./} ;;
    opensuse-tumbleweed) release=tw ;;
    *) release=$ID$VERSION_ID ;;
esac
