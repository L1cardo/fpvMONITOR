#include <hilog/log.h>
#include <multimedia/player_framework/native_avcapability.h>
#include <multimedia/player_framework/native_avcodec_base.h>
#include <napi/native_api.h>

#include <fcntl.h>
#include <unistd.h>

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <ctime>
#include <memory>
#include <mutex>
#include <string>
#include <thread>
#include <utility>
#include <vector>

#include "capture_pack.h"
#include "log.h"
#include "radio.h"
#include "recorder/recorder.h"
#include "screen.h"
#include "test_card.h"
#include "usbmode.h"
#include "video.h"

using namespace kp;

namespace {

std::mutex g_log_mutex;
FILE *g_log_file = nullptr;
std::once_flag g_objects_once;
std::unique_ptr<Screen> g_screen;
std::unique_ptr<Radio> g_radio;
std::mutex g_api_mutex;

std::mutex g_env_mutex;
std::vector<std::pair<std::string, std::string>> g_env_wanted;

std::mutex g_card_mutex;
std::thread g_card_thread;
std::atomic<bool> g_card_on{false};

void file_log_sink(kp::LogLevel level, const char *line) {
  std::lock_guard<std::mutex> lock(g_log_mutex);
  if (g_log_file) {
    timespec ts{};
    clock_gettime(CLOCK_REALTIME, &ts);
    tm local{};
    localtime_r(&ts.tv_sec, &local);
    static const char tags[] = {'D', 'I', 'W', 'E'};
    std::fprintf(g_log_file, "%02d:%02d:%02d.%03ld %c %s\n", local.tm_hour, local.tm_min, local.tm_sec,
                 ts.tv_nsec / 1000000, tags[static_cast<int>(level)], line);
    std::fflush(g_log_file);
  }
  static const ::LogLevel levels[] = {::LOG_DEBUG, ::LOG_INFO, ::LOG_WARN, ::LOG_ERROR};
  OH_LOG_Print(LOG_APP, levels[static_cast<int>(level)], 0xD001, "fpvDROID", "%{public}s", line);
}

void apply_env() {
  std::lock_guard<std::mutex> lock(g_env_mutex);
  for (const auto &[key, value] : g_env_wanted) {
    if (value.empty()) {
      unsetenv(key.c_str());
    } else {
      setenv(key.c_str(), value.c_str(), 1);
    }
  }
  g_env_wanted.clear();
}

std::string do_usb3_switch(int fd) {
  std::string detail;
  const auto result = wsdr::request_usb3_fd(fd, &detail);
  std::string text = wsdr::usb3_switch_name(result);
  if (!detail.empty()) text += ": " + detail;
  KP_LOGI("usb3 switch: %s", text.c_str());
  return text;
}

std::string do_open(int fd) {
  std::lock_guard<std::mutex> lock(g_api_mutex);
  try {
    g_radio->close();
    apply_env();
    g_radio->open(fd);
    return "";
  } catch (const std::exception &error) {
    KP_LOGE("open failed: %s", error.what());
    return error.what()[0] ? error.what() : "open failed";
  }
}

void do_close() {
  std::lock_guard<std::mutex> lock(g_api_mutex);
  if (g_radio) g_radio->close();
  if (g_screen) g_screen->clear();
}

void card_stop() {
  std::lock_guard<std::mutex> lock(g_card_mutex);
  g_card_on = false;
  if (g_card_thread.joinable()) g_card_thread.join();
}

std::atomic<bool> record_osd{true};

// PictureKeeper runs on the same decode thread immediately after post().
thread_local uint64_t shown_id = 0;

void keep_frame(const Frame &frame, PictureBuffer &pixels) {
  if (record_osd || !frame.layer) {
    harmony::submitRecordingFrame(frame, pixels, shown_id);
  } else {
    Frame clean = frame;
    clean.layer.reset();
    harmony::submitRecordingFrame(clean, pixels, shown_id);
  }
}

void card_start() {
  card_stop();
  std::lock_guard<std::mutex> lock(g_card_mutex);
  g_card_on = true;
  KP_LOGI("card: start");
  g_card_thread = std::thread([] {
    auto pixels = std::make_shared<std::vector<uint8_t>>();
    const int width = DecoderOpts{}.width;
    const int height = kNtsc.window.frame_lines();
    for (int tick = 1; g_card_on; ++tick) {
      test_card(*pixels, width, height, tick);
      const Frame frame{pixels->data(), width, height, 0, height};
      shown_id = g_screen->post(frame);
      keep_frame(frame, pixels);
      std::this_thread::sleep_for(std::chrono::milliseconds(33));
    }
  });
}

bool get_string(napi_env env, napi_value value, std::string &out) {
  size_t length = 0;
  if (napi_get_value_string_utf8(env, value, nullptr, 0, &length) != napi_ok) return false;
  out.resize(length + 1);
  size_t copied = 0;
  if (napi_get_value_string_utf8(env, value, out.data(), length + 1, &copied) != napi_ok) return false;
  out.resize(copied);
  return true;
}

bool get_bool(napi_env env, napi_value value, bool &out) {
  return napi_get_value_bool(env, value, &out) == napi_ok;
}

bool get_double(napi_env env, napi_value value, double &out) {
  return napi_get_value_double(env, value, &out) == napi_ok;
}

bool get_int32(napi_env env, napi_value value, int32_t &out) {
  return napi_get_value_int32(env, value, &out) == napi_ok;
}

napi_value make_string(napi_env env, const std::string &text) {
  napi_value value = nullptr;
  napi_create_string_utf8(env, text.c_str(), text.size(), &value);
  return value;
}

napi_value make_bool(napi_env env, bool value) {
  napi_value out = nullptr;
  napi_get_boolean(env, value, &out);
  return out;
}

napi_value make_int64(napi_env env, int64_t value) {
  napi_value out = nullptr;
  napi_create_int64(env, value, &out);
  return out;
}

napi_value get_args(napi_env env, napi_callback_info info, size_t count, napi_value *args) {
  size_t argc = count;
  napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
  return nullptr;
}

uint32_t read_u32(const uint8_t *data, size_t offset) {
  return static_cast<uint32_t>(data[offset]) | (static_cast<uint32_t>(data[offset + 1]) << 8) |
         (static_cast<uint32_t>(data[offset + 2]) << 16) | (static_cast<uint32_t>(data[offset + 3]) << 24);
}

uint16_t read_u16(const uint8_t *data, size_t offset) {
  return static_cast<uint16_t>(data[offset]) | (static_cast<uint16_t>(data[offset + 1]) << 8);
}

bool read_bmp_fd(int fd, int64_t offset, int64_t length, std::vector<uint32_t> &pixels, int &width,
                 int &height) {
  std::vector<uint8_t> bytes;
  uint8_t buffer[8192];
  int64_t position = std::max<int64_t>(0, offset);
  int64_t remaining = length;
  for (;;) {
    size_t want = sizeof(buffer);
    if (remaining >= 0) want = std::min<size_t>(want, static_cast<size_t>(remaining));
    if (want == 0) break;
    const ssize_t count = pread(fd, buffer, want, static_cast<off_t>(position));
    if (count < 0) return false;
    if (count == 0) break;
    bytes.insert(bytes.end(), buffer, buffer + count);
    position += count;
    if (remaining >= 0) remaining -= count;
  }
  if (bytes.size() < 54 || bytes[0] != 'B' || bytes[1] != 'M') return false;
  const uint32_t data_offset = read_u32(bytes.data(), 10);
  const int32_t bmp_width = static_cast<int32_t>(read_u32(bytes.data(), 18));
  const int32_t bmp_height = static_cast<int32_t>(read_u32(bytes.data(), 22));
  const uint16_t bpp = read_u16(bytes.data(), 28);
  const uint32_t compression = read_u32(bytes.data(), 30);
  if (bmp_width <= 0 || bmp_height == 0 || bpp != 24 || compression != 0) return false;
  const bool top_down = bmp_height < 0;
  width = bmp_width;
  height = top_down ? -bmp_height : bmp_height;
  const size_t row_bytes = ((static_cast<size_t>(width) * 3 + 3) / 4) * 4;
  if (data_offset + row_bytes * static_cast<size_t>(height) > bytes.size()) return false;
  pixels.resize(static_cast<size_t>(width) * height);
  for (int y = 0; y < height; ++y) {
    const int source_y = top_down ? y : height - 1 - y;
    const uint8_t *row = bytes.data() + data_offset + static_cast<size_t>(source_y) * row_bytes;
    for (int x = 0; x < width; ++x) {
      const uint8_t blue = row[static_cast<size_t>(x) * 3];
      const uint8_t green = row[static_cast<size_t>(x) * 3 + 1];
      const uint8_t red = row[static_cast<size_t>(x) * 3 + 2];
      pixels[static_cast<size_t>(y) * width + x] =
          0xFF000000u | (static_cast<uint32_t>(red) << 16) | (static_cast<uint32_t>(green) << 8) | blue;
    }
  }
  return true;
}

struct UsbRequest {
  napi_async_work work = nullptr;
  napi_deferred deferred = nullptr;
  int fd = -1;
  int bus = -1;
  int address = -1;
  bool switch_mode = false;
  std::string result;
};

// libusb wraps the granted fd synchronously on the worker doing the open.
thread_local const UsbRequest *opening = nullptr;

void usb_execute(napi_env, void *data) {
  auto *context = static_cast<UsbRequest *>(data);
  opening = context;
  context->result = context->switch_mode ? do_usb3_switch(context->fd) : do_open(context->fd);
  opening = nullptr;
}

void usb_complete(napi_env env, napi_status status, void *data) {
  auto *context = static_cast<UsbRequest *>(data);
  if (status != napi_ok) context->result = "failed: cannot start USB operation";
  napi_resolve_deferred(env, context->deferred, make_string(env, context->result));
  if (context->work) napi_delete_async_work(env, context->work);
  delete context;
}

struct AsyncVoidContext {
  napi_async_work work = nullptr;
  napi_deferred deferred = nullptr;
};

void async_void_execute(napi_env, void *data) {
  (void)data;
  do_close();
}

void async_void_complete(napi_env env, napi_status, void *data) {
  auto *context = static_cast<AsyncVoidContext *>(data);
  napi_value undefined = nullptr;
  napi_get_undefined(env, &undefined);
  napi_resolve_deferred(env, context->deferred, undefined);
  napi_delete_async_work(env, context->work);
  delete context;
}

napi_value InitNative(napi_env env, napi_callback_info info) {
  napi_value args[1] = {nullptr};
  get_args(env, info, 1, args);
  std::string path;
  if (get_string(env, args[0], path)) {
    std::lock_guard<std::mutex> lock(g_log_mutex);
    if (!g_log_file) g_log_file = std::fopen(path.c_str(), "a");
  }
  set_log_sink(file_log_sink);
  std::call_once(g_objects_once, [] {
    g_screen = std::make_unique<Screen>();
    // The Mate driver advertises mutable buffers but crashes on single-buffer swap.
    g_screen->allow_front_buffer(false);
    g_radio = std::make_unique<Radio>([](const Frame &frame) {
      shown_id = g_screen->post(frame);
    }, keep_frame);
  });
  KP_LOGI("fpvDROID HarmonyOS native ready");
  return nullptr;
}

napi_value queue_usb(napi_env env, napi_callback_info info, bool switch_mode) {
  napi_value args[3] = {};
  get_args(env, info, 3, args);
  auto *context = new UsbRequest();
  context->switch_mode = switch_mode;
  napi_value promise = nullptr;
  napi_create_promise(env, &context->deferred, &promise);
  napi_value name = make_string(env, switch_mode ? "fpvdroid.usb3Switch" : "fpvdroid.open");
  if (!get_int32(env, args[0], context->fd) || context->fd < 0 ||
      !get_int32(env, args[1], context->bus) || !get_int32(env, args[2], context->address) ||
      napi_create_async_work(env, nullptr, name, usb_execute, usb_complete, context, &context->work) != napi_ok ||
      napi_queue_async_work(env, context->work) != napi_ok) {
    usb_complete(env, napi_generic_failure, context);
  }
  return promise;
}

napi_value Usb3SwitchAsync(napi_env env, napi_callback_info info) {
  return queue_usb(env, info, true);
}

napi_value OpenAsync(napi_env env, napi_callback_info info) {
  return queue_usb(env, info, false);
}

napi_value CloseAsync(napi_env env, napi_callback_info) {
  auto *context = new AsyncVoidContext();
  napi_value promise = nullptr;
  napi_create_promise(env, &context->deferred, &promise);
  napi_value name = make_string(env, "fpvdroid.close");
  napi_create_async_work(env, nullptr, name, async_void_execute, async_void_complete, context,
                         &context->work);
  napi_queue_async_work(env, context->work);
  return promise;
}

// Query the same codec service and MIME types used by the surface encoder.
napi_value EncoderRange(napi_env env, napi_callback_info info) {
  napi_value args[4] = {};
  get_args(env, info, 4, args);
  int width, height, fps;
  bool hevc;
  napi_value result;
  napi_create_array(env, &result);
  if (!get_int32(env, args[0], width) || !get_int32(env, args[1], height) ||
      !get_int32(env, args[2], fps) || !get_bool(env, args[3], hevc)) return result;
  const char *mime = hevc ? OH_AVCODEC_MIMETYPE_VIDEO_HEVC : OH_AVCODEC_MIMETYPE_VIDEO_AVC;
  OH_AVCapability *cap = OH_AVCodec_GetCapability(mime, true);
  OH_AVRange bits{}, rates{};
  if (!cap || !OH_AVCapability_IsVideoSizeSupported(cap, width, height) ||
      OH_AVCapability_GetEncoderBitrateRange(cap, &bits) != AV_ERR_OK ||
      OH_AVCapability_GetVideoFrameRateRangeForSize(cap, width, height, &rates) != AV_ERR_OK ||
      fps < rates.minVal || fps > rates.maxVal) return result;
  napi_value lo, hi;
  napi_create_int32(env, std::max(1, bits.minVal), &lo);
  napi_create_int32(env, bits.maxVal, &hi);
  napi_set_element(env, result, 0, lo);
  napi_set_element(env, result, 1, hi);
  return result;
}

napi_value StartRecording(napi_env env, napi_callback_info info) {
  napi_value args[9] = {};
  get_args(env, info, 9, args);
  std::string path;
  int width, height, out_width, out_height, fps, bitrate;
  bool hevc, osd;
  if (!get_string(env, args[0], path) || !get_int32(env, args[1], width) ||
      !get_int32(env, args[2], height) || !get_int32(env, args[3], out_width) ||
      !get_int32(env, args[4], out_height) || !get_int32(env, args[5], fps) ||
      !get_int32(env, args[6], bitrate) || !get_bool(env, args[7], hevc) ||
      !get_bool(env, args[8], osd)) return make_bool(env, false);
  record_osd = osd;
  return make_bool(env, harmony::startRecording(path, width, height, out_width, out_height, fps, bitrate, hevc));
}

napi_value StopRecording(napi_env env, napi_callback_info) {
  auto *context = new AsyncVoidContext();
  napi_value promise = nullptr;
  napi_create_promise(env, &context->deferred, &promise);
  napi_create_async_work(env, nullptr, make_string(env, "fpvdroid.stopRecording"),
                         [](napi_env, void *) { harmony::stopRecording(); },
                         async_void_complete, context, &context->work);
  napi_queue_async_work(env, context->work);
  return promise;
}

napi_value RecordingEnded(napi_env env, napi_callback_info) {
  return make_bool(env, harmony::recordingEnded());
}

napi_value RecordingError(napi_env env, napi_callback_info) {
  return make_string(env, harmony::recordingError());
}

napi_value Superspeed(napi_env env, napi_callback_info) {
  return make_bool(env, g_radio && g_radio->superspeed());
}

napi_value Scan(napi_env env, napi_callback_info info) {
  napi_value args[2] = {nullptr};
  get_args(env, info, 2, args);
  double prefer_hz = 0;
  bool hdzero = false;
  get_double(env, args[0], prefer_hz);
  get_bool(env, args[1], hdzero);
  if (g_radio) g_radio->scan(prefer_hz, hdzero ? Kind::Hdz : Kind::Analog);
  if (g_screen) g_screen->clear();
  return nullptr;
}

napi_value Watch(napi_env env, napi_callback_info info) {
  napi_value args[3] = {nullptr};
  get_args(env, info, 3, args);
  double hz = 0;
  bool fresh = false, hdzero = false;
  get_double(env, args[0], hz);
  get_bool(env, args[1], fresh);
  get_bool(env, args[2], hdzero);
  if (g_radio) g_radio->watch(hz, hdzero ? Kind::Hdz : Kind::Analog);
  if (fresh && g_screen) g_screen->clear();
  return nullptr;
}

napi_value Idle(napi_env, napi_callback_info) {
  if (g_radio) g_radio->idle();
  return nullptr;
}

napi_value SweepNative(napi_env env, napi_callback_info info) {
  napi_value args[2] = {nullptr};
  get_args(env, info, 2, args);
  double lo = 0, hi = 0;
  get_double(env, args[0], lo);
  get_double(env, args[1], hi);
  if (g_radio) g_radio->sweep(lo, hi);
  if (g_screen) g_screen->clear();
  return nullptr;
}

napi_value Spectrum(napi_env env, napi_callback_info info) {
  napi_value args[2] = {nullptr};
  get_args(env, info, 2, args);
  double lo = 0, hi = 0;
  get_double(env, args[0], lo);
  get_double(env, args[1], hi);
  return make_string(env, g_radio ? g_radio->spectrum_json(lo, hi) : "{}");
}

napi_value StreamTest(napi_env env, napi_callback_info info) {
  napi_value args[2] = {nullptr};
  get_args(env, info, 2, args);
  int32_t rate = 1;
  double seconds = 1;
  get_int32(env, args[0], rate);
  get_double(env, args[1], seconds);
  if (g_radio) g_radio->stream_test(rate, seconds);
  return nullptr;
}

napi_value SetWatchRate(napi_env env, napi_callback_info info) {
  napi_value args[1] = {nullptr};
  get_args(env, info, 1, args);
  int32_t rate = 1;
  get_int32(env, args[0], rate);
  return make_bool(env, g_radio && g_radio->set_watch_rate(rate));
}

napi_value SetGain(napi_env env, napi_callback_info info) {
  napi_value args[1] = {nullptr};
  get_args(env, info, 1, args);
  double db = -1;
  get_double(env, args[0], db);
  return make_bool(env, g_radio && g_radio->set_gain(db));
}

napi_value SetDiversity(napi_env env, napi_callback_info info) {
  napi_value args[1] = {nullptr};
  get_args(env, info, 1, args);
  int32_t mode = 0;
  get_int32(env, args[0], mode);
  if (g_radio) {
    g_radio->set_diversity(mode == 1 ? Diversity::Combine : mode == 2 ? Diversity::Best : Diversity::Off);
  }
  return nullptr;
}

napi_value SetBlindSpotRepair(napi_env env, napi_callback_info info) {
  napi_value args[1] = {nullptr};
  get_args(env, info, 1, args);
  bool on = false;
  get_bool(env, args[0], on);
  if (g_radio) g_radio->set_blind_spot_repair(on);
  return nullptr;
}

napi_value SetOffsetTuning(napi_env env, napi_callback_info info) {
  napi_value args[1] = {nullptr};
  get_args(env, info, 1, args);
  bool on = false;
  get_bool(env, args[0], on);
  return make_bool(env, g_radio && g_radio->set_offset_tuning(on));
}

napi_value SetPicture(napi_env env, napi_callback_info info) {
  napi_value args[4] = {nullptr};
  get_args(env, info, 4, args);
  bool comb = false, smooth = false, hold_torn = false, strips = false;
  get_bool(env, args[0], comb);
  get_bool(env, args[1], smooth);
  get_bool(env, args[2], hold_torn);
  get_bool(env, args[3], strips);
  PictureOpts picture;
  picture.comb = comb;
  picture.smooth_lines = smooth;
  picture.hold_torn = hold_torn;
  picture.strips = strips;
  if (g_radio) g_radio->set_picture(picture);
  if (g_screen) g_screen->set_strips(strips);
  return nullptr;
}

napi_value PictureGeneration(napi_env env, napi_callback_info) {
  return make_int64(env, g_screen ? g_screen->picture_generation() : 0);
}

napi_value Latency(napi_env env, napi_callback_info) {
  return make_string(env, g_screen ? g_screen->latency_json() : "{}");
}

napi_value SetView(napi_env env, napi_callback_info info) {
  napi_value args[7] = {nullptr};
  get_args(env, info, 7, args);
  double aspect = 4.0 / 3.0, scale = 1.0, eye_shift = 0.0, offset_x = 0.0, offset_y = 0.0;
  int32_t fit = 0;
  bool stereo = false;
  get_double(env, args[0], aspect);
  get_int32(env, args[1], fit);
  get_double(env, args[2], scale);
  get_bool(env, args[3], stereo);
  get_double(env, args[4], eye_shift);
  get_double(env, args[5], offset_x);
  get_double(env, args[6], offset_y);
  if (!g_screen) return nullptr;
  ViewOpts view;
  view.aspect = aspect > 0 ? static_cast<float>(aspect) : 4.f / 3.f;
  view.fit = fit == 1 ? Fit::Stretch : fit == 2 ? Fit::Crop : Fit::Fit;
  view.scale = std::clamp(static_cast<float>(scale), 0.2f, 3.f);
  view.stereo = stereo;
  view.eye_shift = std::clamp(static_cast<float>(eye_shift), -0.25f, 0.25f);
  view.offset_x = std::clamp(static_cast<float>(offset_x), -0.5f, 0.5f);
  view.offset_y = std::clamp(static_cast<float>(offset_y), -0.5f, 0.5f);
  g_screen->set_view(view);
  return nullptr;
}

napi_value SetBackdrop(napi_env env, napi_callback_info info) {
  napi_value args[2] = {nullptr};
  get_args(env, info, 2, args);
  bool on = false, now = false;
  get_bool(env, args[0], on);
  get_bool(env, args[1], now);
  if (g_screen) g_screen->set_backdrop(on, now);
  return nullptr;
}

napi_value SetPreview(napi_env env, napi_callback_info info) {
  napi_value args[5] = {nullptr};
  get_args(env, info, 5, args);
  int32_t left = 0, top = 0, right = 0, bottom = 0;
  double radius = 0;
  get_int32(env, args[0], left);
  get_int32(env, args[1], top);
  get_int32(env, args[2], right);
  get_int32(env, args[3], bottom);
  get_double(env, args[4], radius);
  if (g_screen) {
    const float width = static_cast<float>(std::max(0, right - left));
    const float height = static_cast<float>(std::max(0, bottom - top));
    KP_LOGI("preview: native %d,%d,%d,%d radius=%.1f", left, top, right, bottom, radius);
    g_screen->set_preview(Preview{Rect{static_cast<float>(left), static_cast<float>(top), width, height},
                                  std::max(0.f, static_cast<float>(radius))});
  }
  return nullptr;
}

napi_value SetCardLabel(napi_env env, napi_callback_info info) {
  napi_value args[1] = {nullptr};
  get_args(env, info, 1, args);
  std::string label;
  get_string(env, args[0], label);
  if (g_screen) g_screen->set_card_label(label);
  return nullptr;
}

napi_value Record(napi_env env, napi_callback_info info) {
  napi_value args[2] = {nullptr};
  get_args(env, info, 2, args);
  double seconds = 0;
  std::string prefix;
  get_double(env, args[0], seconds);
  get_string(env, args[1], prefix);
  if (g_radio) g_radio->record(seconds, prefix);
  return nullptr;
}

struct PackRequest {
  napi_async_work work = nullptr;
  napi_deferred deferred = nullptr;
  std::string prefix, output;
  int32_t samples = 0, bank = 0;
  bool both = false, success = false;
};

void pack_execute(napi_env, void *data) {
  auto &request = *static_cast<PackRequest *>(data);
  FILE *file = std::fopen(request.output.c_str(), "wb");
  if (!file) return;
  const auto write = [file](const uint8_t *bytes, size_t count, uint64_t) {
    return std::fwrite(bytes, 1, count, file) == count;
  };
  try {
    const std::string b = request.both ? request.prefix + "_b.cs16" : "";
    request.success = pack_capture(request.prefix + ".cs16", b, request.samples, request.bank, write) > 0;
  } catch (const std::exception &error) {
    KP_LOGE("IQ packing: %s", error.what());
  }
  if (std::fclose(file) != 0) request.success = false;
}

void pack_complete(napi_env env, napi_status status, void *data) {
  std::unique_ptr<PackRequest> request(static_cast<PackRequest *>(data));
  napi_resolve_deferred(env, request->deferred, make_bool(env, status == napi_ok && request->success));
  if (request->work) napi_delete_async_work(env, request->work);
}

napi_value PackCapture(napi_env env, napi_callback_info info) {
  napi_value args[5] = {};
  get_args(env, info, 5, args);
  auto *request = new PackRequest();
  napi_value promise = nullptr;
  napi_create_promise(env, &request->deferred, &promise);
  if (!get_string(env, args[0], request->prefix) || !get_string(env, args[1], request->output) ||
      !get_int32(env, args[2], request->samples) || !get_int32(env, args[3], request->bank) ||
      !get_bool(env, args[4], request->both) || request->samples <= 0 || request->bank <= 0 ||
      request->bank > 65536 ||
      napi_create_async_work(env, nullptr, make_string(env, "fpvdroid.packCapture"), pack_execute,
                             pack_complete, request, &request->work) != napi_ok ||
      napi_queue_async_work(env, request->work) != napi_ok) {
    pack_complete(env, napi_generic_failure, request);
  }
  return promise;
}

napi_value RecordingNative(napi_env env, napi_callback_info) {
  return make_string(env, g_radio ? g_radio->recording_json() : "{}");
}

napi_value Status(napi_env env, napi_callback_info) {
  return make_string(env, g_radio ? g_radio->status_json() : "{\"open\":false}");
}

napi_value SetSurface(napi_env env, napi_callback_info info) {
  napi_value args[1] = {nullptr};
  get_args(env, info, 1, args);
  napi_valuetype type = napi_undefined;
  napi_typeof(env, args[0], &type);
  if (type == napi_bigint) {
    uint64_t surface_id = 0;
    bool lossless = false;
    const napi_status status = napi_get_value_bigint_uint64(env, args[0], &surface_id, &lossless);
    KP_LOGI("surface: native set id=%llu status=%d",
            static_cast<unsigned long long>(surface_id), static_cast<int>(status));
    if (status == napi_ok && lossless && g_screen) {
      OHNativeWindow *window = nullptr;
      if (OH_NativeWindow_CreateNativeWindowFromSurfaceId(surface_id, &window) != 0) {
        KP_LOGE("screen: cannot create native window");
        window = nullptr;
      }
      g_screen->set_window(window);  // consumes the reference returned by Create
    }
  } else if (g_screen) {
    KP_LOGI("surface: native clear type=%d", static_cast<int>(type));
    g_screen->set_window(nullptr);
  }
  return nullptr;
}

napi_value Redraw(napi_env, napi_callback_info) {
  if (g_screen) g_screen->redraw();
  return nullptr;
}

napi_value SetDisplayRefresh(napi_env env, napi_callback_info info) {
  napi_value args[1] = {nullptr};
  get_args(env, info, 1, args);
  double hz = 0;
  get_double(env, args[0], hz);
  if (g_screen) g_screen->set_display_hz(static_cast<float>(hz));
  return nullptr;
}

napi_value TestCard(napi_env env, napi_callback_info info) {
  napi_value args[1] = {nullptr};
  get_args(env, info, 1, args);
  bool on = false;
  get_bool(env, args[0], on);
  if (on) {
    card_start();
  } else {
    card_stop();
    if (g_screen) g_screen->clear();
  }
  return nullptr;
}

napi_value SetOsdFontFd(napi_env env, napi_callback_info info) {
  napi_value args[3] = {nullptr};
  get_args(env, info, 3, args);
  int32_t fd = -1;
  get_int32(env, args[0], fd);
  int32_t offset = 0;
  int32_t length = -1;
  get_int32(env, args[1], offset);
  get_int32(env, args[2], length);
  std::vector<uint32_t> pixels;
  int width = 0, height = 0;
  if (fd < 0 || !read_bmp_fd(fd, offset, length, pixels, width, height) || !g_radio)
    return make_bool(env, false);
  return make_bool(env, g_radio->set_osd_font(pixels.data(), width, height));
}

napi_value SetOsd(napi_env env, napi_callback_info info) {
  napi_value args[1] = {nullptr};
  get_args(env, info, 1, args);
  bool on = false;
  get_bool(env, args[0], on);
  if (g_radio) g_radio->set_osd_shown(on);
  return nullptr;
}

napi_value SetHdzHide(napi_env env, napi_callback_info info) {
  napi_value args[1] = {nullptr};
  get_args(env, info, 1, args);
  bool on = false;
  get_bool(env, args[0], on);
  if (g_radio) g_radio->set_hdz_hide(on);
  return nullptr;
}

napi_value SetDebugEnv(napi_env env, napi_callback_info info) {
  napi_value args[2] = {nullptr};
  get_args(env, info, 2, args);
  std::string key, value;
  get_string(env, args[0], key);
  get_string(env, args[1], value);
  if (key.empty()) return nullptr;
  const bool on = value.empty() || value[0] != '0';
  if (key == "KP_CONCEAL") {
    if (g_radio) g_radio->set_conceal(on);
  } else if (key == "KP_FAST_CPUS") {
    if (g_radio) g_radio->set_fast_cores(on);
  } else if (key == "KP_APP_GAIN") {
    if (g_radio) g_radio->set_app_gain(on);
  } else if (key == "KP_HDZ_PIN") {
    if (g_radio) g_radio->set_hdz_pin(value.empty() ? -1 : std::atoi(value.c_str()));
  } else if (key == "KP_DC") {
    if (g_radio) g_radio->set_blind_spot_repair_debug(on);
  } else if (g_radio && g_radio->set_decoder_help(key, on)) {
  } else if (key == "KP_FRONT_BUFFER") {
    if (on) KP_LOGW("screen: front buffer disabled on HarmonyOS");
  } else {
    std::lock_guard<std::mutex> lock(g_env_mutex);
    g_env_wanted.emplace_back(key, value);
  }
  KP_LOGI("debug: env %s=%s", key.c_str(), value.c_str());
  return nullptr;
}

napi_value HoldPicture(napi_env env, napi_callback_info info) {
  napi_value args[1] = {nullptr};
  get_args(env, info, 1, args);
  int32_t ms = 0;
  get_int32(env, args[0], ms);
  if (g_screen) g_screen->hold(ms);
  return nullptr;
}

napi_value Log(napi_env env, napi_callback_info info) {
  napi_value args[1] = {nullptr};
  get_args(env, info, 1, args);
  std::string message;
  get_string(env, args[0], message);
  KP_LOGI("app: %s", message.c_str());
  return nullptr;
}

}  // namespace

extern "C" int fpvdroid_usb_address(int fd, uint8_t *bus, uint8_t *address) {
  if (!opening || opening->fd != fd || opening->bus < 0 || opening->bus > UINT8_MAX ||
      opening->address <= 0 || opening->address > UINT8_MAX) return 0;
  *bus = static_cast<uint8_t>(opening->bus);
  *address = static_cast<uint8_t>(opening->address);
  return 1;
}

EXTERN_C_START
static napi_value Init(napi_env env, napi_value exports) {
  napi_property_descriptor desc[] = {
      {"init", nullptr, InitNative, nullptr, nullptr, nullptr, napi_default, nullptr},
      {"openAsync", nullptr, OpenAsync, nullptr, nullptr, nullptr, napi_default, nullptr},
      {"usb3SwitchAsync", nullptr, Usb3SwitchAsync, nullptr, nullptr, nullptr, napi_default, nullptr},
      {"closeAsync", nullptr, CloseAsync, nullptr, nullptr, nullptr, napi_default, nullptr},
      {"superspeed", nullptr, Superspeed, nullptr, nullptr, nullptr, napi_default, nullptr},
      {"scan", nullptr, Scan, nullptr, nullptr, nullptr, napi_default, nullptr},
      {"watch", nullptr, Watch, nullptr, nullptr, nullptr, napi_default, nullptr},
      {"idle", nullptr, Idle, nullptr, nullptr, nullptr, napi_default, nullptr},
      {"sweep", nullptr, SweepNative, nullptr, nullptr, nullptr, napi_default, nullptr},
      {"spectrum", nullptr, Spectrum, nullptr, nullptr, nullptr, napi_default, nullptr},
      {"streamTest", nullptr, StreamTest, nullptr, nullptr, nullptr, napi_default, nullptr},
      {"setWatchRate", nullptr, SetWatchRate, nullptr, nullptr, nullptr, napi_default, nullptr},
      {"setGain", nullptr, SetGain, nullptr, nullptr, nullptr, napi_default, nullptr},
      {"setDiversity", nullptr, SetDiversity, nullptr, nullptr, nullptr, napi_default, nullptr},
      {"setBlindSpotRepair", nullptr, SetBlindSpotRepair, nullptr, nullptr, nullptr, napi_default, nullptr},
      {"setOffsetTuning", nullptr, SetOffsetTuning, nullptr, nullptr, nullptr, napi_default, nullptr},
      {"setPicture", nullptr, SetPicture, nullptr, nullptr, nullptr, napi_default, nullptr},
      {"pictureGeneration", nullptr, PictureGeneration, nullptr, nullptr, nullptr, napi_default, nullptr},
      {"latency", nullptr, Latency, nullptr, nullptr, nullptr, napi_default, nullptr},
      {"setView", nullptr, SetView, nullptr, nullptr, nullptr, napi_default, nullptr},
      {"setBackdrop", nullptr, SetBackdrop, nullptr, nullptr, nullptr, napi_default, nullptr},
      {"setPreview", nullptr, SetPreview, nullptr, nullptr, nullptr, napi_default, nullptr},
      {"setCardLabel", nullptr, SetCardLabel, nullptr, nullptr, nullptr, napi_default, nullptr},
      {"encoderRange", nullptr, EncoderRange, nullptr, nullptr, nullptr, napi_default, nullptr},
      {"startRecording", nullptr, StartRecording, nullptr, nullptr, nullptr, napi_default, nullptr},
      {"stopRecording", nullptr, StopRecording, nullptr, nullptr, nullptr, napi_default, nullptr},
      {"recordingEnded", nullptr, RecordingEnded, nullptr, nullptr, nullptr, napi_default, nullptr},
      {"recordingError", nullptr, RecordingError, nullptr, nullptr, nullptr, napi_default, nullptr},
      {"record", nullptr, Record, nullptr, nullptr, nullptr, napi_default, nullptr},
      {"packCapture", nullptr, PackCapture, nullptr, nullptr, nullptr, napi_default, nullptr},
      {"recording", nullptr, RecordingNative, nullptr, nullptr, nullptr, napi_default, nullptr},
      {"status", nullptr, Status, nullptr, nullptr, nullptr, napi_default, nullptr},
      {"setSurface", nullptr, SetSurface, nullptr, nullptr, nullptr, napi_default, nullptr},
      {"redraw", nullptr, Redraw, nullptr, nullptr, nullptr, napi_default, nullptr},
      {"setDisplayRefresh", nullptr, SetDisplayRefresh, nullptr, nullptr, nullptr, napi_default, nullptr},
      {"testCard", nullptr, TestCard, nullptr, nullptr, nullptr, napi_default, nullptr},
      {"setOsdFontFd", nullptr, SetOsdFontFd, nullptr, nullptr, nullptr, napi_default, nullptr},
      {"setOsd", nullptr, SetOsd, nullptr, nullptr, nullptr, napi_default, nullptr},
      {"setHdzHide", nullptr, SetHdzHide, nullptr, nullptr, nullptr, napi_default, nullptr},
      {"setDebugEnv", nullptr, SetDebugEnv, nullptr, nullptr, nullptr, napi_default, nullptr},
      {"holdPicture", nullptr, HoldPicture, nullptr, nullptr, nullptr, napi_default, nullptr},
      {"log", nullptr, Log, nullptr, nullptr, nullptr, napi_default, nullptr},
  };
  napi_define_properties(env, exports, sizeof(desc) / sizeof(desc[0]), desc);
  return exports;
}
EXTERN_C_END

static napi_module fpvDroidModule = {
    1,
    0,
    nullptr,
    Init,
    "fpvdroid",
    nullptr,
    {0},
};

extern "C" __attribute__((constructor)) void RegisterFpvDroidModule(void) {
  napi_module_register(&fpvDroidModule);
}

// HarmonyOS 6 emulator GLES drops the shader body when the version and
// preprocessor defines arrive as separate strings. Submit the same bytes in one piece.
extern "C" void __real_glShaderSource(GLuint, GLsizei, const GLchar *const *, const GLint *);
extern "C" void __wrap_glShaderSource(GLuint shader, GLsizei count, const GLchar *const *parts, const GLint *lengths) {
  std::string code;
  for (int i = 0; i < count; ++i) {
    if (lengths && lengths[i] >= 0) code.append(parts[i], lengths[i]);
    else code.append(parts[i]);
  }
  const char *source = code.c_str();
  GLint length = static_cast<GLint>(code.size());
  __real_glShaderSource(shader, 1, &source, &length);
}
