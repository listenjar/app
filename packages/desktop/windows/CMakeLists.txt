# Project-level configuration.
cmake_minimum_required(VERSION 3.14)
project(desktop LANGUAGES CXX)

# The name of the executable created for the application. Change this to change
# the on-disk name of your application.
set(BINARY_NAME "listenjar")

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
  target_compile_options(${TARGET} PRIVATE /W4 /WX /wd4100)
  target_compile_options(${TARGET} PRIVATE /EHsc)
  target_compile_definitions(${TARGET} PRIVATE "_HAS_EXCEPTIONS=0")
  target_compile_definitions(${TARGET} PRIVATE "$<$<CONFIG:Debug>:_DEBUG>")
endfunction()

# Flutter library and tool build rules.
set(FLUTTER_MANAGED_DIR "${CMAKE_CURRENT_SOURCE_DIR}/flutter")
add_subdirectory(${FLUTTER_MANAGED_DIR})

# WinSparkle, for in-app updates (runner/updates.h): pinned, and checked
# against its SHA-256 before it is unpacked. Its licence ships beside it.
set(WINSPARKLE_VERSION "0.9.4")
set(WINSPARKLE_ARCHIVE "${CMAKE_BINARY_DIR}/WinSparkle-${WINSPARKLE_VERSION}.zip")
file(DOWNLOAD
  "https://github.com/vslavik/winsparkle/releases/download/v${WINSPARKLE_VERSION}/WinSparkle-${WINSPARKLE_VERSION}.zip"
  "${WINSPARKLE_ARCHIVE}"
  EXPECTED_HASH SHA256=6037df37fc263bd1650a1c4949681a9d40ffe991d01f35892a406cb5d103c976
  TLS_VERIFY ON)
set(WINSPARKLE_DIR "${CMAKE_BINARY_DIR}/WinSparkle-${WINSPARKLE_VERSION}")
if(NOT EXISTS "${WINSPARKLE_DIR}/include/winsparkle.h")
  file(ARCHIVE_EXTRACT INPUT "${WINSPARKLE_ARCHIVE}" DESTINATION "${CMAKE_BINARY_DIR}")
endif()
if(CMAKE_GENERATOR_PLATFORM STREQUAL "ARM64")
  set(WINSPARKLE_ARCH "ARM64")
else()
  set(WINSPARKLE_ARCH "x64")
endif()

# Microsoft Edge WebView2, for YouTube's sign-in page
# (runner/youtube_sign_in.h): the SDK's headers and loader, pinned as
# WinSparkle is. The browser itself is Windows'.
set(WEBVIEW2_VERSION "1.0.4258.31")
set(WEBVIEW2_ARCHIVE "${CMAKE_BINARY_DIR}/WebView2-${WEBVIEW2_VERSION}.zip")
file(DOWNLOAD
  "https://api.nuget.org/v3-flatcontainer/microsoft.web.webview2/${WEBVIEW2_VERSION}/microsoft.web.webview2.${WEBVIEW2_VERSION}.nupkg"
  "${WEBVIEW2_ARCHIVE}"
  EXPECTED_HASH SHA256=56f7f4b8bf9aee4b8efefbbdd4f67d5f74ebd1b100ed0806da71bf76af481aa9
  TLS_VERIFY ON)
set(WEBVIEW2_DIR "${CMAKE_BINARY_DIR}/WebView2-${WEBVIEW2_VERSION}")
if(NOT EXISTS "${WEBVIEW2_DIR}/build/native/include/WebView2.h")
  file(ARCHIVE_EXTRACT INPUT "${WEBVIEW2_ARCHIVE}" DESTINATION "${WEBVIEW2_DIR}")
endif()
if(CMAKE_GENERATOR_PLATFORM STREQUAL "ARM64")
  set(WEBVIEW2_ARCH "arm64")
else()
  set(WEBVIEW2_ARCH "x64")
endif()

# Application build; see runner/CMakeLists.txt.
add_subdirectory("runner")


# media_kit_video draws through ANGLE, which media_kit has for x64 only, so on
# Arm it can't link: there it builds as an empty plugin, and the app shows no
# pictures (lib/video.dart's showsPictures). Drop both once media_kit draws on
# Arm (https://github.com/media-kit/media-kit/pull/1481).
if(FLUTTER_TARGET_PLATFORM STREQUAL "windows-arm64")
  set(MEDIA_KIT_LIBS_AVAILABLE OFF)
endif()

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

# The icon of the app's notifications (RegisterNotifier in runner/instance.h),
# which is Linux's window icon.
install(FILES "${CMAKE_CURRENT_SOURCE_DIR}/../linux/runner/resources/app_icon.png"
  DESTINATION "${INSTALL_BUNDLE_DATA_DIR}" COMPONENT Runtime)

install(FILES "${FLUTTER_LIBRARY}" DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
  COMPONENT Runtime)

install(FILES "${WINSPARKLE_DIR}/${WINSPARKLE_ARCH}/Release/WinSparkle.dll"
  DESTINATION "${INSTALL_BUNDLE_LIB_DIR}" COMPONENT Runtime)
install(FILES "${WINSPARKLE_DIR}/COPYING" DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
  RENAME "WinSparkle.LICENSE.txt" COMPONENT Runtime)
install(FILES "${WEBVIEW2_DIR}/LICENSE.txt" DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
  RENAME "WebView2.LICENSE.txt" COMPONENT Runtime)

if(PLUGIN_BUNDLED_LIBRARIES)
  install(FILES "${PLUGIN_BUNDLED_LIBRARIES}"
    DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
    COMPONENT Runtime)
endif()

# Copy the native assets provided by the hook/build.dart from all packages.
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
