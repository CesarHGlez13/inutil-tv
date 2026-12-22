#ifndef INUTIX_AUDIO_H
#define INUTIX_AUDIO_H

#include <SLES/OpenSLES.h>
#include <SLES/OpenSLES_Android.h>

#include <atomic>
#include <cstddef>
#include <cstdint>
#include <vector>

namespace inutix {

/// Reproductor PCM estéreo nativo de ultra-baja latencia sobre OpenSL ES con
/// ring-buffer SPSC lock-free (funciona en Android API 24..36 sin pausas de GC).
class NativeAudioPlayer {
public:
    NativeAudioPlayer();
    ~NativeAudioPlayer();

    bool start(int sampleRateHz);
    void stop();
    void setMuted(bool muted);
    void setPaused(bool paused);

    /// Escribe `frames` fotogramas estéreo (2 * int16 por frame) desde el hilo del core.
    void writeFrames(const int16_t* stereoData, size_t frames);

private:
    static void bqCallback(SLAndroidSimpleBufferQueueItf bq, void* context);
    void fillNextBuffer();

    static constexpr size_t kNumBuffers = 2;
    static constexpr size_t kBufferFrames = 512; // ~10.6 ms a 48 kHz
    static constexpr size_t kRingCapacitySamples = 32768; // potencia de 2

    SLObjectItf engineObj_ = nullptr;
    SLEngineItf engineItf_ = nullptr;
    SLObjectItf outputMixObj_ = nullptr;
    SLObjectItf playerObj_ = nullptr;
    SLPlayItf playItf_ = nullptr;
    SLAndroidSimpleBufferQueueItf bqItf_ = nullptr;

    std::vector<int16_t> ring_;
    std::atomic<size_t> readPos_{0};
    std::atomic<size_t> writePos_{0};
    std::atomic<bool> muted_{false};
    std::atomic<bool> paused_{false};
    std::atomic<bool> running_{false};

    int16_t buffers_[kNumBuffers][kBufferFrames * 2];
    int activeBuf_ = 0;
};

} // namespace inutix

#endif // INUTIX_AUDIO_H
