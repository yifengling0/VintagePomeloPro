#pragma once
#include <vulkan/vulkan.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Bits 0 through 7 correspond to VK_FORMAT_BC1_RGB_UNORM_BLOCK through
 * VK_FORMAT_BC3_SRGB_BLOCK. Only successful synthetic readbacks set bits. */
uint32_t RunDirectBcSampling(VkPhysicalDevice gpu);

#ifdef __cplusplus
}
#endif
