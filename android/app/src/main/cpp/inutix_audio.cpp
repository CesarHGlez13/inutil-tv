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
        sampleRateHz = 48000;
    }
    // Alinear tasas casi-nativas (ej. Neo Geo 47995 Hz / CPS 47994 Hz) exactamente a 48000 Hz
    // o 44100 Hz para mantener AAudio en FastPath/MMAP sin remuestreo software costoso.
    if (sampleRateHz >= 47200 && sampleRateHz <= 48800) {
        sampleRateHz = 48000;
    } else if (sampleRateHz >= 43700 && sampleRateHz <= 44500) {
        sampleRateHz = 44100;
    }
    sampleRateHz_ = sampleRateHz;
    readPos_.store(0, std::memory_order_relaxed);
    writePos_.store(0, std::memory_order_relaxed);
    underrunFlag_.store(false, std::memory_order_relaxed);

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

void NativeAudioPlayer::setMaxQueuedSamples(size_t maxSamples) {
    const size_t clamped = std::clamp<size_t>(maxSamples, 2048u, 32768u) & ~size_t(1);
    maxQueuedSamples_.store(clamped, std::memory_order_relaxed);
}

unsigned NativeAudioPlayer::fillPercent() const {
    const size_t w = writePos_.load(std::memory_order_acquire);
    const size_t r = readPos_.load(std::memory_order_acquire);
    const size_t used = w - r;
    const size_t cap = std::max<size_t>(maxQueuedSamples_.load(std::memory_order_relaxed), 2048u);
    const size_t pct = (used * 100u) / cap;
    return static_cast<unsigned>(std::min<size_t>(pct, 100u));
}

bool NativeAudioPlayer::consumeUnderrunFlag() {
    return underrunFlag_.exchange(false, std::memory_order_acq_rel);
}

void NativeAudioPlayer::writeFrames(const int16_t* stereoData, size_t frames) {
    if (!running_.load(std::memory_order_acquire) || !stereoData || frames == 0) return;
    const size_t samples = frames * 2;
    const size_t mask = kRingCapacitySamples - 1;
    size_t w = writePos_.load(std::memory_order_relaxed);
    size_t r = readPos_.load(std::memory_order_acquire);
    size_t used = w - r;
    // Evita acumular latencia de audio: recorta al punto medio (~32 ms arcade / ~42 ms 3D)
    const size_t maxQueuedSamples = maxQueuedSamples_.load(std::memory_order_relaxed);
    if (used + samples >= maxQueuedSamples) {
        size_t drop = (used + samples) - (maxQueuedSamples / 2);
        readPos_.store(r + (drop & ~size_t(1)), std::memory_order_release);
    }
    const size_t startIdx = w & mask;
    const size_t firstPart = std::min(samples, kRingCapacitySamples - startIdx);
    std::memcpy(ring_.data() + startIdx, stereoData, firstPart * sizeof(int16_t));
    if (samples > firstPart) {
        std::memcpy(ring_.data(), stereoData + firstPart, (samples - firstPart) * sizeof(int16_t));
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
    if (toCopy > 0) {
        const size_t startIdx = r & mask;
        const size_t firstPart = std::min(toCopy, kRingCapacitySamples - startIdx);
        std::memcpy(dst, ring_.data() + startIdx, firstPart * sizeof(int16_t));
        if (toCopy > firstPart) {
            std::memcpy(dst + firstPart, ring_.data(), (toCopy - firstPart) * sizeof(int16_t));
        }
    }
    if (toCopy < needed) {
        std::memset(dst + toCopy, 0, (needed - toCopy) * sizeof(int16_t));
        underrunFlag_.store(true, std::memory_order_relaxed);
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
