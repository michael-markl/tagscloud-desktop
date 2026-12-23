# SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
# SPDX-License-Identifier: GPL-2.0-or-later

find_package(KF${QT_MAJOR_VERSION}KIO REQUIRED)
find_package(KF${QT_MAJOR_VERSION}CoreAddons REQUIRED)

set(CMAKE_AUTOMOC ON)
add_executable(${APPLICATION_EXECUTABLE}-dolphin-plugin-test dolphinplugintest.cpp)
target_link_libraries(${APPLICATION_EXECUTABLE}-dolphin-plugin-test
    Qt${QT_MAJOR_VERSION}::Widgets Qt${QT_MAJOR_VERSION}::Network KF${QT_MAJOR_VERSION}::KIOWidgets KF${QT_MAJOR_VERSION}::CoreAddons)
