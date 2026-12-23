# SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
# SPDX-License-Identifier: GPL-2.0-or-later

# Builds only the Dolphin plugin in shell_integration/dolphin, with the client's branding, for the
# dolphin-tagscloud packages. It builds for KDE Frameworks 6 when they are installed, else for KDE
# Frameworks 5.
cmake_minimum_required(VERSION 3.16)
project(tagscloud-dolphin C CXX)

set(LINUX ON)
include(${CMAKE_CURRENT_SOURCE_DIR}/../../../NEXTCLOUD.cmake)

find_package(KF6KIO QUIET)
if(KF6KIO_FOUND)
    set(QT_MAJOR_VERSION 6)
    # KDE Frameworks look for Qt's Gui and Widgets modules, which in turn need the C compiler to
    # find OpenGL; finding them here first keeps the plugin's own CMake file unchanged.
    find_package(Qt6 6.6 REQUIRED COMPONENTS Core Gui Widgets Network)
else()
    set(QT_MAJOR_VERSION 5)
    find_package(Qt5 5.15 REQUIRED COMPONENTS Core Gui Widgets Network)
endif()

include(GenerateExportHeader)

# The plugin includes the client's config.h for its names; it only needs these.
file(WRITE ${CMAKE_CURRENT_BINARY_DIR}/config.h
    "#pragma once\n"
    "#define APPLICATION_NAME \"${APPLICATION_NAME}\"\n"
    "#define APPLICATION_SHORTNAME \"${APPLICATION_SHORTNAME}\"\n"
    "#define APPLICATION_EXECUTABLE \"${APPLICATION_EXECUTABLE}\"\n"
    "#define APPLICATION_ICON_NAME \"${APPLICATION_ICON_NAME}\"\n")
include_directories(${CMAKE_CURRENT_BINARY_DIR})

add_subdirectory(${CMAKE_CURRENT_SOURCE_DIR}/../../../shell_integration/dolphin ${CMAKE_CURRENT_BINARY_DIR}/dolphin)

option(BUILD_TESTING "Build the test that loads the installed plugins" OFF)
if(BUILD_TESTING)
    add_subdirectory(test)
endif()
