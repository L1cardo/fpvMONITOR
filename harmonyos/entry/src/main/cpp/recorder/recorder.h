#pragma once

#include <cstdint>
#include <string>

#include "video.h"

namespace harmony {
// Use the decoder's picture dimensions, nominal frames/s and bitrate in bits/s.
bool startRecording(const std::string &path, int width, int height, int outWidth, int outHeight,
                    int fps, int bitrate, bool hevc, bool mic);
// Radio's PictureKeeper, on the decode thread after Screen::post returns shownId.
void submitRecordingFrame(const kp::Frame &frame, kp::PictureBuffer &picture, uint64_t shownId);
// Detach the decoder, drain queued pictures and finish the MP4 before returning.
void stopRecording();
bool recordingEnded();
std::string recordingError();
bool recordingMicFailed();
}  // namespace harmony
