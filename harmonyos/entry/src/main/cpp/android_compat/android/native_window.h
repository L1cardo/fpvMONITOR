#pragma once

#include <cerrno>
#include <cstdint>
#include <native_window/external_window.h>

using ANativeWindow = OHNativeWindow;

// Screen::set_window consumes a reference, including on EGL setup failure.
inline void ANativeWindow_acquire(ANativeWindow *window) {
  OH_NativeWindow_NativeObjectReference(window);
}

inline void ANativeWindow_release(ANativeWindow *window) {
  OH_NativeWindow_NativeObjectUnreference(window);
}

inline int ANativeWindow_setBuffersGeometry(ANativeWindow *window, int32_t width, int32_t height, int32_t format) {
  if (!window || width < 0 || height < 0 || (width == 0) != (height == 0)) return -EINVAL;
  // Screen passes (0, 0) to use the size managed by XComponent.
  if (width > 0) {
    int result = OH_NativeWindow_NativeWindowHandleOpt(window, SET_BUFFER_GEOMETRY, width, height);
    if (result != 0) return result;
  }
  return format ? OH_NativeWindow_NativeWindowHandleOpt(window, SET_FORMAT, format) : 0;
}
