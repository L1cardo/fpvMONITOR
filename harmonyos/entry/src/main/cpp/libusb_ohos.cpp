#include <libusb.h>

#include <cerrno>
#include <cstring>
#include <iterator>

#include "log.h"

namespace {
void usb_log(libusb_context *, libusb_log_level level, const char *line) {
  const auto severity = level == LIBUSB_LOG_LEVEL_ERROR ? kp::LogLevel::Error : kp::LogLevel::Warn;
  kp::logf(severity, "%.*s", static_cast<int>(std::strcspn(line, "\r\n")), line);
}
}  // namespace

// Both the USB 3 switch and the radio create their own context. Set the
// options on each one before its backend starts, including after a retry.
extern "C" int __wrap_libusb_init(libusb_context **context) {
  const libusb_init_option options[] = {
      {LIBUSB_OPTION_NO_DEVICE_DISCOVERY, {.ival = 1}},
      {LIBUSB_OPTION_LOG_LEVEL, {.ival = LIBUSB_LOG_LEVEL_WARNING}},
      {LIBUSB_OPTION_LOG_CB, {.log_cbval = usb_log}},
  };
  errno = 0;
  const int result = libusb_init_context(context, options, std::size(options));
  if (result != LIBUSB_SUCCESS) {
    const int reason = errno;
    KP_LOGE("libusb_init_context: %s (%d), errno=%d", libusb_error_name(result), result, reason);
  } else {
    KP_LOGI("libusb: granted descriptor context ready");
  }
  return result;
}
