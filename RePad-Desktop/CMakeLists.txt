cmake_minimum_required(VERSION 3.21)
project(RePadDesktop VERSION 0.1.0 LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_AUTOMOC ON)

# Auto-detect MSYS2 static Qt6 prefix on Windows when available
set(_repad_using_static_qt FALSE)
if(WIN32 AND DEFINED ENV{MINGW_PREFIX})
    file(TO_CMAKE_PATH "$ENV{MINGW_PREFIX}/qt6-static" _repad_static_qt)
    if(EXISTS "${_repad_static_qt}/lib/cmake/Qt6/Qt6Config.cmake")
        list(PREPEND CMAKE_PREFIX_PATH "${_repad_static_qt}")
        set(_repad_using_static_qt TRUE)
        message(STATUS "RePadDesktop using static Qt6 prefix: ${_repad_static_qt}")
    endif()
endif()

if(WIN32 AND _repad_using_static_qt)
    # Match Sunshine's MSYS2 static Qt6 pkg-config shims (HarfBuzz + libtiff static deps)
    set(CMAKE_FIND_LIBRARY_SUFFIXES ".a")
    set(CMAKE_IMPORT_LIBRARY_SUFFIX ".a")
    set(PKG_CONFIG_ARGN --static)
    set(CMAKE_DISABLE_FIND_PACKAGE_harfbuzz TRUE)
    find_package(PkgConfig REQUIRED)
    pkg_check_modules(REPAD_STATIC_TIFF REQUIRED IMPORTED_TARGET libtiff-4)
    if(NOT TARGET TIFF::TIFF)
        add_library(TIFF::TIFF INTERFACE IMPORTED)
        target_link_libraries(TIFF::TIFF INTERFACE PkgConfig::REPAD_STATIC_TIFF)
    endif()
endif()

find_package(Qt6 REQUIRED COMPONENTS Widgets Network)

set(SOURCES
    src/main.cpp
    src/QrCode.h
    src/QrCode.cpp
    src/HostController.h
    src/HostController.cpp
    src/MainWindow.h
    src/MainWindow.cpp
)

if(APPLE)
    set(MACOS_ICON "${CMAKE_CURRENT_SOURCE_DIR}/resources/RePadDesktop.icns")
    set_source_files_properties("${MACOS_ICON}" PROPERTIES MACOSX_PACKAGE_LOCATION "Resources")
    add_executable(RePadDesktop MACOSX_BUNDLE ${SOURCES} "${MACOS_ICON}")
    set_target_properties(RePadDesktop PROPERTIES
        MACOSX_BUNDLE_GUI_IDENTIFIER "com.repad.desktop"
        MACOSX_BUNDLE_BUNDLE_NAME "RePad Desktop"
        MACOSX_BUNDLE_ICON_FILE "RePadDesktop.icns"
        MACOSX_BUNDLE_SHORT_VERSION_STRING "${PROJECT_VERSION}"
        MACOSX_BUNDLE_BUNDLE_VERSION "${PROJECT_VERSION}"
    )
elseif(WIN32)
    add_executable(RePadDesktop WIN32 ${SOURCES} resources/app_icon.rc)
else()
    add_executable(RePadDesktop ${SOURCES})
endif()

target_link_libraries(RePadDesktop PRIVATE Qt6::Widgets Qt6::Network)

if(WIN32)
    # Ensure Windows crypto/network system libraries always appear AFTER static libcrypto.a
    # pulled in by Qt6::Network's static TLS plugin (GNU ld resolves archives strictly left-to-right).
    if(TARGET OpenSSL::Crypto)
        target_link_libraries(OpenSSL::Crypto INTERFACE bcrypt crypt32 ws2_32)
    endif()
    if(TARGET WrapOpenSSL::WrapOpenSSL)
        target_link_libraries(WrapOpenSSL::WrapOpenSSL INTERFACE bcrypt crypt32 ws2_32)
    endif()
    set(CMAKE_CXX_STANDARD_LIBRARIES "${CMAKE_CXX_STANDARD_LIBRARIES} -lbcrypt -lcrypt32 -lws2_32")
endif()

if(WIN32 AND MINGW)
    target_link_options(RePadDesktop PRIVATE
        -static-libgcc
        -static-libstdc++
        -Wl,-Bstatic -lwinpthread -Wl,-Bdynamic
    )
endif()
