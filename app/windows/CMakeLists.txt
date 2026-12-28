# Project-level configuration.
cmake_minimum_required(VERSION 3.14)
project(dronelab LANGUAGES CXX)

# The name of the executable created for the application. Change this to change
# the on-disk name of your application.
set(BINARY_NAME "dronelab")

# Explicitly opt in to modern CMake behaviors to avoid warnings with recent
# versions of CMake.
cmake_policy(VERSION 3.14...3.25)

# Define build configuration option.
get_property(IS_MULTICONFIG GLOBAL PROPERTY GENERATOR_IS_MULTI_CONFIG)
if(IS_MULTICONFIG)
  set(CMAKE_CONFIGURATION_TYPES "Debug;Profile;Release"
    CACHE STRING "" FORCE)
else()
  if(NOT CMAKE_BUILD_TYPE AND NOT CMAKE_CONFIGURATION_TYPES)
    set(CMAKE_BUILD_TYPE "Debug" CACHE
      STRING "Flutter build mode" FORCE)
    set_property(CACHE CMAKE_BUILD_TYPE PROPERTY STRINGS
      "Debug" "Profile" "Release")
  endif()
endif()
# Define settings for the Profile build mode.
set(CMAKE_EXE_LINKER_FLAGS_PROFILE "${CMAKE_EXE_LINKER_FLAGS_RELEASE}")
set(CMAKE_SHARED_LINKER_FLAGS_PROFILE "${CMAKE_SHARED_LINKER_FLAGS_RELEASE}")
set(CMAKE_C_FLAGS_PROFILE "${CMAKE_C_FLAGS_RELEASE}")
set(CMAKE_CXX_FLAGS_PROFILE "${CMAKE_CXX_FLAGS_RELEASE}")

# Use Unicode for all projects.
add_definitions(-DUNICODE -D_UNICODE)

# Compilation settings that should be applied to most targets.
#
# Be cautious about adding new options here, as plugins use this function by
# default. In most cases, you should add new options to specific targets instead
# of modifying this function.
function(APPLY_STANDARD_SETTINGS TARGET)
  target_compile_features(${TARGET} PUBLIC cxx_std_17)
  target_compile_options(${TARGET} PRIVATE /W4 /WX /wd"4100")
  target_compile_options(${TARGET} PRIVATE /EHsc)
  target_compile_definitions(${TARGET} PRIVATE "_HAS_EXCEPTIONS=0")
  target_compile_definitions(${TARGET} PRIVATE "$<$<CONFIG:Debug>:_DEBUG>")
endfunction()

# Flutter library and tool build rules.
set(FLUTTER_MANAGED_DIR "${CMAKE_CURRENT_SOURCE_DIR}/flutter")
add_subdirectory(${FLUTTER_MANAGED_DIR})

# Application build; see runner/CMakeLists.txt.
add_subdirectory("runner")


# Generated plugin build rules, which manage building the plugins and adding
# them to the application.
include(flutter/generated_plugins.cmake)


# === Installation ===
# Support files are copied into place next to the executable, so that it can
# run in place. This is done instead of making a separate bundle (as on Linux)
# so that building and running from within Visual Studio will work.
set(BUILD_BUNDLE_DIR "$<TARGET_FILE_DIR:${BINARY_NAME}>")
# Make the "install" step default, as it's required to run.
set(CMAKE_VS_INCLUDE_INSTALL_TO_DEFAULT_BUILD 1)
if(CMAKE_INSTALL_PREFIX_INITIALIZED_TO_DEFAULT)
  set(CMAKE_INSTALL_PREFIX "${BUILD_BUNDLE_DIR}" CACHE PATH "..." FORCE)
endif()

set(INSTALL_BUNDLE_DATA_DIR "${CMAKE_INSTALL_PREFIX}/data")
set(INSTALL_BUNDLE_LIB_DIR "${CMAKE_INSTALL_PREFIX}")

install(TARGETS ${BINARY_NAME} RUNTIME DESTINATION "${CMAKE_INSTALL_PREFIX}"
  COMPONENT Runtime)

install(FILES "${FLUTTER_ICU_DATA_FILE}" DESTINATION "${INSTALL_BUNDLE_DATA_DIR}"
  COMPONENT Runtime)

install(FILES "${FLUTTER_LIBRARY}" DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
  COMPONENT Runtime)

if(PLUGIN_BUNDLED_LIBRARIES)
  install(FILES "${PLUGIN_BUNDLED_LIBRARIES}"
    DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
    COMPONENT Runtime)
endif()

# Sound out (native/audio_out.c, through miniaudio), for lib/comm/audio_out.dart
enable_language(C)
add_library(dronelab_audio SHARED "../native/audio_out.c")
target_include_directories(dronelab_audio PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}/../../third_party/miniaudio")
install(TARGETS dronelab_audio RUNTIME DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
  COMPONENT Runtime)

# The board's voice effects on the computer's microphone (native/voice_fx_app.c
# and core/audio/voice_fx_chain.c), for lib/comm/voice_fx.dart; and the studio
# chain, HiveSight's Guide voice effects (native/voice_studio_app.c and
# core/audio/studio/, with RNNoise), for lib/comm/sender/studio.dart: the same
# C as Linux's libdronelab_fx
set(STUDIO_DIR "${CMAKE_CURRENT_SOURCE_DIR}/../../core/audio/studio")
set(RNNOISE_DIR "${CMAKE_CURRENT_SOURCE_DIR}/../../third_party/rnnoise")
add_library(rnnoise_dl STATIC
  "${RNNOISE_DIR}/src/denoise.c" "${RNNOISE_DIR}/src/rnn.c" "${RNNOISE_DIR}/src/pitch.c"
  "${RNNOISE_DIR}/src/kiss_fft.c" "${RNNOISE_DIR}/src/celt_lpc.c" "${RNNOISE_DIR}/src/nnet.c"
  "${RNNOISE_DIR}/src/nnet_default.c" "${RNNOISE_DIR}/src/parse_lpcnet_weights.c"
  "${RNNOISE_DIR}/src/rnnoise_data.c" "${RNNOISE_DIR}/src/rnnoise_tables.c")
target_include_directories(rnnoise_dl PRIVATE "${RNNOISE_DIR}/include" "${RNNOISE_DIR}/src")
target_compile_definitions(rnnoise_dl PRIVATE _USE_MATH_DEFINES _CRT_SECURE_NO_WARNINGS)
add_library(dronelab_fx SHARED "../native/voice_fx_app.c" "../../core/audio/voice_fx_chain.c"
  "../../core/audio/fft.c" "../native/voice_studio_app.c" "../native/video_mix.c" "../native/dl_frames.c"
  "${STUDIO_DIR}/studio.c" "${STUDIO_DIR}/sfft.c" "${STUDIO_DIR}/dynamics.c" "${STUDIO_DIR}/filters.c"
  "${STUDIO_DIR}/spectral.c" "${STUDIO_DIR}/pitch.c" "${STUDIO_DIR}/echo.c" "${STUDIO_DIR}/reverb.c"
  "${STUDIO_DIR}/denoise.c" "${STUDIO_DIR}/character.c")
target_include_directories(dronelab_fx PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}/../../core"
  "${RNNOISE_DIR}/include")
target_compile_definitions(dronelab_fx PRIVATE _USE_MATH_DEFINES _CRT_SECURE_NO_WARNINGS)
target_link_libraries(dronelab_fx PRIVATE rnnoise_dl ws2_32)
install(TARGETS dronelab_fx RUNTIME DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
  COMPONENT Runtime)

# The virtual unit (platforms/host), beside the app, for it to start, once
# it has a Windows build: left out until it's been built into build-host at
# the top of the repository, and the app can't start one.
install(PROGRAMS "${CMAKE_CURRENT_SOURCE_DIR}/../../build-host/dronelab-unit.exe"
  DESTINATION "${CMAKE_INSTALL_PREFIX}" OPTIONAL COMPONENT Runtime)

# ffmpeg and ffprobe, in an `ffmpeg` folder beside the app, for HiveSight's videos
# (lib/comm/media_tools.dart finds them). A GPL build (it has libx264), run as separate programs:
# the app's own license is not affected, but the folder carries ffmpeg's license and a notice
# saying where its source is. Fetched once, checked against the hash, and kept in the build folder.
set(FFMPEG_NAME "ffmpeg-n8.1.4-43-gfc652537fd-win64-gpl-8.1")
set(FFMPEG_URL "https://github.com/BtbN/FFmpeg-Builds/releases/download/autobuild-2026-12-19-13-21/${FFMPEG_NAME}.zip")
set(FFMPEG_SHA256 "d0369dcb8b6aa43ca2cc98f3410a4c2d8c239931ebc34127e86d6370a0526838")
set(FFMPEG_DIR "${CMAKE_BINARY_DIR}/ffmpeg-download")
if(NOT EXISTS "${FFMPEG_DIR}/${FFMPEG_NAME}/bin/ffmpeg.exe")
  file(MAKE_DIRECTORY "${FFMPEG_DIR}")
  file(DOWNLOAD "${FFMPEG_URL}" "${FFMPEG_DIR}/ffmpeg.zip" EXPECTED_HASH SHA256=${FFMPEG_SHA256}
    SHOW_PROGRESS STATUS FFMPEG_STATUS)
  list(GET FFMPEG_STATUS 0 FFMPEG_CODE)
  if(FFMPEG_CODE EQUAL 0)
    file(ARCHIVE_EXTRACT INPUT "${FFMPEG_DIR}/ffmpeg.zip" DESTINATION "${FFMPEG_DIR}")
  else()
    message(WARNING "ffmpeg wasn't downloaded (${FFMPEG_STATUS}): the app will be built without it")
    file(REMOVE "${FFMPEG_DIR}/ffmpeg.zip")
  endif()
endif()
# The virtual unit (platforms/host), beside the app, for it to start: built
# first, with MinGW, into build-host-win at the top of the repository (see
# platforms/host/README.md). Left out when it hasn't been, and the app can't
# start one.
install(PROGRAMS "${CMAKE_CURRENT_SOURCE_DIR}/../../build-host-win/dronelab-unit.exe"
  DESTINATION "${CMAKE_INSTALL_PREFIX}" OPTIONAL COMPONENT Runtime)
# The editor's built-in videos (logos turning); on Linux they sit beside the Guide's sender
install(DIRECTORY "${CMAKE_CURRENT_SOURCE_DIR}/../../tools/hivesight-sender/builtin"
  DESTINATION "${CMAKE_INSTALL_PREFIX}" COMPONENT Runtime)
if(EXISTS "${FFMPEG_DIR}/${FFMPEG_NAME}/bin/ffmpeg.exe")
  install(FILES "${FFMPEG_DIR}/${FFMPEG_NAME}/bin/ffmpeg.exe" "${FFMPEG_DIR}/${FFMPEG_NAME}/bin/ffprobe.exe"
    "${FFMPEG_DIR}/${FFMPEG_NAME}/LICENSE.txt" "${CMAKE_CURRENT_SOURCE_DIR}/ffmpeg-notice.txt"
    DESTINATION "${CMAKE_INSTALL_PREFIX}/ffmpeg" COMPONENT Runtime)
endif()

# Copy the native assets provided by the build.dart from all packages.
set(NATIVE_ASSETS_DIR "${PROJECT_BUILD_DIR}native_assets/windows/")
install(DIRECTORY "${NATIVE_ASSETS_DIR}"
   DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
   COMPONENT Runtime)

# Fully re-copy the assets directory on each build to avoid having stale files
# from a previous install.
set(FLUTTER_ASSET_DIR_NAME "flutter_assets")
install(CODE "
  file(REMOVE_RECURSE \"${INSTALL_BUNDLE_DATA_DIR}/${FLUTTER_ASSET_DIR_NAME}\")
  " COMPONENT Runtime)
install(DIRECTORY "${PROJECT_BUILD_DIR}/${FLUTTER_ASSET_DIR_NAME}"
  DESTINATION "${INSTALL_BUNDLE_DATA_DIR}" COMPONENT Runtime)

# Install the AOT library on non-Debug builds only.
install(FILES "${AOT_LIBRARY}" DESTINATION "${INSTALL_BUNDLE_DATA_DIR}"
  CONFIGURATIONS Profile;Release
  COMPONENT Runtime)
