# The virtual unit: the firmware's core/, built to run on a computer, with its
# screen in a window, its sound through the computer's, and its Bluetooth
# link to the app over a local socket. For Linux, and for Windows with MinGW
# (toolchain-mingw.cmake).
#
#   cmake -S platforms/host -B build-host && cmake --build build-host -j
#   build-host/dronelab-unit
#
# See README.md.

cmake_minimum_required(VERSION 3.16)
project(dronelab_unit C CXX)

set(REPO_ROOT ${CMAKE_CURRENT_LIST_DIR}/../..)
set(THIRD_PARTY ${REPO_ROOT}/third_party)

if(NOT CMAKE_BUILD_TYPE)
    set(CMAKE_BUILD_TYPE RelWithDebInfo)
endif()

# Like the 1.75" board: a 466x466 round screen
set(RCAT_IMAGE_SIZE 466)
set(RCAT_LARGE_IMAGES ON)       # a computer has room for the big GIFs
# Voice effects, which the comm channel's voice goes through. One played out
# loud feeds back from the computer's speakers without headphones, as the
# board has echo cancelling and this hasn't; they're off on a new unit.
set(RCAT_VOICE_FX ON)

# The comm channel on from the start: it's what a virtual unit is for
set(RCAT_DEFAULT_COMM_ON ON)

option(RCAT_SERIAL_CONSOLE "The development console (core/app/console.h), read from the terminal" OFF)

# LVGL, with platforms/host/config/lv_conf.h
set(LV_BUILD_CONF_PATH ${CMAKE_CURRENT_LIST_DIR}/config/lv_conf.h CACHE PATH "" FORCE)
set(CONFIG_LV_BUILD_DEMOS OFF CACHE BOOL "" FORCE)
set(CONFIG_LV_BUILD_EXAMPLES OFF CACHE BOOL "" FORCE)
set(CONFIG_LV_USE_THORVG OFF CACHE BOOL "" FORCE)
set(CONFIG_LV_USE_THORVG_INTERNAL OFF CACHE BOOL "" FORCE)
set(LV_BUILD_INSTALL OFF CACHE BOOL "" FORCE)
add_subdirectory(${THIRD_PARTY}/lvgl lvgl EXCLUDE_FROM_ALL)
# LV_USE_LIBJPEG_TURBO
if(WIN32)
    # There's no libjpeg to find for MinGW: build a pinned one
    include(ExternalProject)
    set(JPEG_PREFIX ${CMAKE_BINARY_DIR}/libjpeg-turbo)
    set(JPEG_STATIC ${JPEG_PREFIX}/lib/libjpeg.a)
    set(JPEG_ARGS -DCMAKE_INSTALL_PREFIX=${JPEG_PREFIX} -DCMAKE_INSTALL_LIBDIR=lib -DCMAKE_BUILD_TYPE=Release
        -DENABLE_SHARED=OFF -DWITH_TURBOJPEG=OFF -DWITH_SIMD=OFF)
    if(CMAKE_TOOLCHAIN_FILE)
        get_filename_component(toolchain ${CMAKE_TOOLCHAIN_FILE} ABSOLUTE BASE_DIR ${CMAKE_BINARY_DIR})
        list(APPEND JPEG_ARGS -DCMAKE_TOOLCHAIN_FILE=${toolchain})
    else()
        list(APPEND JPEG_ARGS -DCMAKE_C_COMPILER=${CMAKE_C_COMPILER})
    endif()
    ExternalProject_Add(libjpeg_turbo
        URL https://github.com/libjpeg-turbo/libjpeg-turbo/releases/download/3.1.0/libjpeg-turbo-3.1.0.tar.gz
        URL_HASH SHA256=9564c72b1dfd1d6fe6274c5f95a8d989b59854575d4bbee44ade7bc17aa9bc93
        CMAKE_ARGS ${JPEG_ARGS}
        BUILD_BYPRODUCTS ${JPEG_STATIC})
    file(MAKE_DIRECTORY ${JPEG_PREFIX}/include)
    add_dependencies(lvgl libjpeg_turbo)
    target_include_directories(lvgl PUBLIC ${JPEG_PREFIX}/include)
    target_link_libraries(lvgl PUBLIC ${JPEG_STATIC})
else()
    # Linked in where it can be, as distributions differ in which one they have
    # (libjpeg.so.8 on Ubuntu, .so.62 on Debian and Raspberry Pi OS), so the
    # app's tarball carries a unit that runs on either.
    find_library(RCAT_JPEG_STATIC libjpeg.a)
    if(RCAT_JPEG_STATIC)
        set(JPEG_LIBRARY_RELEASE ${RCAT_JPEG_STATIC} CACHE FILEPATH "" FORCE)
    endif()
    find_package(JPEG REQUIRED)
    target_link_libraries(lvgl PUBLIC JPEG::JPEG m)
endif()

# Mbed TLS, as ESP-IDF has it, for direct comms' encryption: its crypto
# library, built here, as its own CMake wants its test framework too
file(GLOB MBEDTLS_SOURCES ${THIRD_PARTY}/mbedtls/library/*.c)
list(FILTER MBEDTLS_SOURCES EXCLUDE REGEX "/(ssl|x509|pkcs7|net_sockets|debug|mps)[^/]*\\.c$")
add_library(mbedcrypto STATIC ${MBEDTLS_SOURCES})
target_include_directories(mbedcrypto PUBLIC ${THIRD_PARTY}/mbedtls/include PRIVATE ${THIRD_PARTY}/mbedtls/library)

# Opus, for the voice over the comm channel
set(OPUS_BUILD_TESTING OFF CACHE BOOL "" FORCE)
set(OPUS_BUILD_PROGRAMS OFF CACHE BOOL "" FORCE)
set(OPUS_INSTALL_PKG_CONFIG_MODULE OFF CACHE BOOL "" FORCE)
set(OPUS_INSTALL_CMAKE_CONFIG_MODULE OFF CACHE BOOL "" FORCE)
add_subdirectory(${THIRD_PARTY}/opus opus EXCLUDE_FROM_ALL)

# The portable core, with the features chosen in features.cmake
include(${CMAKE_CURRENT_LIST_DIR}/features.cmake)
add_subdirectory(${REPO_ROOT}/core core)
target_include_directories(rcat_core PRIVATE ${THIRD_PARTY}/dr_libs)
target_link_libraries(rcat_core PRIVATE mbedcrypto opus)
target_compile_definitions(rcat_core PRIVATE
    RCAT_HAVE_COMM=1            # the app connects over the socket
    RCAT_HAVE_DIRECT=1          # direct comms, between virtual units over the network
    RCAT_HAVE_FILESYSTEM=1      # images and sounds from a folder, as from the SD card
    RCAT_HAVE_NETWORK=1         # the computer's own
    RCAT_BOARD_NAME="virtual_unit")
if(RCAT_SERIAL_CONSOLE)
    target_compile_definitions(rcat_core PRIVATE RCAT_SERIAL_CONSOLE=1)
endif()

# The firmware's version, as on the boards
execute_process(COMMAND git describe --tags --always --dirty
                WORKING_DIRECTORY ${REPO_ROOT}
                OUTPUT_VARIABLE RCAT_GIT_VERSION OUTPUT_STRIP_TRAILING_WHITESPACE ERROR_QUIET)
if(NOT RCAT_GIT_VERSION)
    set(RCAT_GIT_VERSION unknown)
endif()

if(WIN32)
    enable_language(RC)
    set(HOST_WINDOW window_win.c os_win.c win32/unit.rc)
    set(HOST_COMPAT ${CMAKE_CURRENT_LIST_DIR}/win32/compat)
    target_include_directories(rcat_core PRIVATE ${HOST_COMPAT})
    target_compile_options(rcat_core PRIVATE -include ${CMAKE_CURRENT_LIST_DIR}/win32/compat.h)
    # Everything linked in: one .exe to put beside the app's
    set(HOST_LIBS -static ws2_32 iphlpapi bcrypt gdi32 user32 winmm)
else()
    set(HOST_WINDOW window_x11.c)
    find_package(X11 REQUIRED)
    set(HOST_LIBS X11::X11)
endif()
find_package(Threads REQUIRED)

add_executable(dronelab-unit
    main.c
    hal_audio.c
    hal_ble.c
    hal_direct.c
    hal_display.c
    hal_peer.c
    hal_storage.c
    hal_system.c
    toys_panel.c
    ${HOST_WINDOW})
target_include_directories(dronelab-unit PRIVATE ${THIRD_PARTY}/miniaudio)
target_compile_definitions(dronelab-unit PRIVATE RCAT_GIT_VERSION="${RCAT_GIT_VERSION}")
target_compile_options(dronelab-unit PRIVATE -Wall)
# core/ calls the HAL in here, which calls back into LVGL, so link the core
# as a group with it
target_link_libraries(dronelab-unit PRIVATE
    -Wl,--start-group rcat_core lvgl -Wl,--end-group
    ${HOST_LIBS} Threads::Threads ${CMAKE_DL_LIBS} m)
if(WIN32)
    target_include_directories(dronelab-unit PRIVATE ${HOST_COMPAT})
    target_link_options(dronelab-unit PRIVATE -s)      # 20 MB with its symbols
endif()
