#include "libretro.h"
#include "inutix_audio.h"
#include "inutix_rollback.h"

#include <android/log.h>
#include <android/native_window.h>
#include <android/native_window_jni.h>
#include <dlfcn.h>
#include <jni.h>

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cstdarg>
#include <cstdio>
#include <cstring>
#include <fstream>
#include <mutex>
#include <string>
#include <thread>
#include <unordered_map>
#include <vector>

#define LOGI(...) __android_log_print(ANDROID_LOG_INFO, "InutixRetro", __VA_ARGS__)
#define LOGW(...) __android_log_print(ANDROID_LOG_WARN, "InutixRetro", __VA_ARGS__)
#define LOGE(...) __android_log_print(ANDROID_LOG_ERROR, "InutixRetro", __VA_ARGS__)

namespace {

using retro_init_t = void (*)();
using retro_deinit_t = void (*)();
using retro_api_version_t = unsigned (*)();
using retro_get_system_info_t = void (*)(struct retro_system_info*);
using retro_get_system_av_info_t = void (*)(struct retro_system_av_info*);
using retro_set_environment_t = void (*)(retro_environment_t);
using retro_set_video_refresh_t = void (*)(retro_video_refresh_t);
using retro_set_audio_sample_t = void (*)(retro_audio_sample_t);
using retro_set_audio_sample_batch_t = void (*)(retro_audio_sample_batch_t);
using retro_set_input_poll_t = void (*)(retro_input_poll_t);
using retro_set_input_state_t = void (*)(retro_input_state_t);
using retro_set_controller_port_device_t = void (*)(unsigned, unsigned);
using retro_reset_t = void (*)();
using retro_run_t = void (*)();
using retro_serialize_size_t = size_t (*)();
using retro_serialize_t = bool (*)(void*, size_t);
using retro_unserialize_t = bool (*)(const void*, size_t);
using retro_load_game_t = bool (*)(const struct retro_game_info*);
using retro_unload_game_t = void (*)();
using retro_get_memory_data_t = void* (*)(unsigned);
using retro_get_memory_size_t = size_t (*)(unsigned);

struct CoreApi {
    void* handle = nullptr;
    retro_init_t init = nullptr;
    retro_deinit_t deinit = nullptr;
    retro_api_version_t api_version = nullptr;
    retro_get_system_info_t get_system_info = nullptr;
    retro_get_system_av_info_t get_system_av_info = nullptr;
    retro_set_environment_t set_environment = nullptr;
    retro_set_video_refresh_t set_video_refresh = nullptr;
    retro_set_audio_sample_t set_audio_sample = nullptr;
    retro_set_audio_sample_batch_t set_audio_sample_batch = nullptr;
    retro_set_input_poll_t set_input_poll = nullptr;
    retro_set_input_state_t set_input_state = nullptr;
    retro_set_controller_port_device_t set_controller_port_device = nullptr;
    retro_reset_t reset = nullptr;
    retro_run_t run = nullptr;
    retro_serialize_size_t serialize_size = nullptr;
    retro_serialize_t serialize = nullptr;
    retro_unserialize_t unserialize = nullptr;
    retro_load_game_t load_game = nullptr;
    retro_unload_game_t unload_game = nullptr;
    retro_get_memory_data_t get_memory_data = nullptr;
    retro_get_memory_size_t get_memory_size = nullptr;
};

struct EngineState {
    std::mutex apiMu;
    std::mutex windowMu;
    CoreApi core;
    ANativeWindow* window = nullptr;
    inutix::NativeAudioPlayer audio;
    inutix::RollbackEngine rollback;

    std::string systemDir;
    std::string saveDir;
    std::string coreName;
    std::string sramPath;
    std::unordered_map<std::string, std::string> coreVars;
    std::vector<uint8_t> romData;
    std::vector<uint32_t> rgbaScratch;

    enum retro_pixel_format pixelFormat = RETRO_PIXEL_FORMAT_0RGB1555;
    double targetFps = 60.0;
    double sampleRate = 44100.0;
    unsigned videoWidth = 256;
    unsigned videoHeight = 224;
    float aspectRatio = 4.0f / 3.0f;

    std::atomic<uint16_t> inputMasks[4]{0, 0, 0, 0};
    std::atomic<bool> running{false};
    std::atomic<bool> paused{false};
    std::atomic<bool> muted{false};
    std::atomic<bool> fastForward{false};
    std::atomic<bool> inRollbackFrame{false};
    std::atomic<int> measuredFps{60};

    // Solicitudes seguras ejecutadas en el hilo determinista del núcleo
    std::atomic<bool> pendingReset{false};
    std::mutex stateOpMu;
    std::vector<uint8_t> pendingLoadState;
    bool hasPendingLoadState = false;
    int32_t pendingLoadFrame = -1;

    // Cola de paquetes salientes GGPO (38 bytes) para Relay WSS cuando no hay UDP directo
    std::mutex outboxMu;
    std::vector<std::vector<uint8_t>> outboxPackets;

    // Buffer de estado serializado más reciente (para envío rápido al invitado)
    std::mutex snapshotMu;
    std::vector<uint8_t> latestStateRaw;
    int32_t latestStateFrame = 0;

    std::thread emuThread;
};

EngineState gEngine;

void retroLogCb(enum retro_log_level level, const char* fmt, ...) {
    if (level == RETRO_LOG_DEBUG) return;
    va_list args;
    va_start(args, fmt);
    int prio = ANDROID_LOG_INFO;
    if (level == RETRO_LOG_WARN) prio = ANDROID_LOG_WARN;
    else if (level == RETRO_LOG_ERROR) prio = ANDROID_LOG_ERROR;
    __android_log_vprint(prio, "LibretroCore", fmt, args);
    va_end(args);
}

bool retroEnvironmentCb(unsigned cmd, void* data) {
    switch (cmd) {
        case RETRO_ENVIRONMENT_GET_LOG_INTERFACE: {
            auto* cb = static_cast<struct retro_log_callback*>(data);
            if (cb) cb->log = retroLogCb;
            return true;
        }
        case RETRO_ENVIRONMENT_SET_PIXEL_FORMAT: {
            auto fmt = *static_cast<const enum retro_pixel_format*>(data);
            if (fmt == RETRO_PIXEL_FORMAT_0RGB1555 ||
                fmt == RETRO_PIXEL_FORMAT_XRGB8888 ||
                fmt == RETRO_PIXEL_FORMAT_RGB565) {
                gEngine.pixelFormat = fmt;
                return true;
            }
            return false;
        }
        case RETRO_ENVIRONMENT_GET_CAN_DUPE: {
            if (data) *static_cast<bool*>(data) = true;
            return true;
        }
        case RETRO_ENVIRONMENT_GET_OVERSCAN: {
            if (data) *static_cast<bool*>(data) = false;
            return true;
        }
        case RETRO_ENVIRONMENT_GET_SYSTEM_DIRECTORY: {
            if (data) *static_cast<const char**>(data) = gEngine.systemDir.c_str();
            return true;
        }
        case RETRO_ENVIRONMENT_GET_SAVE_DIRECTORY: {
            if (data) *static_cast<const char**>(data) = gEngine.saveDir.c_str();
            return true;
        }
        case RETRO_ENVIRONMENT_GET_VARIABLE: {
            auto* var = static_cast<struct retro_variable*>(data);
            if (var && var->key) {
                auto it = gEngine.coreVars.find(var->key);
                if (it != gEngine.coreVars.end()) {
                    var->value = it->second.c_str();
                    return true;
                }
                var->value = nullptr;
            }
            return false;
        }
        case RETRO_ENVIRONMENT_GET_VARIABLE_UPDATE: {
            if (data) *static_cast<bool*>(data) = false;
            return true;
        }
        case RETRO_ENVIRONMENT_GET_INPUT_BITMASKS: {
            return true;
        }
        case RETRO_ENVIRONMENT_GET_FASTFORWARDING: {
            if (data) *static_cast<bool*>(data) = gEngine.fastForward.load(std::memory_order_relaxed);
            return true;
        }
        case RETRO_ENVIRONMENT_GET_AUDIO_VIDEO_ENABLE: {
            if (data) {
                int mask = gEngine.inRollbackFrame.load(std::memory_order_relaxed) ? 0 : 3;
                *static_cast<int*>(data) = mask;
            }
            return true;
        }
        case RETRO_ENVIRONMENT_SET_GEOMETRY: {
            auto* geom = static_cast<const struct retro_game_geometry*>(data);
            if (geom) {
                if (geom->base_width > 0) gEngine.videoWidth = geom->base_width;
                if (geom->base_height > 0) gEngine.videoHeight = geom->base_height;
                if (geom->aspect_ratio > 0.1f) gEngine.aspectRatio = geom->aspect_ratio;
            }
            return true;
        }
        case RETRO_ENVIRONMENT_SET_SYSTEM_AV_INFO: {
            auto* av = static_cast<const struct retro_system_av_info*>(data);
            if (av) {
                if (av->timing.fps > 20.0 && av->timing.fps < 130.0) gEngine.targetFps = av->timing.fps;
                if (av->timing.sample_rate > 8000.0) gEngine.sampleRate = av->timing.sample_rate;
                if (av->geometry.base_width > 0) gEngine.videoWidth = av->geometry.base_width;
                if (av->geometry.base_height > 0) gEngine.videoHeight = av->geometry.base_height;
                if (av->geometry.aspect_ratio > 0.1f) gEngine.aspectRatio = av->geometry.aspect_ratio;
            }
            return true;
        }
        case RETRO_ENVIRONMENT_SET_VARIABLES:
        case RETRO_ENVIRONMENT_SET_CORE_OPTIONS:
        case RETRO_ENVIRONMENT_SET_CORE_OPTIONS_INTL:
        case RETRO_ENVIRONMENT_SET_CORE_OPTIONS_V2:
        case RETRO_ENVIRONMENT_SET_CORE_OPTIONS_V2_INTL:
        case RETRO_ENVIRONMENT_SET_CORE_OPTIONS_DISPLAY:
        case RETRO_ENVIRONMENT_SET_INPUT_DESCRIPTORS:
        case RETRO_ENVIRONMENT_SET_CONTROLLER_INFO:
        case RETRO_ENVIRONMENT_SET_PERFORMANCE_LEVEL:
        case RETRO_ENVIRONMENT_SET_SERIALIZATION_QUIRKS:
        case RETRO_ENVIRONMENT_SET_SUPPORT_NO_GAME:
            return true;
        default:
            return false;
    }
}

void retroVideoRefreshCb(const void* data, unsigned width, unsigned height, size_t pitch) {
    if (!data || width == 0 || height == 0) return;
    if (gEngine.inRollbackFrame.load(std::memory_order_relaxed)) return;

    gEngine.videoWidth = width;
    gEngine.videoHeight = height;

    std::lock_guard<std::mutex> lk(gEngine.windowMu);
    if (!gEngine.window) return;

    ANativeWindow_setBuffersGeometry(
        gEngine.window,
        static_cast<int32_t>(width),
        static_cast<int32_t>(height),
        WINDOW_FORMAT_RGBA_8888);

    ANativeWindow_Buffer buf{};
    if (ANativeWindow_lock(gEngine.window, &buf, nullptr) != 0) return;

    auto* dstBase = static_cast<uint32_t*>(buf.bits);
    const int32_t dstStride = buf.stride;
    const unsigned copyW = std::min<unsigned>(width, static_cast<unsigned>(buf.width));
    const unsigned copyH = std::min<unsigned>(height, static_cast<unsigned>(buf.height));

    if (gEngine.pixelFormat == RETRO_PIXEL_FORMAT_RGB565) {
        for (unsigned y = 0; y < copyH; ++y) {
            const auto* src = reinterpret_cast<const uint16_t*>(
                static_cast<const uint8_t*>(data) + y * pitch);
            uint32_t* dst = dstBase + y * dstStride;
            for (unsigned x = 0; x < copyW; ++x) {
                uint16_t p = src[x];
                uint32_t r = ((p >> 11) & 0x1F) * 255 / 31;
                uint32_t g = ((p >> 5) & 0x3F) * 255 / 63;
                uint32_t b = (p & 0x1F) * 255 / 31;
                dst[x] = 0xFF000000u | (b << 16) | (g << 8) | r;
            }
        }
    } else if (gEngine.pixelFormat == RETRO_PIXEL_FORMAT_XRGB8888) {
        for (unsigned y = 0; y < copyH; ++y) {
            const auto* src = reinterpret_cast<const uint32_t*>(
                static_cast<const uint8_t*>(data) + y * pitch);
            uint32_t* dst = dstBase + y * dstStride;
            for (unsigned x = 0; x < copyW; ++x) {
                uint32_t p = src[x];
                uint32_t r = (p >> 16) & 0xFF;
                uint32_t g = (p >> 8) & 0xFF;
                uint32_t b = p & 0xFF;
                dst[x] = 0xFF000000u | (b << 16) | (g << 8) | r;
            }
        }
    } else {
        // RETRO_PIXEL_FORMAT_0RGB1555
        for (unsigned y = 0; y < copyH; ++y) {
            const auto* src = reinterpret_cast<const uint16_t*>(
                static_cast<const uint8_t*>(data) + y * pitch);
            uint32_t* dst = dstBase + y * dstStride;
            for (unsigned x = 0; x < copyW; ++x) {
                uint16_t p = src[x];
                uint32_t r = ((p >> 10) & 0x1F) * 255 / 31;
                uint32_t g = ((p >> 5) & 0x1F) * 255 / 31;
                uint32_t b = (p & 0x1F) * 255 / 31;
                dst[x] = 0xFF000000u | (b << 16) | (g << 8) | r;
            }
        }
    }

    ANativeWindow_unlockAndPost(gEngine.window);
}

void retroAudioSampleCb(int16_t left, int16_t right) {
    if (gEngine.inRollbackFrame.load(std::memory_order_relaxed)) return;
    int16_t frame[2] = { left, right };
    gEngine.audio.writeFrames(frame, 1);
}

size_t retroAudioSampleBatchCb(const int16_t* data, size_t frames) {
    if (!gEngine.inRollbackFrame.load(std::memory_order_relaxed) && data && frames > 0) {
        gEngine.audio.writeFrames(data, frames);
    }
    return frames;
}

void retroInputPollCb() {}

int16_t retroInputStateCb(unsigned port, unsigned device, unsigned index, unsigned id) {
    if (port >= 4) return 0;
    uint16_t mask = gEngine.rollback.isActive()
        ? gEngine.rollback.activeInputForPort(static_cast<int>(port))
        : gEngine.inputMasks[port].load(std::memory_order_relaxed);

    if (device == RETRO_DEVICE_JOYPAD) {
        if (id == RETRO_DEVICE_ID_JOYPAD_MASK) {
            return static_cast<int16_t>(mask);
        }
        if (id < 16) {
            return (mask & (1u << id)) ? 1 : 0;
        }
    }
    return 0;
}

bool serializeCoreInto(std::vector<uint8_t>& outBuf) {
    if (!gEngine.core.serialize_size || !gEngine.core.serialize) return false;
    size_t sz = gEngine.core.serialize_size();
    if (sz == 0 || sz > 16u * 1024u * 1024u) return false;
    if (outBuf.size() != sz) outBuf.resize(sz);
    return gEngine.core.serialize(outBuf.data(), sz);
}

bool unserializeCoreFrom(const uint8_t* data, size_t size) {
    if (!gEngine.core.unserialize || !data || size == 0) return false;
    return gEngine.core.unserialize(data, size);
}

void saveSramToDisk() {
    if (gEngine.sramPath.empty() || !gEngine.core.get_memory_data || !gEngine.core.get_memory_size) return;
    size_t sz = gEngine.core.get_memory_size(RETRO_MEMORY_SAVE_RAM);
    void* ptr = gEngine.core.get_memory_data(RETRO_MEMORY_SAVE_RAM);
    if (!ptr || sz == 0 || sz > 2 * 1024 * 1024) return;
    std::ofstream f(gEngine.sramPath, std::ios::binary | std::ios::trunc);
    if (f) f.write(static_cast<const char*>(ptr), static_cast<std::streamsize>(sz));
}

void loadSramFromDisk() {
    if (gEngine.sramPath.empty() || !gEngine.core.get_memory_data || !gEngine.core.get_memory_size) return;
    size_t sz = gEngine.core.get_memory_size(RETRO_MEMORY_SAVE_RAM);
    void* ptr = gEngine.core.get_memory_data(RETRO_MEMORY_SAVE_RAM);
    if (!ptr || sz == 0) return;
    std::ifstream f(gEngine.sramPath, std::ios::binary);
    if (f) f.read(static_cast<char*>(ptr), static_cast<std::streamsize>(sz));
}

void emulationLoop() {
    using namespace std::chrono;
    auto nextTick = steady_clock::now();
    auto fpsTimer = steady_clock::now();
    int framesInSec = 0;

    auto saveFn = [](std::vector<uint8_t>& outBuf) -> bool {
        return serializeCoreInto(outBuf);
    };
    auto loadFn = [](const uint8_t* data, size_t size) -> bool {
        return unserializeCoreFrom(data, size);
    };
    auto stepFn = [](bool isRollback) {
        gEngine.inRollbackFrame.store(isRollback, std::memory_order_relaxed);
        gEngine.core.run();
        gEngine.inRollbackFrame.store(false, std::memory_order_relaxed);
    };
    auto relaySendFn = [](const uint8_t* data, size_t size) {
        std::lock_guard<std::mutex> lk(gEngine.outboxMu);
        if (gEngine.outboxPackets.size() >= 16) {
            gEngine.outboxPackets.erase(gEngine.outboxPackets.begin());
        }
        gEngine.outboxPackets.emplace_back(data, data + size);
    };

    while (gEngine.running.load(std::memory_order_acquire)) {
        if (gEngine.paused.load(std::memory_order_relaxed)) {
            std::this_thread::sleep_for(milliseconds(12));
            nextTick = steady_clock::now();
            continue;
        }

        // Aplicar reset o carga de estado pendiente en el hilo determinista
        if (gEngine.pendingReset.exchange(false)) {
            if (gEngine.core.reset) gEngine.core.reset();
        }
        {
            std::vector<uint8_t> toLoad;
            int32_t loadFrame = -1;
            {
                std::lock_guard<std::mutex> lk(gEngine.stateOpMu);
                if (gEngine.hasPendingLoadState) {
                    toLoad.swap(gEngine.pendingLoadState);
                    loadFrame = gEngine.pendingLoadFrame;
                    gEngine.hasPendingLoadState = false;
                    gEngine.pendingLoadFrame = -1;
                }
            }
            if (!toLoad.empty()) {
                if (unserializeCoreFrom(toLoad.data(), toLoad.size())) {
                    if (loadFrame >= 0 && gEngine.rollback.isActive()) {
                        gEngine.rollback.resetTimelineToFrame(loadFrame, toLoad.data(), toLoad.size());
                    }
                }
            }
        }

        int extraPacingMs = 0;
        if (gEngine.rollback.isActive()) {
            int slot = gEngine.rollback.localSlot();
            uint16_t localMask = gEngine.inputMasks[slot].load(std::memory_order_relaxed);
            extraPacingMs = gEngine.rollback.stepSimulation(
                localMask, saveFn, loadFn, stepFn, relaySendFn);

            // Actualizar snapshot rápido cada 30 frames (para unirse a mitad de partida o resync)
            int32_t cf = gEngine.rollback.currentFrame();
            if (cf % 30 == 0) {
                std::vector<uint8_t> snap;
                if (serializeCoreInto(snap)) {
                    std::lock_guard<std::mutex> lk(gEngine.snapshotMu);
                    gEngine.latestStateRaw.swap(snap);
                    gEngine.latestStateFrame = cf;
                }
            }
        } else {
            gEngine.inRollbackFrame.store(false, std::memory_order_relaxed);
            gEngine.core.run();
        }

        framesInSec++;
        auto now = steady_clock::now();
        auto elapsedMs = duration_cast<milliseconds>(now - fpsTimer).count();
        if (elapsedMs >= 1000) {
            gEngine.measuredFps.store(
                static_cast<int>((framesInSec * 1000) / std::max<long long>(1, elapsedMs)),
                std::memory_order_relaxed);
            framesInSec = 0;
            fpsTimer = now;
        }

        double fps = std::clamp(gEngine.targetFps, 30.0, 120.0);
        if (gEngine.fastForward.load(std::memory_order_relaxed) && !gEngine.rollback.isActive()) {
            fps *= 2.0;
        }
        auto frameDur = microseconds(static_cast<long long>(1000000.0 / fps)) +
                        milliseconds(extraPacingMs);
        nextTick += frameDur;
        if (nextTick < now - milliseconds(50)) {
            nextTick = now;
        }
        if (nextTick > now) {
            std::this_thread::sleep_until(nextTick);
        }
    }
}

void unloadInternal() {
    gEngine.running.store(false, std::memory_order_release);
    if (gEngine.emuThread.joinable()) {
        gEngine.emuThread.join();
    }
    gEngine.rollback.stop();
    gEngine.audio.stop();

    if (gEngine.core.handle) {
        saveSramToDisk();
        if (gEngine.core.unload_game) gEngine.core.unload_game();
        if (gEngine.core.deinit) gEngine.core.deinit();
        dlclose(gEngine.core.handle);
        gEngine.core = CoreApi{};
    }
    gEngine.romData.clear();
    {
        std::lock_guard<std::mutex> lk(gEngine.outboxMu);
        gEngine.outboxPackets.clear();
    }
    {
        std::lock_guard<std::mutex> lk(gEngine.windowMu);
        if (gEngine.window) {
            ANativeWindow_release(gEngine.window);
            gEngine.window = nullptr;
        }
    }
}

template <typename T>
bool loadSym(void* handle, const char* name, T& out, bool required = true) {
    out = reinterpret_cast<T>(dlsym(handle, name));
    if (!out && required) {
        LOGE("Missing required Libretro symbol: %s", name);
        return false;
    }
    return true;
}

} // namespace

extern "C" {

JNIEXPORT jboolean JNICALL
Java_dev_cesar_tubotv_InutixRetroNative_nativeStart(
    JNIEnv* env,
    jobject,
    jstring corePathJ,
    jstring romPathJ,
    jstring systemDirJ,
    jstring saveDirJ,
    jstring sramPathJ,
    jobject surface) {
    std::lock_guard<std::mutex> apiLk(gEngine.apiMu);
    unloadInternal();

    const char* corePathC = env->GetStringUTFChars(corePathJ, nullptr);
    const char* romPathC = env->GetStringUTFChars(romPathJ, nullptr);
    const char* sysDirC = env->GetStringUTFChars(systemDirJ, nullptr);
    const char* saveDirC = env->GetStringUTFChars(saveDirJ, nullptr);
    const char* sramPathC = env->GetStringUTFChars(sramPathJ, nullptr);

    std::string corePath = corePathC ? corePathC : "";
    std::string romPath = romPathC ? romPathC : "";
    gEngine.systemDir = sysDirC ? sysDirC : "";
    gEngine.saveDir = saveDirC ? saveDirC : "";
    gEngine.sramPath = sramPathC ? sramPathC : "";

    env->ReleaseStringUTFChars(corePathJ, corePathC);
    env->ReleaseStringUTFChars(romPathJ, romPathC);
    env->ReleaseStringUTFChars(systemDirJ, sysDirC);
    env->ReleaseStringUTFChars(saveDirJ, saveDirC);
    env->ReleaseStringUTFChars(sramPathJ, sramPathC);

    // Opciones óptimas por núcleo para 60 FPS bloqueados en MediaTek y determinismo GGPO
    gEngine.coreVars.clear();
    gEngine.coreVars["pcsx_rearmed_bios"] = "auto";
    gEngine.coreVars["pcsx_rearmed_drc"] = "enabled";
    gEngine.coreVars["pcsx_rearmed_neon_interlace_enable"] = "disabled";
    gEngine.coreVars["pcsx_rearmed_dithering"] = "disabled";
    gEngine.coreVars["pcsx_rearmed_frameskip_type"] = "disabled";
    gEngine.coreVars["snes9x_frameskip"] = "disabled";
    gEngine.coreVars["mgba_frameskip"] = "0";
    gEngine.coreVars["genesis_plus_gx_blargg_ntsc_filter"] = "disabled";

    void* handle = dlopen(corePath.c_str(), RTLD_LAZY);
    if (!handle) {
        LOGE("dlopen(%s) failed: %s", corePath.c_str(), dlerror());
        return JNI_FALSE;
    }

    CoreApi api;
    api.handle = handle;
    bool ok = loadSym(handle, "retro_init", api.init) &&
              loadSym(handle, "retro_deinit", api.deinit) &&
              loadSym(handle, "retro_api_version", api.api_version) &&
              loadSym(handle, "retro_get_system_info", api.get_system_info) &&
              loadSym(handle, "retro_get_system_av_info", api.get_system_av_info) &&
              loadSym(handle, "retro_set_environment", api.set_environment) &&
              loadSym(handle, "retro_set_video_refresh", api.set_video_refresh) &&
              loadSym(handle, "retro_set_audio_sample", api.set_audio_sample) &&
              loadSym(handle, "retro_set_audio_sample_batch", api.set_audio_sample_batch) &&
              loadSym(handle, "retro_set_input_poll", api.set_input_poll) &&
              loadSym(handle, "retro_set_input_state", api.set_input_state) &&
              loadSym(handle, "retro_set_controller_port_device", api.set_controller_port_device, false) &&
              loadSym(handle, "retro_reset", api.reset) &&
              loadSym(handle, "retro_run", api.run) &&
              loadSym(handle, "retro_serialize_size", api.serialize_size) &&
              loadSym(handle, "retro_serialize", api.serialize) &&
              loadSym(handle, "retro_unserialize", api.unserialize) &&
              loadSym(handle, "retro_load_game", api.load_game) &&
              loadSym(handle, "retro_unload_game", api.unload_game) &&
              loadSym(handle, "retro_get_memory_data", api.get_memory_data, false) &&
              loadSym(handle, "retro_get_memory_size", api.get_memory_size, false);
    if (!ok) {
        dlclose(handle);
        return JNI_FALSE;
    }

    gEngine.core = api;
    gEngine.pixelFormat = RETRO_PIXEL_FORMAT_0RGB1555;
    gEngine.targetFps = 60.0;
    gEngine.sampleRate = 44100.0;
    gEngine.paused.store(false);
    gEngine.muted.store(false);
    gEngine.fastForward.store(false);
    for (int i = 0; i < 4; ++i) gEngine.inputMasks[i].store(0);

    {
        std::lock_guard<std::mutex> wlk(gEngine.windowMu);
        gEngine.window = surface ? ANativeWindow_fromSurface(env, surface) : nullptr;
    }

    api.set_environment(retroEnvironmentCb);
    api.set_video_refresh(retroVideoRefreshCb);
    api.set_audio_sample(retroAudioSampleCb);
    api.set_audio_sample_batch(retroAudioSampleBatchCb);
    api.set_input_poll(retroInputPollCb);
    api.set_input_state(retroInputStateCb);
    api.init();

    struct retro_system_info sysInfo{};
    api.get_system_info(&sysInfo);
    gEngine.coreName = sysInfo.library_name ? sysInfo.library_name : "Libretro";

    struct retro_game_info gameInfo{};
    gameInfo.path = romPath.c_str();
    if (!sysInfo.need_fullpath) {
        std::ifstream f(romPath, std::ios::binary | std::ios::ate);
        if (!f) {
            LOGE("Failed to open ROM: %s", romPath.c_str());
            unloadInternal();
            return JNI_FALSE;
        }
        auto len = f.tellg();
        if (len <= 0 || len > 128 * 1024 * 1024) {
            LOGE("Invalid ROM size: %lld", static_cast<long long>(len));
            unloadInternal();
            return JNI_FALSE;
        }
        gEngine.romData.resize(static_cast<size_t>(len));
        f.seekg(0);
        f.read(reinterpret_cast<char*>(gEngine.romData.data()), len);
        gameInfo.data = gEngine.romData.data();
        gameInfo.size = gEngine.romData.size();
    }

    if (!api.load_game(&gameInfo)) {
        LOGE("retro_load_game failed for %s (%s)", gEngine.coreName.c_str(), romPath.c_str());
        unloadInternal();
        return JNI_FALSE;
    }

    if (api.set_controller_port_device) {
        for (unsigned p = 0; p < 4; ++p) {
            api.set_controller_port_device(p, RETRO_DEVICE_JOYPAD);
        }
    }

    struct retro_system_av_info avInfo{};
    api.get_system_av_info(&avInfo);
    if (avInfo.timing.fps > 20.0 && avInfo.timing.fps < 130.0) gEngine.targetFps = avInfo.timing.fps;
    if (avInfo.timing.sample_rate > 8000.0) gEngine.sampleRate = avInfo.timing.sample_rate;
    if (avInfo.geometry.base_width > 0) gEngine.videoWidth = avInfo.geometry.base_width;
    if (avInfo.geometry.base_height > 0) gEngine.videoHeight = avInfo.geometry.base_height;
    if (avInfo.geometry.aspect_ratio > 0.1f) gEngine.aspectRatio = avInfo.geometry.aspect_ratio;

    loadSramFromDisk();
    gEngine.audio.start(static_cast<int>(gEngine.sampleRate));

    gEngine.running.store(true, std::memory_order_release);
    gEngine.emuThread = std::thread(emulationLoop);
    LOGI("Started native core %s (%ux%u @ %.2f fps, audio %.0f Hz, stateSize=%zu)",
         gEngine.coreName.c_str(), gEngine.videoWidth, gEngine.videoHeight,
         gEngine.targetFps, gEngine.sampleRate,
         api.serialize_size ? api.serialize_size() : 0);
    return JNI_TRUE;
}

JNIEXPORT void JNICALL
Java_dev_cesar_tubotv_InutixRetroNative_nativeStop(JNIEnv*, jobject) {
    std::lock_guard<std::mutex> apiLk(gEngine.apiMu);
    unloadInternal();
}

JNIEXPORT void JNICALL
Java_dev_cesar_tubotv_InutixRetroNative_nativeSetInputMask(
    JNIEnv*, jobject, jint slot, jint bitmask) {
    if (slot >= 0 && slot < 4) {
        gEngine.inputMasks[slot].store(static_cast<uint16_t>(bitmask & 0xFFFF),
                                       std::memory_order_relaxed);
    }
}

JNIEXPORT void JNICALL
Java_dev_cesar_tubotv_InutixRetroNative_nativeSetPaused(JNIEnv*, jobject, jboolean paused) {
    gEngine.paused.store(paused == JNI_TRUE, std::memory_order_relaxed);
    gEngine.audio.setPaused(paused == JNI_TRUE);
}

JNIEXPORT void JNICALL
Java_dev_cesar_tubotv_InutixRetroNative_nativeSetMuted(JNIEnv*, jobject, jboolean muted) {
    gEngine.muted.store(muted == JNI_TRUE, std::memory_order_relaxed);
    gEngine.audio.setMuted(muted == JNI_TRUE);
}

JNIEXPORT void JNICALL
Java_dev_cesar_tubotv_InutixRetroNative_nativeReset(JNIEnv*, jobject) {
    gEngine.pendingReset.store(true, std::memory_order_relaxed);
}

JNIEXPORT jboolean JNICALL
Java_dev_cesar_tubotv_InutixRetroNative_nativeSaveStateFile(
    JNIEnv* env, jobject, jstring pathJ) {
    const char* pathC = env->GetStringUTFChars(pathJ, nullptr);
    std::string path = pathC ? pathC : "";
    env->ReleaseStringUTFChars(pathJ, pathC);
    if (path.empty() || !gEngine.running.load()) return JNI_FALSE;

    std::vector<uint8_t> raw;
    {
        std::lock_guard<std::mutex> lk(gEngine.snapshotMu);
        raw = gEngine.latestStateRaw;
    }
    if (raw.empty()) {
        // Pausar momentáneamente para serializar con seguridad si no hay snapshot reciente
        bool wasPaused = gEngine.paused.exchange(true);
        std::this_thread::sleep_for(std::chrono::milliseconds(20));
        bool ok = serializeCoreInto(raw);
        gEngine.paused.store(wasPaused);
        if (!ok) return JNI_FALSE;
    }
    std::ofstream f(path, std::ios::binary | std::ios::trunc);
    if (!f) return JNI_FALSE;
    f.write(reinterpret_cast<const char*>(raw.data()), static_cast<std::streamsize>(raw.size()));
    return f.good() ? JNI_TRUE : JNI_FALSE;
}

JNIEXPORT jboolean JNICALL
Java_dev_cesar_tubotv_InutixRetroNative_nativeLoadStateFile(
    JNIEnv* env, jobject, jstring pathJ) {
    const char* pathC = env->GetStringUTFChars(pathJ, nullptr);
    std::string path = pathC ? pathC : "";
    env->ReleaseStringUTFChars(pathJ, pathC);
    if (path.empty() || !gEngine.running.load()) return JNI_FALSE;

    std::ifstream f(path, std::ios::binary | std::ios::ate);
    if (!f) return JNI_FALSE;
    auto sz = f.tellg();
    if (sz <= 0 || sz > 16 * 1024 * 1024) return JNI_FALSE;
    std::vector<uint8_t> buf(static_cast<size_t>(sz));
    f.seekg(0);
    f.read(reinterpret_cast<char*>(buf.data()), sz);
    {
        std::lock_guard<std::mutex> lk(gEngine.stateOpMu);
        gEngine.pendingLoadState.swap(buf);
        gEngine.pendingLoadFrame = -1;
        gEngine.hasPendingLoadState = true;
    }
    return JNI_TRUE;
}

JNIEXPORT jbyteArray JNICALL
Java_dev_cesar_tubotv_InutixRetroNative_nativeCaptureCompressedState(JNIEnv* env, jobject) {
    if (!gEngine.running.load()) return nullptr;
    std::vector<uint8_t> raw;
    bool wasPaused = gEngine.paused.exchange(true);
    std::this_thread::sleep_for(std::chrono::milliseconds(18));
    bool ok = serializeCoreInto(raw);
    gEngine.paused.store(wasPaused);
    if (!ok || raw.empty()) return nullptr;

    std::vector<uint8_t> compressed;
    if (!inutix::RollbackEngine::compressState(raw.data(), raw.size(), compressed)) {
        return nullptr;
    }
    jbyteArray arr = env->NewByteArray(static_cast<jsize>(compressed.size()));
    if (!arr) return nullptr;
    env->SetByteArrayRegion(arr, 0, static_cast<jsize>(compressed.size()),
                            reinterpret_cast<const jbyte*>(compressed.data()));
    return arr;
}

JNIEXPORT jboolean JNICALL
Java_dev_cesar_tubotv_InutixRetroNative_nativeApplyCompressedState(
    JNIEnv* env, jobject, jbyteArray dataJ, jint syncFrame) {
    if (!dataJ || !gEngine.running.load()) return JNI_FALSE;
    jsize len = env->GetArrayLength(dataJ);
    if (len <= 4) return JNI_FALSE;
    std::vector<uint8_t> comp(static_cast<size_t>(len));
    env->GetByteArrayRegion(dataJ, 0, len, reinterpret_cast<jbyte*>(comp.data()));

    std::vector<uint8_t> raw;
    if (!inutix::RollbackEngine::decompressState(comp.data(), comp.size(), raw)) {
        return JNI_FALSE;
    }
    {
        std::lock_guard<std::mutex> lk(gEngine.stateOpMu);
        gEngine.pendingLoadState.swap(raw);
        gEngine.pendingLoadFrame = static_cast<int32_t>(syncFrame);
        gEngine.hasPendingLoadState = true;
    }
    return JNI_TRUE;
}

JNIEXPORT jint JNICALL
Java_dev_cesar_tubotv_InutixRetroNative_nativeStartRollback(
    JNIEnv* env,
    jobject,
    jint localSlot,
    jint playerCount,
    jint inputDelay,
    jint maxRollback,
    jint initialFrame,
    jint udpLocalPort,
    jstring peerHostJ,
    jint peerPort) {
    const char* hostC = peerHostJ ? env->GetStringUTFChars(peerHostJ, nullptr) : nullptr;
    std::string peerHost = hostC ? hostC : "";
    if (hostC) env->ReleaseStringUTFChars(peerHostJ, hostC);

    gEngine.rollback.start(localSlot, playerCount, inputDelay, maxRollback, initialFrame);
    if (!peerHost.empty() && peerPort > 0) {
        gEngine.rollback.bindUdpSocket(udpLocalPort, peerHost, peerPort);
    } else if (udpLocalPort >= 0) {
        gEngine.rollback.bindUdpSocket(udpLocalPort, "", 0);
    }
    return gEngine.rollback.udpBoundPort();
}

JNIEXPORT void JNICALL
Java_dev_cesar_tubotv_InutixRetroNative_nativeStopRollback(JNIEnv*, jobject) {
    gEngine.rollback.stop();
}

JNIEXPORT void JNICALL
Java_dev_cesar_tubotv_InutixRetroNative_nativeSetRollbackDelay(JNIEnv*, jobject, jint delayFrames) {
    gEngine.rollback.setInputDelay(delayFrames);
}

JNIEXPORT void JNICALL
Java_dev_cesar_tubotv_InutixRetroNative_nativeFeedRollbackPacket(
    JNIEnv* env, jobject, jbyteArray packetJ) {
    if (!packetJ) return;
    jsize len = env->GetArrayLength(packetJ);
    if (len < static_cast<jsize>(sizeof(inutix::RollbackPacket))) return;
    uint8_t buf[64];
    size_t copyLen = std::min<size_t>(static_cast<size_t>(len), sizeof(buf));
    env->GetByteArrayRegion(packetJ, 0, static_cast<jsize>(copyLen),
                            reinterpret_cast<jbyte*>(buf));
    gEngine.rollback.ingestRemotePacket(buf, copyLen);
}

JNIEXPORT jbyteArray JNICALL
Java_dev_cesar_tubotv_InutixRetroNative_nativeDrainOutboundPackets(JNIEnv* env, jobject) {
    std::vector<std::vector<uint8_t>> batch;
    {
        std::lock_guard<std::mutex> lk(gEngine.outboxMu);
        if (gEngine.outboxPackets.empty()) return nullptr;
        batch.swap(gEngine.outboxPackets);
    }
    // Empaquetamos solo el paquete más reciente (ya trae 8 frames redundantes!)
    const auto& newest = batch.back();
    jbyteArray arr = env->NewByteArray(static_cast<jsize>(newest.size()));
    if (!arr) return nullptr;
    env->SetByteArrayRegion(arr, 0, static_cast<jsize>(newest.size()),
                            reinterpret_cast<const jbyte*>(newest.data()));
    return arr;
}

JNIEXPORT jintArray JNICALL
Java_dev_cesar_tubotv_InutixRetroNative_nativeGetMetrics(JNIEnv* env, jobject) {
    auto st = gEngine.rollback.getStats();
    jint out[12] = {
        static_cast<jint>(gEngine.measuredFps.load(std::memory_order_relaxed)),
        static_cast<jint>(gEngine.videoWidth),
        static_cast<jint>(gEngine.videoHeight),
        st.active ? 1 : 0,
        st.currentFrame,
        st.confirmedFrame,
        st.frameAdvantage,
        st.pingMs,
        st.rollbackCount,
        st.maxRollbackDepth,
        st.desyncCount,
        (st.udpDirect ? 1 : 0) | (st.needsResync ? 2 : 0)
    };
    jintArray arr = env->NewIntArray(12);
    if (arr) env->SetIntArrayRegion(arr, 0, 12, out);
    return arr;
}

} // extern "C"
