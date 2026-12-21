cmake_minimum_required(VERSION 3.22)
project(fpvdroid_harmony C CXX)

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

get_filename_component(FPVDROID_ROOT "${CMAKE_CURRENT_SOURCE_DIR}/../../../../.." ABSOLUTE)
message(STATUS "fpvDROID upstream root: ${FPVDROID_ROOT}")

find_package(Threads REQUIRED)

add_library(harmony_android_compat STATIC
  android_log_compat.cpp
)
target_include_directories(harmony_android_compat PUBLIC
  "${CMAKE_CURRENT_SOURCE_DIR}/android_compat"
)
target_link_libraries(harmony_android_compat PUBLIC libhilog_ndk.z.so)

set(_lu "${FPVDROID_ROOT}/third_party/libusb")
set(upstream "${FPVDROID_ROOT}")
# Patch only build-local sources. Include the copied headers everywhere so
# the radio and the N-API bridge agree on the size of Radio.
set(FPVDROID_ROOT "${CMAKE_CURRENT_BINARY_DIR}/upstream")
set(wifi third_party/wifi-sdr)
set(driver "${wifi}/external/devourer")
set(usbfs third_party/libusb/libusb/os/linux_usbfs.c)
set(resample native/dsp/hdz/resample.cpp)
file(GLOB_RECURSE inputs CONFIGURE_DEPENDS RELATIVE "${upstream}"
  "${upstream}/${wifi}/src/*" "${upstream}/${driver}/src/*"
  "${upstream}/${driver}/hal/*" "${upstream}/${driver}/examples/common/*"
  "${upstream}/native/radio/*.cpp" "${upstream}/native/radio/*.h"
  "${upstream}/patches/*.patch")
foreach(path IN ITEMS ${inputs} "${wifi}/CMakeLists.txt" "${driver}/CMakeLists.txt" "${usbfs}" "${resample}")
  configure_file("${upstream}/${path}" "${FPVDROID_ROOT}/${path}" COPYONLY)
endforeach()
include("${upstream}/native/cmake/patches.cmake")
kp_apply_patch("${FPVDROID_ROOT}" "${CMAKE_CURRENT_SOURCE_DIR}/ohos.patch"
               "${usbfs}" "fpvdroid_usb_address")
kp_apply_patch("${FPVDROID_ROOT}" "${CMAKE_CURRENT_SOURCE_DIR}/scan.patch"
               "native/radio/radio.cpp" "scan: checking at 20 MS/s")
set(radio_dir "${FPVDROID_ROOT}/native/radio")
set(patched_resample "${FPVDROID_ROOT}/${resample}")

add_library(usb-1.0-static STATIC
  "${_lu}/libusb/core.c"
  "${_lu}/libusb/descriptor.c"
  "${_lu}/libusb/hotplug.c"
  "${_lu}/libusb/io.c"
  "${_lu}/libusb/strerror.c"
  "${_lu}/libusb/sync.c"
  "${FPVDROID_ROOT}/${usbfs}"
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
set(DEVOURER_DIR "${FPVDROID_ROOT}/${driver}")
add_subdirectory("${FPVDROID_ROOT}/${wifi}" wifi-sdr EXCLUDE_FROM_ALL)
set(driver_headers "${FPVDROID_ROOT}/${wifi}/src")
set(FPVDROID_ROOT "${upstream}")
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

file(GLOB FPVDROID_DSP_SOURCES CONFIGURE_DEPENDS "${FPVDROID_ROOT}/native/dsp/*.cpp")
add_library(fpvdroid_dsp STATIC ${FPVDROID_DSP_SOURCES})
target_include_directories(fpvdroid_dsp PUBLIC "${FPVDROID_ROOT}/native/dsp")
target_compile_options(fpvdroid_dsp PRIVATE
  -O3 -ffast-math -Wall -Wextra
  -Wno-unused-command-line-argument
  -Wno-float-to-int-overflow
  -Wno-address-of-packed-member
)

file(GLOB HDZ_DSP_SOURCES CONFIGURE_DEPENDS "${FPVDROID_ROOT}/native/dsp/hdz/*.cpp")
list(REMOVE_ITEM HDZ_DSP_SOURCES "${FPVDROID_ROOT}/${resample}")
list(APPEND HDZ_DSP_SOURCES "${patched_resample}")
add_library(hdz_dsp STATIC ${HDZ_DSP_SOURCES})
target_include_directories(hdz_dsp PUBLIC "${FPVDROID_ROOT}/native/dsp/hdz")
target_link_libraries(hdz_dsp PUBLIC fpvdroid_dsp)
target_compile_options(hdz_dsp PRIVATE
  -O3 -ffast-math -Wall -Wextra
  -Wno-unused-command-line-argument
  -Wno-float-to-int-overflow
  -Wno-address-of-packed-member
)

add_library(fpvdroid_render STATIC
  "${FPVDROID_ROOT}/native/render/video_renderer.cpp"
  "${FPVDROID_ROOT}/native/render/no_signal.cpp"
  "${FPVDROID_ROOT}/native/render/latency.cpp"
  "${FPVDROID_ROOT}/native/render/display_timing.cpp"
  "${FPVDROID_ROOT}/native/render/front_buffer.cpp"
)
target_include_directories(fpvdroid_render PUBLIC "${FPVDROID_ROOT}/native/render")
target_compile_definitions(fpvdroid_render PUBLIC OHOS_PLATFORM)
target_link_libraries(fpvdroid_render PUBLIC fpvdroid_dsp EGL GLESv3 native_window harmony_android_compat)
target_compile_options(fpvdroid_render PRIVATE
  -O2 -Wall -Wextra
  -Wno-unused-command-line-argument
  -Wno-float-to-int-overflow
  -Wno-address-of-packed-member
)

file(GLOB FPVDROID_RADIO_SOURCES CONFIGURE_DEPENDS RELATIVE "${FPVDROID_ROOT}" "${FPVDROID_ROOT}/native/radio/*.cpp")
list(TRANSFORM FPVDROID_RADIO_SOURCES PREPEND "${CMAKE_CURRENT_BINARY_DIR}/upstream/")
add_library(fpvdroid_radio STATIC ${FPVDROID_RADIO_SOURCES})
target_include_directories(fpvdroid_radio PUBLIC "${radio_dir}")
target_link_libraries(fpvdroid_radio PUBLIC fpvdroid_dsp hdz_dsp wsdrcore Threads::Threads)
target_compile_options(fpvdroid_radio PRIVATE
  -O2 -Wall -Wextra
  -Wno-unused-command-line-argument
  -Wno-float-to-int-overflow
  -Wno-address-of-packed-member
)

add_subdirectory(recorder)
add_library(fpvdroid SHARED
  napi_bridge.cpp
  libusb_ohos.cpp
)
target_include_directories(fpvdroid PRIVATE
  "${CMAKE_CURRENT_SOURCE_DIR}"
  "${FPVDROID_ROOT}/native/dsp"
  "${radio_dir}"
  "${FPVDROID_ROOT}/native/render"
  "${driver_headers}"
)
target_link_libraries(fpvdroid PRIVATE
  fpvdroid_radio
  fpvdroid_recorder
  native_media_codecbase
  fpvdroid_render
  fpvdroid_dsp
  Threads::Threads
  libace_napi.z.so
  libnative_window.so
  libhilog_ndk.z.so
  EGL
  GLESv3
)
target_compile_options(fpvdroid PRIVATE
  -O2 -Wall -Wextra
  -Wno-unused-command-line-argument
  -Wno-float-to-int-overflow
  -Wno-address-of-packed-member
)
target_link_options(fpvdroid PRIVATE "-Wl,--wrap=libusb_init" "-Wl,--wrap=glShaderSource")
