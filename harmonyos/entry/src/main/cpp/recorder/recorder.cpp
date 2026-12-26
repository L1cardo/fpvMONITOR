#include "recorder.h"

#include "dvr_queue.h"
#include "dvr_resample.h"
#include "dvr_share.h"
#include "video_renderer.h"

#include <EGL/eglext.h>
#include <multimedia/player_framework/native_avbuffer.h>
#include <multimedia/player_framework/native_avcodec_audiocodec.h>
#include <multimedia/player_framework/native_avcodec_videoencoder.h>
#include <multimedia/player_framework/native_avmuxer.h>
#include <native_window/external_window.h>
#include <ohaudio/native_audiocapturer.h>
#include <ohaudio/native_audiostreambuilder.h>
#include <ohaudio/native_audiostream_base.h>
#include <sys/statvfs.h>
#include <unistd.h>

#include <algorithm>
#include <atomic>
#include <cerrno>
#include <chrono>
#include <condition_variable>
#include <ctime>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <deque>
#include <future>
#include <memory>
#include <mutex>
#include <thread>

namespace {
using Clock = std::chrono::steady_clock;
using namespace std::chrono_literals;

constexpr int kMicRate = 48000;
constexpr int kMicBlock = 1024;
constexpr int kMicBitrate = 96000;
constexpr int64_t kMicJumpNs = 40000000;
constexpr size_t kSoundMost = 30 * kMicRate / kMicBlock;

int64_t micLengthNs(int64_t samples) { return samples * 1000000000LL / kMicRate; }

int64_t steadyNs() {
  return std::chrono::duration_cast<std::chrono::nanoseconds>(Clock::now().time_since_epoch()).count();
}

struct SoundClock {
  std::atomic<int64_t> aheadNs{0};

  void heard(int64_t countedNs, int64_t atNs) {
    const int64_t step = micLengthNs(kMicBlock) / 1000;
    const int64_t ahead = aheadNs.load();
    const int64_t off = atNs - countedNs - ahead;
    aheadNs.store(ahead + (off > kMicJumpNs ? off : std::clamp(off, -step, step)));
  }
};

struct PcmBlock {
  std::vector<uint8_t> data;
  int64_t ptsUs = 0;
};

struct SoundFrame {
  std::vector<uint8_t> data;
  int64_t atUs = 0;
};

class MicSound {
public:
  ~MicSound() { close(); }

  static std::unique_ptr<MicSound> start() {
    auto sound = std::unique_ptr<MicSound>(new MicSound());
    if (!sound->open()) {
      sound->close();
      return nullptr;
    }
    return sound;
  }

  bool failed() const { return failed_.load(); }

  bool ready() {
    std::unique_lock lock(m_);
    frameCv_.wait_for(lock, std::chrono::milliseconds(2000),
                      [this] { return !waiting_.empty() || failed_.load() || !listening_.load(); });
    return !failed_.load() && !waiting_.empty();
  }

  void setOrigin(int64_t ns) {
    std::lock_guard lock(m_);
    originUs_ = ns / 1000;
  }

  bool joinTo(OH_AVMuxer *muxer, int32_t *track) {
    if (!codec_ || failed_.load()) return false;
    OH_AVFormat *format = OH_AudioCodec_GetOutputDescription(codec_);
    OH_AVErrCode rc = AV_ERR_INVALID_VAL;
    if (format) {
      rc = OH_AVMuxer_AddTrack(muxer, track, format);
      OH_AVFormat_Destroy(format);
    }
    if (rc != AV_ERR_OK) {
      OH_AVFormat *fallback = OH_AVFormat_CreateAudioFormat(OH_AVCODEC_MIMETYPE_AUDIO_AAC, kMicRate, 1);
      if (!fallback) return false;
      OH_AVFormat_SetIntValue(fallback, OH_MD_KEY_AAC_IS_ADTS, 0);
      OH_AVFormat_SetLongValue(fallback, OH_MD_KEY_BITRATE, kMicBitrate);
      rc = OH_AVMuxer_AddTrack(muxer, track, fallback);
      OH_AVFormat_Destroy(fallback);
    }
    return rc == AV_ERR_OK;
  }

  template <typename Write>
  void upTo(int64_t pictureUs, Write &&write) {
    std::lock_guard lock(m_);
    if (originUs_ <= 0 || waiting_.empty()) return;
    if (startUs_ < 0) startUs_ = pictureUs;
    while (waiting_.size() > 1 && waiting_[1].atUs - originUs_ <= startUs_) waiting_.pop_front();
    while (waiting_.size() > 1 && waiting_[0].atUs - originUs_ <= pictureUs) writeNextLocked(write);
  }

  template <typename Write>
  void end(int64_t pictureUs, Write &&write) {
    std::lock_guard lock(m_);
    if (originUs_ <= 0 || waiting_.empty()) return;
    if (waiting_[0].atUs - originUs_ <= pictureUs || writtenUs_ < 0) writeNextLocked(write);
  }

  void close() {
    if (capturer_) {
      OH_AudioCapturer_Stop(capturer_);
      OH_AudioCapturer_Release(capturer_);
      capturer_ = nullptr;
    }
    if (builder_) {
      OH_AudioStreamBuilder_Destroy(builder_);
      builder_ = nullptr;
    }
    listening_.store(false);
    pcmCv_.notify_all();
    if (worker_.joinable()) worker_.join();
    if (codec_) {
      OH_AudioCodec_Stop(codec_);
      OH_AudioCodec_Destroy(codec_);
      codec_ = nullptr;
    }
  }

private:
  MicSound() = default;

  static void onRead(OH_AudioCapturer *capturer, void *userData, void *audioData, int32_t audioDataSize) {
    static_cast<MicSound *>(userData)->read(capturer, audioData, audioDataSize);
  }

  static void onError(OH_AudioCapturer *, void *userData, OH_AudioStream_Result) {
    static_cast<MicSound *>(userData)->fail();
  }

  void read(OH_AudioCapturer *capturer, void *audioData, int32_t audioDataSize) {
    if (!listening_.load() || !audioData || audioDataSize <= 0) return;
    const int32_t samples = audioDataSize / 2;
    const int64_t came = steadyNs() - micLengthNs(samples);
    int64_t at = came;
    int64_t framePos = 0, stampNs = 0;
    if (capturer && OH_AudioCapturer_GetTimestamp(capturer, CLOCK_MONOTONIC, &framePos, &stampNs) ==
                         AUDIOSTREAM_SUCCESS) {
      at = std::min(came, stampNs + micLengthNs(heard_ - framePos));
    }
    const int64_t counted = micLengthNs(heard_);
    clock_.heard(counted, at);
    heard_ += samples;
    PcmBlock block;
    block.ptsUs = counted / 1000;
    block.data.resize(static_cast<size_t>(audioDataSize));
    std::memcpy(block.data.data(), audioData, static_cast<size_t>(audioDataSize));
    {
      std::lock_guard lock(m_);
      if (pcm_.size() >= 200) pcm_.pop_front();
      pcm_.push_back(std::move(block));
    }
    pcmCv_.notify_one();
  }

  bool open() {
    OH_AVFormat *format = OH_AVFormat_CreateAudioFormat(OH_AVCODEC_MIMETYPE_AUDIO_AAC, kMicRate, 1);
    if (!format) return false;
    const bool configured =
        OH_AVFormat_SetLongValue(format, OH_MD_KEY_BITRATE, kMicBitrate) &&
        OH_AVFormat_SetIntValue(format, OH_MD_KEY_PROFILE, AAC_PROFILE_LC) &&
        OH_AVFormat_SetIntValue(format, OH_MD_KEY_AUDIO_SAMPLE_FORMAT, SAMPLE_S16LE) &&
        OH_AVFormat_SetIntValue(format, OH_MD_KEY_ENABLE_SYNC_MODE, 1);
    codec_ = OH_AudioCodec_CreateByMime(OH_AVCODEC_MIMETYPE_AUDIO_AAC, true);
    if (!configured || !codec_) {
      OH_AVFormat_Destroy(format);
      return false;
    }
    const bool prepared = OH_AudioCodec_Configure(codec_, format) == AV_ERR_OK &&
                          OH_AudioCodec_Prepare(codec_) == AV_ERR_OK &&
                          OH_AudioCodec_Start(codec_) == AV_ERR_OK;
    OH_AVFormat_Destroy(format);
    if (!prepared) return false;

    if (OH_AudioStreamBuilder_Create(&builder_, AUDIOSTREAM_TYPE_CAPTURER) != AUDIOSTREAM_SUCCESS) return false;
    OH_AudioStreamBuilder_SetSamplingRate(builder_, kMicRate);
    OH_AudioStreamBuilder_SetChannelCount(builder_, 1);
    OH_AudioStreamBuilder_SetSampleFormat(builder_, AUDIOSTREAM_SAMPLE_S16LE);
    OH_AudioStreamBuilder_SetEncodingType(builder_, AUDIOSTREAM_ENCODING_TYPE_RAW);
    OH_AudioStreamBuilder_SetCapturerInfo(builder_, AUDIOSTREAM_SOURCE_TYPE_MIC);
    OH_AudioStreamBuilder_SetFrameSizeInCallback(builder_, kMicBlock);
    if (OH_AudioStreamBuilder_SetCapturerReadDataCallback(builder_, onRead, this) != AUDIOSTREAM_SUCCESS)
      return false;
    OH_AudioStreamBuilder_SetCapturerErrorCallback(builder_, onError, this);
    if (OH_AudioStreamBuilder_GenerateCapturer(builder_, &capturer_) != AUDIOSTREAM_SUCCESS || !capturer_) return false;
    listening_.store(true);
    if (OH_AudioCapturer_Start(capturer_) != AUDIOSTREAM_SUCCESS) {
      listening_.store(false);
      return false;
    }
    worker_ = std::thread([this] { loop(); });
    return true;
  }

  template <typename Write>
  void writeNextLocked(Write &write) {
    SoundFrame frame = std::move(waiting_.front());
    waiting_.pop_front();
    const int64_t atUs = frame.atUs - originUs_;
    writtenUs_ = std::max(atUs, std::max(startUs_, writtenUs_ + 1));
    write(frame.data, writtenUs_);
  }

  void fail() {
    if (!failed_.exchange(true)) {
      listening_.store(false);
      pcmCv_.notify_all();
      frameCv_.notify_all();
    }
  }

  void loop() {
    std::vector<uint8_t> pending;
    int64_t pendingPtsUs = 0;
    constexpr int32_t kBlockBytes = kMicBlock * 2;
    int flushTries = 0;
    for (;;) {
      bool pcmEmpty = true;
      {
        std::unique_lock lock(m_);
        if (pcm_.empty() && listening_.load()) {
          pcmCv_.wait_for(lock, std::chrono::milliseconds(20),
                          [this] { return !pcm_.empty() || !listening_.load(); });
        }
        if (!pcm_.empty()) {
          PcmBlock block = std::move(pcm_.front());
          pcm_.pop_front();
          if (pending.empty()) pendingPtsUs = block.ptsUs;
          pending.insert(pending.end(), block.data.begin(), block.data.end());
          const size_t most = static_cast<size_t>(kMicBlock * 2) * 50;
          if (pending.size() > most) {
            const size_t drop = pending.size() - most;
            pending.erase(pending.begin(), pending.begin() + drop);
            pendingPtsUs += static_cast<int64_t>(drop) * 1000000LL / (2 * kMicRate);
          }
        }
        pcmEmpty = pcm_.empty();
      }

      const bool stopping = !listening_.load() && pcmEmpty;
      bool fed = false;
      while (!pending.empty() && (pending.size() >= static_cast<size_t>(kBlockBytes) || stopping)) {
        uint32_t index = 0;
        if (OH_AudioCodec_QueryInputBuffer(codec_, &index, 0) != AV_ERR_OK) break;
        OH_AVBuffer *buffer = OH_AudioCodec_GetInputBuffer(codec_, index);
        if (!buffer) break;
        const int32_t capacity = OH_AVBuffer_GetCapacity(buffer);
        if (capacity <= 0) break;
        const int32_t n = static_cast<int32_t>(
            std::min<size_t>(pending.size(), std::min<size_t>(static_cast<size_t>(capacity), kBlockBytes)));
        std::memcpy(OH_AVBuffer_GetAddr(buffer), pending.data(), static_cast<size_t>(n));
        OH_AVCodecBufferAttr attr{};
        attr.offset = 0;
        attr.size = n;
        attr.pts = pendingPtsUs;
        attr.flags = AVCODEC_BUFFER_FLAGS_NONE;
        if (OH_AVBuffer_SetBufferAttr(buffer, &attr) != AV_ERR_OK ||
            OH_AudioCodec_PushInputBuffer(codec_, index) != AV_ERR_OK) {
          fail();
          return;
        }
        pending.erase(pending.begin(), pending.begin() + n);
        pendingPtsUs += static_cast<int64_t>(n) * 1000000LL / (2 * kMicRate);
        fed = true;
      }
      if (!fed && !pending.empty() && listening_.load()) std::this_thread::sleep_for(2ms);

      for (;;) {
        uint32_t index = 0;
        if (OH_AudioCodec_QueryOutputBuffer(codec_, &index, 0) != AV_ERR_OK) break;
        OH_AVBuffer *buffer = OH_AudioCodec_GetOutputBuffer(codec_, index);
        OH_AVCodecBufferAttr attr{};
        if (buffer && OH_AVBuffer_GetBufferAttr(buffer, &attr) == AV_ERR_OK && attr.size > 0 &&
            (attr.flags & AVCODEC_BUFFER_FLAGS_CODEC_DATA) == 0) {
          SoundFrame frame;
          frame.data.resize(static_cast<size_t>(attr.size));
          std::memcpy(frame.data.data(), OH_AVBuffer_GetAddr(buffer), static_cast<size_t>(attr.size));
          frame.atUs = attr.pts + clock_.aheadNs.load() / 1000;
          {
            std::lock_guard lock(m_);
            waiting_.push_back(std::move(frame));
            if (waiting_.size() > kSoundMost) waiting_.pop_front();
          }
          frameCv_.notify_all();
        }
        OH_AudioCodec_FreeOutputBuffer(codec_, index);
      }

      if (stopping && pending.empty()) break;
      if (stopping && !fed) {
        if (++flushTries > 100) break;
        std::this_thread::sleep_for(5ms);
      } else {
        flushTries = 0;
      }
    }
  }

  std::mutex m_;
  std::condition_variable pcmCv_, frameCv_;
  std::deque<PcmBlock> pcm_;
  std::deque<SoundFrame> waiting_;
  int64_t originUs_ = 0, startUs_ = -1, writtenUs_ = -1;
  int64_t heard_ = 0;
  SoundClock clock_;
  std::atomic<bool> listening_{false}, failed_{false};
  OH_AVCodec *codec_ = nullptr;
  OH_AudioStreamBuilder *builder_ = nullptr;
  OH_AudioCapturer *capturer_ = nullptr;
  std::thread worker_;
};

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
  int32_t audioTrack = -1;
  bool encoderStarted = false, muxerStarted = false;
  int fd = -1;
  std::string temporary;
  std::unique_ptr<MicSound> mic;
  std::atomic<bool> micFailed{false};
  std::atomic<int64_t> originUs{0};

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

    if (mic && !mic->ready()) {
      KP_LOGW("DVR: microphone did not start; recording without sound");
      mic->close();
      mic.reset();
      micFailed = true;
    }

    // Publish only a finalized clip, including when another attempt already used this path.
    temporary = path + ".XXXXXX";
    fd = mkstemp(temporary.data());
    if (fd < 0) return fail(std::string("Create recording file: ") + std::strerror(errno));
    muxer = OH_AVMuxer_Create(fd, AV_OUTPUT_FORMAT_MPEG_4);
    if (!muxer) return fail("Cannot create MP4 muxer");
    if (!check(OH_AVMuxer_AddTrack(muxer, &track, format.get()), "Add MP4 video track")) return false;
    if (mic) {
      if (!mic->joinTo(muxer, &audioTrack)) {
        KP_LOGW("DVR: cannot add microphone track; recording without sound");
        mic->close();
        mic.reset();
        micFailed = true;
        audioTrack = -1;
      } else {
        KP_LOGI("DVR: microphone track added");
      }
    }
    if (!check(OH_AVMuxer_Start(muxer), "Start MP4 muxer")) return false;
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
      if (firstNs < 0) {
        firstNs = picture->captured_ns;
        originUs = firstNs / 1000;
        if (mic) mic->setOrigin(firstNs);
      }
      lastNs = lastNs <= 0 ? picture->captured_ns : std::max(lastNs + 1000, picture->captured_ns);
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
    auto writeAudio = [this](const std::vector<uint8_t> &data, int64_t us) {
      if (!muxer || audioTrack < 0 || data.empty()) return;
      const int32_t need = static_cast<int32_t>(data.size());
      OH_AVBuffer *buffer = OH_AVBuffer_Create(need);
      if (!buffer) {
        micFailed = true;
        audioTrack = -1;
        return;
      }
      std::memcpy(OH_AVBuffer_GetAddr(buffer), data.data(), data.size());
      OH_AVCodecBufferAttr attr{};
      attr.offset = 0;
      attr.size = need;
      attr.pts = us;
      attr.flags = AVCODEC_BUFFER_FLAGS_SYNC_FRAME;
      if (OH_AVBuffer_SetBufferAttr(buffer, &attr) != AV_ERR_OK ||
          OH_AVMuxer_WriteSampleBuffer(muxer, static_cast<uint32_t>(audioTrack), buffer) != AV_ERR_OK) {
        KP_LOGW("DVR: cannot write microphone audio");
        micFailed = true;
        audioTrack = -1;
      }
      OH_AVBuffer_Destroy(buffer);
    };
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
      if (mic && lastUs >= 0) mic->upTo(lastUs, writeAudio);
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
          const int64_t origin = originUs.load() > 0 ? originUs.load() : firstUs;
          attr.pts -= origin;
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
    if (!failed && mic && lastUs >= 0) mic->end(lastUs, writeAudio);
    if (mic && mic->failed()) micFailed = true;
  }

  void run(std::promise<bool> ready, std::string path, int fps, int bitrate, bool hevc, bool micWanted) {
    if (micWanted) {
      mic = MicSound::start();
      if (!mic) {
        KP_LOGW("DVR: microphone unavailable; recording without sound");
        micFailed = true;
      }
    }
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
    if (mic) {
      if (mic->failed()) micFailed = true;
      mic->close();
      mic.reset();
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
bool lastMicFailed = false;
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
                    int fps, int bitrate, bool hevc, bool mic) {
  std::lock_guard lock(control);
  if (current && !current->stopping && !current->queue.changed && !current->failed) {
    lastError = "Recording already in progress";
    return false;
  }
  current.reset();
  lastError.clear();
  lastMicFailed = false;
  if (path.empty() || path.find('\0') != std::string::npos || width <= 0 || height <= 0 ||
      outWidth <= 0 || outHeight <= 0 || outHeight > height || fps <= 0 || bitrate <= 0) {
    lastError = "Invalid recording path or video format";
    return false;
  }
  try {
    current = std::make_unique<Session>(width, height, outWidth, outHeight);
    std::promise<bool> ready;
    auto started = ready.get_future();
    current->worker = std::thread(&Session::run, current.get(), std::move(ready), path, fps, bitrate, hevc, mic);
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
  lastMicFailed = current->micFailed.load() || (current->mic && current->mic->failed());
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

bool recordingMicFailed() {
  std::lock_guard lock(control);
  if (!current) return lastMicFailed;
  return current->micFailed.load() || (current->mic && current->mic->failed());
}
}  // namespace harmony
