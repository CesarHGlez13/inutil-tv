#include "inutix_vk_renderer.h"

#include <android/log.h>
#include <dlfcn.h>

#include <algorithm>
#include <atomic>
#include <cstring>

#define VKLOGI(...) __android_log_print(ANDROID_LOG_INFO, "InutixVk", __VA_ARGS__)
#define VKLOGW(...) __android_log_print(ANDROID_LOG_WARN, "InutixVk", __VA_ARGS__)
#define VKLOGE(...) __android_log_print(ANDROID_LOG_ERROR, "InutixVk", __VA_ARGS__)

namespace inutix {

namespace {

// Guardia lock-free para drivers móviles Vulkan (especialmente Qualcomm Adreno 7xx/8xx):
// vkResetCommandPool(dev, pool, 0) en vulkan.adreno.so retiene bloques KGSL internos
// de alto consumo hasta causar OOM/SIGKILL por lmkd. Cada 16 resets agregamos
// VK_COMMAND_POOL_RESET_RELEASE_RESOURCES_BIT + vkTrimCommandPool() para devolver
// memoria KGSL al kernel sin costo notable por frame.
struct VkPoolTrimGuard {
    PFN_vkGetInstanceProcAddr realGipa = nullptr;
    PFN_vkGetDeviceProcAddr realGdpa = nullptr;
    PFN_vkResetCommandPool realResetCp = nullptr;
    PFN_vkTrimCommandPool realTrimCp = nullptr;

    std::atomic<uint64_t> resetCount{0};
    std::atomic<uint64_t> trimCount{0};
    std::atomic<bool> active{false};

    void reset() {
        realResetCp = nullptr;
        realTrimCp = nullptr;
        resetCount = 0;
        trimCount = 0;
        active.store(true, std::memory_order_relaxed);
    }
};

static VkPoolTrimGuard gVkPoolGuard;

static VKAPI_ATTR VkResult VKAPI_CALL hookResetCommandPool(
    VkDevice dev, VkCommandPool pool, VkCommandPoolResetFlags flags) {
    if (!gVkPoolGuard.realResetCp) return VK_ERROR_INITIALIZATION_FAILED;
    const uint64_t n = gVkPoolGuard.resetCount.fetch_add(1, std::memory_order_relaxed) + 1u;
    const bool shouldTrim = gVkPoolGuard.active.load(std::memory_order_relaxed) && ((n & 15u) == 0u);
    VkCommandPoolResetFlags effFlags = shouldTrim
        ? (flags | VK_COMMAND_POOL_RESET_RELEASE_RESOURCES_BIT)
        : flags;
    VkResult r = gVkPoolGuard.realResetCp(dev, pool, effFlags);
    if (shouldTrim && r == VK_SUCCESS && gVkPoolGuard.realTrimCp) {
        gVkPoolGuard.realTrimCp(dev, pool, 0);
        gVkPoolGuard.trimCount.fetch_add(1, std::memory_order_relaxed);
    }
    return r;
}

static VKAPI_ATTR PFN_vkVoidFunction VKAPI_CALL hookedGetDeviceProcAddr(VkDevice dev, const char* name) {
    if (!gVkPoolGuard.realGdpa || !name) return nullptr;
    PFN_vkVoidFunction fn = gVkPoolGuard.realGdpa(dev, name);
    if (!fn) return nullptr;
    if (std::strcmp(name, "vkResetCommandPool") == 0) {
        gVkPoolGuard.realResetCp = reinterpret_cast<PFN_vkResetCommandPool>(fn);
        if (!gVkPoolGuard.realTrimCp && dev != VK_NULL_HANDLE) {
            auto trim = reinterpret_cast<PFN_vkTrimCommandPool>(
                gVkPoolGuard.realGdpa(dev, "vkTrimCommandPool"));
            if (!trim) {
                trim = reinterpret_cast<PFN_vkTrimCommandPool>(
                    gVkPoolGuard.realGdpa(dev, "vkTrimCommandPoolKHR"));
            }
            gVkPoolGuard.realTrimCp = trim;
        }
        return reinterpret_cast<PFN_vkVoidFunction>(hookResetCommandPool);
    }
    return fn;
}

static VKAPI_ATTR PFN_vkVoidFunction VKAPI_CALL hookedGetInstanceProcAddr(VkInstance inst, const char* name) {
    if (!gVkPoolGuard.realGipa || !name) return nullptr;
    PFN_vkVoidFunction fn = gVkPoolGuard.realGipa(inst, name);
    if (!fn) return nullptr;
    if (std::strcmp(name, "vkGetDeviceProcAddr") == 0) {
        gVkPoolGuard.realGdpa = reinterpret_cast<PFN_vkGetDeviceProcAddr>(fn);
        return reinterpret_cast<PFN_vkVoidFunction>(hookedGetDeviceProcAddr);
    }
    if (std::strcmp(name, "vkResetCommandPool") == 0) {
        gVkPoolGuard.realResetCp = reinterpret_cast<PFN_vkResetCommandPool>(fn);
        if (!gVkPoolGuard.realTrimCp && inst != VK_NULL_HANDLE) {
            auto trim = reinterpret_cast<PFN_vkTrimCommandPool>(
                gVkPoolGuard.realGipa(inst, "vkTrimCommandPool"));
            if (!trim) {
                trim = reinterpret_cast<PFN_vkTrimCommandPool>(
                    gVkPoolGuard.realGipa(inst, "vkTrimCommandPoolKHR"));
            }
            gVkPoolGuard.realTrimCp = trim;
        }
        return reinterpret_cast<PFN_vkVoidFunction>(hookResetCommandPool);
    }
    return fn;
}

static void cbSetImage(
    void* handle,
    const struct retro_vulkan_image* image,
    uint32_t numSemaphores,
    const VkSemaphore* semaphores,
    uint32_t srcQueueFamily) {
    if (handle) {
        static_cast<VkRenderer*>(handle)->onSetImage(
            image, numSemaphores, semaphores, srcQueueFamily);
    }
}

static uint32_t cbGetSyncIndex(void* handle) {
    return handle ? static_cast<VkRenderer*>(handle)->onGetSyncIndex() : 0;
}

static uint32_t cbGetSyncIndexMask(void* handle) {
    return handle ? static_cast<VkRenderer*>(handle)->onGetSyncIndexMask() : 1u;
}

static void cbSetCommandBuffers(
    void* handle,
    uint32_t numCmd,
    const VkCommandBuffer* cmd) {
    if (handle) {
        static_cast<VkRenderer*>(handle)->onSetCommandBuffers(numCmd, cmd);
    }
}

static void cbWaitSyncIndex(void* handle) {
    if (handle) static_cast<VkRenderer*>(handle)->onWaitSyncIndex();
}

static void cbLockQueue(void* handle) {
    if (handle) static_cast<VkRenderer*>(handle)->onLockQueue();
}

static void cbUnlockQueue(void* handle) {
    if (handle) static_cast<VkRenderer*>(handle)->onUnlockQueue();
}

static void cbSetSignalSemaphore(void* handle, VkSemaphore sem) {
    if (handle) static_cast<VkRenderer*>(handle)->onSetSignalSemaphore(sem);
}

struct CreateInstanceWrapperOpaque {
    PFN_vkCreateInstance pfnCreateInstance;
};

static VkInstance defaultCreateInstanceWrapper(void* opaque, const VkInstanceCreateInfo* ci) {
    auto* ctx = static_cast<CreateInstanceWrapperOpaque*>(opaque);
    if (!ctx || !ctx->pfnCreateInstance || !ci) return VK_NULL_HANDLE;
    std::vector<const char*> exts;
    if (ci->ppEnabledExtensionNames && ci->enabledExtensionCount > 0) {
        exts.assign(ci->ppEnabledExtensionNames,
                    ci->ppEnabledExtensionNames + ci->enabledExtensionCount);
    }
    auto ensureExt = [&](const char* name) {
        for (const char* e : exts) {
            if (e && std::strcmp(e, name) == 0) return;
        }
        exts.push_back(name);
    };
    ensureExt(VK_KHR_SURFACE_EXTENSION_NAME);
    ensureExt(VK_KHR_ANDROID_SURFACE_EXTENSION_NAME);

    VkInstanceCreateInfo patched = *ci;
    patched.enabledExtensionCount = static_cast<uint32_t>(exts.size());
    patched.ppEnabledExtensionNames = exts.data();

    VkInstance inst = VK_NULL_HANDLE;
    if (ctx->pfnCreateInstance(&patched, nullptr, &inst) != VK_SUCCESS) {
        return VK_NULL_HANDLE;
    }
    return inst;
}

struct CreateDeviceWrapperOpaque {
    PFN_vkCreateDevice pfnCreateDevice;
};

static VkDevice defaultCreateDeviceWrapper(
    VkPhysicalDevice gpu,
    void* opaque,
    const VkDeviceCreateInfo* ci) {
    auto* ctx = static_cast<CreateDeviceWrapperOpaque*>(opaque);
    if (!ctx || !ctx->pfnCreateDevice || !ci) return VK_NULL_HANDLE;
    std::vector<const char*> exts;
    if (ci->ppEnabledExtensionNames && ci->enabledExtensionCount > 0) {
        exts.assign(ci->ppEnabledExtensionNames,
                    ci->ppEnabledExtensionNames + ci->enabledExtensionCount);
    }
    bool hasSwapchain = false;
    for (const char* e : exts) {
        if (e && std::strcmp(e, VK_KHR_SWAPCHAIN_EXTENSION_NAME) == 0) {
            hasSwapchain = true;
            break;
        }
    }
    if (!hasSwapchain) exts.push_back(VK_KHR_SWAPCHAIN_EXTENSION_NAME);

    VkDeviceCreateInfo patched = *ci;
    patched.enabledExtensionCount = static_cast<uint32_t>(exts.size());
    patched.ppEnabledExtensionNames = exts.data();

    VkDevice dev = VK_NULL_HANDLE;
    if (ctx->pfnCreateDevice(gpu, &patched, nullptr, &dev) != VK_SUCCESS) {
        return VK_NULL_HANDLE;
    }
    return dev;
}

} // namespace

bool VkRenderer::isAvailable() {
    static int cached = -1;
    if (cached != -1) return cached == 1;
    void* lib = dlopen("libvulkan.so", RTLD_NOW | RTLD_LOCAL);
    if (!lib) lib = dlopen("libvulkan.so.1", RTLD_NOW | RTLD_LOCAL);
    if (!lib) {
        cached = 0;
        return false;
    }
    auto gipa = reinterpret_cast<PFN_vkGetInstanceProcAddr>(
        dlsym(lib, "vkGetInstanceProcAddr"));
    bool ok = (gipa != nullptr);
    dlclose(lib);
    cached = ok ? 1 : 0;
    return ok;
}

bool VkRenderer::loadVulkanLibrary() {
    if (vkLib_) return true;
    vkLib_ = dlopen("libvulkan.so", RTLD_NOW | RTLD_LOCAL);
    if (!vkLib_) vkLib_ = dlopen("libvulkan.so.1", RTLD_NOW | RTLD_LOCAL);
    if (!vkLib_) {
        VKLOGW("libvulkan.so not found on this device");
        return false;
    }
    pfnGetInstanceProcAddr_ = reinterpret_cast<PFN_vkGetInstanceProcAddr>(
        dlsym(vkLib_, "vkGetInstanceProcAddr"));
    if (!pfnGetInstanceProcAddr_) {
        VKLOGE("vkGetInstanceProcAddr missing");
        return false;
    }
    pfnCreateInstance_ = reinterpret_cast<PFN_vkCreateInstance>(
        pfnGetInstanceProcAddr_(VK_NULL_HANDLE, "vkCreateInstance"));
    return pfnCreateInstance_ != nullptr;
}

bool VkRenderer::init(
    ANativeWindow* window,
    const struct retro_hw_render_context_negotiation_interface_vulkan* negotiation) {
    shutdown();
    if (!window) return false;
    if (!loadVulkanLibrary()) return false;

    negotiation_ = negotiation;
    lastWindow_ = window;
    presentedFrames_ = 0;
    isQualcommGpu_ = false;
    gVkPoolGuard.reset();
    gVkPoolGuard.realGipa = pfnGetInstanceProcAddr_;

    VkApplicationInfo defaultApp{};
    defaultApp.sType = VK_STRUCTURE_TYPE_APPLICATION_INFO;
    defaultApp.pApplicationName = "InutixArcade";
    defaultApp.applicationVersion = VK_MAKE_VERSION(1, 0, 0);
    defaultApp.pEngineName = "InutixRetro";
    defaultApp.engineVersion = VK_MAKE_VERSION(1, 0, 0);
    defaultApp.apiVersion = VK_API_VERSION_1_1;

    const VkApplicationInfo* appInfo = &defaultApp;
    if (negotiation_ && negotiation_->get_application_info) {
        const VkApplicationInfo* coreApp = negotiation_->get_application_info();
        if (coreApp) appInfo = coreApp;
    }

    if (negotiation_ &&
        negotiation_->interface_version >= 2 &&
        negotiation_->create_instance) {
        CreateInstanceWrapperOpaque opaque{pfnCreateInstance_};
        instance_ = negotiation_->create_instance(
            pfnGetInstanceProcAddr_,
            appInfo,
            reinterpret_cast<void*>(defaultCreateInstanceWrapper),
            &opaque);
    }

    if (instance_ == VK_NULL_HANDLE) {
        const char* instExts[] = {
            VK_KHR_SURFACE_EXTENSION_NAME,
            VK_KHR_ANDROID_SURFACE_EXTENSION_NAME,
        };
        VkInstanceCreateInfo ici{};
        ici.sType = VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO;
        ici.pApplicationInfo = appInfo;
        ici.enabledExtensionCount = 2;
        ici.ppEnabledExtensionNames = instExts;
        if (pfnCreateInstance_(&ici, nullptr, &instance_) != VK_SUCCESS) {
            VKLOGE("vkCreateInstance failed");
            shutdown();
            return false;
        }
    }

#define LOAD_INST(field, name) \
    field = reinterpret_cast<decltype(field)>(pfnGetInstanceProcAddr_(instance_, name))

    LOAD_INST(pfnDestroyInstance_, "vkDestroyInstance");
    LOAD_INST(pfnGetDeviceProcAddr_, "vkGetDeviceProcAddr");
    LOAD_INST(pfnEnumeratePhysicalDevices_, "vkEnumeratePhysicalDevices");
    LOAD_INST(pfnGetPhysicalDeviceProps_, "vkGetPhysicalDeviceProperties");
    LOAD_INST(pfnGetQueueFamilyProps_, "vkGetPhysicalDeviceQueueFamilyProperties");
    LOAD_INST(pfnGetSurfaceSupport_, "vkGetPhysicalDeviceSurfaceSupportKHR");
    LOAD_INST(pfnGetSurfaceCaps_, "vkGetPhysicalDeviceSurfaceCapabilitiesKHR");
    LOAD_INST(pfnGetSurfaceFormats_, "vkGetPhysicalDeviceSurfaceFormatsKHR");
    LOAD_INST(pfnGetSurfacePresentModes_, "vkGetPhysicalDeviceSurfacePresentModesKHR");
    LOAD_INST(pfnCreateAndroidSurface_, "vkCreateAndroidSurfaceKHR");
    LOAD_INST(pfnDestroySurface_, "vkDestroySurfaceKHR");
    LOAD_INST(pfnCreateDevice_, "vkCreateDevice");
#undef LOAD_INST

    if (!pfnEnumeratePhysicalDevices_ || !pfnCreateAndroidSurface_ || !pfnCreateDevice_) {
        VKLOGE("Missing core Vulkan instance entrypoints");
        shutdown();
        return false;
    }

    VkAndroidSurfaceCreateInfoKHR sci{};
    sci.sType = VK_STRUCTURE_TYPE_ANDROID_SURFACE_CREATE_INFO_KHR;
    sci.window = window;
    if (pfnCreateAndroidSurface_(instance_, &sci, nullptr, &surface_) != VK_SUCCESS) {
        VKLOGE("vkCreateAndroidSurfaceKHR failed");
        shutdown();
        return false;
    }

    uint32_t gpuCount = 0;
    pfnEnumeratePhysicalDevices_(instance_, &gpuCount, nullptr);
    if (gpuCount == 0) {
        VKLOGE("No Vulkan physical devices");
        shutdown();
        return false;
    }
    std::vector<VkPhysicalDevice> gpus(gpuCount);
    pfnEnumeratePhysicalDevices_(instance_, &gpuCount, gpus.data());
    gpu_ = gpus[0];

    if (pfnGetPhysicalDeviceProps_) {
        VkPhysicalDeviceProperties props{};
        pfnGetPhysicalDeviceProps_(gpu_, &props);
        isQualcommGpu_ = (props.vendorID == 0x5143u);
        VKLOGI("Vulkan GPU: %s (vendor=0x%04x, api=%u.%u.%u, qualcommGuard=%d)",
               props.deviceName, props.vendorID,
               VK_VERSION_MAJOR(props.apiVersion),
               VK_VERSION_MINOR(props.apiVersion),
               VK_VERSION_PATCH(props.apiVersion),
               isQualcommGpu_ ? 1 : 0);
    }

    // Pick graphics+present queue family
    uint32_t qfCount = 0;
    pfnGetQueueFamilyProps_(gpu_, &qfCount, nullptr);
    std::vector<VkQueueFamilyProperties> qfProps(qfCount);
    pfnGetQueueFamilyProps_(gpu_, &qfCount, qfProps.data());
    bool foundQf = false;
    for (uint32_t i = 0; i < qfCount; ++i) {
        VkBool32 supportsPresent = VK_FALSE;
        if (pfnGetSurfaceSupport_) {
            pfnGetSurfaceSupport_(gpu_, i, surface_, &supportsPresent);
        } else {
            supportsPresent = VK_TRUE;
        }
        if ((qfProps[i].queueFlags & VK_QUEUE_GRAPHICS_BIT) && supportsPresent) {
            queueFamily_ = i;
            presentQueueFamily_ = i;
            foundQf = true;
            break;
        }
    }
    if (!foundQf) {
        VKLOGE("No Vulkan graphics+present queue family");
        shutdown();
        return false;
    }

    // Allow core context negotiation (v2 -> v1 -> default)
    struct retro_vulkan_context vkCtx{};
    bool negotiated = false;
    if (negotiation_ &&
        negotiation_->interface_version >= 2 &&
        negotiation_->create_device2) {
        CreateDeviceWrapperOpaque devOpaque{pfnCreateDevice_};
        negotiated = negotiation_->create_device2(
            &vkCtx,
            instance_,
            gpu_,
            surface_,
            hookedGetInstanceProcAddr,
            reinterpret_cast<void*>(defaultCreateDeviceWrapper),
            &devOpaque);
    } else if (negotiation_ && negotiation_->create_device) {
        const char* reqExts[] = {VK_KHR_SWAPCHAIN_EXTENSION_NAME};
        VkPhysicalDeviceFeatures reqFeats{};
        negotiated = negotiation_->create_device(
            &vkCtx,
            instance_,
            gpu_,
            surface_,
            hookedGetInstanceProcAddr,
            reqExts,
            1,
            nullptr,
            0,
            &reqFeats);
    }

    if (negotiated && vkCtx.device != VK_NULL_HANDLE) {
        gpu_ = vkCtx.gpu ? vkCtx.gpu : gpu_;
        device_ = vkCtx.device;
        queue_ = vkCtx.queue;
        queueFamily_ = vkCtx.queue_family_index;
        presentQueue_ = vkCtx.presentation_queue ? vkCtx.presentation_queue : vkCtx.queue;
        presentQueueFamily_ = vkCtx.presentation_queue
            ? vkCtx.presentation_queue_family_index
            : vkCtx.queue_family_index;
        coreCreatedDevice_ = true;
    } else {
        if (negotiation_) {
            VKLOGW("Core Vulkan negotiation did not create device (ver=%u); falling back",
                   negotiation_->interface_version);
        }
        float prio = 1.0f;
        VkDeviceQueueCreateInfo qci{};
        qci.sType = VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO;
        qci.queueFamilyIndex = queueFamily_;
        qci.queueCount = 1;
        qci.pQueuePriorities = &prio;

        const char* devExts[] = {VK_KHR_SWAPCHAIN_EXTENSION_NAME};
        VkDeviceCreateInfo dci{};
        dci.sType = VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO;
        dci.queueCreateInfoCount = 1;
        dci.pQueueCreateInfos = &qci;
        dci.enabledExtensionCount = 1;
        dci.ppEnabledExtensionNames = devExts;
        if (pfnCreateDevice_(gpu_, &dci, nullptr, &device_) != VK_SUCCESS) {
            VKLOGE("vkCreateDevice failed");
            shutdown();
            return false;
        }
        coreCreatedDevice_ = false;
    }

#define LOAD_DEV(field, name) \
    field = reinterpret_cast<decltype(field)>(pfnGetDeviceProcAddr_(device_, name))

    LOAD_DEV(pfnDestroyDevice_, "vkDestroyDevice");
    LOAD_DEV(pfnGetDeviceQueue_, "vkGetDeviceQueue");
    LOAD_DEV(pfnDeviceWaitIdle_, "vkDeviceWaitIdle");
    LOAD_DEV(pfnCreateSwapchain_, "vkCreateSwapchainKHR");
    LOAD_DEV(pfnDestroySwapchain_, "vkDestroySwapchainKHR");
    LOAD_DEV(pfnGetSwapchainImages_, "vkGetSwapchainImagesKHR");
    LOAD_DEV(pfnAcquireNextImage_, "vkAcquireNextImageKHR");
    LOAD_DEV(pfnQueuePresent_, "vkQueuePresentKHR");
    LOAD_DEV(pfnCreateCommandPool_, "vkCreateCommandPool");
    LOAD_DEV(pfnDestroyCommandPool_, "vkDestroyCommandPool");
    LOAD_DEV(pfnTrimCommandPool_, "vkTrimCommandPool");
    if (!pfnTrimCommandPool_) {
        LOAD_DEV(pfnTrimCommandPool_, "vkTrimCommandPoolKHR");
    }
    if (!gVkPoolGuard.realTrimCp && pfnTrimCommandPool_) {
        gVkPoolGuard.realTrimCp = pfnTrimCommandPool_;
    }
    LOAD_DEV(pfnAllocateCommandBuffers_, "vkAllocateCommandBuffers");
    LOAD_DEV(pfnResetCommandBuffer_, "vkResetCommandBuffer");
    LOAD_DEV(pfnBeginCommandBuffer_, "vkBeginCommandBuffer");
    LOAD_DEV(pfnEndCommandBuffer_, "vkEndCommandBuffer");
    LOAD_DEV(pfnCmdPipelineBarrier_, "vkCmdPipelineBarrier");
    LOAD_DEV(pfnCmdClearColorImage_, "vkCmdClearColorImage");
    LOAD_DEV(pfnCmdBlitImage_, "vkCmdBlitImage");
    LOAD_DEV(pfnCreateSemaphore_, "vkCreateSemaphore");
    LOAD_DEV(pfnDestroySemaphore_, "vkDestroySemaphore");
    LOAD_DEV(pfnCreateFence_, "vkCreateFence");
    LOAD_DEV(pfnDestroyFence_, "vkDestroyFence");
    LOAD_DEV(pfnWaitForFences_, "vkWaitForFences");
    LOAD_DEV(pfnResetFences_, "vkResetFences");
    LOAD_DEV(pfnQueueSubmit_, "vkQueueSubmit");
#undef LOAD_DEV

    if (queue_ == VK_NULL_HANDLE && pfnGetDeviceQueue_) {
        pfnGetDeviceQueue_(device_, queueFamily_, 0, &queue_);
        presentQueue_ = queue_;
    }

    if (!createSurfaceAndSwapchain(window)) {
        shutdown();
        return false;
    }

    VkCommandPoolCreateInfo cpci{};
    cpci.sType = VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO;
    cpci.flags = VK_COMMAND_POOL_CREATE_RESET_COMMAND_BUFFER_BIT;
    cpci.queueFamilyIndex = queueFamily_;
    if (pfnCreateCommandPool_(device_, &cpci, nullptr, &cmdPool_) != VK_SUCCESS) {
        VKLOGE("vkCreateCommandPool failed");
        shutdown();
        return false;
    }

    VkCommandBufferAllocateInfo cbai{};
    cbai.sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO;
    cbai.commandPool = cmdPool_;
    cbai.level = VK_COMMAND_BUFFER_LEVEL_PRIMARY;
    cbai.commandBufferCount = kMaxFramesInFlight;
    if (pfnAllocateCommandBuffers_(device_, &cbai, cmdBufs_) != VK_SUCCESS) {
        VKLOGE("vkAllocateCommandBuffers failed");
        shutdown();
        return false;
    }

    VkSemaphoreCreateInfo smci{};
    smci.sType = VK_STRUCTURE_TYPE_SEMAPHORE_CREATE_INFO;
    VkFenceCreateInfo fci{};
    fci.sType = VK_STRUCTURE_TYPE_FENCE_CREATE_INFO;
    fci.flags = VK_FENCE_CREATE_SIGNALED_BIT;
    for (uint32_t i = 0; i < kMaxFramesInFlight; ++i) {
        if (pfnCreateSemaphore_(device_, &smci, nullptr, &acquireSems_[i]) != VK_SUCCESS ||
            pfnCreateSemaphore_(device_, &smci, nullptr, &presentSems_[i]) != VK_SUCCESS ||
            pfnCreateFence_(device_, &fci, nullptr, &fences_[i]) != VK_SUCCESS) {
            VKLOGE("Failed creating sync primitives");
            shutdown();
            return false;
        }
    }

    std::memset(&iface_, 0, sizeof(iface_));
    iface_.interface_type = RETRO_HW_RENDER_INTERFACE_VULKAN;
    iface_.interface_version = RETRO_HW_RENDER_INTERFACE_VULKAN_VERSION;
    iface_.handle = this;
    iface_.instance = instance_;
    iface_.gpu = gpu_;
    iface_.device = device_;
    gVkPoolGuard.realGdpa = pfnGetDeviceProcAddr_;
    iface_.get_device_proc_addr = hookedGetDeviceProcAddr;
    iface_.get_instance_proc_addr = hookedGetInstanceProcAddr;
    iface_.queue = queue_;
    iface_.queue_index = queueFamily_;
    iface_.set_image = cbSetImage;
    iface_.get_sync_index = cbGetSyncIndex;
    iface_.get_sync_index_mask = cbGetSyncIndexMask;
    iface_.set_command_buffers = cbSetCommandBuffers;
    iface_.wait_sync_index = cbWaitSyncIndex;
    iface_.lock_queue = cbLockQueue;
    iface_.unlock_queue = cbUnlockQueue;
    iface_.set_signal_semaphore = cbSetSignalSemaphore;

    ready_ = true;
    VKLOGI("Vulkan HW presenter ready (%ux%u, negotiated=%d)",
           swapchainExtent_.width, swapchainExtent_.height, negotiated ? 1 : 0);
    return true;
}

bool VkRenderer::createSurfaceAndSwapchain(ANativeWindow* window) {
    if (surface_ == VK_NULL_HANDLE) {
        VkAndroidSurfaceCreateInfoKHR sci{};
        sci.sType = VK_STRUCTURE_TYPE_ANDROID_SURFACE_CREATE_INFO_KHR;
        sci.window = window;
        if (pfnCreateAndroidSurface_(instance_, &sci, nullptr, &surface_) != VK_SUCCESS) {
            VKLOGE("vkCreateAndroidSurfaceKHR failed on recover");
            return false;
        }
    }

    VkSurfaceCapabilitiesKHR caps{};
    if (pfnGetSurfaceCaps_(gpu_, surface_, &caps) != VK_SUCCESS) {
        VKLOGE("vkGetPhysicalDeviceSurfaceCapabilitiesKHR failed");
        return false;
    }

    uint32_t fmtCount = 0;
    pfnGetSurfaceFormats_(gpu_, surface_, &fmtCount, nullptr);
    std::vector<VkSurfaceFormatKHR> fmts(fmtCount);
    if (fmtCount > 0) pfnGetSurfaceFormats_(gpu_, surface_, &fmtCount, fmts.data());

    VkSurfaceFormatKHR chosen{VK_FORMAT_R8G8B8A8_UNORM, VK_COLOR_SPACE_SRGB_NONLINEAR_KHR};
    for (const auto& f : fmts) {
        if (f.format == VK_FORMAT_R8G8B8A8_UNORM || f.format == VK_FORMAT_B8G8R8A8_UNORM) {
            chosen = f;
            break;
        }
    }
    swapchainFormat_ = chosen.format;

    VkExtent2D extent = caps.currentExtent;
    if (extent.width == 0xFFFFFFFFu || extent.width == 0 || extent.height == 0) {
        int32_t w = ANativeWindow_getWidth(window);
        int32_t h = ANativeWindow_getHeight(window);
        extent.width = static_cast<uint32_t>(w > 0 ? w : 640);
        extent.height = static_cast<uint32_t>(h > 0 ? h : 480);
    }
    swapchainExtent_ = extent;

    uint32_t imgCount = std::max(caps.minImageCount, 3u);
    if (caps.maxImageCount > 0 && imgCount > caps.maxImageCount) {
        imgCount = caps.maxImageCount;
    }

    VkPresentModeKHR chosenPresentMode = VK_PRESENT_MODE_FIFO_KHR;
    if (pfnGetSurfacePresentModes_) {
        uint32_t pmCount = 0;
        pfnGetSurfacePresentModes_(gpu_, surface_, &pmCount, nullptr);
        if (pmCount > 0) {
            std::vector<VkPresentModeKHR> modes(pmCount);
            pfnGetSurfacePresentModes_(gpu_, surface_, &pmCount, modes.data());
            // Preferir MAILBOX (0 tearing, sin caída de 60->30 FPS), luego FIFO_RELAXED, luego IMMEDIATE.
            bool hasMailbox = false;
            bool hasFifoRelaxed = false;
            bool hasImmediate = false;
            for (VkPresentModeKHR m : modes) {
                if (m == VK_PRESENT_MODE_MAILBOX_KHR) hasMailbox = true;
                else if (m == VK_PRESENT_MODE_FIFO_RELAXED_KHR) hasFifoRelaxed = true;
                else if (m == VK_PRESENT_MODE_IMMEDIATE_KHR) hasImmediate = true;
            }
            if (hasMailbox) {
                chosenPresentMode = VK_PRESENT_MODE_MAILBOX_KHR;
            } else if (hasFifoRelaxed) {
                chosenPresentMode = VK_PRESENT_MODE_FIFO_RELAXED_KHR;
            } else if (hasImmediate) {
                chosenPresentMode = VK_PRESENT_MODE_IMMEDIATE_KHR;
            }
        }
    }

    VkCompositeAlphaFlagBitsKHR compositeAlpha = VK_COMPOSITE_ALPHA_OPAQUE_BIT_KHR;
    if (!(caps.supportedCompositeAlpha & VK_COMPOSITE_ALPHA_OPAQUE_BIT_KHR)) {
        compositeAlpha = VK_COMPOSITE_ALPHA_INHERIT_BIT_KHR;
    }

    if (caps.supportedUsageFlags &&
        !(caps.supportedUsageFlags & VK_IMAGE_USAGE_TRANSFER_DST_BIT)) {
        VKLOGW("Swapchain surface does not advertise TRANSFER_DST_BIT (flags=0x%x)",
               caps.supportedUsageFlags);
    }

    VkSwapchainCreateInfoKHR sc{};
    sc.sType = VK_STRUCTURE_TYPE_SWAPCHAIN_CREATE_INFO_KHR;
    sc.surface = surface_;
    sc.minImageCount = imgCount;
    sc.imageFormat = chosen.format;
    sc.imageColorSpace = chosen.colorSpace;
    sc.imageExtent = extent;
    sc.imageArrayLayers = 1;
    sc.imageUsage = VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT | VK_IMAGE_USAGE_TRANSFER_DST_BIT;
    sc.imageSharingMode = VK_SHARING_MODE_EXCLUSIVE;
    sc.preTransform = (caps.supportedTransforms & VK_SURFACE_TRANSFORM_IDENTITY_BIT_KHR)
        ? VK_SURFACE_TRANSFORM_IDENTITY_BIT_KHR
        : caps.currentTransform;
    sc.compositeAlpha = compositeAlpha;
    sc.presentMode = chosenPresentMode;
    sc.clipped = VK_TRUE;
    sc.oldSwapchain = swapchain_;

    VkSwapchainKHR newSc = VK_NULL_HANDLE;
    if (pfnCreateSwapchain_(device_, &sc, nullptr, &newSc) != VK_SUCCESS) {
        VKLOGE("vkCreateSwapchainKHR failed");
        return false;
    }
    if (swapchain_ != VK_NULL_HANDLE) {
        pfnDestroySwapchain_(device_, swapchain_, nullptr);
    }
    swapchain_ = newSc;

    uint32_t actualImgs = 0;
    pfnGetSwapchainImages_(device_, swapchain_, &actualImgs, nullptr);
    swapchainImages_.resize(actualImgs);
    pfnGetSwapchainImages_(device_, swapchain_, &actualImgs, swapchainImages_.data());
    return !swapchainImages_.empty();
}

void VkRenderer::destroySwapchain() {
    if (device_ != VK_NULL_HANDLE && pfnDeviceWaitIdle_) {
        pfnDeviceWaitIdle_(device_);
    }
    if (swapchain_ != VK_NULL_HANDLE && pfnDestroySwapchain_) {
        pfnDestroySwapchain_(device_, swapchain_, nullptr);
        swapchain_ = VK_NULL_HANDLE;
    }
    swapchainImages_.clear();
}

bool VkRenderer::recoverSurface(ANativeWindow* window) {
    if (!ready_ || !window) return false;
    std::lock_guard<std::mutex> lk(queueMu_);
    destroySwapchain();
    if (surface_ != VK_NULL_HANDLE && pfnDestroySurface_) {
        pfnDestroySurface_(instance_, surface_, nullptr);
        surface_ = VK_NULL_HANDLE;
    }
    lastWindow_ = window;
    return createSurfaceAndSwapchain(window);
}

void VkRenderer::onSetImage(
    const struct retro_vulkan_image* image,
    uint32_t numSemaphores,
    const VkSemaphore* semaphores,
    uint32_t /*srcQueueFamily*/) {
    if (image && image->create_info.image != VK_NULL_HANDLE) {
        coreImage_ = *image;
        hasCoreImage_ = true;
    } else {
        hasCoreImage_ = false;
    }
    coreWaitSems_.clear();
    if (semaphores && numSemaphores > 0) {
        coreWaitSems_.assign(semaphores, semaphores + numSemaphores);
    }
}

void VkRenderer::onSetCommandBuffers(uint32_t numCmd, const VkCommandBuffer* cmd) {
    coreCmdBufs_.clear();
    if (cmd && numCmd > 0) {
        coreCmdBufs_.assign(cmd, cmd + numCmd);
    }
}

void VkRenderer::onWaitSyncIndex() {
    if (!ready_ || !pfnWaitForFences_) return;
    pfnWaitForFences_(device_, 1, &fences_[currentSyncIndex_], VK_TRUE, UINT64_MAX);
}

void VkRenderer::presentFrame(unsigned width, unsigned height) {
    if (!ready_ || swapchain_ == VK_NULL_HANDLE) return;

    std::lock_guard<std::mutex> lk(queueMu_);
    const uint32_t slot = currentSyncIndex_;
    pfnWaitForFences_(device_, 1, &fences_[slot], VK_TRUE, UINT64_MAX);

    uint32_t imgIdx = 0;
    VkResult acq = pfnAcquireNextImage_(
        device_, swapchain_, 100000000ULL, acquireSems_[slot], VK_NULL_HANDLE, &imgIdx);
    if (acq == VK_ERROR_OUT_OF_DATE_KHR) {
        if (lastWindow_) {
            destroySwapchain();
            createSurfaceAndSwapchain(lastWindow_);
        }
        coreCmdBufs_.clear();
        coreWaitSems_.clear();
        coreSignalSem_ = VK_NULL_HANDLE;
        return;
    }
    if (acq != VK_SUCCESS && acq != VK_SUBOPTIMAL_KHR) {
        VKLOGW("vkAcquireNextImageKHR failed: %d", static_cast<int>(acq));
        coreCmdBufs_.clear();
        coreWaitSems_.clear();
        coreSignalSem_ = VK_NULL_HANDLE;
        return;
    }

    pfnResetFences_(device_, 1, &fences_[slot]);

    VkCommandBuffer cmd = cmdBufs_[slot];
    const bool trimFrontendPool = ((presentedFrames_ & 63u) == 63u);
    pfnResetCommandBuffer_(
        cmd,
        trimFrontendPool ? VK_COMMAND_BUFFER_RESET_RELEASE_RESOURCES_BIT : 0);
    if (trimFrontendPool && pfnTrimCommandPool_ && cmdPool_ != VK_NULL_HANDLE) {
        pfnTrimCommandPool_(device_, cmdPool_, 0);
    }
    VkCommandBufferBeginInfo bi{};
    bi.sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO;
    bi.flags = VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT;
    pfnBeginCommandBuffer_(cmd, &bi);

    VkImage dstImg = swapchainImages_[imgIdx];
    VkImageSubresourceRange subRange{VK_IMAGE_ASPECT_COLOR_BIT, 0, 1, 0, 1};

    // Transition swapchain image UNDEFINED -> TRANSFER_DST_OPTIMAL
    VkImageMemoryBarrier toDst{};
    toDst.sType = VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER;
    toDst.srcAccessMask = 0;
    toDst.dstAccessMask = VK_ACCESS_TRANSFER_WRITE_BIT;
    toDst.oldLayout = VK_IMAGE_LAYOUT_UNDEFINED;
    toDst.newLayout = VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL;
    toDst.srcQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED;
    toDst.dstQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED;
    toDst.image = dstImg;
    toDst.subresourceRange = subRange;
    pfnCmdPipelineBarrier_(
        cmd,
        VK_PIPELINE_STAGE_TOP_OF_PIPE_BIT,
        VK_PIPELINE_STAGE_TRANSFER_BIT,
        0, 0, nullptr, 0, nullptr, 1, &toDst);

    VkClearColorValue black{{0.0f, 0.0f, 0.0f, 1.0f}};
    pfnCmdClearColorImage_(
        cmd, dstImg, VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, &black, 1, &subRange);

    if (hasCoreImage_ && coreImage_.create_info.image != VK_NULL_HANDLE &&
        width > 0 && height > 0) {
        VkImage srcImg = coreImage_.create_info.image;
        VkImageLayout oldSrcLayout = coreImage_.image_layout;
        if (oldSrcLayout != VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL &&
            oldSrcLayout != VK_IMAGE_LAYOUT_GENERAL) {
            VkImageMemoryBarrier srcToTransfer{};
            srcToTransfer.sType = VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER;
            srcToTransfer.srcAccessMask = VK_ACCESS_MEMORY_WRITE_BIT;
            srcToTransfer.dstAccessMask = VK_ACCESS_TRANSFER_READ_BIT;
            srcToTransfer.oldLayout = oldSrcLayout;
            srcToTransfer.newLayout = VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL;
            srcToTransfer.srcQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED;
            srcToTransfer.dstQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED;
            srcToTransfer.image = srcImg;
            srcToTransfer.subresourceRange = subRange;
            pfnCmdPipelineBarrier_(
                cmd,
                VK_PIPELINE_STAGE_ALL_COMMANDS_BIT,
                VK_PIPELINE_STAGE_TRANSFER_BIT,
                0, 0, nullptr, 0, nullptr, 1, &srcToTransfer);
        }

        // Llenar swapchain completo (sin doble letterbox; Flutter controla Completa / 16:9 / Original)
        const int32_t sw = static_cast<int32_t>(swapchainExtent_.width);
        const int32_t sh = static_cast<int32_t>(swapchainExtent_.height);
        const int32_t dx0 = 0, dy0 = 0, dx1 = sw, dy1 = sh;

        VkImageBlit blit{};
        blit.srcSubresource = {VK_IMAGE_ASPECT_COLOR_BIT, 0, 0, 1};
        blit.srcOffsets[0] = {0, 0, 0};
        blit.srcOffsets[1] = {static_cast<int32_t>(width), static_cast<int32_t>(height), 1};
        blit.dstSubresource = {VK_IMAGE_ASPECT_COLOR_BIT, 0, 0, 1};
        blit.dstOffsets[0] = {dx0, dy0, 0};
        blit.dstOffsets[1] = {dx1, dy1, 1};
        pfnCmdBlitImage_(
            cmd,
            srcImg,
            oldSrcLayout == VK_IMAGE_LAYOUT_GENERAL
                ? VK_IMAGE_LAYOUT_GENERAL
                : VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL,
            dstImg,
            VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL,
            1,
            &blit,
            VK_FILTER_LINEAR);

        if (oldSrcLayout != VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL &&
            oldSrcLayout != VK_IMAGE_LAYOUT_GENERAL) {
            VkImageMemoryBarrier srcRestore{};
            srcRestore.sType = VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER;
            srcRestore.srcAccessMask = VK_ACCESS_TRANSFER_READ_BIT;
            srcRestore.dstAccessMask = VK_ACCESS_SHADER_READ_BIT | VK_ACCESS_MEMORY_WRITE_BIT;
            srcRestore.oldLayout = VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL;
            srcRestore.newLayout = oldSrcLayout;
            srcRestore.srcQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED;
            srcRestore.dstQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED;
            srcRestore.image = srcImg;
            srcRestore.subresourceRange = subRange;
            pfnCmdPipelineBarrier_(
                cmd,
                VK_PIPELINE_STAGE_TRANSFER_BIT,
                VK_PIPELINE_STAGE_ALL_COMMANDS_BIT,
                0, 0, nullptr, 0, nullptr, 1, &srcRestore);
        }
    }

    // Transition swapchain image TRANSFER_DST_OPTIMAL -> PRESENT_SRC_KHR
    VkImageMemoryBarrier toPresent{};
    toPresent.sType = VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER;
    toPresent.srcAccessMask = VK_ACCESS_TRANSFER_WRITE_BIT;
    toPresent.dstAccessMask = 0;
    toPresent.oldLayout = VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL;
    toPresent.newLayout = VK_IMAGE_LAYOUT_PRESENT_SRC_KHR;
    toPresent.srcQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED;
    toPresent.dstQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED;
    toPresent.image = dstImg;
    toPresent.subresourceRange = subRange;
    pfnCmdPipelineBarrier_(
        cmd,
        VK_PIPELINE_STAGE_TRANSFER_BIT,
        VK_PIPELINE_STAGE_BOTTOM_OF_PIPE_BIT,
        0, 0, nullptr, 0, nullptr, 1, &toPresent);

    pfnEndCommandBuffer_(cmd);

    std::vector<VkCommandBuffer> allCmds = coreCmdBufs_;
    allCmds.push_back(cmd);

    std::vector<VkSemaphore> waits;
    std::vector<VkPipelineStageFlags> stages;
    waits.push_back(acquireSems_[slot]);
    stages.push_back(VK_PIPELINE_STAGE_TRANSFER_BIT);
    for (VkSemaphore s : coreWaitSems_) {
        if (s != VK_NULL_HANDLE) {
            waits.push_back(s);
            stages.push_back(VK_PIPELINE_STAGE_ALL_COMMANDS_BIT);
        }
    }

    std::vector<VkSemaphore> signals;
    signals.push_back(presentSems_[slot]);
    if (coreSignalSem_ != VK_NULL_HANDLE) {
        signals.push_back(coreSignalSem_);
    }

    VkSubmitInfo si{};
    si.sType = VK_STRUCTURE_TYPE_SUBMIT_INFO;
    si.waitSemaphoreCount = static_cast<uint32_t>(waits.size());
    si.pWaitSemaphores = waits.data();
    si.pWaitDstStageMask = stages.data();
    si.commandBufferCount = static_cast<uint32_t>(allCmds.size());
    si.pCommandBuffers = allCmds.data();
    si.signalSemaphoreCount = static_cast<uint32_t>(signals.size());
    si.pSignalSemaphores = signals.data();

    VkResult sub = pfnQueueSubmit_(queue_, 1, &si, fences_[slot]);
    if (sub != VK_SUCCESS) {
        VKLOGE("vkQueueSubmit failed: %d", static_cast<int>(sub));
        if (pfnDestroyFence_ && pfnCreateFence_) {
            pfnDestroyFence_(device_, fences_[slot], nullptr);
            VkFenceCreateInfo fci{};
            fci.sType = VK_STRUCTURE_TYPE_FENCE_CREATE_INFO;
            fci.flags = VK_FENCE_CREATE_SIGNALED_BIT;
            fences_[slot] = VK_NULL_HANDLE;
            pfnCreateFence_(device_, &fci, nullptr, &fences_[slot]);
        }
        coreCmdBufs_.clear();
        coreWaitSems_.clear();
        coreSignalSem_ = VK_NULL_HANDLE;
        return;
    }

    VkPresentInfoKHR pi{};
    pi.sType = VK_STRUCTURE_TYPE_PRESENT_INFO_KHR;
    pi.waitSemaphoreCount = 1;
    pi.pWaitSemaphores = &presentSems_[slot];
    pi.swapchainCount = 1;
    pi.pSwapchains = &swapchain_;
    pi.pImageIndices = &imgIdx;
    VkResult pres = pfnQueuePresent_(presentQueue_, &pi);
    if (pres == VK_ERROR_OUT_OF_DATE_KHR && lastWindow_) {
        destroySwapchain();
        createSurfaceAndSwapchain(lastWindow_);
    }

    coreCmdBufs_.clear();
    coreWaitSems_.clear();
    coreSignalSem_ = VK_NULL_HANDLE;
    currentSyncIndex_ = (currentSyncIndex_ + 1u) % kMaxFramesInFlight;
    ++presentedFrames_;
}

void VkRenderer::shutdown() {
    ready_ = false;
    if (device_ != VK_NULL_HANDLE && pfnDeviceWaitIdle_) {
        pfnDeviceWaitIdle_(device_);
    }
    for (uint32_t i = 0; i < kMaxFramesInFlight; ++i) {
        if (fences_[i] != VK_NULL_HANDLE && pfnDestroyFence_) {
            pfnDestroyFence_(device_, fences_[i], nullptr);
            fences_[i] = VK_NULL_HANDLE;
        }
        if (acquireSems_[i] != VK_NULL_HANDLE && pfnDestroySemaphore_) {
            pfnDestroySemaphore_(device_, acquireSems_[i], nullptr);
            acquireSems_[i] = VK_NULL_HANDLE;
        }
        if (presentSems_[i] != VK_NULL_HANDLE && pfnDestroySemaphore_) {
            pfnDestroySemaphore_(device_, presentSems_[i], nullptr);
            presentSems_[i] = VK_NULL_HANDLE;
        }
    }
    if (cmdPool_ != VK_NULL_HANDLE && pfnDestroyCommandPool_) {
        pfnDestroyCommandPool_(device_, cmdPool_, nullptr);
        cmdPool_ = VK_NULL_HANDLE;
    }
    destroySwapchain();
    if (device_ != VK_NULL_HANDLE) {
        if (coreCreatedDevice_ && negotiation_ && negotiation_->destroy_device) {
            negotiation_->destroy_device();
        } else if (pfnDestroyDevice_) {
            pfnDestroyDevice_(device_, nullptr);
        }
        device_ = VK_NULL_HANDLE;
    }
    if (surface_ != VK_NULL_HANDLE && pfnDestroySurface_) {
        pfnDestroySurface_(instance_, surface_, nullptr);
        surface_ = VK_NULL_HANDLE;
    }
    if (instance_ != VK_NULL_HANDLE && pfnDestroyInstance_) {
        pfnDestroyInstance_(instance_, nullptr);
        instance_ = VK_NULL_HANDLE;
    }
    if (vkLib_) {
        dlclose(vkLib_);
        vkLib_ = nullptr;
    }
    coreCreatedDevice_ = false;
    negotiation_ = nullptr;
    hasCoreImage_ = false;
    coreCmdBufs_.clear();
    coreWaitSems_.clear();
    coreSignalSem_ = VK_NULL_HANDLE;
}

} // namespace inutix
