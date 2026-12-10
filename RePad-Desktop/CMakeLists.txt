cmake_minimum_required(VERSION 3.21)
project(RePadDesktop VERSION 0.1.0 LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_AUTOMOC ON)

# Auto-detect MSYS2 static Qt6 prefix on Windows when available
if(WIN32 AND NOT Qt6_DIR AND DEFINED ENV{MINGW_PREFIX})
    file(TO_CMAKE_PATH "$ENV{MINGW_PREFIX}/qt6-static" _repad_static_qt)
    if(EXISTS "${_repad_static_qt}/lib/cmake/Qt6/Qt6Config.cmake")
        list(PREPEND CMAKE_PREFIX_PATH "${_repad_static_qt}")
        message(STATUS "RePadDesktop using static Qt6 prefix: ${_repad_static_qt}")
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
    add_executable(RePadDesktop MACOSX_BUNDLE ${SOURCES})
    set_target_properties(RePadDesktop PROPERTIES
        MACOSX_BUNDLE_GUI_IDENTIFIER "com.repad.desktop"
        MACOSX_BUNDLE_BUNDLE_NAME "RePad Desktop"
        MACOSX_BUNDLE_SHORT_VERSION_STRING "${PROJECT_VERSION}"
        MACOSX_BUNDLE_BUNDLE_VERSION "${PROJECT_VERSION}"
    )
elseif(WIN32)
    add_executable(RePadDesktop WIN32 ${SOURCES})
else()
    add_executable(RePadDesktop ${SOURCES})
endif()

target_link_libraries(RePadDesktop PRIVATE Qt6::Widgets Qt6::Network)

if(WIN32 AND MINGW)
    target_link_options(RePadDesktop PRIVATE
        -static-libgcc
        -static-libstdc++
        -Wl,-Bstatic -lwinpthread -Wl,-Bdynamic
    )
endif()
