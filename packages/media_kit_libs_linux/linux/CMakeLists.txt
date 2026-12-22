cmake_minimum_required(VERSION 3.14)

# Read by media_kit_video, which is built after this.
option(MEDIA_KIT_LIBS_AVAILABLE "package:media_kit libraries are available." ON)

set(PROJECT_NAME "media_kit_libs_linux")
project(${PROJECT_NAME} LANGUAGES CXX)

# ../../libmpv/build.sh's (moon run app:libmpv-linux), which media_kit_video
# asks pkg-config for: this one, whatever the system has.
set(LIBMPV "${CMAKE_CURRENT_SOURCE_DIR}/libmpv")
if(NOT EXISTS "${LIBMPV}/lib/libmpv.so.2")
  message(FATAL_ERROR "There is no libmpv for this architecture: moon run app:libmpv-linux")
endif()
file(CREATE_LINK "${LIBMPV}/lib/libmpv.so.2" "${CMAKE_CURRENT_BINARY_DIR}/libmpv.so" SYMBOLIC)
file(WRITE "${CMAKE_CURRENT_BINARY_DIR}/mpv.pc" "Name: mpv
Description: mpv's library, for this app alone
Version: 2.6.0
Libs: -L${CMAKE_CURRENT_BINARY_DIR} -lmpv
Cflags: -I${LIBMPV}/include
")
set(ENV{PKG_CONFIG_PATH} "${CMAKE_CURRENT_BINARY_DIR}:$ENV{PKG_CONFIG_PATH}")

set(PLUGIN_NAME "media_kit_libs_linux_plugin")
add_library(${PLUGIN_NAME} SHARED "media_kit_libs_linux_plugin.cc")
apply_standard_settings(${PLUGIN_NAME})
set_target_properties(${PLUGIN_NAME} PROPERTIES CXX_VISIBILITY_PRESET hidden)
target_compile_definitions(${PLUGIN_NAME} PRIVATE FLUTTER_PLUGIN_IMPL)
target_include_directories(${PLUGIN_NAME} INTERFACE "${CMAKE_CURRENT_SOURCE_DIR}/include")
target_link_libraries(${PLUGIN_NAME} PRIVATE flutter)
# The app links media_kit_video, whose libmpv the linker looks for too.
target_link_options(${PLUGIN_NAME} INTERFACE "LINKER:-rpath-link,${LIBMPV}/lib")

set(media_kit_libs_linux_bundled_libraries "${LIBMPV}/lib/libmpv.so.2" PARENT_SCOPE)
