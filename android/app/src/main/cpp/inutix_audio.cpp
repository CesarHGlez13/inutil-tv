#include "inutix_audio.h"

#include <android/log.h>
#include <algorithm>
#include <cstring>

#define LOGI(...) __android_log_print(ANDROID_LOG_INFO, "InutixAudio", __VA_ARGS__)
#define LOGW(...) __android_log_print(ANDROID_LOG_WARN, "InutixAudio", __VA_ARGS__)

namespace inutix {

NativeAudioPlayer::NativeAudioPlayer()
    : ring_(kRingCapacitySamples, 0) {
    std::memset(buffers_, 0, sizeof(buffers_));
}

NativeAudioPlayer::~NativeAudioPlayer() {
    stop();
}

static SLuint32 toSlSampleRateMilliHz(int hz) {
    // OpenSL ES espera milliHz (ej. 44100 -> 44100000). Aceptamos rangos estándar
    // o el exacto del núcleo Libretro (SNES 32040 Hz, GBA 32768 Hz, PS1 44100 Hz).
    if (hz < 8000) hz = 44100;
    if (hz > 96000) hz = 48000;
    return static_cast<SLuint32>(hz) * 1000u;
}

bool NativeAudioPlayer::start(int sampleRateHz) {
    stop();
    readPos_.store(0, std::memory_order_relaxed);
    writePos_.store(0, std::memory_order_relaxed);
    std::memset(buffers_, 0, sizeof(buffers_));

    SLresult res = slCreateEngine(&engineObj_, 0, nullptr, 0, nullptr, nullptr);
    if (res != SL_RESULT_SUCCESS) return false;
    res = (*engineObj_)->Realize(engineObj_, SL_BOOLEAN_FALSE);
    if (res != SL_RESULT_SUCCESS) { stop(); return false; }
    res = (*engineObj_)->GetInterface(engineObj_, SL_IID_ENGINE, &engineItf_);
    if (res != SL_RESULT_SUCCESS) { stop(); return false; }

    res = (*engineItf_)->CreateOutputMix(engineItf_, &outputMixObj_, 0, nullptr, nullptr);
    if (res != SL_RESULT_SUCCESS) { stop(); return false; }
    res = (*outputMixObj_)->Realize(outputMixObj_, SL_BOOLEAN_FALSE);
    if (res != SL_RESULT_SUCCESS) { stop(); return false; }

    SLDataLocator_AndroidSimpleBufferQueue locBufq = {
        SL_DATALOCATOR_ANDROIDSIMPLEBUFFERQUEUE,
        static_cast<SLuint32>(kNumBuffers)
    };
    SLDataFormat_PCM formatPcm = {
        SL_DATAFORMAT_PCM,
        2,
        toSlSampleRateMilliHz(sampleRateHz),
        SL_PCMSAMPLEFORMAT_FIXED_16,
        SL_PCMSAMPLEFORMAT_FIXED_16,
        SL_SPEAKER_FRONT_LEFT | SL_SPEAKER_FRONT_RIGHT,
        SL_BYTEORDER_LITTLEENDIAN
    };
    SLDataSource audioSrc = { &locBufq, &formatPcm };
    SLDataLocator_OutputMix locOutmix = { SL_DATALOCATOR_OUTPUTMIX, outputMixObj_ };
    SLDataSink audioSnk = { &locOutmix, nullptr };

    const SLInterfaceID ids[1] = { SL_IID_BUFFERQUEUE };
    const SLboolean req[1] = { SL_BOOLEAN_TRUE };
    res = (*engineItf_)->CreateAudioPlayer(engineItf_, &playerObj_, &audioSrc, &audioSnk, 1, ids, req);
    if (res != SL_RESULT_SUCCESS) {
        // Reintento seguro a 44100 Hz si el HAL rechaza frecuencias no estándar (ej. 32040 Hz)
        formatPcm.samplesPerSec = SL_SAMPLINGRATE_44_1;
        res = (*engineItf_)->CreateAudioPlayer(engineItf_, &playerObj_, &audioSrc, &audioSnk, 1, ids, req);
        if (res != SL_RESULT_SUCCESS) {
            LOGW("CreateAudioPlayer failed: %u", res);
            stop();
            return false;
        }
    }

    res = (*playerObj_)->Realize(playerObj_, SL_BOOLEAN_FALSE);
    if (res != SL_RESULT_SUCCESS) { stop(); return false; }
    res = (*playerObj_)->GetInterface(playerObj_, SL_IID_PLAY, &playItf_);
    if (res != SL_RESULT_SUCCESS) { stop(); return false; }
    res = (*playerObj_)->GetInterface(playerObj_, SL_IID_BUFFERQUEUE, &bqItf_);
    if (res != SL_RESULT_SUCCESS) { stop(); return false; }

    res = (*bqItf_)->RegisterCallback(bqItf_, bqCallback, this);
    if (res != SL_RESULT_SUCCESS) { stop(); return false; }

    running_.store(true, std::memory_order_release);
    res = (*playItf_)->SetPlayState(playItf_, SL_PLAYSTATE_PLAYING);
    if (res != SL_RESULT_SUCCESS) { stop(); return false; }

    // Pre-encolar buffers de silencio iniciales para arrancar el callback
    for (size_t i = 0; i < kNumBuffers; ++i) {
        (*bqItf_)->Enqueue(bqItf_, buffers_[i], sizeof(buffers_[i]));
    }
    LOGI("OpenSL ES audio started at %d Hz", sampleRateHz);
    return true;
}

void NativeAudioPlayer::stop() {
    running_.store(false, std::memory_order_release);
    if (playItf_) {
        (*playItf_)->SetPlayState(playItf_, SL_PLAYSTATE_STOPPED);
    }
    if (bqItf_) {
        (*bqItf_)->Clear(bqItf_);
    }
    if (playerObj_) {
        (*playerObj_)->Destroy(playerObj_);
        playerObj_ = nullptr;
        playItf_ = nullptr;
        bqItf_ = nullptr;
    }
    if (outputMixObj_) {
        (*outputMixObj_)->Destroy(outputMixObj_);
        outputMixObj_ = nullptr;
    }
    if (engineObj_) {
        (*engineObj_)->Destroy(engineObj_);
        engineObj_ = nullptr;
        engineItf_ = nullptr;
    }
}

void NativeAudioPlayer::setMuted(bool muted) {
    muted_.store(muted, std::memory_order_relaxed);
}

void NativeAudioPlayer::setPaused(bool paused) {
    paused_.store(paused, std::memory_order_relaxed);
}

void NativeAudioPlayer::writeFrames(const int16_t* stereoData, size_t frames) {
    if (!running_.load(std::memory_order_acquire) || !stereoData || frames == 0) return;
    const size_t samples = frames * 2;
    const size_t mask = kRingCapacitySamples - 1;
    size_t w = writePos_.load(std::memory_order_relaxed);
    size_t r = readPos_.load(std::memory_order_acquire);
    size_t used = w - r;
    if (used + samples >= kRingCapacitySamples - 4) {
        // Evita acumular latencia de audio si el productor va más rápido: avanza r
        size_t drop = (used + samples) - (kRingCapacitySamples / 2);
        readPos_.store(r + (drop & ~size_t(1)), std::memory_order_release);
    }
    for (size_t i = 0; i < samples; ++i) {
        ring_[(w + i) & mask] = stereoData[i];
    }
    writePos_.store(w + samples, std::memory_order_release);
}

void NativeAudioPlayer::bqCallback(SLAndroidSimpleBufferQueueItf, void* context) {
    auto* self = static_cast<NativeAudioPlayer*>(context);
    if (self && self->running_.load(std::memory_order_acquire)) {
        self->fillNextBuffer();
    }
}

void NativeAudioPlayer::fillNextBuffer() {
    int16_t* dst = buffers_[activeBuf_];
    activeBuf_ = (activeBuf_ + 1) % kNumBuffers;
    constexpr size_t needed = kBufferFrames * 2;

    if (muted_.load(std::memory_order_relaxed) || paused_.load(std::memory_order_relaxed)) {
        std::memset(dst, 0, needed * sizeof(int16_t));
        // Drenar silenciosamente para no acumular audio viejo al despausar
        readPos_.store(writePos_.load(std::memory_order_acquire), std::memory_order_release);
    } else {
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
    }
    if (bqItf_ && running_.load(std::memory_order_acquire)) {
        (*bqItf_)->Enqueue(bqItf_, dst, needed * sizeof(int16_t));
    }
}

} // namespace inutix
