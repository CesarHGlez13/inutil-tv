#include "libretro.h"
#include "inutix_audio.h"
#include "inutix_gl_renderer.h"
#include "inutix_vk_renderer.h"
#include "inutix_rollback.h"

#include <android/api-level.h>
#include <android/log.h>
#include <android/native_window.h>
#include <android/native_window_jni.h>
#include <GLES2/gl2.h>
#include <dlfcn.h>
#include <jni.h>
#include <sys/prctl.h>
#include <sys/resource.h>
#include <sys/stat.h>
#include <unistd.h>

#include <algorithm>
#include <atomic>
#include <cctype>
#include <cerrno>
#include <chrono>
#include <cmath>
#include <condition_variable>
#include <cstdarg>
#include <cstdio>
#include <cstdlib>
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
using retro_cheat_reset_t = void (*)();
using retro_cheat_set_t = void (*)(unsigned, bool, const char*);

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
    retro_cheat_reset_t cheat_reset = nullptr;
    retro_cheat_set_t cheat_set = nullptr;
};

struct PendingCheatOp {
    unsigned index = 0;
    bool enabled = false;
    std::string code;
};

struct EngineState {
    std::mutex apiMu;
    CoreApi core;
    std::mutex cheatMu;
    bool pendingCheatReset = false;
    std::vector<PendingCheatOp> pendingCheats;
    ANativeWindow* window = nullptr;
    inutix::GlRenderer gl;
    inutix::VkRenderer vk;
    inutix::NativeAudioPlayer audio;
    inutix::RollbackEngine rollback;

    std::string systemDir;
    std::string saveDir;
    std::string coreName;
    std::string sramPath;
    std::unordered_map<std::string, std::string> coreVars;
    std::atomic<bool> coreVarsDirty{false};
    std::mutex coreVarsMu;
    bool isPs2Core = false;
    bool isFbNeoCore = false;
    bool coreSetRotation = false;
    unsigned coreRotation = 0u;
    retro_audio_buffer_status_callback_t audioBufferStatusCb = nullptr;
    std::string ps2PerfTier = "performance";
    bool ps2Widescreen = true;
    bool ps2HdTextures = false;
    bool ps2DrawDistance = false;
    bool ps2FastBoot = true;
    std::vector<uint8_t> romData;

    enum retro_pixel_format pixelFormat = RETRO_PIXEL_FORMAT_0RGB1555;
    double targetFps = 60.0;
    double sampleRate = 44100.0;
    unsigned videoWidth = 256;
    unsigned videoHeight = 224;
    unsigned maxWidth = 640;
    unsigned maxHeight = 480;
    float aspectRatio = 4.0f / 3.0f;

    // Hardware OpenGL ES / Vulkan 3D render callback (PSP, N64, Dolphin, Flycast, Citra, PCSX2, Xemu, Xenia, Cemu)
    bool hwRenderEnabled = false;
    bool vkRenderEnabled = false;
    bool preferVulkanCore = false;
    struct retro_hw_render_callback hwCallback{};
    const struct retro_hw_render_context_negotiation_interface_vulkan* vkNegotiation = nullptr;

    // Entradas digitales (16 botones), sticks analógicos reales (PSP/N64/PS1) y puntero (NDS)
    std::atomic<uint16_t> inputMasks[4]{0, 0, 0, 0};
    std::atomic<int16_t> analogLX[4]{0, 0, 0, 0};
    std::atomic<int16_t> analogLY[4]{0, 0, 0, 0};
    std::atomic<int16_t> analogRX[4]{0, 0, 0, 0};
    std::atomic<int16_t> analogRY[4]{0, 0, 0, 0};
    std::atomic<int16_t> pointerX{0};
    std::atomic<int16_t> pointerY{0};
    std::atomic<bool> pointerPressed{false};

    std::atomic<bool> running{false};
    std::atomic<bool> paused{false};
    std::atomic<bool> muted{false};
    std::atomic<bool> crtFilter{false};
    std::atomic<bool> fastForward{false};
    std::atomic<float> fastForwardMultiplier{2.0f};
    bool gameLoaded{false};
    std::atomic<bool> inRollbackFrame{false};
    std::atomic<int> measuredFps{60};

    std::atomic<bool> pendingReset{false};
    std::atomic<int> pendingControllerPortPlayers{0};
    std::mutex stateOpMu;
    std::vector<uint8_t> pendingLoadState;
    bool hasPendingLoadState = false;
    int32_t pendingLoadFrame = -1;

    std::mutex outboxMu;
    std::vector<std::vector<uint8_t>> outboxPackets;

    std::mutex windowMu;
    ANativeWindow* pendingWindow = nullptr;
    bool hasPendingWindow = false;
    std::atomic<bool> pendingResumeCheck{false};
    std::atomic<bool> pendingSurfaceResize{false};
    std::atomic<bool> pendingHwFboResize{false};

    std::mutex snapshotMu;
    std::condition_variable snapshotCv;
    std::atomic<bool> wantSnapshot{false};
    uint64_t snapshotSeq = 0;
    std::vector<uint8_t> latestStateRaw;
    int32_t latestStateFrame = 0;

    // Miniatura RGBA ligera del último frame para Save States con captura real (estilo Delta/PPSSPP)
    std::mutex thumbMu;
    std::condition_variable thumbCv;
    std::atomic<bool> wantThumb{false};
    uint64_t thumbSeq = 0;
    std::vector<uint8_t> lastThumbRgba;
    unsigned lastThumbW = 0;
    unsigned lastThumbH = 0;
    uint32_t thumbFrameCounter = 0;

    std::thread emuThread;
};

EngineState gEngine;

JavaVM* gJvm = nullptr;
std::mutex gSinkMu;
jobject gPacketSinkObj = nullptr;
jmethodID gOnPacketMid = nullptr;

bool dispatchOutboundPacketJni(JNIEnv* emuEnv, const uint8_t* data, size_t size) {
    if (!emuEnv || !data || size == 0) return false;
    jobject sink = nullptr;
    jmethodID mid = nullptr;
    {
        std::lock_guard<std::mutex> lk(gSinkMu);
        sink = gPacketSinkObj;
        mid = gOnPacketMid;
    }
    if (!sink || !mid) return false;
    jbyteArray arr = emuEnv->NewByteArray(static_cast<jsize>(size));
    if (!arr) return false;
    emuEnv->SetByteArrayRegion(arr, 0, static_cast<jsize>(size),
                               reinterpret_cast<const jbyte*>(data));
    emuEnv->CallVoidMethod(sink, mid, arr);
    if (emuEnv->ExceptionCheck()) {
        emuEnv->ExceptionClear();
    }
    emuEnv->DeleteLocalRef(arr);
    return true;
}

uintptr_t hwGetCurrentFramebufferCb() {
    return gEngine.gl.hwFramebufferId();
}

retro_proc_address_t hwGetProcAddressCb(const char* sym) {
    return inutix::GlRenderer::getProcAddress(sym);
}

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
        case RETRO_ENVIRONMENT_SET_ROTATION: {
            if (data) {
                const unsigned rot = (*static_cast<const unsigned*>(data)) & 3u;
                gEngine.coreSetRotation = true;
                gEngine.coreRotation = rot;
                gEngine.gl.setRotation(rot);
                LOGI("SET_ROTATION: %u (%u deg CCW)", rot, rot * 90u);
            }
            return true;
        }
        case RETRO_ENVIRONMENT_SET_AUDIO_BUFFER_STATUS_CALLBACK: {
            auto* cb = static_cast<const struct retro_audio_buffer_status_callback*>(data);
            gEngine.audioBufferStatusCb = cb ? cb->callback : nullptr;
            return true;
        }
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
        case RETRO_ENVIRONMENT_GET_PREFERRED_HW_RENDER: {
            if (data) {
                const bool useVk = gEngine.preferVulkanCore && inutix::VkRenderer::isAvailable();
                *static_cast<unsigned*>(data) =
                    useVk ? RETRO_HW_CONTEXT_VULKAN : RETRO_HW_CONTEXT_OPENGLES3;
                return true;
            }
            return false;
        }
        case RETRO_ENVIRONMENT_SET_HW_RENDER: {
            auto* cb = static_cast<struct retro_hw_render_callback*>(data);
            if (!cb) return false;
            if (cb->context_type == RETRO_HW_CONTEXT_VULKAN) {
                if (!inutix::VkRenderer::isAvailable()) return false;
                cb->get_current_framebuffer = nullptr;
                cb->get_proc_address = nullptr;
                gEngine.hwCallback = *cb;
                gEngine.hwRenderEnabled = true;
                gEngine.vkRenderEnabled = true;
                LOGI("HW_RENDER Vulkan enabled (ver=%u.%u)",
                     cb->version_major, cb->version_minor);
                return true;
            }
            if (cb->context_type == RETRO_HW_CONTEXT_OPENGLES2 ||
                cb->context_type == RETRO_HW_CONTEXT_OPENGLES3 ||
                cb->context_type == RETRO_HW_CONTEXT_OPENGLES_VERSION ||
                cb->context_type == RETRO_HW_CONTEXT_OPENGL ||
                cb->context_type == RETRO_HW_CONTEXT_OPENGL_CORE) {
                cb->get_current_framebuffer = hwGetCurrentFramebufferCb;
                cb->get_proc_address = hwGetProcAddressCb;
                gEngine.hwCallback = *cb;
                gEngine.hwRenderEnabled = true;
                gEngine.vkRenderEnabled = false;
                LOGI("HW_RENDER enabled (ctxType=%d depth=%d stencil=%d bottomLeft=%d)",
                     static_cast<int>(cb->context_type), cb->depth, cb->stencil,
                     cb->bottom_left_origin);
                return true;
            }
            return false;
        }
        case RETRO_ENVIRONMENT_GET_HW_RENDER_INTERFACE: {
            if (!data || !gEngine.vkRenderEnabled || !gEngine.vk.isReady()) return false;
            *static_cast<const struct retro_hw_render_interface**>(data) =
                reinterpret_cast<const struct retro_hw_render_interface*>(gEngine.vk.interfacePtr());
            return true;
        }
        case RETRO_ENVIRONMENT_SET_HW_RENDER_CONTEXT_NEGOTIATION_INTERFACE: {
            auto* iface =
                static_cast<const struct retro_hw_render_context_negotiation_interface*>(data);
            if (!iface) return false;
            if (iface->interface_type == RETRO_HW_RENDER_CONTEXT_NEGOTIATION_INTERFACE_VULKAN) {
                gEngine.vkNegotiation =
                    reinterpret_cast<const struct retro_hw_render_context_negotiation_interface_vulkan*>(iface);
                return true;
            }
            return false;
        }
        case RETRO_ENVIRONMENT_GET_HW_RENDER_CONTEXT_NEGOTIATION_INTERFACE_SUPPORT: {
            auto* iface =
                static_cast<struct retro_hw_render_context_negotiation_interface*>(data);
            if (!iface || !inutix::VkRenderer::isAvailable()) return false;
            iface->interface_type = RETRO_HW_RENDER_CONTEXT_NEGOTIATION_INTERFACE_VULKAN;
            iface->interface_version =
                RETRO_HW_RENDER_CONTEXT_NEGOTIATION_INTERFACE_VULKAN_VERSION;
            return true;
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
        case RETRO_ENVIRONMENT_GET_LANGUAGE: {
            // 3 = RETRO_LANGUAGE_SPANISH: fuerza idioma Español en ROMs multi-idioma (NDS/GBA/PSP/PS1)
            if (data) *static_cast<unsigned*>(data) = 3u;
            return true;
        }
        case RETRO_ENVIRONMENT_GET_VARIABLE: {
            auto* var = static_cast<struct retro_variable*>(data);
            if (var && var->key) {
                std::lock_guard<std::mutex> lk(gEngine.coreVarsMu);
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
            if (data) {
                *static_cast<bool*>(data) =
                    gEngine.coreVarsDirty.exchange(false, std::memory_order_acq_rel);
            }
            return true;
        }
        case RETRO_ENVIRONMENT_GET_CORE_OPTIONS_VERSION: {
            if (data) *static_cast<unsigned*>(data) = 2u;
            return true;
        }
        case RETRO_ENVIRONMENT_GET_INPUT_BITMASKS: {
            return true;
        }
        case RETRO_ENVIRONMENT_GET_FASTFORWARDING: {
            if (data) *static_cast<bool*>(data) = gEngine.fastForward.load(std::memory_order_relaxed);
            return true;
        }
        case RETRO_ENVIRONMENT_GET_THROTTLE_STATE: {
            if (data) {
                auto* ts = static_cast<struct retro_throttle_state*>(data);
                const bool ff = gEngine.fastForward.load(std::memory_order_relaxed) &&
                                !gEngine.rollback.isActive();
                ts->mode = ff ? RETRO_THROTTLE_FAST_FORWARD : RETRO_THROTTLE_VSYNC;
                ts->rate = static_cast<float>(std::clamp(gEngine.targetFps, 30.0, 120.0));
                if (ff) {
                    ts->rate *= std::clamp(
                        gEngine.fastForwardMultiplier.load(std::memory_order_relaxed), 1.25f, 3.5f);
                }
            }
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
                if (geom->max_width > 0) gEngine.maxWidth = geom->max_width;
                if (geom->max_height > 0) gEngine.maxHeight = geom->max_height;
                // Arcade vertical (FBNeo): el núcleo reporta aspect_ratio ~0.75 (3:4) o 0.75-0.8.
                // Si la relación de aspecto real del framebuffer es < 1.0, debe respetarse
                // (juego vertical) y NUNCA forzarse a 4:3 ni 16:9.
                if (geom->aspect_ratio > 0.1f) {
                    gEngine.aspectRatio = geom->aspect_ratio;
                    LOGI("SET_GEOMETRY: %ux%u aspect=%.4f (max=%ux%u)",
                         gEngine.videoWidth, gEngine.videoHeight, gEngine.aspectRatio,
                         gEngine.maxWidth, gEngine.maxHeight);
                } else if (gEngine.videoWidth > 0 && gEngine.videoHeight > 0) {
                    gEngine.aspectRatio = static_cast<float>(gEngine.videoWidth) /
                                          static_cast<float>(gEngine.videoHeight);
                }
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
                if (av->geometry.max_width > 0) gEngine.maxWidth = av->geometry.max_width;
                if (av->geometry.max_height > 0) gEngine.maxHeight = av->geometry.max_height;
                if (av->geometry.aspect_ratio > 0.1f) {
                    gEngine.aspectRatio = av->geometry.aspect_ratio;
                } else if (gEngine.videoWidth > 0 && gEngine.videoHeight > 0) {
                    gEngine.aspectRatio = static_cast<float>(gEngine.videoWidth) /
                                          static_cast<float>(gEngine.videoHeight);
                }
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

void captureSoftwareThumb(const void* data, unsigned width, unsigned height, size_t pitch, unsigned pixelFormat) {
    const unsigned step = std::max(1u, width / 240u);
    const unsigned tw = std::max(1u, width / step);
    const unsigned th = std::max(1u, height / step);
    std::vector<uint8_t> rgba(static_cast<size_t>(tw) * th * 4u);
    const auto* base = static_cast<const uint8_t*>(data);

    for (unsigned y = 0; y < th; ++y) {
        const uint8_t* row = base + static_cast<size_t>(y * step) * pitch;
        uint8_t* dst = rgba.data() + static_cast<size_t>(y) * tw * 4u;
        if (pixelFormat == RETRO_PIXEL_FORMAT_XRGB8888) {
            const auto* src32 = reinterpret_cast<const uint32_t*>(row);
            for (unsigned x = 0; x < tw; ++x) {
                uint32_t px = src32[x * step];
                dst[x * 4 + 0] = static_cast<uint8_t>((px >> 16) & 0xFF);
                dst[x * 4 + 1] = static_cast<uint8_t>((px >> 8) & 0xFF);
                dst[x * 4 + 2] = static_cast<uint8_t>(px & 0xFF);
                dst[x * 4 + 3] = 255;
            }
        } else if (pixelFormat == RETRO_PIXEL_FORMAT_RGB565) {
            const auto* src16 = reinterpret_cast<const uint16_t*>(row);
            for (unsigned x = 0; x < tw; ++x) {
                uint16_t px = src16[x * step];
                uint8_t r = static_cast<uint8_t>((px >> 11) & 0x1F);
                uint8_t g = static_cast<uint8_t>((px >> 5) & 0x3F);
                uint8_t b = static_cast<uint8_t>(px & 0x1F);
                dst[x * 4 + 0] = static_cast<uint8_t>((r << 3) | (r >> 2));
                dst[x * 4 + 1] = static_cast<uint8_t>((g << 2) | (g >> 4));
                dst[x * 4 + 2] = static_cast<uint8_t>((b << 3) | (b >> 2));
                dst[x * 4 + 3] = 255;
            }
        } else {
            const auto* src16 = reinterpret_cast<const uint16_t*>(row);
            for (unsigned x = 0; x < tw; ++x) {
                uint16_t px = src16[x * step];
                uint8_t r = static_cast<uint8_t>((px >> 10) & 0x1F);
                uint8_t g = static_cast<uint8_t>((px >> 5) & 0x1F);
                uint8_t b = static_cast<uint8_t>(px & 0x1F);
                dst[x * 4 + 0] = static_cast<uint8_t>((r << 3) | (r >> 2));
                dst[x * 4 + 1] = static_cast<uint8_t>((g << 3) | (g >> 2));
                dst[x * 4 + 2] = static_cast<uint8_t>((b << 3) | (b >> 2));
                dst[x * 4 + 3] = 255;
            }
        }
    }
    {
        std::lock_guard<std::mutex> lk(gEngine.thumbMu);
        gEngine.lastThumbRgba.swap(rgba);
        gEngine.lastThumbW = tw;
        gEngine.lastThumbH = th;
        gEngine.thumbSeq++;
    }
    gEngine.thumbCv.notify_all();
}

void captureHwThumb(unsigned width, unsigned height, bool bottomLeftOrigin) {
    if (width == 0 || height == 0 || width > 1920 || height > 1200) return;
    const auto fbo = static_cast<GLuint>(gEngine.gl.hwFramebufferId());
    if (fbo == 0) return;
    glBindFramebuffer(GL_FRAMEBUFFER, fbo);
    std::vector<uint8_t> full(static_cast<size_t>(width) * height * 4u);
    glReadPixels(0, 0, static_cast<GLsizei>(width), static_cast<GLsizei>(height),
                 GL_RGBA, GL_UNSIGNED_BYTE, full.data());
    glBindFramebuffer(GL_FRAMEBUFFER, 0);
    const unsigned step = std::max(1u, width / 240u);
    const unsigned tw = std::max(1u, width / step);
    const unsigned th = std::max(1u, height / step);
    std::vector<uint8_t> rgba(static_cast<size_t>(tw) * th * 4u);
    for (unsigned y = 0; y < th; ++y) {
        unsigned srcY = bottomLeftOrigin ? (height - 1u - (y * step)) : (y * step);
        const uint8_t* srcRow = full.data() + static_cast<size_t>(srcY) * width * 4u;
        uint8_t* dstRow = rgba.data() + static_cast<size_t>(y) * tw * 4u;
        for (unsigned x = 0; x < tw; ++x) {
            const uint8_t* s = srcRow + static_cast<size_t>(x * step) * 4u;
            dstRow[x * 4 + 0] = s[0];
            dstRow[x * 4 + 1] = s[1];
            dstRow[x * 4 + 2] = s[2];
            dstRow[x * 4 + 3] = 255;
        }
    }
    {
        std::lock_guard<std::mutex> lk(gEngine.thumbMu);
        gEngine.lastThumbRgba.swap(rgba);
        gEngine.lastThumbW = tw;
        gEngine.lastThumbH = th;
        gEngine.thumbSeq++;
    }
    gEngine.thumbCv.notify_all();
}

void retroVideoRefreshCb(const void* data, unsigned width, unsigned height, size_t pitch) {
    if (!data || width == 0 || height == 0) return;
    if (gEngine.inRollbackFrame.load(std::memory_order_relaxed)) return;

    // Arcade vertical (FBNeo): detectar rotación por framebuffer real (240x320)
    // o por aspect_ratio < 1.0 (Doh entrega 288x256 ancho>alto pero vertical:
    // base_width/base_height y aspect_ratio ya vienen intercambiados).
    // OJO: library_name es "FinalBurn Neo", NO "FBNeo" — comparar solo "FBNeo"
    // dejaba la rotación siempre desactivada.
    const bool isFbNeo = gEngine.isFbNeoCore ||
                         gEngine.coreName.find("FBNeo") != std::string::npos ||
                         gEngine.coreName.find("FinalBurn") != std::string::npos;
    if (isFbNeo && !gEngine.coreSetRotation) {
        gEngine.gl.setRotate90Cw(height > width || gEngine.aspectRatio < 1.0f);
    }
    if (gEngine.thumbFrameCounter == 0) {
        LOGI("VideoRefresh primer frame: %ux%u aspect=%.4f core=%s rot=%u fmt=%d hw=%d",
             width, height, gEngine.aspectRatio, gEngine.coreName.c_str(),
             gEngine.gl.rotation(), static_cast<int>(gEngine.pixelFormat),
             data == RETRO_HW_FRAME_BUFFER_VALID ? 1 : 0);
    }
    gEngine.videoWidth = width;
    gEngine.videoHeight = height;
    gEngine.gl.setCrtFilter(gEngine.crtFilter.load(std::memory_order_relaxed));
    ++gEngine.thumbFrameCounter;

    if (data == RETRO_HW_FRAME_BUFFER_VALID) {
        if (gEngine.vkRenderEnabled) {
            gEngine.vk.presentFrame(width, height);
            return;
        }
        // NUNCA ejecutar glReadPixels periódico durante juego activo (bloquea el
        // pipeline GPU móvil 15–40 ms cada vez). Capturar solo bajo demanda al guardar estado.
        if (gEngine.wantThumb.exchange(false, std::memory_order_acq_rel)) {
            captureHwThumb(width, height, gEngine.hwCallback.bottom_left_origin);
        }
        gEngine.gl.presentHwFrameAspect(width, height, gEngine.hwCallback.bottom_left_origin,
                                        gEngine.aspectRatio);
        // Si el núcleo escaló por encima del FBO inicial (ej. 3x 1440x816), crecer para el siguiente frame
        if (width > gEngine.gl.hwWidth() || height > gEngine.gl.hwHeight()) {
            std::string tier;
            if (gEngine.isPs2Core) {
                std::lock_guard<std::mutex> lk(gEngine.coreVarsMu);
                tier = gEngine.ps2PerfTier;
            }
            unsigned maxCapW = gEngine.isPs2Core
                ? (tier == "ultra_low" ? 480u : (tier == "quality" ? 1280u : 640u))
                : 1920u;
            unsigned maxCapH = gEngine.isPs2Core
                ? (tier == "ultra_low" ? 360u : (tier == "quality" ? 960u : 480u))
                : 1088u;
            if (gEngine.isPs2Core) {
                const unsigned surfW = gEngine.gl.surfaceWidth();
                const unsigned surfH = gEngine.gl.surfaceHeight();
                if (surfW >= 320u && surfH >= 240u) {
                    maxCapW = std::min(maxCapW, surfW);
                    maxCapH = std::min(maxCapH, surfH);
                }
            }
            const unsigned nw = std::clamp(width, 320u, maxCapW);
            const unsigned nh = std::clamp(height, 240u, maxCapH);
            if (nw != gEngine.gl.hwWidth() || nh != gEngine.gl.hwHeight()) {
                gEngine.gl.ensureHwFramebuffer(nw, nh, gEngine.hwCallback.depth, gEngine.hwCallback.stencil);
            }
        }
        return;
    }
    // Capturar miniatura software únicamente bajo demanda al guardar estado (evita picos 1 Hz).
    if (gEngine.wantThumb.exchange(false, std::memory_order_acq_rel)) {
        captureSoftwareThumb(data, width, height, pitch, gEngine.pixelFormat);
    }
    gEngine.gl.presentSoftwareFrameAspect(data, width, height, pitch, gEngine.pixelFormat,
                                          gEngine.aspectRatio);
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
    if (device == RETRO_DEVICE_POINTER) {
        if (id == RETRO_DEVICE_ID_POINTER_X) return gEngine.pointerX.load(std::memory_order_relaxed);
        if (id == RETRO_DEVICE_ID_POINTER_Y) return gEngine.pointerY.load(std::memory_order_relaxed);
        if (id == RETRO_DEVICE_ID_POINTER_PRESSED) {
            return gEngine.pointerPressed.load(std::memory_order_relaxed) ? 1 : 0;
        }
        return 0;
    }

    if (port >= 4) return 0;

    if (device == RETRO_DEVICE_ANALOG) {
        if (gEngine.rollback.isActive()) {
            // En GGPO rollback, sintetizar stick izquierdo de forma 100% determinista desde
            // el D-Pad sincronizado (nunca leer ejes locales no transmitidos por red).
            if (index == RETRO_DEVICE_INDEX_ANALOG_LEFT) {
                uint16_t m = gEngine.rollback.activeInputForPort(static_cast<int>(port));
                if (id == RETRO_DEVICE_ID_ANALOG_X) {
                    int16_t vx = 0;
                    if (m & (1u << 6)) vx = -32767;
                    else if (m & (1u << 7)) vx = 32767;
                    return vx;
                }
                int16_t vy = 0;
                if (m & (1u << 4)) vy = -32767;
                else if (m & (1u << 5)) vy = 32767;
                return vy;
            }
            return 0;
        }
        if (index == RETRO_DEVICE_INDEX_ANALOG_LEFT) {
            if (id == RETRO_DEVICE_ID_ANALOG_X) {
                return gEngine.analogLX[port].load(std::memory_order_relaxed);
            }
            if (id == RETRO_DEVICE_ID_ANALOG_Y) {
                return gEngine.analogLY[port].load(std::memory_order_relaxed);
            }
            return 0;
        }
        if (index == RETRO_DEVICE_INDEX_ANALOG_RIGHT) {
            if (id == RETRO_DEVICE_ID_ANALOG_X) {
                return gEngine.analogRX[port].load(std::memory_order_relaxed);
            }
            if (id == RETRO_DEVICE_ID_ANALOG_Y) {
                return gEngine.analogRY[port].load(std::memory_order_relaxed);
            }
            return 0;
        }
        if (index == RETRO_DEVICE_INDEX_ANALOG_BUTTON) {
            uint16_t m = gEngine.inputMasks[port].load(std::memory_order_relaxed);
            return (id < 16u && (m & (1u << id))) ? 32767 : 0;
        }
        return 0;
    }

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
    // PS2 / Wii / GameCube / 3DS / Xbox pueden serializar estados de 40–180 MB.
    if (sz == 0 || sz > 256u * 1024u * 1024u) return false;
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
    if (!ptr || sz == 0 || sz > 16u * 1024u * 1024u) return;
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

void applyControllerPortsForPlayers(int playerCount) {
    if (!gEngine.gameLoaded || !gEngine.core.set_controller_port_device) return;
    const bool isSnes = gEngine.coreName.find("Snes9x") != std::string::npos ||
                        gEngine.coreName.find("SNES") != std::string::npos;
    if (isSnes) {
        // SNES: puerto 1 = RETRO_DEVICE_MULTITAP (257 = (1<<8)|JOYPAD) para 3-4J (Bomberman, NBA Jam, Secret of Mana)
        constexpr unsigned kSnesMultitap = (1u << 8) | RETRO_DEVICE_JOYPAD;
        gEngine.core.set_controller_port_device(0, RETRO_DEVICE_JOYPAD);
        gEngine.core.set_controller_port_device(1, playerCount >= 3 ? kSnesMultitap : RETRO_DEVICE_JOYPAD);
        gEngine.core.set_controller_port_device(2, RETRO_DEVICE_JOYPAD);
        gEngine.core.set_controller_port_device(3, RETRO_DEVICE_JOYPAD);
    } else if (gEngine.isPs2Core || gEngine.isFbNeoCore) {
        // PS2 (DualShock 2) y FBNeo ("Classic" = RETRO_DEVICE_ANALOG = 5):
        // habilita sticks analógicos + D-Pad sin warning "Unknown device type".
        for (unsigned p = 0; p < 4; ++p) {
            gEngine.core.set_controller_port_device(p, RETRO_DEVICE_ANALOG);
        }
    } else {
        for (unsigned p = 0; p < 4; ++p) {
            gEngine.core.set_controller_port_device(p, RETRO_DEVICE_JOYPAD);
        }
    }
}

void computeHwFboSize(unsigned& fw, unsigned& fh) {
    fw = std::max<unsigned>(gEngine.videoWidth, std::min<unsigned>(gEngine.maxWidth, 1920u));
    fh = std::max<unsigned>(gEngine.videoHeight, std::min<unsigned>(gEngine.maxHeight, 1088u));
    if (gEngine.coreName.find("PPSSPP") != std::string::npos) {
        fw = std::max<unsigned>(fw, 960u);
        fh = std::max<unsigned>(fh, 544u);
    } else if (gEngine.isPs2Core) {
        // Acotar el FBO PS2 al tier activo para evitar sobre-dimensionarlo a 1920x1088 en software GS.
        std::string tier;
        {
            std::lock_guard<std::mutex> lk(gEngine.coreVarsMu);
            tier = gEngine.ps2PerfTier;
        }
        unsigned maxW = 640u;
        unsigned maxH = 480u;
        if (tier == "ultra_low") {
            maxW = 480u;
            maxH = 360u;
        } else if (tier == "quality") {
            maxW = 1280u;
            maxH = 960u;
        }
        // Nunca sobre-dimensionar el FBO por encima de la superficie/pantalla real.
        const unsigned surfW = gEngine.gl.surfaceWidth();
        const unsigned surfH = gEngine.gl.surfaceHeight();
        if (surfW >= 320u && surfH >= 240u) {
            maxW = std::min(maxW, surfW);
            maxH = std::min(maxH, surfH);
        }
        const unsigned baseW = gEngine.videoWidth > 0 ? gEngine.videoWidth : 640u;
        const unsigned baseH = gEngine.videoHeight > 0 ? gEngine.videoHeight : 480u;
        fw = std::clamp(baseW, 320u, maxW);
        fh = std::clamp(baseH, 240u, maxH);
    }
}

void applyPs2CoreOptions(const std::string& perfTier, bool markDirty) {
    // Opciones verificadas directamente contra PCEE2 nightly arm64-v8a
    // (libretro_pcsx2.so, retro_core_option_v2_definition en .rela.dyn/.rodata).
    // Usa GSDeviceVK (Vulkan HW GPU) automáticamente en dispositivos con Vulkan
    // (5x–10x más rápido que software CPU -> 60 FPS fluidos en Adreno/Mali) y cae
    // limpiamente a software solo si Vulkan no está disponible.
    const bool useVulkan = inutix::VkRenderer::isAvailable();
    std::lock_guard<std::mutex> lk(gEngine.coreVarsMu);
    gEngine.ps2PerfTier = perfTier;
    gEngine.coreVars["pcsx2_renderer"] = useVulkan ? "vulkan" : "software";
    gEngine.coreVars["pcsx2_cpu_recompiler"] = "enabled";
    gEngine.coreVars["pcsx2_rec_ee"] = "enabled";
    gEngine.coreVars["pcsx2_rec_iop"] = "enabled";
    gEngine.coreVars["pcsx2_rec_vu0"] = "enabled";
    gEngine.coreVars["pcsx2_rec_vu1"] = "enabled";
    gEngine.coreVars["pcsx2_mtvu"] = "enabled";
    gEngine.coreVars["pcsx2_instant_vu1"] = "enabled";
    gEngine.coreVars["pcsx2_frame_limiter"] = "frontend";
    gEngine.coreVars["pcsx2_memcard_slot1_enable"] = "enabled";
    gEngine.coreVars["pcsx2_cheats"] = "enabled";
    gEngine.coreVars["pcsx2_widescreen_patches"] =
        gEngine.ps2Widescreen ? "enabled" : "disabled";
    gEngine.coreVars["pcsx2_aspect_ratio"] = gEngine.ps2Widescreen ? "16:9" : "4:3";
    gEngine.coreVars["pcsx2_texture_replacements"] =
        gEngine.ps2HdTextures ? "auto" : "disabled";
    (void)gEngine.ps2FastBoot; // Sin equivalente pcsx2_fastboot en PCEE2.

    if (perfTier == "ultra_low") {
        gEngine.coreVars["pcsx2_upscale_multiplier"] = "1";
        gEngine.coreVars["pcsx2_ee_cycle_rate"] = useVulkan ? "-1" : "-2";
        gEngine.coreVars["pcsx2_ee_cycle_skip"] = useVulkan ? "1" : "2";
        gEngine.coreVars["pcsx2_frame_handover"] = "previous";
        gEngine.coreVars["pcsx2_skip_duplicate_frames"] = "enabled";
        gEngine.coreVars["pcsx2_hw_download_mode"] = "disabled";
        gEngine.coreVars["pcsx2_blending_accuracy"] = "minimum";
        gEngine.coreVars["pcsx2_texture_filtering"] = "nearest";
        gEngine.coreVars["pcsx2_trilinear_filtering"] = "off";
        gEngine.coreVars["pcsx2_anisotropic_filtering"] = "0";
        gEngine.coreVars["pcsx2_mipmapping"] = "disabled";
        gEngine.coreVars["pcsx2_deinterlace_mode"] = "1"; // Off
        gEngine.coreVars["pcsx2_audio_buffer_ms"] = "150";
    } else if (perfTier == "performance") {
        gEngine.coreVars["pcsx2_upscale_multiplier"] = "1";
        gEngine.coreVars["pcsx2_ee_cycle_rate"] = useVulkan ? "0" : (gEngine.ps2DrawDistance ? "0" : "-1");
        gEngine.coreVars["pcsx2_ee_cycle_skip"] = useVulkan ? "0" : "2";
        gEngine.coreVars["pcsx2_frame_handover"] = "previous";
        gEngine.coreVars["pcsx2_skip_duplicate_frames"] = "enabled";
        gEngine.coreVars["pcsx2_hw_download_mode"] = "disabled";
        gEngine.coreVars["pcsx2_blending_accuracy"] = "minimum";
        gEngine.coreVars["pcsx2_texture_filtering"] = useVulkan ? "bilinear_ps2" : "nearest";
        gEngine.coreVars["pcsx2_trilinear_filtering"] = "off";
        gEngine.coreVars["pcsx2_anisotropic_filtering"] = "0";
        gEngine.coreVars["pcsx2_mipmapping"] = useVulkan ? "enabled" : "disabled";
        gEngine.coreVars["pcsx2_deinterlace_mode"] = "1"; // Off
        gEngine.coreVars["pcsx2_audio_buffer_ms"] = "100";
    } else if (perfTier == "quality") {
        gEngine.coreVars["pcsx2_upscale_multiplier"] = useVulkan ? "2" : "1";
        gEngine.coreVars["pcsx2_ee_cycle_rate"] = useVulkan ? "1" : "0"; // 130% EE en Vulkan quita caídas nativas PS2
        gEngine.coreVars["pcsx2_ee_cycle_skip"] = "0";
        gEngine.coreVars["pcsx2_frame_handover"] = "previous";
        gEngine.coreVars["pcsx2_skip_duplicate_frames"] = "enabled";
        gEngine.coreVars["pcsx2_hw_download_mode"] = "unsynchronized";
        gEngine.coreVars["pcsx2_blending_accuracy"] = "basic";
        gEngine.coreVars["pcsx2_texture_filtering"] = "bilinear_forced";
        gEngine.coreVars["pcsx2_trilinear_filtering"] = "ps2";
        gEngine.coreVars["pcsx2_anisotropic_filtering"] = "2";
        gEngine.coreVars["pcsx2_mipmapping"] = "enabled";
        gEngine.coreVars["pcsx2_deinterlace_mode"] = "0"; // Automatic
        gEngine.coreVars["pcsx2_audio_buffer_ms"] = "100";
    } else {
        // auto: 2x HD en Vulkan GPU sin cycle skip (60 FPS sostenidos), 1x en software fallback
        gEngine.coreVars["pcsx2_upscale_multiplier"] = useVulkan ? "2" : "1";
        gEngine.coreVars["pcsx2_ee_cycle_rate"] = useVulkan ? "0" : (gEngine.ps2DrawDistance ? "0" : "-1");
        gEngine.coreVars["pcsx2_ee_cycle_skip"] = useVulkan ? "0" : "1";
        gEngine.coreVars["pcsx2_frame_handover"] = "previous";
        gEngine.coreVars["pcsx2_skip_duplicate_frames"] = "enabled";
        gEngine.coreVars["pcsx2_hw_download_mode"] = "unsynchronized";
        gEngine.coreVars["pcsx2_blending_accuracy"] = "minimum";
        gEngine.coreVars["pcsx2_texture_filtering"] = "bilinear_ps2";
        gEngine.coreVars["pcsx2_trilinear_filtering"] = "off";
        gEngine.coreVars["pcsx2_anisotropic_filtering"] = "0";
        gEngine.coreVars["pcsx2_mipmapping"] = "enabled";
        gEngine.coreVars["pcsx2_deinterlace_mode"] = "1"; // Off
        gEngine.coreVars["pcsx2_audio_buffer_ms"] = "100";
    }

    if (markDirty) {
        gEngine.coreVarsDirty.store(true, std::memory_order_release);
    }
}

void applyArcadeCoreOptions(const std::string& perfTier, bool markDirty) {
    // Opciones verificadas directamente en retro_core_option_v2_definition de libretro_fbneo.so:
    // - fbneo-force-60hz=enabled + fbneo-samplerate=48000 mantiene AAudio en FastPath 48 kHz
    //   y sincroniza Neo Geo (59.18 Hz) / CPS (59.63 Hz) a 60.00 Hz exactos sin micro-judder.
    // - fbneo-allow-depth-32=disabled en performance/auto usa el camino GPU RGB565 directo
    //   (0 conversión CPU, 50% menos ancho de banda); enabled en quality para máxima fidelidad.
    // - fbneo-cpu-speed-adjust=120%/130% elimina el slowdown de hardware original en Metal Slug y KOF.
    // - fbneo-frameskip-type=Auto en gama baja usa RETRO_ENVIRONMENT_SET_AUDIO_BUFFER_STATUS_CALLBACK.
    std::lock_guard<std::mutex> lk(gEngine.coreVarsMu);
    const bool isPerf = (perfTier == "performance" || perfTier == "ultra_low");
    const bool isQuality = (perfTier == "quality");
    gEngine.coreVars["fbneo-samplerate"] = "48000";
    gEngine.coreVars["fbneo-force-60hz"] = "enabled";
    gEngine.coreVars["fbneo-vertical-mode"] = "disabled";
    gEngine.coreVars["fbneo-diagnostic-input"] = "None";
    gEngine.coreVars["fbneo-neogeo-mode"] = "DIPSWITCH";
    gEngine.coreVars["fbneo-memcard-mode"] = "per-game";
    gEngine.coreVars["fbneo-hiscores"] = "enabled";
    gEngine.coreVars["fbneo-socd"] = "2";
    gEngine.coreVars["fbneo-allow-depth-32"] = isQuality ? "enabled" : "disabled";
    gEngine.coreVars["fbneo-fm-interpolation"] = isQuality ? "4-point 3rd order" : "disabled";
    gEngine.coreVars["fbneo-sample-interpolation"] =
        isPerf ? "disabled" : (isQuality ? "4-point 3rd order" : "2-point 1st order");
    gEngine.coreVars["fbneo-cpu-speed-adjust"] =
        isPerf ? "100%" : (isQuality ? "130%" : "120%");
    gEngine.coreVars["fbneo-frameskip-type"] = isPerf ? "Auto" : "disabled";
    gEngine.coreVars["fbneo-frameskip-manual-threshold"] = "33";
    if (markDirty) {
        gEngine.coreVarsDirty.store(true, std::memory_order_release);
    }
}

void applyHeavyCoreOptions(const std::string& corePath, const std::string& perfTier, bool markDirty) {
    std::string lower = corePath;
    std::transform(lower.begin(), lower.end(), lower.begin(), [](unsigned char c) {
        return static_cast<char>(std::tolower(c));
    });
    const bool isPerf = (perfTier == "performance" || perfTier == "ultra_low");
    std::lock_guard<std::mutex> lk(gEngine.coreVarsMu);

    if (lower.find("dolphin") != std::string::npos) {
        // Valores exactos verificados en retro_core_option_v2_definition de libretro_dolphin.so:
        // - dolphin_efb_scale: "1".."10" (antes "1x (640x528)" no coincidía)
        // - dolphin_shader_compilation_mode: "3" = Async Skip Drawing (elimina stutter de shaders)
        // - dolphin_efb_access_enable=disabled + defer_efb_copies + fast_depth + immediate_xfb + dual-core
        gEngine.coreVars["dolphin_renderer"] = "Hardware";
        gEngine.coreVars["dolphin_cpu_core"] = "JITARM64";
        gEngine.coreVars["dolphin_efb_scale"] = (perfTier == "quality") ? "2" : "1";
        gEngine.coreVars["dolphin_dsp_hle"] = "enabled";
        gEngine.coreVars["dolphin_dsp_jit"] = "enabled";
        gEngine.coreVars["dolphin_fastmem"] = "enabled";
        gEngine.coreVars["dolphin_main_cpu_thread"] = "enabled";
        gEngine.coreVars["dolphin_widescreen"] = "enabled";
        gEngine.coreVars["dolphin_progressive_scan"] = "enabled";
        gEngine.coreVars["dolphin_pal60"] = "enabled";
        gEngine.coreVars["dolphin_shader_compilation_mode"] = "3";
        gEngine.coreVars["dolphin_wait_for_shaders"] = "disabled";
        gEngine.coreVars["dolphin_efb_to_texture"] = "enabled";
        gEngine.coreVars["dolphin_efb_access_enable"] = "disabled";
        gEngine.coreVars["dolphin_efb_emulate_format_changes"] = "disabled";
        gEngine.coreVars["dolphin_defer_efb_copies"] = "enabled";
        gEngine.coreVars["dolphin_fast_depth_calculation"] = "enabled";
        gEngine.coreVars["dolphin_immediate_xfb"] = "enabled";
        gEngine.coreVars["dolphin_disable_copy_filter"] = "enabled";
        gEngine.coreVars["dolphin_gpu_texture_decoding"] = "enabled";
        gEngine.coreVars["dolphin_fast_disc_speed"] = "enabled";
        gEngine.coreVars["dolphin_cpu_clock_rate"] = isPerf ? "0.70" : "1.00";
        gEngine.coreVars["dolphin_skip_dupe_frames"] = "enabled";
        gEngine.coreVars["dolphin_language"] = "Spanish";
    } else if (lower.find("flycast") != std::string::npos) {
        // Claves y valores verificados en libretro_flycast.so (API 21, GLES 3.0, HLE BIOS).
        gEngine.coreVars["reicast_hle_bios"] = "enabled";
        gEngine.coreVars["reicast_threaded_rendering"] = "enabled";
        gEngine.coreVars["reicast_internal_resolution"] = isPerf ? "640x480" : "960x720";
        gEngine.coreVars["reicast_anisotropic_filtering"] = isPerf ? "off" : "2";
        gEngine.coreVars["reicast_auto_skip_frame"] = isPerf ? "some" : "disabled";
        gEngine.coreVars["reicast_widescreen_hack"] = "enabled";
        gEngine.coreVars["reicast_alpha_sorting"] =
            isPerf ? "per-strip (fast, least accurate)" : "per-triangle (normal)";
        gEngine.coreVars["reicast_sh4clock"] = isPerf ? "100" : "120";
        gEngine.coreVars["reicast_delay_frame_swapping"] = "disabled";
        gEngine.coreVars["reicast_emulate_framebuffer"] = "disabled";
        gEngine.coreVars["reicast_detect_vsync_swap_interval"] = "disabled";
        gEngine.coreVars["reicast_gdrom_fast_loading"] = "enabled";
        gEngine.coreVars["reicast_enable_dsp"] = isPerf ? "disabled" : "enabled";
        gEngine.coreVars["reicast_mipmapping"] = "enabled";
        gEngine.coreVars["reicast_language"] = "Spanish";
    } else if (lower.find("citra") != std::string::npos) {
        // Claves verificadas en libretro_citra.so (API 21, GLES 3.0, New 3DS JIT + Fast Shaders).
        gEngine.coreVars["citra_use_cpu_jit"] = "enabled";
        gEngine.coreVars["citra_use_hw_shaders"] = "enabled";
        gEngine.coreVars["citra_use_hw_shader_cache"] = "enabled";
        gEngine.coreVars["citra_use_shader_jit"] = "enabled";
        gEngine.coreVars["citra_resolution_factor"] =
            (perfTier == "quality") ? "2x" : "1x (Native)";
        gEngine.coreVars["citra_layout_option"] = "Large Screen, Small Screen";
        gEngine.coreVars["citra_touch_touchscreen"] = "enabled";
        gEngine.coreVars["citra_is_new_3ds"] = "enabled";
        gEngine.coreVars["citra_use_acc_mul"] = "disabled";
        gEngine.coreVars["citra_use_acc_geo_shaders"] = "disabled";
        gEngine.coreVars["citra_texture_filter"] = "none";
        gEngine.coreVars["citra_texture_sampling"] = "Linear";
        gEngine.coreVars["citra_language"] = "Spanish";
    } else if (lower.find("yabasanshiro") != std::string::npos) {
        // Claves verificadas en libretro_yabasanshiro.so (API 21, GLES 3.0, HLE BIOS + SH2 Dynarec).
        gEngine.coreVars["yabasanshiro_force_hle_bios"] = "enabled";
        gEngine.coreVars["yabasanshiro_sh2coretype"] = "dynarec";
        gEngine.coreVars["yabasanshiro_polygon_mode"] = "perspective_correction";
        gEngine.coreVars["yabasanshiro_resolution_mode"] =
            (perfTier == "quality") ? "2x" : "original";
        gEngine.coreVars["yabasanshiro_frameskip"] = isPerf ? "enabled" : "disabled";
        gEngine.coreVars["yabasanshiro_rbg_resolution_mode"] = "original";
        gEngine.coreVars["yabasanshiro_rbg_use_compute_shader"] = "disabled";
        gEngine.coreVars["yabasanshiro_system_language"] = "Spanish";
    } else if (lower.find("xemu") != std::string::npos) {
        gEngine.coreVars["xemu_renderer"] = inutix::VkRenderer::isAvailable() ? "vulkan" : "opengl";
        gEngine.coreVars["xemu_cpu_boost"] = "enabled";
        gEngine.coreVars["xemu_hard_fpu"] = "enabled";
        gEngine.coreVars["xemu_memory"] = "64";
        gEngine.coreVars["xemu_vp_workers"] = "0";
        gEngine.coreVars["xemu_audio_thread"] = "enabled";
        gEngine.coreVars["xemu_use_dsp"] = isPerf ? "disabled" : "enabled";
        gEngine.coreVars["xemu_hrtf"] = "disabled";
        gEngine.coreVars["xemu_async_pipelines"] = "enabled";
        gEngine.coreVars["xemu_skip_boot_anim"] = "enabled";
        gEngine.coreVars["xemu_display_sync"] = "disabled";
        gEngine.coreVars["xemu_surface_scale"] = "1";
        gEngine.coreVars["xemu_anisotropic_filtering"] = isPerf ? "1" : "2";
        gEngine.coreVars["xemu_texture_upscaling"] = isPerf ? "nearest" : "auto";
        gEngine.coreVars["xemu_aspect_ratio"] = "auto";
        gEngine.coreVars["xemu_language"] = "english";
        gEngine.coreVars["xemu_vk_fast_paths"] = "no_gpl";
    } else if (lower.find("xenia") != std::string::npos) {
        gEngine.coreVars["xenia_graphics_api"] = "vulkan";
        gEngine.coreVars["xenia_draw_resolution_scale"] = "1";
        gEngine.coreVars["xenia_draw_resolution_scale_threshold"] = "0";
        gEngine.coreVars["xenia_internal_display_resolution"] = isPerf ? "5" : "8";
        gEngine.coreVars["xenia_async_shader_compilation"] = "disabled";
        gEngine.coreVars["xenia_store_shaders"] = "disabled";
        gEngine.coreVars["xenia_anisotropic_filtering"] = isPerf ? "0" : "1";
        gEngine.coreVars["xenia_occlusion_query"] = "fake";
        gEngine.coreVars["xenia_render_target_path"] = "performance";
        // CRÍTICO en Android Adreno/Mali (sin VK_EXT_external_memory_host):
        // readback_resolve=enabled fuerza copias staging síncronas GPU->CPU de 1–7 s por frame.
        gEngine.coreVars["xenia_readback_resolve"] = "disabled";
        gEngine.coreVars["xenia_clear_memory_page_state"] = "disabled";
        gEngine.coreVars["xenia_half_pixel_offset"] = "enabled";
        gEngine.coreVars["xenia_dedicated_xma_thread"] = "enabled";
        gEngine.coreVars["xenia_xma_decoder"] = "new";
        gEngine.coreVars["xenia_audio_enabled"] = "enabled";
        gEngine.coreVars["xenia_audio_channels"] = "stereo";
        gEngine.coreVars["xenia_widescreen"] = "enabled";
        gEngine.coreVars["xenia_unlock_framerate"] = "disabled";
        gEngine.coreVars["xenia_wait_for_frame"] = "disabled";
        gEngine.coreVars["xenia_protect_zero"] = "enabled";
        gEngine.coreVars["xenia_break_on_unimplemented_instructions"] = "disabled";
        gEngine.coreVars["xenia_apply_patches"] = "enabled";
        gEngine.coreVars["xenia_log_level"] = "none";
        gEngine.coreVars["xenia_user_language"] = "Spanish";
        gEngine.coreVars["xenia_user_country"] = "Mexico";
        gEngine.coreVars["xenia_gpu_allow_invalid_fetch_constants"] = "enabled";
        gEngine.coreVars["xenia_gpu_allow_invalid_upload_range"] = "enabled";
    } else if (lower.find("cemu") != std::string::npos) {
        gEngine.coreVars["cemu_cpu_mode"] = "multicore_recompiler";
        gEngine.coreVars["cemu_thread_quantum"] = (perfTier == "quality") ? "60000" : "45000";
        gEngine.coreVars["cemu_internal_resolution"] =
            isPerf ? "0.5x" : ((perfTier == "quality") ? "native" : "0.75x");
        gEngine.coreVars["cemu_accurate_shader_mul"] = "disabled";
        gEngine.coreVars["cemu_async_shader_compile"] = "enabled";
        gEngine.coreVars["cemu_precompiled_shaders"] = "enabled";
        gEngine.coreVars["cemu_gx2drawdone_sync"] = "disabled";
        gEngine.coreVars["cemu_render_ahead"] = "disabled";
        gEngine.coreVars["cemu_bc1_16bit"] = "enabled";
        gEngine.coreVars["cemu_vk_accurate_barriers"] = "disabled";
        gEngine.coreVars["cemu_audio_thread"] = "enabled";
        gEngine.coreVars["cemu_audio_channels"] = "stereo";
        gEngine.coreVars["cemu_console_language"] = "Spanish";
        gEngine.coreVars["cemu_gamepad_motion"] = "disabled";
        gEngine.coreVars["cemu_number_of_screen_layouts"] = "2";
        gEngine.coreVars["cemu_screen_layout1"] = "Default Screen";
    } else if (lower.find("parallel") != std::string::npos || lower.find("n64") != std::string::npos) {
        gEngine.coreVars["parallel-n64-cpucore"] = "dynamic_recompiler";
        gEngine.coreVars["parallel-n64-gfxplugin"] = "gln64";
        gEngine.coreVars["parallel-n64-rspplugin"] = "hle";
        gEngine.coreVars["parallel-n64-virefresh"] = "2200";
        gEngine.coreVars["parallel-n64-gfxplugin-accuracy"] = isPerf ? "low" : "medium";
        gEngine.coreVars["parallel-n64-dithering"] = "disabled";
        gEngine.coreVars["parallel-n64-send_allist_to_hle_rsp"] = "hle";
        gEngine.coreVars["parallel-n64-screensize"] =
            (perfTier == "quality") ? "960x720" : "640x480";
        gEngine.coreVars["parallel-n64-filtering"] = "automatic";
    } else if (lower.find("melonds") != std::string::npos) {
        gEngine.coreVars["melonds_jit_enable"] = "enabled";
        gEngine.coreVars["melonds_jit_branch_optimisations"] = "enabled";
        gEngine.coreVars["melonds_jit_literal_optimisations"] = "enabled";
        gEngine.coreVars["melonds_jit_fast_memory"] = "enabled";
        gEngine.coreVars["melonds_jit_block_size"] = "32";
        gEngine.coreVars["melonds_audio_interpolation"] = isPerf ? "None" : "Linear";
    } else if (lower.find("pcsx_rearmed") != std::string::npos) {
        gEngine.coreVars["pcsx_rearmed_psxclock"] = "75";
        gEngine.coreVars["pcsx_rearmed_gteregsunneeded"] = "enabled";
        gEngine.coreVars["pcsx_rearmed_spu_interpolation"] = "simple";
        gEngine.coreVars["pcsx_rearmed_frameskip_type"] = isPerf ? "auto_threshold" : "disabled";
    } else {
        return;
    }

    if (markDirty) {
        gEngine.coreVarsDirty.store(true, std::memory_order_release);
    }
}

void emulationLoop() {
    using namespace std::chrono;

    JNIEnv* emuEnv = nullptr;
    bool attachedJni = false;
    if (gJvm != nullptr) {
        if (gJvm->AttachCurrentThread(&emuEnv, nullptr) == JNI_OK) {
            attachedJni = true;
        }
    }

    // Prioridad alta en el planificador Android (EAS/WALT) para correr en núcleos Prime/Big
    // + timer slack de 1 ns (elimina jitter de 0.5–2 ms del kernel Linux en sleep_until).
    setpriority(PRIO_PROCESS, 0, -10);
    prctl(PR_SET_TIMERSLACK, 1, 0, 0, 0);

    // 1. Inicializar Vulkan HW presenter (si el core pidió RETRO_HW_CONTEXT_VULKAN)
    //    o EGL/OpenGL ES 3.0+ en el MISMO hilo que corre retro_run().
    if (gEngine.vkRenderEnabled) {
        if (!gEngine.vk.init(gEngine.window, gEngine.vkNegotiation)) {
            LOGE("Vulkan HW init failed on emu thread");
            gEngine.running.store(false, std::memory_order_release);
            if (attachedJni && gJvm) gJvm->DetachCurrentThread();
            return;
        }
        if (gEngine.hwCallback.context_reset) {
            gEngine.hwCallback.context_reset();
        }
    } else {
        const bool wantGles3 = gEngine.hwRenderEnabled;
        if (!gEngine.gl.init(gEngine.window, wantGles3)) {
            LOGE("EGL init failed on emu thread");
            gEngine.running.store(false, std::memory_order_release);
            if (attachedJni && gJvm) gJvm->DetachCurrentThread();
            return;
        }
        if (gEngine.coreSetRotation) {
            gEngine.gl.setRotation(gEngine.coreRotation);
        }
        if (gEngine.hwRenderEnabled) {
            unsigned fw = 0, fh = 0;
            computeHwFboSize(fw, fh);
            gEngine.gl.ensureHwFramebuffer(fw, fh, gEngine.hwCallback.depth, gEngine.hwCallback.stencil);
            if (gEngine.hwCallback.context_reset) {
                gEngine.hwCallback.context_reset();
            }
        }
    }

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
    auto relaySendFn = [emuEnv](const uint8_t* data, size_t size) {
        // Push inmediato JNI (<0.5 ms) para eliminar latencia de polling de 16 ms
        if (emuEnv != nullptr && dispatchOutboundPacketJni(emuEnv, data, size)) {
            return;
        }
        std::lock_guard<std::mutex> lk(gEngine.outboxMu);
        if (gEngine.outboxPackets.size() >= 16) {
            gEngine.outboxPackets.erase(gEngine.outboxPackets.begin());
        }
        gEngine.outboxPackets.emplace_back(data, data + size);
    };

    auto ramHashFn = []() -> uint32_t {
        if (!gEngine.core.get_memory_data || !gEngine.core.get_memory_size) return 0;
        size_t sz = gEngine.core.get_memory_size(RETRO_MEMORY_SYSTEM_RAM);
        if (sz < 1024u || sz > (8u * 1024u * 1024u)) return 0;
        const void* ptr = gEngine.core.get_memory_data(RETRO_MEMORY_SYSTEM_RAM);
        if (!ptr) return 0;
        return inutix::RollbackEngine::crc32(reinterpret_cast<const uint8_t*>(ptr), sz);
    };

    while (gEngine.running.load(std::memory_order_acquire)) {
        // Verificar si llegó un nuevo Surface desde Flutter al volver de segundo plano
        {
            ANativeWindow* nextWin = nullptr;
            bool swapWin = false;
            {
                std::lock_guard<std::mutex> lk(gEngine.windowMu);
                if (gEngine.hasPendingWindow) {
                    nextWin = gEngine.pendingWindow;
                    gEngine.pendingWindow = nullptr;
                    gEngine.hasPendingWindow = false;
                    swapWin = true;
                }
            }
            if (swapWin && nextWin != nullptr) {
                if (gEngine.window) {
                    ANativeWindow_release(gEngine.window);
                }
                gEngine.window = nextWin;
                if (gEngine.vkRenderEnabled) {
                    gEngine.vk.recoverSurface(gEngine.window);
                } else {
                    int rec = gEngine.gl.recoverSurface(gEngine.window);
                    if (rec == 2 && gEngine.hwRenderEnabled) {
                        unsigned fw = 0, fh = 0;
                        computeHwFboSize(fw, fh);
                        gEngine.gl.ensureHwFramebuffer(fw, fh, gEngine.hwCallback.depth, gEngine.hwCallback.stencil);
                        if (gEngine.hwCallback.context_reset) {
                            gEngine.hwCallback.context_reset();
                        }
                    }
                }
                nextTick = steady_clock::now();
            }
        }

        if (gEngine.paused.load(std::memory_order_relaxed)) {
            std::this_thread::sleep_for(milliseconds(12));
            nextTick = steady_clock::now();
            continue;
        }

        // Al reanudar tras background/cambio de app, validar superficie EGL y audio Oboe
        if (gEngine.pendingResumeCheck.exchange(false, std::memory_order_relaxed) ||
            (!gEngine.vkRenderEnabled && gEngine.gl.needsSurfaceRecovery())) {
            gEngine.audio.ensureRunning();
            if (!gEngine.vkRenderEnabled) {
                gEngine.gl.refreshSurfaceSize();
            }
            if (!gEngine.vkRenderEnabled && gEngine.gl.needsSurfaceRecovery() && gEngine.window != nullptr) {
                int rec = gEngine.gl.recoverSurface(gEngine.window);
                if (rec == 2 && gEngine.hwRenderEnabled) {
                    unsigned fw = 0, fh = 0;
                    computeHwFboSize(fw, fh);
                    gEngine.gl.ensureHwFramebuffer(fw, fh, gEngine.hwCallback.depth, gEngine.hwCallback.stencil);
                    if (gEngine.hwCallback.context_reset) {
                        gEngine.hwCallback.context_reset();
                    }
                }
            }
            nextTick = steady_clock::now();
        }
        // Recrear EGLSurface/FBO HW (GL) o swapchain (Vulkan) al cambiar de tier en vivo.
        if (gEngine.pendingSurfaceResize.exchange(false, std::memory_order_acq_rel) &&
            gEngine.window != nullptr) {
            if (gEngine.vkRenderEnabled) {
                gEngine.vk.recoverSurface(gEngine.window);
                gEngine.pendingHwFboResize.store(false, std::memory_order_release);
            } else {
                int rec = gEngine.gl.recoverSurface(gEngine.window);
                if (rec == 2 && gEngine.hwRenderEnabled) {
                    unsigned fw = 0, fh = 0;
                    computeHwFboSize(fw, fh);
                    gEngine.gl.ensureHwFramebuffer(fw, fh, gEngine.hwCallback.depth, gEngine.hwCallback.stencil);
                    gEngine.pendingHwFboResize.store(false, std::memory_order_release);
                    if (gEngine.hwCallback.context_reset) {
                        gEngine.hwCallback.context_reset();
                    }
                }
            }
            nextTick = steady_clock::now();
        }
        if (gEngine.pendingHwFboResize.exchange(false, std::memory_order_acq_rel) &&
            gEngine.hwRenderEnabled && !gEngine.vkRenderEnabled) {
            unsigned fw = 0, fh = 0;
            computeHwFboSize(fw, fh);
            gEngine.gl.ensureHwFramebuffer(fw, fh, gEngine.hwCallback.depth, gEngine.hwCallback.stencil);
        }

        if (gEngine.pendingReset.exchange(false)) {
            if (gEngine.core.reset) gEngine.core.reset();
        }
        {
            bool doCheatReset = false;
            std::vector<PendingCheatOp> cheatsToApply;
            {
                std::lock_guard<std::mutex> lk(gEngine.cheatMu);
                if (gEngine.pendingCheatReset) {
                    doCheatReset = true;
                    gEngine.pendingCheatReset = false;
                }
                if (!gEngine.pendingCheats.empty()) {
                    cheatsToApply.swap(gEngine.pendingCheats);
                }
            }
            if (doCheatReset && gEngine.core.cheat_reset) {
                gEngine.core.cheat_reset();
            }
            if (!cheatsToApply.empty() && gEngine.core.cheat_set) {
                for (const auto& op : cheatsToApply) {
                    gEngine.core.cheat_set(op.index, op.enabled, op.code.c_str());
                }
            }
        }
        {
            int pendingPorts = gEngine.pendingControllerPortPlayers.exchange(
                0, std::memory_order_acq_rel);
            if (pendingPorts > 0) {
                applyControllerPortsForPlayers(pendingPorts);
            }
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
                localMask, saveFn, loadFn, stepFn, relaySendFn, ramHashFn);

            int32_t cf = gEngine.rollback.currentFrame();
            if (gEngine.wantSnapshot.exchange(false, std::memory_order_acq_rel)) {
                std::vector<uint8_t> snap;
                if (serializeCoreInto(snap)) {
                    const bool isHeavySnap = snap.size() >= (512u * 1024u);
                    if (isHeavySnap && cf < 60) {
                        // Solo en el join inicial: pausar el reloj mientras el invitado descarga
                        // el primer snapshot. En estado estacionario el host NO se congela:
                        // el invitado salta con resetTimelineToFrame y la redundancia UDP (12)
                        // cubre los frames que el host avanzó de más.
                        gEngine.rollback.beginSyncHold(cf, 2200);
                    }
                    {
                        std::lock_guard<std::mutex> lk(gEngine.snapshotMu);
                        gEngine.latestStateRaw.swap(snap);
                        gEngine.latestStateFrame = cf;
                        gEngine.snapshotSeq++;
                    }
                    gEngine.snapshotCv.notify_all();
                }
            }
        } else {
            gEngine.inRollbackFrame.store(false, std::memory_order_relaxed);
            if (gEngine.audioBufferStatusCb) {
                const unsigned occ = gEngine.audio.fillPercent();
                const bool underrun = gEngine.audio.consumeUnderrunFlag();
                gEngine.audioBufferStatusCb(true, occ, underrun);
            }
            gEngine.core.run();
            if (gEngine.wantSnapshot.exchange(false, std::memory_order_acq_rel)) {
                std::vector<uint8_t> snap;
                if (serializeCoreInto(snap)) {
                    {
                        std::lock_guard<std::mutex> lk(gEngine.snapshotMu);
                        gEngine.latestStateRaw.swap(snap);
                        gEngine.latestStateFrame = 0;
                        gEngine.snapshotSeq++;
                    }
                    gEngine.snapshotCv.notify_all();
                }
            }
        }

        framesInSec++;
        auto now = steady_clock::now();
        auto elapsedMs = duration_cast<milliseconds>(now - fpsTimer).count();
        if (elapsedMs >= 1000) {
            const long long denom = std::max<long long>(1, elapsedMs);
            gEngine.measuredFps.store(
                static_cast<int>((framesInSec * 1000 + denom / 2) / denom),
                std::memory_order_relaxed);
            framesInSec = 0;
            fpsTimer = now;
        }

        double fps = std::clamp(gEngine.targetFps, 30.0, 120.0);
        // Normalizar frecuencias sub-60 Hz (GBA 59.73, NDS 59.83, PS1 59.94, Arcade 59.18)
        // a 60.05 Hz exactos para eliminar micro-judder y sostener >= 60 FPS en pantallas 60/120 Hz.
        if (fps >= 58.0 && fps < 60.05 && !gEngine.rollback.isActive()) {
            fps = 60.05;
        }
        if (gEngine.fastForward.load(std::memory_order_relaxed) && !gEngine.rollback.isActive()) {
            double mult = std::clamp<double>(
                static_cast<double>(gEngine.fastForwardMultiplier.load(std::memory_order_relaxed)),
                1.25, 3.5);
            fps *= mult;
        }
        auto frameDur = nanoseconds(std::llround(1000000000.0 / fps)) +
                        milliseconds(extraPacingMs);
        nextTick += frameDur;
        if (nextTick < now - milliseconds(50)) {
            nextTick = now;
        }
        if (nextTick > now) {
            auto sleepTarget = nextTick - microseconds(250);
            if (sleepTarget > now) {
                std::this_thread::sleep_until(sleepTarget);
            }
            while (steady_clock::now() < nextTick) {
                std::this_thread::yield();
            }
        }
    }

    // Destruir contexto HW/GL/Vulkan en el mismo hilo
    if (gEngine.hwRenderEnabled && gEngine.hwCallback.context_destroy) {
        gEngine.hwCallback.context_destroy();
    }
    if (gEngine.vkRenderEnabled) {
        gEngine.vk.shutdown();
    } else {
        gEngine.gl.destroy();
    }
    if (attachedJni && gJvm) {
        gJvm->DetachCurrentThread();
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
        if (gEngine.gameLoaded) {
            saveSramToDisk();
            if (gEngine.core.unload_game) gEngine.core.unload_game();
            gEngine.gameLoaded = false;
        }
        if (gEngine.core.deinit) gEngine.core.deinit();
        dlclose(gEngine.core.handle);
        gEngine.core = CoreApi{};
    }
    gEngine.hwRenderEnabled = false;
    gEngine.vkRenderEnabled = false;
    gEngine.preferVulkanCore = false;
    gEngine.vkNegotiation = nullptr;
    gEngine.hwCallback = retro_hw_render_callback{};
    gEngine.romData.clear();
    {
        std::lock_guard<std::mutex> lk(gEngine.cheatMu);
        gEngine.pendingCheatReset = false;
        gEngine.pendingCheats.clear();
    }
    {
        std::lock_guard<std::mutex> lk(gEngine.outboxMu);
        gEngine.outboxPackets.clear();
    }
    {
        std::lock_guard<std::mutex> lk(gEngine.windowMu);
        if (gEngine.pendingWindow) {
            ANativeWindow_release(gEngine.pendingWindow);
            gEngine.pendingWindow = nullptr;
        }
        gEngine.hasPendingWindow = false;
    }
    if (gEngine.window) {
        ANativeWindow_release(gEngine.window);
        gEngine.window = nullptr;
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

JNIEXPORT jint JNICALL JNI_OnLoad(JavaVM* vm, void*) {
    gJvm = vm;
    return JNI_VERSION_1_6;
}

JNIEXPORT void JNICALL
Java_dev_cesar_tubotv_InutixRetroNative_nativeRegisterPacketSink(
    JNIEnv* env, jobject, jobject sinkObj) {
    std::lock_guard<std::mutex> lk(gSinkMu);
    if (gPacketSinkObj) {
        env->DeleteGlobalRef(gPacketSinkObj);
        gPacketSinkObj = nullptr;
        gOnPacketMid = nullptr;
    }
    if (sinkObj) {
        jclass cls = env->GetObjectClass(sinkObj);
        if (cls) {
            jmethodID mid = env->GetMethodID(cls, "onNativeRollbackPacket", "([B)V");
            if (mid) {
                gPacketSinkObj = env->NewGlobalRef(sinkObj);
                gOnPacketMid = mid;
            }
            env->DeleteLocalRef(cls);
        }
    }
}

JNIEXPORT void JNICALL
Java_dev_cesar_tubotv_InutixRetroNative_nativeRebindSurface(
    JNIEnv* env, jobject, jobject surface) {
    if (!surface || !gEngine.running.load(std::memory_order_acquire)) return;
    ANativeWindow* win = ANativeWindow_fromSurface(env, surface);
    if (!win) return;
    std::lock_guard<std::mutex> lk(gEngine.windowMu);
    if (gEngine.pendingWindow) {
        ANativeWindow_release(gEngine.pendingWindow);
    }
    gEngine.pendingWindow = win;
    gEngine.hasPendingWindow = true;
}

JNIEXPORT void JNICALL
Java_dev_cesar_tubotv_InutixRetroNative_nativeNotifyPeerSilent(
    JNIEnv*, jobject, jint slot) {
    gEngine.rollback.notifyPeerSilent(slot);
}

JNIEXPORT void JNICALL
Java_dev_cesar_tubotv_InutixRetroNative_nativeRequestResync(JNIEnv*, jobject) {
    gEngine.rollback.requestResync();
}

JNIEXPORT void JNICALL
Java_dev_cesar_tubotv_InutixRetroNative_nativeSetUdpPeers(
    JNIEnv* env,
    jobject,
    jstring pubHostJ,
    jint pubPort,
    jstring localHostJ,
    jint localPort) {
    const char* pubC = pubHostJ ? env->GetStringUTFChars(pubHostJ, nullptr) : nullptr;
    const char* locC = localHostJ ? env->GetStringUTFChars(localHostJ, nullptr) : nullptr;
    std::string pubH = pubC ? pubC : "";
    std::string locH = locC ? locC : "";
    if (pubC) env->ReleaseStringUTFChars(pubHostJ, pubC);
    if (locC) env->ReleaseStringUTFChars(localHostJ, locC);
    gEngine.rollback.setUdpPeers(pubH, pubPort, locH, localPort);
}

JNIEXPORT jstring JNICALL
Java_dev_cesar_tubotv_InutixRetroNative_nativeGetPublicUdpEndpoint(JNIEnv* env, jobject) {
    std::string ep = gEngine.rollback.discoveredPublicEndpoint();
    return env->NewStringUTF(ep.c_str());
}

JNIEXPORT void JNICALL
Java_dev_cesar_tubotv_InutixRetroNative_nativeSetUdpRelay(
    JNIEnv* env, jobject, jstring hostJ, jint port, jlong token) {
    const char* hostC = hostJ ? env->GetStringUTFChars(hostJ, nullptr) : nullptr;
    std::string host = hostC ? hostC : "";
    if (hostC) env->ReleaseStringUTFChars(hostJ, hostC);
    gEngine.rollback.setUdpRelay(host, port, static_cast<uint32_t>(token & 0xFFFFFFFFLL));
}

JNIEXPORT jboolean JNICALL
Java_dev_cesar_tubotv_InutixRetroNative_nativeStart(
    JNIEnv* env,
    jobject,
    jstring corePathJ,
    jstring romPathJ,
    jstring systemDirJ,
    jstring saveDirJ,
    jstring sramPathJ,
    jobject surface,
    jstring perfModeJ) {
    std::lock_guard<std::mutex> apiLk(gEngine.apiMu);
    unloadInternal();

    const char* corePathC = env->GetStringUTFChars(corePathJ, nullptr);
    const char* romPathC = env->GetStringUTFChars(romPathJ, nullptr);
    const char* sysDirC = env->GetStringUTFChars(systemDirJ, nullptr);
    const char* saveDirC = env->GetStringUTFChars(saveDirJ, nullptr);
    const char* sramPathC = env->GetStringUTFChars(sramPathJ, nullptr);
    const char* perfModeC = perfModeJ ? env->GetStringUTFChars(perfModeJ, nullptr) : nullptr;

    std::string corePath = corePathC ? corePathC : "";
    std::string romPath = romPathC ? romPathC : "";
    gEngine.systemDir = sysDirC ? sysDirC : "";
    gEngine.saveDir = saveDirC ? saveDirC : "";
    gEngine.sramPath = sramPathC ? sramPathC : "";
    std::string perfMode = perfModeC ? perfModeC : "auto";

    env->ReleaseStringUTFChars(corePathJ, corePathC);
    env->ReleaseStringUTFChars(romPathJ, romPathC);
    env->ReleaseStringUTFChars(systemDirJ, sysDirC);
    env->ReleaseStringUTFChars(saveDirJ, saveDirC);
    env->ReleaseStringUTFChars(sramPathJ, sramPathC);
    if (perfModeC) env->ReleaseStringUTFChars(perfModeJ, perfModeC);

    // Opciones óptimas por núcleo para 60 FPS fluidos hasta en MediaTek gama media/baja
    {
        std::lock_guard<std::mutex> lk(gEngine.coreVarsMu);
        gEngine.coreVars.clear();
    }
    gEngine.coreVarsDirty.store(false, std::memory_order_release);
    gEngine.pendingSurfaceResize.store(false, std::memory_order_release);
    gEngine.pendingHwFboResize.store(false, std::memory_order_release);
    gEngine.isPs2Core = (corePath.find("pcsx2") != std::string::npos ||
                         corePath.find("pcee2") != std::string::npos ||
                         corePath.find("lrps2") != std::string::npos);
    gEngine.isFbNeoCore = (corePath.find("fbneo") != std::string::npos);
    gEngine.coreSetRotation = false;
    gEngine.coreRotation = 0u;
    gEngine.audioBufferStatusCb = nullptr;
    gEngine.gl.setRotation(0u);
    gEngine.preferVulkanCore = (gEngine.isPs2Core ||
                                corePath.find("xemu") != std::string::npos ||
                                corePath.find("xenia") != std::string::npos ||
                                corePath.find("cemu") != std::string::npos);
    // PS1 (2x NEON HD real + 75 MHz anti-slowdown + 60 FPS + determinismo estricto GGPO)
    gEngine.coreVars["pcsx_rearmed_bios"] = "auto";
    gEngine.coreVars["pcsx_rearmed_drc"] = "enabled";
    gEngine.coreVars["pcsx_rearmed_drc_thread"] = "disabled";
    gEngine.coreVars["pcsx_rearmed_gpu_thread_rendering"] = "disabled";
    gEngine.coreVars["pcsx_rearmed_spu_thread"] = "disabled";
    gEngine.coreVars["pcsx_rearmed_cd_readahead"] = "0";
    gEngine.coreVars["pcsx_rearmed_cd_turbo"] = "disabled";
    gEngine.coreVars["pcsx_rearmed_memcard2"] = "disabled";
    gEngine.coreVars["pcsx_rearmed_neon_enhancement_enable"] = "enabled";
    gEngine.coreVars["pcsx_rearmed_neon_enhancement_no_main"] = "disabled";
    gEngine.coreVars["pcsx_rearmed_neon_interlace_enable_v2"] = "disabled";
    gEngine.coreVars["pcsx_rearmed_dithering"] = "disabled";
    gEngine.coreVars["pcsx_rearmed_psxclock"] = "75";
    gEngine.coreVars["pcsx_rearmed_gteregsunneeded"] = "enabled";
    gEngine.coreVars["pcsx_rearmed_spu_interpolation"] = "simple";
    gEngine.coreVars["pcsx_rearmed_frameskip_type"] =
        (perfMode == "performance" || perfMode == "ultra_low") ? "auto_threshold" : "disabled";
    // Multitap PS1 en modo auto: activa 3-4 jugadores en juegos compatibles (CTR, Crash Bash, Bomberman) sin romper 1P/2P
    gEngine.coreVars["pcsx_rearmed_multitap"] = "auto";
    gEngine.coreVars["pcsx_rearmed_multitap1"] = "auto";
    gEngine.coreVars["pcsx_rearmed_multitap2"] = "disabled";
    // Arcade (FBNeo) — rotación vertical->horizontal en el frontend (GlRenderer 90° CW)
    gEngine.coreVars["fbneo-vertical-mode"] = "disabled";
    // PSP (PPSSPP — valores exactos case-sensitive verificados en libretro_ppsspp.so)
    // OpenGL ES 3.x + ARM64 Dynarec JIT + GPU readback skip + pipelining 2 frames
    gEngine.coreVars["ppsspp_cpu_core"] = "JIT";
    gEngine.coreVars["ppsspp_backend"] = "opengl";
    gEngine.coreVars["ppsspp_software_rendering"] = "disabled";
    gEngine.coreVars["ppsspp_fast_memory"] = "enabled";
    gEngine.coreVars["ppsspp_ignore_bad_memory_access"] = "enabled";
    gEngine.coreVars["ppsspp_io_timing_method"] = "Fast";
    gEngine.coreVars["ppsspp_force_lag_sync"] = "disabled";
    gEngine.coreVars["ppsspp_frame_duplication"] = "enabled";
    gEngine.coreVars["ppsspp_detect_vsync_swap_interval"] = "disabled";
    gEngine.coreVars["ppsspp_inflight_frames"] = "Up to 2";
    gEngine.coreVars["ppsspp_depth_raster"] = "off";
    gEngine.coreVars["ppsspp_skip_buffer_effects"] = "disabled";
    gEngine.coreVars["ppsspp_skip_gpu_readbacks"] = "enabled";
    gEngine.coreVars["ppsspp_mulitsample_level"] = "Disabled";
    gEngine.coreVars["ppsspp_texture_filtering"] = "Auto";
    gEngine.coreVars["ppsspp_texture_scaling_level"] = "disabled";
    gEngine.coreVars["ppsspp_texture_deposterize"] = "disabled";
    gEngine.coreVars["ppsspp_texture_shader"] = "disabled";
    gEngine.coreVars["ppsspp_cropto16x9"] = "enabled";
    gEngine.coreVars["ppsspp_psp_model"] = "psp_2000_3000";
    gEngine.coreVars["ppsspp_language"] = "Spanish";
    if (perfMode == "performance") {
        gEngine.coreVars["ppsspp_internal_resolution"] = "480x272";
        gEngine.coreVars["ppsspp_locked_cpu_speed"] = "disabled";
        gEngine.coreVars["ppsspp_frameskip"] = "1";
        gEngine.coreVars["ppsspp_auto_frameskip"] = "enabled";
        gEngine.coreVars["ppsspp_frameskiptype"] = "Number of frames";
        gEngine.coreVars["ppsspp_lower_resolution_for_effects"] = "Aggressive";
        gEngine.coreVars["ppsspp_texture_anisotropic_filtering"] = "disabled";
    } else if (perfMode == "quality") {
        gEngine.coreVars["ppsspp_internal_resolution"] = "1440x816";
        gEngine.coreVars["ppsspp_locked_cpu_speed"] = "333MHz";
        gEngine.coreVars["ppsspp_frameskip"] = "disabled";
        gEngine.coreVars["ppsspp_auto_frameskip"] = "disabled";
        gEngine.coreVars["ppsspp_lower_resolution_for_effects"] = "Safe";
        gEngine.coreVars["ppsspp_texture_anisotropic_filtering"] = "8x";
    } else {
        // Auto: 2x HD (960x544), 0 frameskip, reloj PSP 333MHz (elimina caídas de GTA LCS/VCS)
        gEngine.coreVars["ppsspp_internal_resolution"] = "960x544";
        gEngine.coreVars["ppsspp_locked_cpu_speed"] = "333MHz";
        gEngine.coreVars["ppsspp_frameskip"] = "disabled";
        gEngine.coreVars["ppsspp_auto_frameskip"] = "disabled";
        gEngine.coreVars["ppsspp_lower_resolution_for_effects"] = "Balanced";
        gEngine.coreVars["ppsspp_texture_anisotropic_filtering"] = "4x";
    }
    // Nintendo 64 (ParaLLEl N64 — estable en Android 11–16 con OpenGL ES + VI refresh 2200)
    gEngine.coreVars["parallel-n64-cpucore"] = "dynamic_recompiler";
    gEngine.coreVars["parallel-n64-gfxplugin"] = "gln64";
    gEngine.coreVars["parallel-n64-rspplugin"] = "hle";
    gEngine.coreVars["parallel-n64-virefresh"] = "2200";
    gEngine.coreVars["parallel-n64-gfxplugin-accuracy"] =
        (perfMode == "performance" || perfMode == "ultra_low") ? "low" : "medium";
    gEngine.coreVars["parallel-n64-dithering"] = "disabled";
    gEngine.coreVars["parallel-n64-send_allist_to_hle_rsp"] = "hle";
    gEngine.coreVars["parallel-n64-screensize"] = (perfMode == "quality") ? "960x720" : "640x480";
    gEngine.coreVars["parallel-n64-filtering"] = "automatic";
    // Nintendo DS (melonDS — JIT completo con branch/literal/fastmem)
    gEngine.coreVars["melonds_screen_layout"] = "Top/Bottom";
    gEngine.coreVars["melonds_touch_mode"] = "Touch";
    gEngine.coreVars["melonds_jit_enable"] = "enabled";
    gEngine.coreVars["melonds_jit_branch_optimisations"] = "enabled";
    gEngine.coreVars["melonds_jit_literal_optimisations"] = "enabled";
    gEngine.coreVars["melonds_jit_fast_memory"] = "enabled";
    gEngine.coreVars["melonds_jit_block_size"] = "32";
    gEngine.coreVars["melonds_audio_interpolation"] =
        (perfMode == "performance" || perfMode == "ultra_low") ? "None" : "Linear";
    gEngine.coreVars["melonds_language"] = "Spanish";
    gEngine.coreVars["melonds_boot_directly"] = "enabled";
    // 2D / Arcade (FinalBurn Neo 1.0.0.3 + SNES + GBA + NES + Genesis — anti-slowdown 60+ FPS)
    gEngine.coreVars["mgba_frameskip"] = "disabled";
    gEngine.coreVars["mgba_idle_optimization"] = "Remove Known";
    gEngine.coreVars["mgba_interframe_blending"] = "OFF";
    gEngine.coreVars["snes9x_overclock_cycles"] = "compatible";
    gEngine.coreVars["snes9x_overclock_superfx"] = "200%";
    gEngine.coreVars["fceumm_overclocking"] = "2x-Postrender";
    gEngine.coreVars["fceumm_nospritelimit"] = "enabled";
    gEngine.coreVars["genesis_plus_gx_blargg_ntsc_filter"] = "disabled";
    gEngine.coreVars["genesis_plus_gx_overclock"] = "150";
    gEngine.coreVars["genesis_plus_gx_no_sprite_limit"] = "enabled";
    applyArcadeCoreOptions(perfMode, false);
    // PlayStation 2 (PCSX2-Libretro / LRPS2 / PCEE2 — Dynarec + tiers dinámicos)
    if (gEngine.isPs2Core) {
        applyPs2CoreOptions(perfMode, false);
    }
    // Wii (Dolphin), Xbox (xemu), Xbox 360 (xenia_edge) y Wii U (Cemu) — opciones verificadas en ELF
    applyHeavyCoreOptions(corePath, perfMode, false);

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
              loadSym(handle, "retro_get_memory_size", api.get_memory_size, false) &&
              loadSym(handle, "retro_cheat_reset", api.cheat_reset, false) &&
              loadSym(handle, "retro_cheat_set", api.cheat_set, false);
    if (!ok) {
        dlclose(handle);
        return JNI_FALSE;
    }

    gEngine.core = api;
    gEngine.pixelFormat = RETRO_PIXEL_FORMAT_0RGB1555;
    gEngine.hwRenderEnabled = false;
    gEngine.hwCallback = retro_hw_render_callback{};
    gEngine.targetFps = 60.0;
    gEngine.sampleRate = 44100.0;
    gEngine.paused.store(false);
    gEngine.muted.store(false);
    gEngine.fastForward.store(false);
    gEngine.pointerPressed.store(false);
    gEngine.thumbFrameCounter = 0;
    gEngine.wantThumb.store(false, std::memory_order_relaxed);
    gEngine.pendingControllerPortPlayers.store(0, std::memory_order_relaxed);
    for (int i = 0; i < 4; ++i) {
        gEngine.inputMasks[i].store(0);
        gEngine.analogLX[i].store(0);
        gEngine.analogLY[i].store(0);
        gEngine.analogRX[i].store(0);
        gEngine.analogRY[i].store(0);
    }

    gEngine.window = surface ? ANativeWindow_fromSurface(env, surface) : nullptr;

    // En Android el cwd por defecto es `/` (sin permisos bajo SELinux).
    // Xenia Edge (Xbox 360) y otros cores consultan rutas relativas como
    // `config/<title_id>.config.toml`, `content/`, `cache/`, `patches/` vía
    // std::filesystem::status(), que lanza filesystem_error (SIGABRT) con EACCES en `/`.
    if (!gEngine.systemDir.empty()) {
        std::string lowerCoreDir = corePath;
        std::transform(lowerCoreDir.begin(), lowerCoreDir.end(), lowerCoreDir.begin(),
                       [](unsigned char c) { return static_cast<char>(std::tolower(c)); });
        std::string workDir = gEngine.systemDir;
        mkdir(workDir.c_str(), 0755);
        if (lowerCoreDir.find("xenia") != std::string::npos) {
            workDir = gEngine.systemDir + "/xenia";
            mkdir(workDir.c_str(), 0755);
            mkdir((workDir + "/config").c_str(), 0755);
            mkdir((workDir + "/content").c_str(), 0755);
            mkdir((workDir + "/cache").c_str(), 0755);
            mkdir((workDir + "/patches").c_str(), 0755);
            mkdir((workDir + "/shaders").c_str(), 0755);
            setenv("HOME", workDir.c_str(), 1);
            setenv("XDG_DATA_HOME", workDir.c_str(), 1);
        }
        if (chdir(workDir.c_str()) == 0) {
            LOGI("Core working directory set to %s", workDir.c_str());
        } else {
            LOGW("chdir(%s) failed: errno=%d", workDir.c_str(), errno);
        }
    }

    // Xenia Edge (Xbox 360) libretro no invoca xe::InitializeAndroidAppFromMainThread
    // dentro de retro_init(), dejando android_api_level=0 y ASharedMemory_create=nullptr
    // (hace fallback a /dev/ashmem bloqueado por SELinux en Android 10+ -> falla al
    // reservar el espacio de direcciones guest de 4 GB).
    using xe_init_android_t = void (*)(int, JNIEnv*, jobject, jobject);
    auto applyXeniaMobileMemoryLimits = [](void* coreHandle) {
        if (!coreHandle) return;
        int applied = 0;
        // CRÍTICO en Qualcomm Adreno 7xx/8xx: vkQueueBindSparse en buffers sparse
        // de 512 MB / 2 GB infla la memoria KGSL del driver hasta 6–8 GB (OOM/SIGKILL
        // por lmkd al entrar a gameplay 3D). Usar buffer plano fijo de 512 MB evita
        // 100% los sparse binds y elimina el bloat KGSL.
        if (auto* sparseShared = reinterpret_cast<bool*>(
                dlsym(coreHandle, "_ZN5cvars27vulkan_sparse_shared_memoryE"))) {
            *sparseShared = false;
            ++applied;
        }
        if (auto* tiledShared = reinterpret_cast<bool*>(
                dlsym(coreHandle, "_ZN5cvars19tiled_shared_memoryE"))) {
            *tiledShared = false;
            ++applied;
        }
        // Desactivar VK_KHR_dynamic_rendering en móviles (Adreno 7xx/8xx acumula
        // metadatos internos KGSL con dynamic rendering).
        if (auto* dynRender = reinterpret_cast<bool*>(
                dlsym(coreHandle, "_ZN5cvars24vulkan_dynamic_renderingE"))) {
            *dynRender = false;
            ++applied;
        }
        // Limitar hilos de compilación de pipelines QGLC a 1 (evita picos paralelos
        // de compilador Adreno QGLC de 3–6 GB al entrar a gameplay 3D).
        if (auto* pipeThreads = reinterpret_cast<int32_t*>(
                dlsym(coreHandle, "_ZN5cvars32vulkan_pipeline_creation_threadsE"))) {
            *pipeThreads = 1;
            ++applied;
        }
        // Ajustar límites de caché de texturas para memoria unificada móvil (evitar OOM).
        if (auto* texSoft = reinterpret_cast<uint32_t*>(
                dlsym(coreHandle, "_ZN5cvars31texture_cache_memory_limit_softE"))) {
            *texSoft = 256u;
            ++applied;
        }
        if (auto* texHard = reinterpret_cast<uint32_t*>(
                dlsym(coreHandle, "_ZN5cvars31texture_cache_memory_limit_hardE"))) {
            *texHard = 448u;
            ++applied;
        }
        if (auto* texLife = reinterpret_cast<uint32_t*>(
                dlsym(coreHandle, "_ZN5cvars40texture_cache_memory_limit_soft_lifetimeE"))) {
            *texLife = 10u;
            ++applied;
        }
        if (applied > 0) {
            LOGI("Applied Xenia mobile Vulkan memory guard (%d cvars: sparse=0, tiled=0, dynRender=0, pipeThreads=2, texSoft=256MB, texHard=448MB, life=10s)",
                 applied);
        }
    };
    const bool isXeniaHandle = (dlsym(handle, "_ZN2xe34InitializeAndroidAppFromMainThreadEiP7_JNIEnvP8_jobjectS3_") != nullptr);
    if (auto xeInitAndroid = reinterpret_cast<xe_init_android_t>(
            dlsym(handle, "_ZN2xe34InitializeAndroidAppFromMainThreadEiP7_JNIEnvP8_jobjectS3_"))) {
        const int apiLevel = android_get_device_api_level();
        xeInitAndroid(apiLevel, env, nullptr, nullptr);
        LOGI("Initialized Xenia Android subsystem (API %d, ASharedMemory_create enabled)", apiLevel);
        applyXeniaMobileMemoryLimits(handle);
    }

    api.set_environment(retroEnvironmentCb);
    api.set_video_refresh(retroVideoRefreshCb);
    api.set_audio_sample(retroAudioSampleCb);
    api.set_audio_sample_batch(retroAudioSampleBatchCb);
    api.set_input_poll(retroInputPollCb);
    api.set_input_state(retroInputStateCb);
    api.init();
    if (isXeniaHandle) {
        applyXeniaMobileMemoryLimits(handle);
    }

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
        if (len <= 0 || len > 512 * 1024 * 1024) {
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

    gEngine.gameLoaded = false;
    if (!api.load_game(&gameInfo)) {
        LOGE("retro_load_game failed for %s (%s)", gEngine.coreName.c_str(), romPath.c_str());
        unloadInternal();
        return JNI_FALSE;
    }
    gEngine.gameLoaded = true;

    // Arcade vertical (FBNeo): usar rotación reportada por RETRO_ENVIRONMENT_SET_ROTATION;
    // solo aplicar heurística de respaldo si el core nunca llamó SET_ROTATION.
    if (!gEngine.coreSetRotation) {
        gEngine.gl.setRotate90Cw((gEngine.isFbNeoCore ||
                                  gEngine.coreName.find("FBNeo") != std::string::npos ||
                                  gEngine.coreName.find("FinalBurn") != std::string::npos) &&
                                 gEngine.videoHeight > gEngine.videoWidth);
    }

    if (api.set_controller_port_device) {
        std::string lowerCore = corePath;
        std::transform(lowerCore.begin(), lowerCore.end(), lowerCore.begin(), [](unsigned char c) {
            return static_cast<char>(std::tolower(c));
        });
        const bool wantsAnalog = gEngine.isPs2Core || gEngine.isFbNeoCore ||
            lowerCore.find("dolphin") != std::string::npos ||
            lowerCore.find("flycast") != std::string::npos ||
            lowerCore.find("citra") != std::string::npos ||
            lowerCore.find("xemu") != std::string::npos ||
            lowerCore.find("xenia") != std::string::npos ||
            lowerCore.find("cemu") != std::string::npos;
        const unsigned portDev = wantsAnalog ? RETRO_DEVICE_ANALOG : RETRO_DEVICE_JOYPAD;
        for (unsigned p = 0; p < 4; ++p) {
            api.set_controller_port_device(p, portDev);
        }
    }

    struct retro_system_av_info avInfo{};
    api.get_system_av_info(&avInfo);
    if (avInfo.timing.fps > 20.0 && avInfo.timing.fps < 130.0) gEngine.targetFps = avInfo.timing.fps;
    if (avInfo.timing.sample_rate > 8000.0) gEngine.sampleRate = avInfo.timing.sample_rate;
    if (avInfo.geometry.base_width > 0) gEngine.videoWidth = avInfo.geometry.base_width;
    if (avInfo.geometry.base_height > 0) gEngine.videoHeight = avInfo.geometry.base_height;
    if (avInfo.geometry.max_width > 0) gEngine.maxWidth = avInfo.geometry.max_width;
    if (avInfo.geometry.max_height > 0) gEngine.maxHeight = avInfo.geometry.max_height;
    if (avInfo.geometry.aspect_ratio > 0.1f) gEngine.aspectRatio = avInfo.geometry.aspect_ratio;

    loadSramFromDisk();
    gEngine.audio.setMaxQueuedSamples(gEngine.isFbNeoCore ? 6144u : 8192u);
    gEngine.audio.start(static_cast<int>(gEngine.sampleRate));

    gEngine.running.store(true, std::memory_order_release);
    gEngine.emuThread = std::thread(emulationLoop);
    LOGI("Started native core %s (%ux%u @ %.2f fps, hwRender=%d, audio=%.0f Hz)",
         gEngine.coreName.c_str(), gEngine.videoWidth, gEngine.videoHeight,
         gEngine.targetFps, gEngine.hwRenderEnabled ? 1 : 0, gEngine.sampleRate);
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
Java_dev_cesar_tubotv_InutixRetroNative_nativeSetAnalog(
    JNIEnv*, jobject, jint slot, jint lx, jint ly, jint rx, jint ry) {
    if (slot >= 0 && slot < 4) {
        gEngine.analogLX[slot].store(static_cast<int16_t>(std::clamp(lx, -32767, 32767)),
                                     std::memory_order_relaxed);
        gEngine.analogLY[slot].store(static_cast<int16_t>(std::clamp(ly, -32767, 32767)),
                                     std::memory_order_relaxed);
        gEngine.analogRX[slot].store(static_cast<int16_t>(std::clamp(rx, -32767, 32767)),
                                     std::memory_order_relaxed);
        gEngine.analogRY[slot].store(static_cast<int16_t>(std::clamp(ry, -32767, 32767)),
                                     std::memory_order_relaxed);
    }
}

JNIEXPORT void JNICALL
Java_dev_cesar_tubotv_InutixRetroNative_nativeSetControllerPortDevice(
    JNIEnv*, jobject, jint port, jint device) {
    if (port >= 0 && port < 4 && gEngine.gameLoaded && gEngine.core.set_controller_port_device) {
        gEngine.core.set_controller_port_device(
            static_cast<unsigned>(port),
            static_cast<unsigned>(device));
    }
}

JNIEXPORT jboolean JNICALL
Java_dev_cesar_tubotv_InutixRetroNative_nativeSupportsCheats(JNIEnv*, jobject) {
    return (gEngine.gameLoaded && gEngine.core.cheat_set != nullptr) ? JNI_TRUE : JNI_FALSE;
}

JNIEXPORT jboolean JNICALL
Java_dev_cesar_tubotv_InutixRetroNative_nativeCheatReset(JNIEnv*, jobject) {
    if (!gEngine.gameLoaded || !gEngine.core.cheat_reset) return JNI_FALSE;
    std::lock_guard<std::mutex> lk(gEngine.cheatMu);
    gEngine.pendingCheatReset = true;
    gEngine.pendingCheats.clear();
    return JNI_TRUE;
}

JNIEXPORT jboolean JNICALL
Java_dev_cesar_tubotv_InutixRetroNative_nativeCheatSet(
    JNIEnv* env, jobject, jint index, jboolean enabled, jstring codeJ) {
    if (!gEngine.gameLoaded || !gEngine.core.cheat_set || index < 0) return JNI_FALSE;
    const char* codeC = codeJ ? env->GetStringUTFChars(codeJ, nullptr) : nullptr;
    std::string code = codeC ? codeC : "";
    if (codeC) env->ReleaseStringUTFChars(codeJ, codeC);
    std::lock_guard<std::mutex> lk(gEngine.cheatMu);
    PendingCheatOp op;
    op.index = static_cast<unsigned>(index);
    op.enabled = (enabled == JNI_TRUE);
    op.code = std::move(code);
    gEngine.pendingCheats.push_back(std::move(op));
    return JNI_TRUE;
}

JNIEXPORT void JNICALL
Java_dev_cesar_tubotv_InutixRetroNative_nativeSetPointer(
    JNIEnv*, jobject, jint x, jint y, jboolean pressed) {
    gEngine.pointerX.store(static_cast<int16_t>(std::clamp(x, -32767, 32767)),
                           std::memory_order_relaxed);
    gEngine.pointerY.store(static_cast<int16_t>(std::clamp(y, -32767, 32767)),
                           std::memory_order_relaxed);
    gEngine.pointerPressed.store(pressed == JNI_TRUE, std::memory_order_relaxed);
}

JNIEXPORT void JNICALL
Java_dev_cesar_tubotv_InutixRetroNative_nativeSetCrtFilter(JNIEnv*, jobject, jboolean enabled) {
    gEngine.crtFilter.store(enabled == JNI_TRUE, std::memory_order_relaxed);
}

JNIEXPORT void JNICALL
Java_dev_cesar_tubotv_InutixRetroNative_nativeSetPaused(JNIEnv*, jobject, jboolean paused) {
    const bool p = (paused == JNI_TRUE);
    if (p) {
        for (int i = 0; i < 4; ++i) {
            gEngine.inputMasks[i].store(0, std::memory_order_relaxed);
            gEngine.analogLX[i].store(0, std::memory_order_relaxed);
            gEngine.analogLY[i].store(0, std::memory_order_relaxed);
            gEngine.analogRX[i].store(0, std::memory_order_relaxed);
            gEngine.analogRY[i].store(0, std::memory_order_relaxed);
        }
        gEngine.pointerPressed.store(false, std::memory_order_relaxed);
    } else {
        gEngine.pendingResumeCheck.store(true, std::memory_order_relaxed);
    }
    gEngine.paused.store(p, std::memory_order_relaxed);
    gEngine.audio.setPaused(p);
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
    // Solicitar SIEMPRE un snapshot fresco del instante actual (corrige bug de guardar estado viejo)
    if (!gEngine.paused.load(std::memory_order_relaxed)) {
        std::unique_lock<std::mutex> lk(gEngine.snapshotMu);
        uint64_t prevSeq = gEngine.snapshotSeq;
        gEngine.wantSnapshot.store(true, std::memory_order_release);
        gEngine.snapshotCv.wait_for(lk, std::chrono::milliseconds(3000), [&] {
            return gEngine.snapshotSeq != prevSeq || !gEngine.running.load();
        });
        raw = gEngine.latestStateRaw;
    } else {
        if (!serializeCoreInto(raw)) {
            std::lock_guard<std::mutex> lk(gEngine.snapshotMu);
            raw = gEngine.latestStateRaw;
        }
    }
    if (raw.empty()) {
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

JNIEXPORT jbyteArray JNICALL
Java_dev_cesar_tubotv_InutixRetroNative_nativeCaptureFrameRgba(JNIEnv* env, jobject) {
    if (gEngine.running.load(std::memory_order_acquire) &&
        !gEngine.paused.load(std::memory_order_relaxed)) {
        std::unique_lock<std::mutex> lk(gEngine.thumbMu);
        const uint64_t prevSeq = gEngine.thumbSeq;
        gEngine.wantThumb.store(true, std::memory_order_release);
        gEngine.thumbCv.wait_for(lk, std::chrono::milliseconds(60), [&] {
            return gEngine.thumbSeq != prevSeq || !gEngine.running.load(std::memory_order_relaxed);
        });
    }
    std::lock_guard<std::mutex> lk(gEngine.thumbMu);
    if (gEngine.lastThumbRgba.empty() || gEngine.lastThumbW == 0 || gEngine.lastThumbH == 0) {
        return nullptr;
    }
    const size_t total = 8u + gEngine.lastThumbRgba.size();
    jbyteArray arr = env->NewByteArray(static_cast<jsize>(total));
    if (!arr) return nullptr;
    uint32_t hdr[2] = { gEngine.lastThumbW, gEngine.lastThumbH };
    env->SetByteArrayRegion(arr, 0, 8, reinterpret_cast<const jbyte*>(hdr));
    env->SetByteArrayRegion(arr, 8, static_cast<jsize>(gEngine.lastThumbRgba.size()),
                            reinterpret_cast<const jbyte*>(gEngine.lastThumbRgba.data()));
    return arr;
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
    if (sz <= 0 || sz > 256 * 1024 * 1024) return JNI_FALSE;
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
    // Solicitar snapshot fresco al hilo de emulación sin pausar ni cortar el audio (0 ms stutter)
    if (!gEngine.paused.load(std::memory_order_relaxed)) {
        std::unique_lock<std::mutex> lk(gEngine.snapshotMu);
        uint64_t prevSeq = gEngine.snapshotSeq;
        gEngine.wantSnapshot.store(true, std::memory_order_release);
        gEngine.snapshotCv.wait_for(lk, std::chrono::milliseconds(250), [&] {
            return gEngine.snapshotSeq != prevSeq || !gEngine.running.load();
        });
        raw = gEngine.latestStateRaw;
    }
    if (raw.empty()) {
        bool wasPaused = gEngine.paused.exchange(true);
        std::this_thread::sleep_for(std::chrono::milliseconds(18));
        bool ok = serializeCoreInto(raw);
        gEngine.paused.store(wasPaused);
        if (!ok || raw.empty()) return nullptr;
    }

    // Limpiar needsResync inmediatamente al capturar el snapshot de sincronización
    gEngine.rollback.clearNeedsResync();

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

    int effectiveCount = std::clamp(std::max<int>(playerCount, localSlot + 1), 2, 4);
    gEngine.pendingControllerPortPlayers.store(effectiveCount, std::memory_order_release);
    gEngine.rollback.start(localSlot, effectiveCount, inputDelay, maxRollback, initialFrame);
    if (!peerHost.empty() && peerPort > 0) {
        gEngine.rollback.bindUdpSocket(udpLocalPort, peerHost, peerPort);
    } else if (udpLocalPort >= 0) {
        gEngine.rollback.bindUdpSocket(udpLocalPort, "", 0);
    }
    return gEngine.rollback.udpBoundPort();
}

JNIEXPORT void JNICALL
Java_dev_cesar_tubotv_InutixRetroNative_nativeSetRollbackPlayerCount(
    JNIEnv*, jobject, jint playerCount) {
    int clamped = std::clamp<int>(playerCount, 2, 4);
    gEngine.pendingControllerPortPlayers.store(clamped, std::memory_order_release);
    gEngine.rollback.setPlayerCount(clamped);
}

JNIEXPORT void JNICALL
Java_dev_cesar_tubotv_InutixRetroNative_nativeStopRollback(JNIEnv*, jobject) {
    gEngine.rollback.stop();
    gEngine.pendingControllerPortPlayers.store(2, std::memory_order_release);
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
    if (len < static_cast<jsize>(sizeof(inutix::RollbackPacketV1))) return;
    uint8_t buf[80];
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
    const auto& newest = batch.back();
    jbyteArray arr = env->NewByteArray(static_cast<jsize>(newest.size()));
    if (!arr) return nullptr;
    env->SetByteArrayRegion(arr, 0, static_cast<jsize>(newest.size()),
                            reinterpret_cast<const jbyte*>(newest.data()));
    return arr;
}

JNIEXPORT void JNICALL
Java_dev_cesar_tubotv_InutixRetroNative_nativeSetFastForwardSpeed(
    JNIEnv*, jobject, jfloat multiplier) {
    float clamped = std::clamp(static_cast<float>(multiplier), 1.25f, 3.5f);
    gEngine.fastForwardMultiplier.store(clamped, std::memory_order_relaxed);
}

JNIEXPORT void JNICALL
Java_dev_cesar_tubotv_InutixRetroNative_nativeSetPerfTier(
    JNIEnv* env, jobject, jstring tierJ) {
    if (!tierJ) return;
    const char* tierC = env->GetStringUTFChars(tierJ, nullptr);
    std::string tier = tierC ? tierC : "auto";
    if (tierC) env->ReleaseStringUTFChars(tierJ, tierC);

    if (gEngine.isPs2Core) {
        applyPs2CoreOptions(tier, true);
        gEngine.pendingSurfaceResize.store(true, std::memory_order_release);
        gEngine.pendingHwFboResize.store(true, std::memory_order_release);
        LOGI("PS2 dynamic perf tier updated -> %s", tier.c_str());
    } else if (gEngine.isFbNeoCore) {
        applyArcadeCoreOptions(tier, true);
        gEngine.pendingSurfaceResize.store(true, std::memory_order_release);
        LOGI("FBNeo dynamic perf tier updated -> %s", tier.c_str());
    } else if (gEngine.coreName.find("PPSSPP") != std::string::npos) {
        std::lock_guard<std::mutex> lk(gEngine.coreVarsMu);
        if (tier == "performance" || tier == "ultra_low") {
            gEngine.coreVars["ppsspp_internal_resolution"] = "480x272";
            gEngine.coreVars["ppsspp_auto_frameskip"] = "enabled";
            gEngine.coreVars["ppsspp_frameskip"] = "1";
        } else if (tier == "quality") {
            gEngine.coreVars["ppsspp_internal_resolution"] = "1440x816";
            gEngine.coreVars["ppsspp_auto_frameskip"] = "disabled";
            gEngine.coreVars["ppsspp_frameskip"] = "disabled";
        } else {
            gEngine.coreVars["ppsspp_internal_resolution"] = "960x544";
            gEngine.coreVars["ppsspp_auto_frameskip"] = "disabled";
            gEngine.coreVars["ppsspp_frameskip"] = "disabled";
        }
        gEngine.coreVarsDirty.store(true, std::memory_order_release);
        gEngine.pendingSurfaceResize.store(true, std::memory_order_release);
        gEngine.pendingHwFboResize.store(true, std::memory_order_release);
    } else if (gEngine.coreName.find("Xemu") != std::string::npos ||
               gEngine.coreName.find("xemu") != std::string::npos ||
               gEngine.coreName.find("Xenia") != std::string::npos ||
               gEngine.coreName.find("xenia") != std::string::npos ||
               gEngine.coreName.find("Cemu") != std::string::npos ||
               gEngine.coreName.find("cemu") != std::string::npos ||
               gEngine.coreName.find("Dolphin") != std::string::npos ||
               gEngine.coreName.find("dolphin") != std::string::npos ||
               gEngine.coreName.find("Citra") != std::string::npos ||
               gEngine.coreName.find("citra") != std::string::npos ||
               gEngine.coreName.find("Flycast") != std::string::npos ||
               gEngine.coreName.find("flycast") != std::string::npos ||
               gEngine.coreName.find("YabaSanshiro") != std::string::npos ||
               gEngine.coreName.find("yabasanshiro") != std::string::npos ||
               gEngine.coreName.find("ParaLLEl") != std::string::npos ||
               gEngine.coreName.find("melonDS") != std::string::npos ||
               gEngine.coreName.find("PCSX") != std::string::npos) {
        applyHeavyCoreOptions(gEngine.coreName, tier, true);
        gEngine.pendingSurfaceResize.store(true, std::memory_order_release);
        gEngine.pendingHwFboResize.store(true, std::memory_order_release);
    }
}

JNIEXPORT void JNICALL
Java_dev_cesar_tubotv_InutixRetroNative_nativeSetPs2Mods(
    JNIEnv*,
    jobject,
    jboolean widescreen,
    jboolean hdTextures,
    jboolean drawDistance,
    jboolean fastBoot) {
    std::string currentTier;
    bool ws;
    bool hd;
    bool lod;
    bool fb;
    {
        std::lock_guard<std::mutex> lk(gEngine.coreVarsMu);
        gEngine.ps2Widescreen = (widescreen == JNI_TRUE);
        gEngine.ps2HdTextures = (hdTextures == JNI_TRUE);
        gEngine.ps2DrawDistance = (drawDistance == JNI_TRUE);
        gEngine.ps2FastBoot = (fastBoot == JNI_TRUE);
        currentTier = gEngine.ps2PerfTier;
        ws = gEngine.ps2Widescreen;
        hd = gEngine.ps2HdTextures;
        lod = gEngine.ps2DrawDistance;
        fb = gEngine.ps2FastBoot;
    }
    if (gEngine.isPs2Core) {
        applyPs2CoreOptions(currentTier, true);
        LOGI("PS2 mods updated (ws=%d hd=%d lod=%d fastBoot=%d)",
             ws ? 1 : 0,
             hd ? 1 : 0,
             lod ? 1 : 0,
             fb ? 1 : 0);
    }
}

JNIEXPORT jstring JNICALL
Java_dev_cesar_tubotv_InutixRetroNative_nativeGetGlRenderer(JNIEnv* env, jobject) {
    const std::string& ren = gEngine.gl.rendererName();
    return env->NewStringUTF(ren.c_str());
}

JNIEXPORT jintArray JNICALL
Java_dev_cesar_tubotv_InutixRetroNative_nativeGetMetrics(JNIEnv* env, jobject) {
    auto st = gEngine.rollback.getStats();
    jint out[15] = {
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
        (st.udpDirect ? 1 : 0) | (st.needsResync ? 2 : 0) | (st.peerStalled ? 4 : 0),
        st.jitterMs,
        st.inputDelay,
        gEngine.gl.needsSurfaceRecovery() ? 1 : 0
    };
    jintArray arr = env->NewIntArray(15);
    if (arr) env->SetIntArrayRegion(arr, 0, 15, out);
    return arr;
}

} // extern "C"
