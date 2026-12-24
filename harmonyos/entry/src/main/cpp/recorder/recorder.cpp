#include "recorder.h"

#include "dvr_queue.h"
#include "dvr_resample.h"
#include "dvr_share.h"
#include "video_renderer.h"

#include <EGL/eglext.h>
#include <multimedia/player_framework/native_avbuffer.h>
#include <multimedia/player_framework/native_avcodec_videoencoder.h>
#include <multimedia/player_framework/native_avmuxer.h>
#include <native_window/external_window.h>
#include <sys/statvfs.h>
#include <unistd.h>

#include <algorithm>
#include <atomic>
#include <cerrno>
#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <future>
#include <memory>
#include <mutex>
#include <thread>

namespace {
using Clock = std::chrono::steady_clock;
using namespace std::chrono_literals;

struct Session;
std::mutex gate;
Session *active = nullptr;  // Only touched under gate, including the decoder's last keep().

// Screen announces its EGL context through dvr_share.h. A replacement context can reuse the same handle.
std::mutex shareMutex;
EGLContext screenContext = EGL_NO_CONTEXT;
uint64_t generation = 0;
Session *sharing = nullptr;

struct Session {
  Session(int w, int h, int targetWidth, int targetHeight)
      : width(w), height(h), outWidth(targetWidth), outHeight(targetHeight), queue(w, h) {}
  ~Session() {
    if (worker.joinable()) {
      detach();
      worker.join();
    }
  }

  const int width, height, outWidth, outHeight;
  kp::DvrQueue queue;
  std::thread worker;
  std::atomic<bool> stopping{false}, inputDone{false}, failed{false};
  std::atomic<int64_t> samples{0};
  std::mutex errorMutex;
  std::string error;

  OH_AVCodec *encoder = nullptr;
  OHNativeWindow *window = nullptr;
  OH_AVMuxer *muxer = nullptr;
  int32_t track = -1;
  bool encoderStarted = false, muxerStarted = false;
  int fd = -1;
  std::string temporary;

  EGLDisplay display = EGL_NO_DISPLAY;
  EGLContext context = EGL_NO_CONTEXT;
  EGLSurface surface = EGL_NO_SURFACE;
  kp::DvrTextures textures;
  kp::LayerTexture layer;
  kp::DvrResample resample;

  bool fail(std::string reason) {
    std::lock_guard lock(errorMutex);
    if (error.empty()) error = std::move(reason);
    failed = true;
    queue.wake();
    return false;
  }

  bool check(int code, const char *operation) {
    return code == 0 || fail(std::string(operation) + " (" + std::to_string(code) + ")");
  }

  void detach() {
    std::lock_guard lock(gate);
    if (active == this) active = nullptr;
    stopping = true;
    queue.wake();
  }

  bool openCodec(const std::string &path, int fps, int bitrate, bool hevc) {
    const char *mime = hevc ? OH_AVCODEC_MIMETYPE_VIDEO_HEVC : OH_AVCODEC_MIMETYPE_VIDEO_AVC;
    encoder = OH_VideoEncoder_CreateByMime(mime);
    if (!encoder) return fail(std::string("No encoder for ") + mime);
    std::unique_ptr<OH_AVFormat, decltype(&OH_AVFormat_Destroy)> format(
        OH_AVFormat_CreateVideoFormat(mime, outWidth, outHeight), OH_AVFormat_Destroy);
    if (!format || !OH_AVFormat_SetDoubleValue(format.get(), OH_MD_KEY_FRAME_RATE, fps) ||
        !OH_AVFormat_SetLongValue(format.get(), OH_MD_KEY_BITRATE, bitrate) ||
        !OH_AVFormat_SetIntValue(format.get(), OH_MD_KEY_PIXEL_FORMAT, AV_PIXEL_FORMAT_SURFACE_FORMAT) ||
        !OH_AVFormat_SetIntValue(format.get(), OH_MD_KEY_ENABLE_SYNC_MODE, 1))
      return fail("Cannot set video format");
    if (!check(OH_VideoEncoder_Configure(encoder, format.get()), "Configure video encoder") ||
        !check(OH_VideoEncoder_GetSurface(encoder, &window), "Get encoder surface") ||
        !check(OH_NativeWindow_NativeWindowHandleOpt(window, SET_BUFFER_GEOMETRY, outWidth, outHeight),
               "Set encoder surface size") ||
        !check(OH_VideoEncoder_Prepare(encoder), "Prepare video encoder")) return false;

    // Publish only a finalized clip, including when another attempt already used this path.
    temporary = path + ".XXXXXX";
    fd = mkstemp(temporary.data());
    if (fd < 0) return fail(std::string("Create recording file: ") + std::strerror(errno));
    muxer = OH_AVMuxer_Create(fd, AV_OUTPUT_FORMAT_MPEG_4);
    if (!muxer) return fail("Cannot create MP4 muxer");
    if (!check(OH_AVMuxer_AddTrack(muxer, &track, format.get()), "Add MP4 video track") ||
        !check(OH_AVMuxer_Start(muxer), "Start MP4 muxer")) return false;
    muxerStarted = true;
    encoderStarted = check(OH_VideoEncoder_Start(encoder), "Start video encoder");
    return encoderStarted;
  }

  bool openSurface() {
    EGLDisplay d = eglGetDisplay(EGL_DEFAULT_DISPLAY);
    if (d == EGL_NO_DISPLAY || !eglInitialize(d, nullptr, nullptr)) return fail("Cannot initialize DVR display");
    display = d;
    const EGLint attrs[] = {EGL_SURFACE_TYPE, EGL_WINDOW_BIT, EGL_RENDERABLE_TYPE, EGL_OPENGL_ES3_BIT_KHR,
                            EGL_RED_SIZE, 8, EGL_GREEN_SIZE, 8, EGL_BLUE_SIZE, 8, EGL_ALPHA_SIZE, 8, EGL_NONE};
    EGLConfig config;
    EGLint count;
    if (!eglChooseConfig(d, attrs, &config, 1, &count) || !count) return fail("No DVR EGL configuration");
    const EGLint version[] = {EGL_CONTEXT_CLIENT_VERSION, 3, EGL_NONE};
    uint64_t group = 0;
    {
      std::lock_guard lock(shareMutex);
      if (screenContext != EGL_NO_CONTEXT) context = eglCreateContext(d, config, screenContext, version);
      if (context != EGL_NO_CONTEXT) group = generation;
    }
    if (context == EGL_NO_CONTEXT) context = eglCreateContext(d, config, EGL_NO_CONTEXT, version);
    surface = eglCreateWindowSurface(d, config, window, nullptr);
    if (surface == EGL_NO_SURFACE || context == EGL_NO_CONTEXT || !eglMakeCurrent(d, surface, surface, context))
      return fail("Cannot draw to encoder surface");
    EGLint w = 0, h = 0;
    if (!eglQuerySurface(d, surface, EGL_WIDTH, &w) || !eglQuerySurface(d, surface, EGL_HEIGHT, &h) ||
        w != outWidth || h != outHeight) return fail("Unexpected encoder surface size");
    if (!resample.init(width, (height - h) / 2, w, h) || !textures.init(width, height)) return fail("Cannot initialize DVR shaders");
    if (group && textures.share()) {
      std::lock_guard lock(shareMutex);
      if (group == generation) sharing = this;
    }
    return true;
  }

  void closeSurface() {
    {
      std::lock_guard lock(shareMutex);
      if (sharing == this) sharing = nullptr;
    }
    if (display == EGL_NO_DISPLAY) return;
    if (context != EGL_NO_CONTEXT && eglGetCurrentContext() == context) {
      textures.destroy();
      layer.destroy();
      resample.destroy();
      eglMakeCurrent(display, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
    }
    if (surface != EGL_NO_SURFACE) eglDestroySurface(display, surface);
    if (context != EGL_NO_CONTEXT) eglDestroyContext(display, context);
    // The screen still uses the default display.
    eglReleaseThread();
  }

  void feed() {
    int64_t firstNs = -1, lastNs = 0;
    while (!failed) {
      const bool ending = stopping || queue.changed.load();
      const auto *picture = queue.front();
      if (!picture) {
        if (ending) break;
        queue.wait_for(100ms);
        continue;
      }
      // As on Android, give the screen up to 50 ms to finish its copy while the queue is short.
      const auto left = picture->kept_at + 50ms - Clock::now();
      const kp::DvrTextures::Slot *source;
      {
        std::lock_guard lock(shareMutex);
        const bool wait = !ending && queue.waiting() <= 2 && left > 0ns;
        source = textures.take(sharing == this ? picture->shown_id : 0, wait);
      }
      if (!source) {
        queue.wait_for(left);
        continue;
      }
      // The surface encoder forwards this timestamp directly as AVBuffer PTS (microseconds).
      if (firstNs < 0) firstNs = picture->captured_ns;
      lastNs = std::max(lastNs + 1000, picture->captured_ns - firstNs + 1000);
      if (!check(OH_NativeWindow_NativeWindowHandleOpt(window, SET_UI_TIMESTAMP, uint64_t(lastNs / 1000)),
                 "Set video timestamp")) break;
      const bool layered = layer.bind(picture->layer, kp::DvrResample::kLayerUnit);
      textures.fill(source, picture->rgbx->data());
      resample.draw(layered);
      if (glGetError() != GL_NO_ERROR || !eglSwapBuffers(display, surface)) fail("Submit picture to video encoder");
      if (textures.from_screen(source)) {
        std::lock_guard lock(shareMutex);
        textures.release(source);
      }
      queue.release();
    }
    inputDone = true;
  }

  void drain(int fps) {
    bool sentEnd = false;
    int64_t firstUs = -1, lastUs = -1;
    auto deadline = Clock::time_point::max();
    auto roomChecked = Clock::now();
    while (!failed) {
      const auto now = Clock::now();
      if (now - roomChecked >= 1s) {
        roomChecked = now;
        struct statvfs fs{};
        if (statvfs(temporary.c_str(), &fs) == 0 &&
            static_cast<uint64_t>(fs.f_bavail) * fs.f_frsize < 300000000ULL) {
          fail("storage_low");
          break;
        }
      }
      if (inputDone && !sentEnd) {
        if (!check(OH_VideoEncoder_NotifyEndOfStream(encoder), "End video stream")) break;
        sentEnd = true;
      }
      // A stalled last swap must also time out. Stopping the codec releases the producer.
      if (stopping || queue.changed.load()) {
        if (deadline == Clock::time_point::max()) deadline = Clock::now() + 5s;
        if (Clock::now() >= deadline) {
          fail("Video encoder timed out while stopping");
          break;
        }
      }
      uint32_t index;
      const auto status = OH_VideoEncoder_QueryOutputBuffer(encoder, &index, 20000);
      if (status == AV_ERR_TRY_AGAIN_LATER || status == AV_ERR_STREAM_CHANGED) continue;
      if (!check(status, "Read video encoder output")) break;
      deadline = Clock::time_point::max();
      OH_AVBuffer *buffer = OH_VideoEncoder_GetOutputBuffer(encoder, index);
      OH_AVCodecBufferAttr attr{};
      if (!buffer || OH_AVBuffer_GetBufferAttr(buffer, &attr) != AV_ERR_OK) {
        fail("Cannot read encoded buffer");
      } else if (attr.size > 0) {
        // The MP4 muxer consumes Annex B parameter sets, including separate CODEC_DATA packets.
        const bool config = (attr.flags & AVCODEC_BUFFER_FLAGS_CODEC_DATA) &&
                            !(attr.flags & AVCODEC_BUFFER_FLAGS_SYNC_FRAME);
        if (config) {
          attr.pts = std::max<int64_t>(0, lastUs);
        } else {
          if (firstUs < 0) firstUs = attr.pts;
          attr.pts -= firstUs;
          if (attr.pts <= lastUs) attr.pts = lastUs + std::max(1, 1000000 / fps);
          lastUs = attr.pts;
        }
        if (check(OH_AVBuffer_SetBufferAttr(buffer, &attr), "Set MP4 timestamp") &&
            check(OH_AVMuxer_WriteSampleBuffer(muxer, track, buffer), "Write MP4 video") && !config) {
          samples.fetch_add(1);
        }
      }
      check(OH_VideoEncoder_FreeOutputBuffer(encoder, index), "Release encoded buffer");
      if (attr.flags & AVCODEC_BUFFER_FLAGS_EOS) {
        if (!sentEnd) fail("Video encoder ended unexpectedly");
        else if (lastUs < 0) fail("No pictures recorded");
        break;
      }
    }
    if (failed) {
      detach();
      OH_VideoEncoder_Stop(encoder);
      encoderStarted = false;
    }
  }

  void run(std::promise<bool> ready, std::string path, int fps, int bitrate, bool hevc) {
    std::thread output;
    try {
      if (openCodec(path, fps, bitrate, hevc) && openSurface()) {
        output = std::thread(&Session::drain, this, fps);
        std::lock_guard lock(gate);
        if (!failed) active = this;
      }
    } catch (const std::exception &e) {
      fail(e.what());
    }
    ready.set_value(!failed);
    if (output.joinable()) {
      feed();
      output.join();
    }
    detach();
    closeSurface();
    if (encoderStarted) check(OH_VideoEncoder_Stop(encoder), "Stop video encoder");
    if (window) OH_NativeWindow_DestroyNativeWindow(window);
    if (encoder) OH_VideoEncoder_Destroy(encoder);
    bool finalized = false;
    if (muxerStarted) {
      finalized = OH_AVMuxer_Stop(muxer) == 0;
      if (!finalized) fail("Finalize MP4");
    }
    if (muxer) OH_AVMuxer_Destroy(muxer);
    if (fd >= 0) {
      if (close(fd) != 0) fail("Close recording file");
      const bool keep = samples.load() > 0 && finalized;
      if (keep) {
        if (std::rename(temporary.c_str(), path.c_str()) != 0) {
          fail(std::string("Save recording: ") + std::strerror(errno));
          unlink(temporary.c_str());
        }
      } else {
        unlink(temporary.c_str());
      }
    }
  }
};

std::mutex control;
std::unique_ptr<Session> current;
std::string lastError;
}  // namespace

void kp::dvr_screen_context(EGLContext context) {
  std::lock_guard lock(shareMutex);
  screenContext = context;
  ++generation;
  sharing = nullptr;
}

void kp::dvr_presented(VideoRenderer &renderer, const ShownCopies &copies) {
  std::unique_lock lock(shareMutex, std::try_to_lock);
  if (!lock || !sharing) return;
  bool wake = false;
  for (int i = 0; i < copies.count; ++i)
    wake |= sharing->textures.put(copies.lines[i], [&](GLuint texture, int w, int h, int lo, int hi) {
      return renderer.copy_lines(texture, w, h, lo, hi);
    });
  if (wake) sharing->queue.wake();
}

namespace harmony {
void submitRecordingFrame(const kp::Frame &frame, kp::PictureBuffer &picture, uint64_t shownId) {
  std::unique_lock lock(gate, std::try_to_lock);
  if (!lock || !active || !frame.finished() || !picture) return;
  if (picture->size() < size_t(frame.width) * frame.height * 4) return;
  active->queue.keep(frame, picture, shownId);
}

bool startRecording(const std::string &path, int width, int height, int outWidth, int outHeight,
                    int fps, int bitrate, bool hevc) {
  std::lock_guard lock(control);
  if (current && !current->stopping && !current->queue.changed && !current->failed) {
    lastError = "Recording already in progress";
    return false;
  }
  current.reset();
  lastError.clear();
  if (path.empty() || path.find('\0') != std::string::npos || width <= 0 || height <= 0 ||
      outWidth <= 0 || outHeight <= 0 || outHeight > height || fps <= 0 || bitrate <= 0) {
    lastError = "Invalid recording path or video format";
    return false;
  }
  try {
    current = std::make_unique<Session>(width, height, outWidth, outHeight);
    std::promise<bool> ready;
    auto started = ready.get_future();
    current->worker = std::thread(&Session::run, current.get(), std::move(ready), path, fps, bitrate, hevc);
    if (started.get()) return true;
    current->worker.join();
    lastError = current->error;
  } catch (const std::exception &e) {
    lastError = e.what();
  }
  current.reset();
  return false;
}

void stopRecording() {
  std::lock_guard lock(control);
  if (!current) return;
  current->detach();
  current->worker.join();
  lastError = current->error;
  current.reset();
}

bool recordingEnded() {
  std::lock_guard lock(control);
  return !current || current->failed || current->queue.changed || current->stopping;
}

std::string recordingError() {
  std::lock_guard lock(control);
  if (!current) return lastError;
  std::lock_guard errorLock(current->errorMutex);
  return current->error.empty() ? lastError : current->error;
}
}  // namespace harmony
