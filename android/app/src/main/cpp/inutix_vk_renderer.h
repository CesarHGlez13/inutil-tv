#ifndef INUTIX_VK_RENDERER_H
#define INUTIX_VK_RENDERER_H

#ifndef VK_NO_PROTOTYPES
#define VK_NO_PROTOTYPES
#endif
#ifndef VK_USE_PLATFORM_ANDROID_KHR
#define VK_USE_PLATFORM_ANDROID_KHR
#endif

#include <vulkan/vulkan.h>
#include <vulkan/vulkan_android.h>
#include <android/native_window.h>

#include <cstdint>
#include <mutex>
#include <vector>

#include "libretro.h"

// Official Libretro Vulkan HW render interface ABI (version 5) & negotiation (v1/v2).
#ifdef __cplusplus
extern "C" {
#endif

#define RETRO_HW_RENDER_INTERFACE_VULKAN_VERSION 5
#define RETRO_HW_RENDER_CONTEXT_NEGOTIATION_INTERFACE_VULKAN_VERSION 2

struct retro_vulkan_image {
    VkImageView image_view;
    VkImageLayout image_layout;
    VkImageViewCreateInfo create_info;
};

typedef void (*retro_vulkan_set_image_t)(
    void* handle,
    const struct retro_vulkan_image* image,
    uint32_t num_semaphores,
    const VkSemaphore* semaphores,
    uint32_t src_queue_family);

typedef uint32_t (*retro_vulkan_get_sync_index_t)(void* handle);
typedef uint32_t (*retro_vulkan_get_sync_index_mask_t)(void* handle);

typedef void (*retro_vulkan_set_command_buffers_t)(
    void* handle,
    uint32_t num_cmd,
    const VkCommandBuffer* cmd);

typedef void (*retro_vulkan_wait_sync_index_t)(void* handle);
typedef void (*retro_vulkan_lock_queue_t)(void* handle);
typedef void (*retro_vulkan_unlock_queue_t)(void* handle);
typedef void (*retro_vulkan_set_signal_semaphore_t)(void* handle, VkSemaphore semaphore);

typedef const VkApplicationInfo* (*retro_vulkan_get_application_info_t)(void);

struct retro_vulkan_context {
    VkPhysicalDevice gpu;
    VkDevice device;
    VkQueue queue;
    uint32_t queue_family_index;
    VkQueue presentation_queue;
    uint32_t presentation_queue_family_index;
};

typedef bool (*retro_vulkan_create_device_t)(
    struct retro_vulkan_context* context,
    VkInstance instance,
    VkPhysicalDevice gpu,
    VkSurfaceKHR surface,
    PFN_vkGetInstanceProcAddr get_instance_proc_addr,
    const char** required_device_extensions,
    unsigned num_required_device_extensions,
    const char** required_device_layers,
    unsigned num_required_device_layers,
    const VkPhysicalDeviceFeatures* required_features);

typedef void (*retro_vulkan_destroy_device_t)(void);

typedef VkInstance (*retro_vulkan_create_instance_t)(
    PFN_vkGetInstanceProcAddr get_instance_proc_addr,
    const VkApplicationInfo* app,
    void* create_instance_wrapper,
    void* opaque);

typedef bool (*retro_vulkan_create_device2_t)(
    struct retro_vulkan_context* context,
    VkInstance instance,
    VkPhysicalDevice gpu,
    VkSurfaceKHR surface,
    PFN_vkGetInstanceProcAddr get_instance_proc_addr,
    void* create_device_wrapper,
    void* opaque);

struct retro_hw_render_context_negotiation_interface_vulkan {
    enum retro_hw_render_context_negotiation_interface_type interface_type;
    unsigned interface_version;
    retro_vulkan_get_application_info_t get_application_info;
    retro_vulkan_create_device_t create_device;
    retro_vulkan_destroy_device_t destroy_device;
    // Version 2 fields:
    retro_vulkan_create_instance_t create_instance;
    retro_vulkan_create_device2_t create_device2;
};

struct retro_hw_render_interface_vulkan {
    enum retro_hw_render_interface_type interface_type;
    unsigned interface_version;
    void* handle;
    VkInstance instance;
    VkPhysicalDevice gpu;
    VkDevice device;
    PFN_vkGetDeviceProcAddr get_device_proc_addr;
    PFN_vkGetInstanceProcAddr get_instance_proc_addr;
    VkQueue queue;
    unsigned queue_index;
    retro_vulkan_set_image_t set_image;
    retro_vulkan_get_sync_index_t get_sync_index;
    retro_vulkan_get_sync_index_mask_t get_sync_index_mask;
    retro_vulkan_set_command_buffers_t set_command_buffers;
    retro_vulkan_wait_sync_index_t wait_sync_index;
    retro_vulkan_lock_queue_t lock_queue;
    retro_vulkan_unlock_queue_t unlock_queue;
    retro_vulkan_set_signal_semaphore_t set_signal_semaphore;
};

#ifdef __cplusplus
}
#endif

namespace inutix {

class VkRenderer {
public:
    VkRenderer() = default;
    ~VkRenderer() { shutdown(); }

    static bool isAvailable();

    bool init(
        ANativeWindow* window,
        const struct retro_hw_render_context_negotiation_interface_vulkan* negotiation);

    bool recoverSurface(ANativeWindow* window);
    void presentFrame(unsigned width, unsigned height);
    void shutdown();

    bool isReady() const { return ready_; }
    const struct retro_hw_render_interface_vulkan* interfacePtr() const {
        return ready_ ? &iface_ : nullptr;
    }

    // Callbacks invoked by Libretro Vulkan cores
    void onSetImage(
        const struct retro_vulkan_image* image,
        uint32_t numSemaphores,
        const VkSemaphore* semaphores,
        uint32_t srcQueueFamily);
    uint32_t onGetSyncIndex() const { return currentSyncIndex_; }
    uint32_t onGetSyncIndexMask() const { return (1u << kMaxFramesInFlight) - 1u; }
    void onSetCommandBuffers(uint32_t numCmd, const VkCommandBuffer* cmd);
    void onWaitSyncIndex();
    void onLockQueue() { queueMu_.lock(); }
    void onUnlockQueue() { queueMu_.unlock(); }
    void onSetSignalSemaphore(VkSemaphore sem) { coreSignalSem_ = sem; }

private:
    static constexpr uint32_t kMaxFramesInFlight = 2;

    bool loadVulkanLibrary();
    bool createSurfaceAndSwapchain(ANativeWindow* window);
    void destroySwapchain();

    void* vkLib_ = nullptr;
    bool ready_ = false;
    bool coreCreatedDevice_ = false;
    const struct retro_hw_render_context_negotiation_interface_vulkan* negotiation_ = nullptr;

    PFN_vkGetInstanceProcAddr pfnGetInstanceProcAddr_ = nullptr;
    PFN_vkGetDeviceProcAddr pfnGetDeviceProcAddr_ = nullptr;
    PFN_vkCreateInstance pfnCreateInstance_ = nullptr;
    PFN_vkDestroyInstance pfnDestroyInstance_ = nullptr;
    PFN_vkEnumeratePhysicalDevices pfnEnumeratePhysicalDevices_ = nullptr;
    PFN_vkGetPhysicalDeviceProperties pfnGetPhysicalDeviceProps_ = nullptr;
    PFN_vkGetPhysicalDeviceQueueFamilyProperties pfnGetQueueFamilyProps_ = nullptr;
    PFN_vkGetPhysicalDeviceSurfaceSupportKHR pfnGetSurfaceSupport_ = nullptr;
    PFN_vkGetPhysicalDeviceSurfaceCapabilitiesKHR pfnGetSurfaceCaps_ = nullptr;
    PFN_vkGetPhysicalDeviceSurfaceFormatsKHR pfnGetSurfaceFormats_ = nullptr;
    PFN_vkGetPhysicalDeviceSurfacePresentModesKHR pfnGetSurfacePresentModes_ = nullptr;
    PFN_vkCreateAndroidSurfaceKHR pfnCreateAndroidSurface_ = nullptr;
    PFN_vkDestroySurfaceKHR pfnDestroySurface_ = nullptr;
    PFN_vkCreateDevice pfnCreateDevice_ = nullptr;
    PFN_vkDestroyDevice pfnDestroyDevice_ = nullptr;
    PFN_vkGetDeviceQueue pfnGetDeviceQueue_ = nullptr;
    PFN_vkDeviceWaitIdle pfnDeviceWaitIdle_ = nullptr;
    PFN_vkCreateSwapchainKHR pfnCreateSwapchain_ = nullptr;
    PFN_vkDestroySwapchainKHR pfnDestroySwapchain_ = nullptr;
    PFN_vkGetSwapchainImagesKHR pfnGetSwapchainImages_ = nullptr;
    PFN_vkAcquireNextImageKHR pfnAcquireNextImage_ = nullptr;
    PFN_vkQueuePresentKHR pfnQueuePresent_ = nullptr;
    PFN_vkCreateCommandPool pfnCreateCommandPool_ = nullptr;
    PFN_vkDestroyCommandPool pfnDestroyCommandPool_ = nullptr;
    PFN_vkTrimCommandPool pfnTrimCommandPool_ = nullptr;
    PFN_vkAllocateCommandBuffers pfnAllocateCommandBuffers_ = nullptr;
    PFN_vkResetCommandBuffer pfnResetCommandBuffer_ = nullptr;
    PFN_vkBeginCommandBuffer pfnBeginCommandBuffer_ = nullptr;
    PFN_vkEndCommandBuffer pfnEndCommandBuffer_ = nullptr;
    PFN_vkCmdPipelineBarrier pfnCmdPipelineBarrier_ = nullptr;
    PFN_vkCmdClearColorImage pfnCmdClearColorImage_ = nullptr;
    PFN_vkCmdBlitImage pfnCmdBlitImage_ = nullptr;
    PFN_vkCreateSemaphore pfnCreateSemaphore_ = nullptr;
    PFN_vkDestroySemaphore pfnDestroySemaphore_ = nullptr;
    PFN_vkCreateFence pfnCreateFence_ = nullptr;
    PFN_vkDestroyFence pfnDestroyFence_ = nullptr;
    PFN_vkWaitForFences pfnWaitForFences_ = nullptr;
    PFN_vkResetFences pfnResetFences_ = nullptr;
    PFN_vkQueueSubmit pfnQueueSubmit_ = nullptr;

    VkInstance instance_ = VK_NULL_HANDLE;
    VkPhysicalDevice gpu_ = VK_NULL_HANDLE;
    VkDevice device_ = VK_NULL_HANDLE;
    VkQueue queue_ = VK_NULL_HANDLE;
    uint32_t queueFamily_ = 0;
    VkQueue presentQueue_ = VK_NULL_HANDLE;
    uint32_t presentQueueFamily_ = 0;
    VkSurfaceKHR surface_ = VK_NULL_HANDLE;
    VkSwapchainKHR swapchain_ = VK_NULL_HANDLE;
    VkFormat swapchainFormat_ = VK_FORMAT_R8G8B8A8_UNORM;
    VkExtent2D swapchainExtent_{0, 0};
    std::vector<VkImage> swapchainImages_;

    VkCommandPool cmdPool_ = VK_NULL_HANDLE;
    VkCommandBuffer cmdBufs_[kMaxFramesInFlight]{VK_NULL_HANDLE, VK_NULL_HANDLE};
    VkSemaphore acquireSems_[kMaxFramesInFlight]{VK_NULL_HANDLE, VK_NULL_HANDLE};
    VkSemaphore presentSems_[kMaxFramesInFlight]{VK_NULL_HANDLE, VK_NULL_HANDLE};
    VkFence fences_[kMaxFramesInFlight]{VK_NULL_HANDLE, VK_NULL_HANDLE};
    uint32_t currentSyncIndex_ = 0;
    uint32_t presentedFrames_ = 0;
    bool isQualcommGpu_ = false;

    // Frame state passed by the core before retroVideoRefreshCb
    bool hasCoreImage_ = false;
    struct retro_vulkan_image coreImage_{};
    std::vector<VkSemaphore> coreWaitSems_;
    std::vector<VkCommandBuffer> coreCmdBufs_;
    VkSemaphore coreSignalSem_ = VK_NULL_HANDLE;

    ANativeWindow* lastWindow_ = nullptr;
    std::mutex queueMu_;
    struct retro_hw_render_interface_vulkan iface_{};
};

} // namespace inutix

#endif // INUTIX_VK_RENDERER_H
