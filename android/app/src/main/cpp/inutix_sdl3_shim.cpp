#include <android/log.h>
#include <android/native_window.h>
#include <android/native_window_jni.h>
#include <dlfcn.h>
#include <jni.h>

#include <atomic>
#include <chrono>
#include <cstdint>
#include <cstring>
#include <deque>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

#define XLOGI(...) __android_log_print(ANDROID_LOG_INFO, "InutixXboxSDL", __VA_ARGS__)
#define XLOGE(...) __android_log_print(ANDROID_LOG_ERROR, "InutixXboxSDL", __VA_ARGS__)

namespace {

constexpr uint32_t kSdlEventQuit = 0x100u;
constexpr uint32_t kSdlEventWindowResized = 0x206u;
constexpr uint32_t kSdlEventWindowPixelSizeChanged = 0x207u;

struct SdlAtomicInt {
    int value;
};

struct alignas(8) SdlEventRaw {
    uint8_t bytes[128];
};

struct SdlWindowEventRaw {
    uint32_t type;
    uint32_t reserved;
    uint64_t timestamp;
    uint32_t windowID;
    int32_t data1;
    int32_t data2;
};

std::mutex gWindowMu;
ANativeWindow* gWindow = nullptr;

std::mutex gEventMu;
std::deque<SdlEventRaw> gEvents;

uint64_t monotonicNs() {
    using namespace std::chrono;
    return static_cast<uint64_t>(
        duration_cast<nanoseconds>(steady_clock::now().time_since_epoch()).count());
}

void pushSimpleEvent(uint32_t type) {
    SdlEventRaw ev{};
    std::memcpy(ev.bytes, &type, sizeof(type));
    uint64_t ts = monotonicNs();
    std::memcpy(ev.bytes + 8, &ts, sizeof(ts));
    std::lock_guard<std::mutex> lk(gEventMu);
    gEvents.push_back(ev);
}

void pushWindowResizeEvent(uint32_t type, int32_t w, int32_t h) {
    SdlEventRaw ev{};
    SdlWindowEventRaw we{};
    we.type = type;
    we.reserved = 0;
    we.timestamp = monotonicNs();
    we.windowID = 1u;
    we.data1 = w;
    we.data2 = h;
    std::memcpy(ev.bytes, &we, sizeof(we));
    std::lock_guard<std::mutex> lk(gEventMu);
    gEvents.push_back(ev);
}

} // namespace

extern "C" {

// ---- SDL3 C ABI shim for libhakuxcore.so (versioned SDL3_0.0.0) ----

int SDL_GetAtomicInt(SdlAtomicInt* a) {
    if (!a) return 0;
    return __atomic_load_n(&a->value, __ATOMIC_SEQ_CST);
}

int SDL_SetAtomicInt(SdlAtomicInt* a, int v) {
    if (!a) return 0;
    return __atomic_exchange_n(&a->value, v, __ATOMIC_SEQ_CST);
}

bool SDL_SetHint(const char* /*name*/, const char* /*value*/) {
    return true;
}

bool SDL_Init(uint32_t /*flags*/) {
    return true;
}

const char* SDL_GetError(void) {
    return "";
}

void* SDL_CreateWindow(const char* /*title*/, int /*w*/, int /*h*/, uint64_t /*flags*/) {
    return reinterpret_cast<void*>(static_cast<uintptr_t>(1));
}

uint32_t SDL_GetWindowProperties(void* /*window*/) {
    return 1u;
}

void* SDL_GetPointerProperty(uint32_t /*props*/, const char* name, void* defaultValue) {
    if (name && std::strcmp(name, "SDL.window.android.window") == 0) {
        std::lock_guard<std::mutex> lk(gWindowMu);
        return gWindow ? static_cast<void*>(gWindow) : defaultValue;
    }
    return defaultValue;
}

bool SDL_PollEvent(void* eventOut) {
    std::lock_guard<std::mutex> lk(gEventMu);
    if (gEvents.empty()) return false;
    SdlEventRaw ev = gEvents.front();
    gEvents.pop_front();
    if (eventOut) {
        std::memcpy(eventOut, ev.bytes, sizeof(ev.bytes));
    }
    return true;
}

void SDL_Delay(uint32_t ms) {
    if (ms == 0) {
        std::this_thread::yield();
        return;
    }
    std::this_thread::sleep_for(std::chrono::milliseconds(ms));
}

void* SDL_OpenGamepad(uint32_t /*instance_id*/) {
    return nullptr;
}

void SDL_CloseGamepad(void* /*gamepad*/) {}

const char* SDL_GetGamepadName(void* /*gamepad*/) {
    return "";
}

uint32_t SDL_GetGamepadID(void* /*gamepad*/) {
    return 0u;
}

bool SDL_GetGamepadButton(void* /*gamepad*/, int /*button*/) {
    return false;
}

int16_t SDL_GetGamepadAxis(void* /*gamepad*/, int /*axis*/) {
    return 0;
}

bool SDL_RumbleGamepad(void* /*gamepad*/, uint16_t /*low*/, uint16_t /*high*/, uint32_t /*ms*/) {
    return false;
}

// ---- JNI bridge for dev.cesar.tubotv.InutixXboxNative ----

JNIEXPORT jboolean JNICALL
Java_dev_cesar_tubotv_InutixXboxNative_nativeSetSurface(
    JNIEnv* env, jobject /*thiz*/, jobject surfaceObj, jint width, jint height) {
    if (!surfaceObj) return JNI_FALSE;
    ANativeWindow* win = ANativeWindow_fromSurface(env, surfaceObj);
    if (!win) {
        XLOGE("ANativeWindow_fromSurface returned null");
        return JNI_FALSE;
    }
    const int32_t aw = ANativeWindow_getWidth(win);
    const int32_t ah = ANativeWindow_getHeight(win);
    const int32_t effW = (aw > 0) ? aw : static_cast<int32_t>(width);
    const int32_t effH = (ah > 0) ? ah : static_cast<int32_t>(height);
    bool wasRebind = false;
    {
        std::lock_guard<std::mutex> lk(gWindowMu);
        if (gWindow) {
            ANativeWindow_release(gWindow);
            wasRebind = true;
        }
        gWindow = win;
    }
    XLOGI("Surface bound: %dx%d (req=%dx%d, rebind=%d)", effW, effH, width, height, wasRebind ? 1 : 0);
    if (wasRebind && effW > 0 && effH > 0) {
        pushWindowResizeEvent(kSdlEventWindowResized, effW, effH);
        pushWindowResizeEvent(kSdlEventWindowPixelSizeChanged, effW, effH);
    }
    return JNI_TRUE;
}

JNIEXPORT void JNICALL
Java_dev_cesar_tubotv_InutixXboxNative_nativeClearSurface(JNIEnv* /*env*/, jobject /*thiz*/) {
    std::lock_guard<std::mutex> lk(gWindowMu);
    if (gWindow) {
        ANativeWindow_release(gWindow);
        gWindow = nullptr;
    }
}

static std::string gHakuCorePath;

JNIEXPORT void JNICALL
Java_dev_cesar_tubotv_InutixXboxNative_nativeSetCorePath(
    JNIEnv* env, jobject /*thiz*/, jstring corePath) {
    if (!corePath) {
        gHakuCorePath.clear();
        return;
    }
    const char* cstr = env->GetStringUTFChars(corePath, nullptr);
    if (cstr) {
        gHakuCorePath.assign(cstr);
        env->ReleaseStringUTFChars(corePath, cstr);
    }
}

JNIEXPORT void JNICALL
Java_dev_cesar_tubotv_InutixXboxNative_nativeRequestQuit(JNIEnv* /*env*/, jobject /*thiz*/) {
    pushSimpleEvent(kSdlEventQuit);
}

JNIEXPORT jint JNICALL
Java_dev_cesar_tubotv_InutixXboxNative_nativeRunMain(
    JNIEnv* env, jobject /*thiz*/, jobjectArray argsArray) {
    using sdl_main_fn = int (*)(int, char**);
    const char* target = gHakuCorePath.empty() ? "libhakuxcore.so" : gHakuCorePath.c_str();
    void* handle = dlopen(target, RTLD_NOW | RTLD_GLOBAL);
    if (!handle) {
        XLOGE("dlopen(%s) failed: %s", target, dlerror());
        return -10;
    }
    auto mainFn = reinterpret_cast<sdl_main_fn>(dlsym(handle, "SDL_main"));
    if (!mainFn) {
        XLOGE("dlsym(SDL_main) failed: %s", dlerror());
        return -11;
    }

    std::vector<std::string> storage;
    storage.emplace_back("hakuX");
    if (argsArray) {
        const jsize n = env->GetArrayLength(argsArray);
        for (jsize i = 0; i < n; ++i) {
            auto jstr = static_cast<jstring>(env->GetObjectArrayElement(argsArray, i));
            if (jstr) {
                const char* cstr = env->GetStringUTFChars(jstr, nullptr);
                if (cstr) {
                    storage.emplace_back(cstr);
                    env->ReleaseStringUTFChars(jstr, cstr);
                }
                env->DeleteLocalRef(jstr);
            }
        }
    }

    std::vector<char*> argv;
    argv.reserve(storage.size() + 1);
    for (auto& s : storage) {
        argv.push_back(s.data());
    }
    argv.push_back(nullptr);

    XLOGI("Invoking hakuX SDL_main (argc=%zu)", storage.size());
    int rc = mainFn(static_cast<int>(storage.size()), argv.data());
    XLOGI("hakuX SDL_main exited with code %d", rc);
    return rc;
}

} // extern "C"
