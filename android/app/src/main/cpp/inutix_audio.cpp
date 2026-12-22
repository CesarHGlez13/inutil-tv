#include "inutix_audio.h"

#include <android/log.h>
#include <algorithm>
#include <cstring>

#define LOGI(...) __android_log_print(ANDROID_LOG_INFO, "InutixOboe", __VA_ARGS__)
#define LOGW(...) __android_log_print(ANDROID_LOG_WARN, "InutixOboe", __VA_ARGS__)

namespace inutix {

NativeAudioPlayer::NativeAudioPlayer()
    : ring_(kRingCapacitySamples, 0) {}

NativeAudioPlayer::~NativeAudioPlayer() {
    stop();
}

bool NativeAudioPlayer::start(int sampleRateHz) {
    stop();
    if (sampleRateHz < 8000 || sampleRateHz > 96000) {
        sampleRateHz = 44100;
    }
    sampleRateHz_ = sampleRateHz;
    readPos_.store(0, std::memory_order_relaxed);
    writePos_.store(0, std::memory_order_relaxed);

    std::lock_guard<std::mutex> lk(streamMu_);
    running_.store(true, std::memory_order_release);
    if (!openStreamLocked(sampleRateHz_)) {
        running_.store(false, std::memory_order_release);
        return false;
    }
    return true;
}

bool NativeAudioPlayer::openStreamLocked(int sampleRateHz) {
    oboe::AudioStreamBuilder builder;
    builder.setDirection(oboe::Direction::Output)
           ->setPerformanceMode(oboe::PerformanceMode::LowLatency)
           ->setSharingMode(oboe::SharingMode::Shared)
           ->setFormat(oboe::AudioFormat::I16)
           ->setChannelCount(oboe::ChannelCount::Stereo)
           ->setSampleRate(sampleRateHz)
           ->setSampleRateConversionQuality(oboe::SampleRateConversionQuality::Medium)
           ->setUsage(oboe::Usage::Game)
           ->setDataCallback(this)
           ->setErrorCallback(this);

    oboe::Result res = builder.openStream(stream_);
    if (res != oboe::Result::OK || !stream_) {
        LOGW("Oboe openStream(%d Hz) failed: %s; retrying default rate",
             sampleRateHz, oboe::convertToText(res));
        builder.setSampleRate(oboe::kUnspecified);
        res = builder.openStream(stream_);
        if (res != oboe::Result::OK || !stream_) {
            LOGW("Oboe fallback openStream failed: %s", oboe::convertToText(res));
            stream_.reset();
            return false;
        }
    }

    // Ajustar tamaño de buffer a ~2 bursts para latencia mínima sin underruns
    int32_t burst = stream_->getFramesPerBurst();
    if (burst > 0) {
        stream_->setBufferSizeInFrames(burst * 2);
    }

    res = stream_->requestStart();
    if (res != oboe::Result::OK) {
        LOGW("Oboe requestStart failed: %s", oboe::convertToText(res));
        stream_->close();
        stream_.reset();
        return false;
    }
    LOGI("Oboe started: api=%d rate=%d burst=%d",
         static_cast<int>(stream_->getAudioApi()),
         stream_->getSampleRate(),
         burst);
    return true;
}

void NativeAudioPlayer::stop() {
    running_.store(false, std::memory_order_release);
    std::lock_guard<std::mutex> lk(streamMu_);
    if (stream_) {
        stream_->requestStop();
        stream_->close();
        stream_.reset();
    }
}

void NativeAudioPlayer::setMuted(bool muted) {
    muted_.store(muted, std::memory_order_relaxed);
}

void NativeAudioPlayer::setPaused(bool paused) {
    bool prev = paused_.exchange(paused, std::memory_order_relaxed);
    if (prev && !paused) {
        readPos_.store(writePos_.load(std::memory_order_acquire), std::memory_order_release);
        ensureRunning();
    }
}

void NativeAudioPlayer::ensureRunning() {
    if (!running_.load(std::memory_order_acquire)) return;
    std::lock_guard<std::mutex> lk(streamMu_);
    if (!running_.load(std::memory_order_acquire)) return;
    if (stream_) {
        auto st = stream_->getState();
        if (st == oboe::StreamState::Started || st == oboe::StreamState::Starting) {
            return;
        }
        if (st == oboe::StreamState::Paused || st == oboe::StreamState::Stopped ||
            st == oboe::StreamState::Open) {
            if (stream_->requestStart() == oboe::Result::OK) {
                LOGI("Oboe stream resumed from state=%d", static_cast<int>(st));
                return;
            }
        }
        stream_->close();
        stream_.reset();
    }
    LOGI("Reopening Oboe stream after background/disconnect");
    openStreamLocked(sampleRateHz_);
}

void NativeAudioPlayer::writeFrames(const int16_t* stereoData, size_t frames) {
    if (!running_.load(std::memory_order_acquire) || !stereoData || frames == 0) return;
    const size_t samples = frames * 2;
    const size_t mask = kRingCapacitySamples - 1;
    size_t w = writePos_.load(std::memory_order_relaxed);
    size_t r = readPos_.load(std::memory_order_acquire);
    size_t used = w - r;
    // Evita acumular latencia de audio (>140 ms): recorta suavemente al punto medio
    constexpr size_t maxQueuedSamples = 16384;
    if (used + samples >= maxQueuedSamples) {
        size_t drop = (used + samples) - (maxQueuedSamples / 2);
        readPos_.store(r + (drop & ~size_t(1)), std::memory_order_release);
    }
    for (size_t i = 0; i < samples; ++i) {
        ring_[(w + i) & mask] = stereoData[i];
    }
    writePos_.store(w + samples, std::memory_order_release);
}

oboe::DataCallbackResult NativeAudioPlayer::onAudioReady(oboe::AudioStream*,
                                                         void* audioData,
                                                         int32_t numFrames) {
    auto* dst = static_cast<int16_t*>(audioData);
    const size_t needed = static_cast<size_t>(numFrames) * 2;

    if (!running_.load(std::memory_order_acquire) ||
        muted_.load(std::memory_order_relaxed) ||
        paused_.load(std::memory_order_relaxed)) {
        std::memset(dst, 0, needed * sizeof(int16_t));
        readPos_.store(writePos_.load(std::memory_order_acquire), std::memory_order_release);
        return oboe::DataCallbackResult::Continue;
    }

    size_t r = readPos_.load(std::memory_order_relaxed);
    size_t w = writePos_.load(std::memory_order_acquire);
    size_t avail = w - r;
    size_t toCopy = std::min(avail, needed);
    const size_t mask = kRingCapacitySamples - 1;
    for (size_t i = 0; i < toCopy; ++i) {
        dst[i] = ring_[(r + i) & mask];
    }
    if (toCopy < needed) {
        std::memset(dst + toCopy, 0, (needed - toCopy) * sizeof(int16_t));
    }
    readPos_.store(r + toCopy, std::memory_order_release);
    return oboe::DataCallbackResult::Continue;
}

void NativeAudioPlayer::onErrorAfterClose(oboe::AudioStream*, oboe::Result error) {
    if (running_.load(std::memory_order_acquire)) {
        LOGI("Oboe stream closed (err=%s); reopening stream", oboe::convertToText(error));
        std::lock_guard<std::mutex> lk(streamMu_);
        if (running_.load(std::memory_order_acquire)) {
            stream_.reset();
            openStreamLocked(sampleRateHz_);
        }
    }
}

} // namespace inutix
