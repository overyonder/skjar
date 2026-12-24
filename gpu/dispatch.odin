#+build !darwin
#+private
package gpu

import vk "vendor:vulkan"

// Addresses returned for one VkDevice are valid only for that device.
// Keep the small subset we use with its renderer, so opening a second
// window cannot replace the first window's calls in vendor:vulkan.
Dispatch :: struct {
	CreateInstance:                               vk.ProcCreateInstance,
	EnumerateInstanceExtensionProperties:         vk.ProcEnumerateInstanceExtensionProperties,
	EnumerateInstanceLayerProperties:             vk.ProcEnumerateInstanceLayerProperties,
	EnumerateInstanceVersion:                     vk.ProcEnumerateInstanceVersion,
	CreateDebugUtilsMessengerEXT:                 vk.ProcCreateDebugUtilsMessengerEXT,
	CreateDevice:                                 vk.ProcCreateDevice,
	CreateWin32SurfaceKHR:                        vk.ProcCreateWin32SurfaceKHR,
	CreateXlibSurfaceKHR:                         vk.ProcCreateXlibSurfaceKHR,
	DestroyDebugUtilsMessengerEXT:                vk.ProcDestroyDebugUtilsMessengerEXT,
	DestroyInstance:                              vk.ProcDestroyInstance,
	DestroySurfaceKHR:                            vk.ProcDestroySurfaceKHR,
	EnumerateDeviceExtensionProperties:           vk.ProcEnumerateDeviceExtensionProperties,
	EnumeratePhysicalDevices:                     vk.ProcEnumeratePhysicalDevices,
	GetDeviceProcAddr:                            vk.ProcGetDeviceProcAddr,
	GetPhysicalDeviceExternalSemaphoreProperties: vk.ProcGetPhysicalDeviceExternalSemaphoreProperties,
	GetPhysicalDeviceFeatures2:                   vk.ProcGetPhysicalDeviceFeatures2,
	GetPhysicalDeviceFormatProperties2:           vk.ProcGetPhysicalDeviceFormatProperties2,
	GetPhysicalDeviceImageFormatProperties2:      vk.ProcGetPhysicalDeviceImageFormatProperties2,
	GetPhysicalDeviceMemoryProperties:            vk.ProcGetPhysicalDeviceMemoryProperties,
	GetPhysicalDeviceProperties:                  vk.ProcGetPhysicalDeviceProperties,
	GetPhysicalDeviceQueueFamilyProperties:       vk.ProcGetPhysicalDeviceQueueFamilyProperties,
	GetPhysicalDeviceSurfaceCapabilitiesKHR:      vk.ProcGetPhysicalDeviceSurfaceCapabilitiesKHR,
	GetPhysicalDeviceSurfaceFormatsKHR:           vk.ProcGetPhysicalDeviceSurfaceFormatsKHR,
	GetPhysicalDeviceSurfaceSupportKHR:           vk.ProcGetPhysicalDeviceSurfaceSupportKHR,
	AcquireNextImageKHR:                          vk.ProcAcquireNextImageKHR,
	AllocateCommandBuffers:                       vk.ProcAllocateCommandBuffers,
	AllocateDescriptorSets:                       vk.ProcAllocateDescriptorSets,
	AllocateMemory:                               vk.ProcAllocateMemory,
	BeginCommandBuffer:                           vk.ProcBeginCommandBuffer,
	BindBufferMemory:                             vk.ProcBindBufferMemory,
	BindImageMemory:                              vk.ProcBindImageMemory,
	CmdBeginRendering:                            vk.ProcCmdBeginRendering,
	CmdBindDescriptorSets:                        vk.ProcCmdBindDescriptorSets,
	CmdBindPipeline:                              vk.ProcCmdBindPipeline,
	CmdCopyBufferToImage:                         vk.ProcCmdCopyBufferToImage,
	CmdCopyImageToBuffer:                         vk.ProcCmdCopyImageToBuffer,
	CmdDraw:                                      vk.ProcCmdDraw,
	CmdEndRendering:                              vk.ProcCmdEndRendering,
	CmdPipelineBarrier2:                          vk.ProcCmdPipelineBarrier2,
	CmdPushConstants:                             vk.ProcCmdPushConstants,
	CmdSetScissor:                                vk.ProcCmdSetScissor,
	CmdSetViewport:                               vk.ProcCmdSetViewport,
	CreateBuffer:                                 vk.ProcCreateBuffer,
	CreateCommandPool:                            vk.ProcCreateCommandPool,
	CreateDescriptorPool:                         vk.ProcCreateDescriptorPool,
	CreateDescriptorSetLayout:                    vk.ProcCreateDescriptorSetLayout,
	CreateFence:                                  vk.ProcCreateFence,
	CreateGraphicsPipelines:                      vk.ProcCreateGraphicsPipelines,
	CreateImage:                                  vk.ProcCreateImage,
	CreateImageView:                              vk.ProcCreateImageView,
	CreatePipelineLayout:                         vk.ProcCreatePipelineLayout,
	CreateSampler:                                vk.ProcCreateSampler,
	CreateSemaphore:                              vk.ProcCreateSemaphore,
	CreateShaderModule:                           vk.ProcCreateShaderModule,
	CreateSwapchainKHR:                           vk.ProcCreateSwapchainKHR,
	DestroyBuffer:                                vk.ProcDestroyBuffer,
	DestroyCommandPool:                           vk.ProcDestroyCommandPool,
	DestroyDescriptorPool:                        vk.ProcDestroyDescriptorPool,
	DestroyDescriptorSetLayout:                   vk.ProcDestroyDescriptorSetLayout,
	DestroyDevice:                                vk.ProcDestroyDevice,
	DestroyFence:                                 vk.ProcDestroyFence,
	DestroyImage:                                 vk.ProcDestroyImage,
	DestroyImageView:                             vk.ProcDestroyImageView,
	DestroyPipeline:                              vk.ProcDestroyPipeline,
	DestroyPipelineLayout:                        vk.ProcDestroyPipelineLayout,
	DestroySampler:                               vk.ProcDestroySampler,
	DestroySemaphore:                             vk.ProcDestroySemaphore,
	DestroyShaderModule:                          vk.ProcDestroyShaderModule,
	DestroySwapchainKHR:                          vk.ProcDestroySwapchainKHR,
	DeviceWaitIdle:                               vk.ProcDeviceWaitIdle,
	EndCommandBuffer:                             vk.ProcEndCommandBuffer,
	FreeMemory:                                   vk.ProcFreeMemory,
	GetBufferMemoryRequirements:                  vk.ProcGetBufferMemoryRequirements,
	GetDeviceQueue:                               vk.ProcGetDeviceQueue,
	GetImageDrmFormatModifierPropertiesEXT:       vk.ProcGetImageDrmFormatModifierPropertiesEXT,
	GetImageMemoryRequirements:                   vk.ProcGetImageMemoryRequirements,
	GetImageSubresourceLayout:                    vk.ProcGetImageSubresourceLayout,
	GetMemoryFdKHR:                               vk.ProcGetMemoryFdKHR,
	GetMemoryHostPointerPropertiesEXT:            vk.ProcGetMemoryHostPointerPropertiesEXT,
	GetSemaphoreFdKHR:                            vk.ProcGetSemaphoreFdKHR,
	GetSwapchainImagesKHR:                        vk.ProcGetSwapchainImagesKHR,
	MapMemory:                                    vk.ProcMapMemory,
	QueuePresentKHR:                              vk.ProcQueuePresentKHR,
	QueueSubmit2:                                 vk.ProcQueueSubmit2,
	ResetCommandBuffer:                           vk.ProcResetCommandBuffer,
	ResetFences:                                  vk.ProcResetFences,
	UnmapMemory:                                  vk.ProcUnmapMemory,
	UpdateDescriptorSets:                         vk.ProcUpdateDescriptorSets,
	WaitForFences:                                vk.ProcWaitForFences,
}

load_global :: proc(
	p: ^Dispatch,
	get: vk.ProcGetInstanceProcAddr,
) -> bool {
	p.CreateInstance = auto_cast get(nil, "vkCreateInstance")
	p.EnumerateInstanceExtensionProperties = auto_cast get(
		nil,
		"vkEnumerateInstanceExtensionProperties",
	)
	p.EnumerateInstanceLayerProperties = auto_cast get(
		nil,
		"vkEnumerateInstanceLayerProperties",
	)
	p.EnumerateInstanceVersion = auto_cast get(
		nil,
		"vkEnumerateInstanceVersion",
	)
	return(
		p.CreateInstance != nil &&
		p.EnumerateInstanceExtensionProperties != nil &&
		p.EnumerateInstanceLayerProperties != nil \
	)
}

load_instance :: proc(
	p: ^Dispatch,
	get: vk.ProcGetInstanceProcAddr,
	instance: vk.Instance,
) {
	p.CreateDebugUtilsMessengerEXT = auto_cast get(
		instance,
		"vkCreateDebugUtilsMessengerEXT",
	)
	p.CreateDevice = auto_cast get(instance, "vkCreateDevice")
	p.CreateWin32SurfaceKHR = auto_cast get(
		instance,
		"vkCreateWin32SurfaceKHR",
	)
	p.CreateXlibSurfaceKHR = auto_cast get(
		instance,
		"vkCreateXlibSurfaceKHR",
	)
	p.DestroyDebugUtilsMessengerEXT = auto_cast get(
		instance,
		"vkDestroyDebugUtilsMessengerEXT",
	)
	p.DestroyInstance = auto_cast get(
		instance,
		"vkDestroyInstance",
	)
	p.DestroySurfaceKHR = auto_cast get(
		instance,
		"vkDestroySurfaceKHR",
	)
	p.EnumerateDeviceExtensionProperties = auto_cast get(
		instance,
		"vkEnumerateDeviceExtensionProperties",
	)
	p.EnumeratePhysicalDevices = auto_cast get(
		instance,
		"vkEnumeratePhysicalDevices",
	)
	p.GetDeviceProcAddr = auto_cast get(
		instance,
		"vkGetDeviceProcAddr",
	)
	p.GetPhysicalDeviceExternalSemaphoreProperties = auto_cast get(
		instance,
		"vkGetPhysicalDeviceExternalSemaphoreProperties",
	)
	p.GetPhysicalDeviceFeatures2 = auto_cast get(
		instance,
		"vkGetPhysicalDeviceFeatures2",
	)
	p.GetPhysicalDeviceFormatProperties2 = auto_cast get(
		instance,
		"vkGetPhysicalDeviceFormatProperties2",
	)
	p.GetPhysicalDeviceImageFormatProperties2 = auto_cast get(
		instance,
		"vkGetPhysicalDeviceImageFormatProperties2",
	)
	p.GetPhysicalDeviceMemoryProperties = auto_cast get(
		instance,
		"vkGetPhysicalDeviceMemoryProperties",
	)
	p.GetPhysicalDeviceProperties = auto_cast get(
		instance,
		"vkGetPhysicalDeviceProperties",
	)
	p.GetPhysicalDeviceQueueFamilyProperties = auto_cast get(
		instance,
		"vkGetPhysicalDeviceQueueFamilyProperties",
	)
	p.GetPhysicalDeviceSurfaceCapabilitiesKHR = auto_cast get(
		instance,
		"vkGetPhysicalDeviceSurfaceCapabilitiesKHR",
	)
	p.GetPhysicalDeviceSurfaceFormatsKHR = auto_cast get(
		instance,
		"vkGetPhysicalDeviceSurfaceFormatsKHR",
	)
	p.GetPhysicalDeviceSurfaceSupportKHR = auto_cast get(
		instance,
		"vkGetPhysicalDeviceSurfaceSupportKHR",
	)
}

load_device :: proc(p: ^Dispatch, device: vk.Device) {
	get := p.GetDeviceProcAddr
	p.AcquireNextImageKHR = auto_cast get(
		device,
		"vkAcquireNextImageKHR",
	)
	p.AllocateCommandBuffers = auto_cast get(
		device,
		"vkAllocateCommandBuffers",
	)
	p.AllocateDescriptorSets = auto_cast get(
		device,
		"vkAllocateDescriptorSets",
	)
	p.AllocateMemory = auto_cast get(device, "vkAllocateMemory")
	p.BeginCommandBuffer = auto_cast get(
		device,
		"vkBeginCommandBuffer",
	)
	p.BindBufferMemory = auto_cast get(
		device,
		"vkBindBufferMemory",
	)
	p.BindImageMemory = auto_cast get(
		device,
		"vkBindImageMemory",
	)
	p.CmdBeginRendering = auto_cast get(
		device,
		"vkCmdBeginRendering",
	)
	p.CmdBindDescriptorSets = auto_cast get(
		device,
		"vkCmdBindDescriptorSets",
	)
	p.CmdBindPipeline = auto_cast get(
		device,
		"vkCmdBindPipeline",
	)
	p.CmdCopyBufferToImage = auto_cast get(
		device,
		"vkCmdCopyBufferToImage",
	)
	p.CmdCopyImageToBuffer = auto_cast get(
		device,
		"vkCmdCopyImageToBuffer",
	)
	p.CmdDraw = auto_cast get(device, "vkCmdDraw")
	p.CmdEndRendering = auto_cast get(
		device,
		"vkCmdEndRendering",
	)
	p.CmdPipelineBarrier2 = auto_cast get(
		device,
		"vkCmdPipelineBarrier2",
	)
	p.CmdPushConstants = auto_cast get(
		device,
		"vkCmdPushConstants",
	)
	p.CmdSetScissor = auto_cast get(device, "vkCmdSetScissor")
	p.CmdSetViewport = auto_cast get(device, "vkCmdSetViewport")
	p.CreateBuffer = auto_cast get(device, "vkCreateBuffer")
	p.CreateCommandPool = auto_cast get(
		device,
		"vkCreateCommandPool",
	)
	p.CreateDescriptorPool = auto_cast get(
		device,
		"vkCreateDescriptorPool",
	)
	p.CreateDescriptorSetLayout = auto_cast get(
		device,
		"vkCreateDescriptorSetLayout",
	)
	p.CreateFence = auto_cast get(device, "vkCreateFence")
	p.CreateGraphicsPipelines = auto_cast get(
		device,
		"vkCreateGraphicsPipelines",
	)
	p.CreateImage = auto_cast get(device, "vkCreateImage")
	p.CreateImageView = auto_cast get(
		device,
		"vkCreateImageView",
	)
	p.CreatePipelineLayout = auto_cast get(
		device,
		"vkCreatePipelineLayout",
	)
	p.CreateSampler = auto_cast get(device, "vkCreateSampler")
	p.CreateSemaphore = auto_cast get(
		device,
		"vkCreateSemaphore",
	)
	p.CreateShaderModule = auto_cast get(
		device,
		"vkCreateShaderModule",
	)
	p.CreateSwapchainKHR = auto_cast get(
		device,
		"vkCreateSwapchainKHR",
	)
	p.DestroyBuffer = auto_cast get(device, "vkDestroyBuffer")
	p.DestroyCommandPool = auto_cast get(
		device,
		"vkDestroyCommandPool",
	)
	p.DestroyDescriptorPool = auto_cast get(
		device,
		"vkDestroyDescriptorPool",
	)
	p.DestroyDescriptorSetLayout = auto_cast get(
		device,
		"vkDestroyDescriptorSetLayout",
	)
	p.DestroyDevice = auto_cast get(device, "vkDestroyDevice")
	p.DestroyFence = auto_cast get(device, "vkDestroyFence")
	p.DestroyImage = auto_cast get(device, "vkDestroyImage")
	p.DestroyImageView = auto_cast get(
		device,
		"vkDestroyImageView",
	)
	p.DestroyPipeline = auto_cast get(
		device,
		"vkDestroyPipeline",
	)
	p.DestroyPipelineLayout = auto_cast get(
		device,
		"vkDestroyPipelineLayout",
	)
	p.DestroySampler = auto_cast get(device, "vkDestroySampler")
	p.DestroySemaphore = auto_cast get(
		device,
		"vkDestroySemaphore",
	)
	p.DestroyShaderModule = auto_cast get(
		device,
		"vkDestroyShaderModule",
	)
	p.DestroySwapchainKHR = auto_cast get(
		device,
		"vkDestroySwapchainKHR",
	)
	p.DeviceWaitIdle = auto_cast get(device, "vkDeviceWaitIdle")
	p.EndCommandBuffer = auto_cast get(
		device,
		"vkEndCommandBuffer",
	)
	p.FreeMemory = auto_cast get(device, "vkFreeMemory")
	p.GetBufferMemoryRequirements = auto_cast get(
		device,
		"vkGetBufferMemoryRequirements",
	)
	p.GetDeviceQueue = auto_cast get(device, "vkGetDeviceQueue")
	p.GetImageDrmFormatModifierPropertiesEXT = auto_cast get(
		device,
		"vkGetImageDrmFormatModifierPropertiesEXT",
	)
	p.GetImageMemoryRequirements = auto_cast get(
		device,
		"vkGetImageMemoryRequirements",
	)
	p.GetImageSubresourceLayout = auto_cast get(
		device,
		"vkGetImageSubresourceLayout",
	)
	p.GetMemoryFdKHR = auto_cast get(device, "vkGetMemoryFdKHR")
	p.GetMemoryHostPointerPropertiesEXT = auto_cast get(
		device,
		"vkGetMemoryHostPointerPropertiesEXT",
	)
	p.GetSemaphoreFdKHR = auto_cast get(
		device,
		"vkGetSemaphoreFdKHR",
	)
	p.GetSwapchainImagesKHR = auto_cast get(
		device,
		"vkGetSwapchainImagesKHR",
	)
	p.MapMemory = auto_cast get(device, "vkMapMemory")
	p.QueuePresentKHR = auto_cast get(
		device,
		"vkQueuePresentKHR",
	)
	p.QueueSubmit2 = auto_cast get(device, "vkQueueSubmit2")
	p.ResetCommandBuffer = auto_cast get(
		device,
		"vkResetCommandBuffer",
	)
	p.ResetFences = auto_cast get(device, "vkResetFences")
	p.UnmapMemory = auto_cast get(device, "vkUnmapMemory")
	p.UpdateDescriptorSets = auto_cast get(
		device,
		"vkUpdateDescriptorSets",
	)
	p.WaitForFences = auto_cast get(device, "vkWaitForFences")
}
