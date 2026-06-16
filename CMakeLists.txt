cmake_minimum_required(VERSION 3.20)
project(SessionMgr VERSION 1.0.1 LANGUAGES CXX OBJCXX)
set(CMAKE_CXX_STANDARD 17)
set(CMAKE_OBJCXX_STANDARD 17)
set(CMAKE_CXX_VISIBILITY_PRESET hidden)
set(CMAKE_OSX_DEPLOYMENT_TARGET "11.0")
set(CMAKE_OSX_ARCHITECTURES "arm64;x86_64")

# Include paths for NPP plugin interface and Scintilla constants.
set(NPP_MACOS_DIR      "${CMAKE_SOURCE_DIR}/../../notepad-plus-plus-macos")
set(NPP_WIN_DIR        "${CMAKE_SOURCE_DIR}/../../notepad-plus-plus")
set(SCINTILLA_INCLUDE  "${NPP_WIN_DIR}/scintilla/include")
set(NPP_PLUGIN_INCLUDE "${NPP_MACOS_DIR}/src")

if(NOT CMAKE_BUILD_TYPE)
    set(CMAKE_BUILD_TYPE Release CACHE STRING "" FORCE)
endif()

add_library(SessionMgr SHARED
    src/PluginEntry.mm
    src/SessionMgr.mm
    src/SessionStore.mm
    src/SettingsStore.mm
    src/SessionsWindow.mm
    src/SettingsWindow.mm
)

target_include_directories(SessionMgr PRIVATE
    ${NPP_PLUGIN_INCLUDE}
    ${SCINTILLA_INCLUDE}
    src
)

target_link_libraries(SessionMgr PRIVATE
    "-framework Cocoa"
    "-framework AppKit"
)

target_compile_options(SessionMgr PRIVATE
    -Wall -Wno-unused-parameter
    -fvisibility=hidden
    $<$<COMPILE_LANGUAGE:OBJCXX>:-fobjc-arc>
)

set_target_properties(SessionMgr PROPERTIES PREFIX "" SUFFIX ".dylib")

# Install into the user's plugin folder so iterating during development is just
# `make install && reopen Nextpad++`.
set(PLUGIN_INSTALL_DIR "$ENV{HOME}/Library/Application Support/Nextpad++/plugins/SessionMgr")
# Stamp version into the dylib Mach-O current_version (Plugins Admin reads it).
target_link_options(SessionMgr PRIVATE "-Wl,-current_version,${PROJECT_VERSION}")
install(TARGETS SessionMgr DESTINATION "${PLUGIN_INSTALL_DIR}")
