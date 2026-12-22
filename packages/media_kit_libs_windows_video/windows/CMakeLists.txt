cmake_minimum_required(VERSION 3.18)

# Read by media_kit_video, which is built after this.
option(MEDIA_KIT_LIBS_AVAILABLE "package:media_kit libraries are available." ON)

set(PROJECT_NAME "media_kit_libs_windows_video")
project(${PROJECT_NAME} LANGUAGES CXX)

# Deal with MSVC incompatiblity
add_compile_definitions(_DISABLE_CONSTEXPR_MUTEX_CONSTRUCTOR)

# ../../libmpv/build.sh's (moon run app:libmpv-windows, on a Mac or Linux),
# where media_kit_video links and includes it from.
if(FLUTTER_TARGET_PLATFORM STREQUAL "windows-arm64")
  set(LIBMPV "${CMAKE_CURRENT_SOURCE_DIR}/libmpv/arm64")
else()
  set(LIBMPV "${CMAKE_CURRENT_SOURCE_DIR}/libmpv/x64")
endif()
if(NOT EXISTS "${LIBMPV}/libmpv-2.dll")
  message(FATAL_ERROR "There is no ${LIBMPV}: moon run app:libmpv-windows, on a Mac or Linux")
endif()
file(COPY "${LIBMPV}/" DESTINATION "${CMAKE_BINARY_DIR}/libmpv")

# media_kit's build of ANGLE, which draws OpenGL with Direct3D.
set(ANGLE_ARCHIVE "${CMAKE_BINARY_DIR}/ANGLE.7z")
set(ANGLE_SRC "${CMAKE_BINARY_DIR}/ANGLE")
file(DOWNLOAD
  "https://github.com/alexmercerind/flutter-windows-ANGLE-OpenGL-ES/releases/download/v1.0.1/ANGLE.7z"
  "${ANGLE_ARCHIVE}"
  EXPECTED_HASH SHA256=cc5911bb15d596fd5a2b362613ad35b7093b427117269a7359054a65746a5f9a
  TLS_VERIFY ON)
if(NOT EXISTS "${ANGLE_SRC}/libEGL.dll")
  file(ARCHIVE_EXTRACT INPUT "${ANGLE_ARCHIVE}" DESTINATION "${ANGLE_SRC}")
endif()

set(PLUGIN_NAME "media_kit_libs_windows_video_plugin")
add_library(
  ${PLUGIN_NAME} SHARED
  "include/media_kit_libs_windows_video/media_kit_libs_windows_video_plugin_c_api.h"
  "media_kit_libs_windows_video_plugin_c_api.cpp"
)
apply_standard_settings(${PLUGIN_NAME})
set_target_properties(${PLUGIN_NAME} PROPERTIES CXX_VISIBILITY_PRESET hidden)
target_compile_definitions(${PLUGIN_NAME} PRIVATE FLUTTER_PLUGIN_IMPL)
target_include_directories(${PLUGIN_NAME} INTERFACE "${CMAKE_CURRENT_SOURCE_DIR}/include")
target_link_libraries(${PLUGIN_NAME} PRIVATE flutter flutter_wrapper_plugin)

set(
  media_kit_libs_windows_video_bundled_libraries
  "${LIBMPV}/libmpv-2.dll"
  "${ANGLE_SRC}/d3dcompiler_47.dll"
  "${ANGLE_SRC}/libEGL.dll"
  "${ANGLE_SRC}/libGLESv2.dll"
  "${ANGLE_SRC}/vk_swiftshader.dll"
  "${ANGLE_SRC}/vulkan-1.dll"
  "${ANGLE_SRC}/zlib.dll"
  PARENT_SCOPE
)
