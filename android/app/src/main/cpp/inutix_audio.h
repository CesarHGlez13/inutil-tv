#ifndef INUTIX_AUDIO_H
#define INUTIX_AUDIO_H

#include <oboe/Oboe.h>

#include <atomic>
#include <cstddef>
#include <cstdint>
#include <memory>
#include <mutex>
#include <vector>

namespace inutix {

/// Motor de audio profesional de baja latencia sobre Google Oboe 1.9.3:
/// - Usa AAudio MMAP automático en Android 8.1+ (MediaTek / Xiaomi / Samsung)
///   y OpenSL ES como respaldo en Android 7.
/// - Conversión de frecuencia por hardware/Oboe (32040 Hz SNES, 32768 Hz GBA,
///   44100 Hz PSP/PS1/Arcade, 48000 Hz N64) sin crujidos ni deriva.
/// - Re-apertura automática ante conexión/desconexión de audífonos Bluetooth.
class NativeAudioPlayer : public oboe::AudioStreamDataCallback,
                          public oboe::AudioStreamErrorCallback {
public:
    NativeAudioPlayer();
    ~NativeAudioPlayer() override;

    bool start(int sampleRateHz);
    void stop();
    void setMuted(bool muted);
    void setPaused(bool paused);
    /// Verifica y reactiva el stream Oboe al volver de segundo plano en Android/MIUI.
    void ensureRunning();

    /// Escribe `frames` fotogramas estéreo (2 * int16 por frame) desde el hilo del core.
    void writeFrames(const int16_t* stereoData, size_t frames);

    oboe::DataCallbackResult onAudioReady(oboe::AudioStream* stream,
                                          void* audioData,
                                          int32_t numFrames) override;

    void onErrorAfterClose(oboe::AudioStream* stream, oboe::Result error) override;

private:
    bool openStreamLocked(int sampleRateHz);

    static constexpr size_t kRingCapacitySamples = 65536; // potencia de 2 (~0.7s a 44.1 kHz)

    std::mutex streamMu_;
    std::shared_ptr<oboe::AudioStream> stream_;
    int sampleRateHz_ = 44100;

    std::vector<int16_t> ring_;
    std::atomic<size_t> readPos_{0};
    std::atomic<size_t> writePos_{0};
    std::atomic<bool> muted_{false};
    std::atomic<bool> paused_{false};
    std::atomic<bool> running_{false};
};

} // namespace inutix

#endif // INUTIX_AUDIO_H
