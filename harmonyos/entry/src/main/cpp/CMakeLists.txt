cmake_minimum_required(VERSION 3.22)
project(fpvmonitor_harmony C CXX)

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
if(NOT CMAKE_BUILD_TYPE)
  set(CMAKE_BUILD_TYPE Release)
endif()

# The HarmonyOS toolchain adds a GCC compatibility flag that Clang does not
# use. The Wi-Fi SDR headers also provide their own endian macros, so silence
# those harmless warnings in the build-local upstream copy.
add_compile_options(
  -Qunused-arguments
  -Wno-unused-command-line-argument
  -Wno-macro-redefined
)

get_filename_component(FPVMONITOR_ROOT "${CMAKE_CURRENT_SOURCE_DIR}/../../../../.." ABSOLUTE)
message(STATUS "fpvMONITOR upstream root: ${FPVMONITOR_ROOT}")

find_package(Threads REQUIRED)

add_library(harmony_android_compat STATIC
  android_log_compat.cpp
)
target_include_directories(harmony_android_compat PUBLIC
  "${CMAKE_CURRENT_SOURCE_DIR}/android_compat"
)
target_link_libraries(harmony_android_compat PUBLIC libhilog_ndk.z.so)

set(_lu "${FPVMONITOR_ROOT}/third_party/libusb")
set(upstream "${FPVMONITOR_ROOT}")
# Patch only build-local sources. Include the copied headers everywhere so
# the radio and the N-API bridge agree on the size of Radio.
set(FPVMONITOR_ROOT "${CMAKE_CURRENT_BINARY_DIR}/upstream")
# Upstream moves and deletes files between releases; do not let a previous
# build's copy keep compiling files that no longer exist upstream.
file(REMOVE_RECURSE "${FPVMONITOR_ROOT}")
# Upstream native/cmake/patches.cmake reads this name for the build-local copy.
set(FPVDROID_ROOT "${FPVMONITOR_ROOT}")
set(wifi third_party/wifi-sdr)
set(driver "${wifi}/external/devourer")
set(usbfs third_party/libusb/libusb/os/linux_usbfs.c)
file(GLOB_RECURSE inputs CONFIGURE_DEPENDS LIST_DIRECTORIES false RELATIVE "${upstream}"
  "${upstream}/${wifi}/src/*" "${upstream}/${driver}/src/*"
  "${upstream}/${driver}/hal/*" "${upstream}/${driver}/examples/common/*"
  "${upstream}/native/radio/*.cpp" "${upstream}/native/radio/*.h"
  "${upstream}/native/dsp/*"
  "${upstream}/patches/*.patch")
foreach(path IN ITEMS ${inputs} "${wifi}/CMakeLists.txt" "${driver}/CMakeLists.txt" "${usbfs}")
  configure_file("${upstream}/${path}" "${FPVMONITOR_ROOT}/${path}" COPYONLY)
endforeach()
include("${upstream}/native/cmake/patches.cmake")
unset(FPVDROID_ROOT)
kp_apply_patch("${FPVMONITOR_ROOT}" "${CMAKE_CURRENT_SOURCE_DIR}/ohos.patch"
               "${usbfs}" "fpvmonitor_usb_address")
kp_apply_patch("${FPVMONITOR_ROOT}" "${CMAKE_CURRENT_SOURCE_DIR}/scan.patch"
               "native/radio/radio.cpp" "scan: checking at 20 MS/s")
get_filename_component(_core_dir "${FPVMONITOR_ROOT}" REALPATH)
get_filename_component(_core_above "${_core_dir}" DIRECTORY)
execute_process(
  COMMAND "${CMAKE_COMMAND}" -E env "GIT_CEILING_DIRECTORIES=${_core_above}"
          "${GIT_EXECUTABLE}" -C "${_core_dir}" apply --unidiff-zero
          "${CMAKE_CURRENT_SOURCE_DIR}/core14.patch"
  RESULT_VARIABLE _core14_result
  ERROR_VARIABLE _core14_error
)
if(NOT _core14_result EQUAL 0)
  message(FATAL_ERROR "core14.patch did not apply: ${_core14_error}")
endif()
file(READ "${FPVMONITOR_ROOT}/native/dsp/video.h" _core14_video)
string(FIND "${_core14_video}" "hold_frames" _core14_marker)
if(_core14_marker EQUAL -1)
  message(FATAL_ERROR "core14.patch did not add hold_frames")
endif()
set(radio_dir "${FPVMONITOR_ROOT}/native/radio")
set(dsp_dir "${FPVMONITOR_ROOT}/native/dsp")

add_library(usb-1.0-static STATIC
  "${_lu}/libusb/core.c"
  "${_lu}/libusb/descriptor.c"
  "${_lu}/libusb/hotplug.c"
  "${_lu}/libusb/io.c"
  "${_lu}/libusb/strerror.c"
  "${_lu}/libusb/sync.c"
  "${FPVMONITOR_ROOT}/${usbfs}"
  "${_lu}/libusb/os/linux_netlink.c"
  "${_lu}/libusb/os/events_posix.c"
  "${_lu}/libusb/os/threads_posix.c"
)
target_include_directories(usb-1.0-static PRIVATE "${_lu}/android" "${_lu}/libusb/os")
target_include_directories(usb-1.0-static PUBLIC
  "${_lu}/libusb"
  "${CMAKE_CURRENT_SOURCE_DIR}/android_compat"
)
target_compile_definitions(usb-1.0-static PRIVATE __ANDROID__=1)
target_compile_options(usb-1.0-static PRIVATE -w)
target_link_libraries(usb-1.0-static PUBLIC Threads::Threads harmony_android_compat)

if(CMAKE_HOST_APPLE)
  list(APPEND CMAKE_PROGRAM_PATH /opt/homebrew/bin /usr/local/bin)
endif()
set(DEVOURER_DIR "${FPVMONITOR_ROOT}/${driver}")
add_subdirectory("${FPVMONITOR_ROOT}/${wifi}" wifi-sdr EXCLUDE_FROM_ALL)
set(driver_headers "${FPVMONITOR_ROOT}/${wifi}/src")
target_link_libraries(devourer PUBLIC usb-1.0-static Threads::Threads)
target_compile_options(devourer PRIVATE
  -Qunused-arguments
  -Wno-unused-command-line-argument
  -Wno-float-to-int-overflow
  -Wno-address-of-packed-member
  -Wno-unused-function
)
target_compile_options(wsdrcore PRIVATE
  -Qunused-arguments
  -Wno-unused-command-line-argument
  -Wno-float-to-int-overflow
  -Wno-address-of-packed-member
  -Wno-unused-const-variable
  -Wno-unused-function
)

file(GLOB FPVMONITOR_DSP_SOURCES CONFIGURE_DEPENDS "${dsp_dir}/*.cpp")
add_library(fpvmonitor_dsp STATIC ${FPVMONITOR_DSP_SOURCES})
target_include_directories(fpvmonitor_dsp PUBLIC "${dsp_dir}")
target_compile_options(fpvmonitor_dsp PRIVATE
  -O3 -ffast-math -Wall -Wextra
  -Wno-unused-command-line-argument
  -Wno-float-to-int-overflow
  -Wno-address-of-packed-member
)

file(GLOB HDZ_DSP_SOURCES CONFIGURE_DEPENDS "${dsp_dir}/hdz/*.cpp")
add_library(hdz_dsp STATIC ${HDZ_DSP_SOURCES})
target_include_directories(hdz_dsp PUBLIC "${dsp_dir}/hdz")
target_link_libraries(hdz_dsp PUBLIC fpvmonitor_dsp)
target_compile_options(hdz_dsp PRIVATE
  -O3 -ffast-math -Wall -Wextra
  -Wno-unused-command-line-argument
  -Wno-float-to-int-overflow
  -Wno-address-of-packed-member
)

add_library(fpvmonitor_render STATIC
  "${upstream}/native/render/video_renderer.cpp"
  "${upstream}/native/render/no_signal.cpp"
  "${upstream}/native/render/latency.cpp"
  "${upstream}/native/render/display_timing.cpp"
  "${upstream}/native/render/front_buffer.cpp"
)
target_include_directories(fpvmonitor_render PUBLIC "${upstream}/native/render")
target_compile_definitions(fpvmonitor_render PUBLIC OHOS_PLATFORM)
target_link_libraries(fpvmonitor_render PUBLIC fpvmonitor_dsp EGL GLESv3 native_window harmony_android_compat)
target_compile_options(fpvmonitor_render PRIVATE
  -O2 -Wall -Wextra
  -Wno-unused-command-line-argument
  -Wno-float-to-int-overflow
  -Wno-address-of-packed-member
)

file(GLOB FPVMONITOR_RADIO_SOURCES CONFIGURE_DEPENDS RELATIVE "${upstream}" "${upstream}/native/radio/*.cpp")
list(TRANSFORM FPVMONITOR_RADIO_SOURCES PREPEND "${CMAKE_CURRENT_BINARY_DIR}/upstream/")
add_library(fpvmonitor_radio STATIC ${FPVMONITOR_RADIO_SOURCES})
target_include_directories(fpvmonitor_radio PUBLIC "${radio_dir}")
target_link_libraries(fpvmonitor_radio PUBLIC fpvmonitor_dsp hdz_dsp wsdrcore Threads::Threads)
target_compile_options(fpvmonitor_radio PRIVATE
  -O2 -Wall -Wextra
  -Wno-unused-command-line-argument
  -Wno-float-to-int-overflow
  -Wno-address-of-packed-member
)

add_subdirectory(recorder)
add_library(fpvmonitor SHARED
  napi_bridge.cpp
  libusb_ohos.cpp
)
target_include_directories(fpvmonitor PRIVATE
  "${CMAKE_CURRENT_SOURCE_DIR}"
  "${dsp_dir}"
  "${radio_dir}"
  "${upstream}/native/render"
  "${driver_headers}"
)
target_link_libraries(fpvmonitor PRIVATE
  fpvmonitor_radio
  fpvmonitor_recorder
  native_media_codecbase
  native_media_acodec
  ohaudio
  fpvmonitor_render
  fpvmonitor_dsp
  Threads::Threads
  libace_napi.z.so
  libnative_window.so
  libhilog_ndk.z.so
  EGL
  GLESv3
)
target_compile_options(fpvmonitor PRIVATE
  -O2 -Wall -Wextra
  -Wno-unused-command-line-argument
  -Wno-float-to-int-overflow
  -Wno-address-of-packed-member
)
target_link_options(fpvmonitor PRIVATE "-Wl,--wrap=libusb_init" "-Wl,--wrap=glShaderSource")
