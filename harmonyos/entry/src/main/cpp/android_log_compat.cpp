#include <android/log.h>
#include <hilog/log.h>

int __android_log_write(int priority, const char *tag, const char *text) {
  LogLevel level = LOG_INFO;
  switch (priority) {
    case ANDROID_LOG_DEBUG:
      level = LOG_DEBUG;
      break;
    case ANDROID_LOG_WARN:
      level = LOG_WARN;
      break;
    case ANDROID_LOG_ERROR:
    case ANDROID_LOG_FATAL:
      level = LOG_ERROR;
      break;
    default:
      level = LOG_INFO;
      break;
  }
  OH_LOG_Print(LOG_APP, level, 0xD001, tag != nullptr ? tag : "fpvmonitor", "%{public}s",
               text != nullptr ? text : "");
  return 0;
}
