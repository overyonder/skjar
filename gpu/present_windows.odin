#+private
package gpu

import "core:fmt"
import vk "vendor:vulkan"

Present_Slot :: struct {
	image:    vk.Image,
	view:     vk.ImageView,
	sync_sem: vk.Semaphore,
}

Present_State :: Swapchain_State

init_surface :: proc(r: ^Renderer) -> bool {
	if r.fn.CreateWin32SurfaceKHR == nil do return false
	info := vk.Win32SurfaceCreateInfoKHR {
		sType     = .WIN32_SURFACE_CREATE_INFO_KHR,
		hinstance = r.win.native.instance,
		hwnd      = r.win.native.hwnd,
	}
	if res := r.fn.CreateWin32SurfaceKHR(
		r.instance,
		&info,
		nil,
		&r.surface,
	); res != .SUCCESS {
		fmt.eprintln("vulkan: CreateWin32SurfaceKHR", res)
		return false
	}
	return true
}
