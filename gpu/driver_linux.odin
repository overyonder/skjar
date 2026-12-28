#+private
package gpu

import "../platform"
import "core:dynlib"
import "core:os"
import "core:strings"
import "core:sys/linux"
import vk "vendor:vulkan"

/*
Finds the graphics driver without Vulkan's loader. That one opens every driver
on the system, and some systems keep it where a program can't find it. The
kernel says which cards there are, and each driver leaves a small file that
says where it is.
*/
MOST_DRIVERS :: 8

@(private = "file", rodata)
DRIVER_OF := [?]struct {kernel, library: string} {
	{"amdgpu", "radeon"},
	{"nvidia", "nvidia"},
	{"nouveau", "nouveau"},
	{"xe", "intel"},
	{"i915", "intel"},
	{"virtio-pci", "virtio"},
	{"virtio_gpu", "virtio"},
	{"asahi", "asahi"},
	{"msm_dpu", "freedreno"},
	{"v3d", "broadcom"},
	{"panfrost", "panfrost"},
	{"panthor", "panfrost"},
	{"powervr", "powervr"},
}

// The drivers for the cards in this computer, the fastest card's first
find_drivers :: proc(found: ^[MOST_DRIVERS]string) -> []string {
	wanted: [MOST_DRIVERS]string
	cards := 0
	for minor in 128 ..< 128 + MOST_DRIVERS {
		path: [64]u8
		platform.write_text(path[:len(path) - 1], "/sys/class/drm/renderD", minor, "/device/driver")
		target: [256]u8
		size, problem := linux.readlink(cstring(&path[0]), target[:])
		if problem != .NONE do continue
		kernel := string(target[:size])
		kernel = kernel[strings.last_index_byte(kernel, '/') + 1:]
		for d in DRIVER_OF do if d.kernel == kernel {
			wanted[cards] = d.library
			cards += 1
			break
		}
	}

	count := 0
	temp := context.temp_allocator
	list := os.get_env("VK_DRIVER_FILES", temp)
	if list == "" do list = os.get_env("VK_ICD_FILENAMES", temp)
	if list != "" {
		// Files, whatever card they are for, or folders
		for path in strings.split_iterator(&list, ":") {
			if os.is_directory(path) {
				add_folder(path, wanted[:cards], found, &count)
			} else {
				slash := strings.last_index_byte(path, '/')
				folder := slash < 0 ? "." : path[:slash]
				add_driver(linux.AT_FDCWD, folder, strings.clone_to_cstring(path, temp), nil, found, &count)
			}
		}
		return order_drivers(found[:count], cards)
	}
	if cards == 0 do return nil

	home := os.get_env("HOME", temp)
	config, data := os.get_env("XDG_CONFIG_HOME", temp), os.get_env("XDG_DATA_HOME", temp)
	if config == "" do config = strings.concatenate({home, "/.config"}, temp)
	if data == "" do data = strings.concatenate({home, "/.local/share"}, temp)
	places := [?]string {
		config,
		"/etc/xdg",
		"/etc",
		data,
		"/run/opengl-driver/share",
		"/usr/local/share",
		"/usr/share",
	}
	for place in places do add_folder(strings.concatenate({place, "/vulkan/icd.d"}, temp), wanted[:cards], found, &count)
	return order_drivers(found[:count], cards)
}

// Borrow the names on each directory page. A manifest may be
// a symlink. Open it by name and examine the file we actually got.
@(private = "file")
add_folder :: proc(folder: string, cards: []string, found: ^[MOST_DRIVERS]string, count: ^int) {
	if len(cards) == 0 || count^ == len(found) do return
	dir, err := linux.open(strings.clone_to_cstring(folder, context.temp_allocator), {.DIRECTORY, .CLOEXEC})
	if err != .NONE do return
	defer linux.close(dir)
	page: [4096]u8 = ---
	for count^ < len(found) {
		size, issue := linux.getdents(dir, page[:])
		if issue == .EINTR do continue
		if issue != .NONE || size == 0 do return
		at := 0
		for entry in linux.dirent_iterate_buf(page[:size], &at) {
			name := linux.dirent_name(entry)
			if strings.has_suffix(name, ".json") {
				add_driver(dir, folder, cstring(raw_data(name)), cards, found, count)
			}
		}
	}
}

// Read each manifest once, even on a laptop with several cards.
@(private = "file")
add_driver :: proc(
	dir: linux.Fd, folder: string, path: cstring, cards: []string,
	found: ^[MOST_DRIVERS]string, count: ^int,
) {
	if count^ == len(found) || strings.contains(string(path), ".i686.") do return
	fd, err := linux.openat(dir, path, {.CLOEXEC, .NONBLOCK})
	if err != .NONE do return
	defer linux.close(fd)
	info: linux.Stat
	if linux.fstat(fd, &info) != .NONE || info.mode & linux.S_IFMT != linux.S_IFREG || int(info.size) <= 0 do return
	file := non_zero_make([]u8, int(info.size), context.temp_allocator)
	for rest := file; len(rest) != 0; {
		n, issue := linux.read(fd, rest)
		if issue == .EINTR do continue
		if issue != .NONE || n == 0 do return
		rest = rest[n:]
	}
	text := string(file)
	if value_of(text, `"library_arch"`) == "32" do return
	library := value_of(text, `"library_path"`)
	if library == "" do return
	if len(cards) != 0 {
		match := false
		for card in cards do if strings.contains(library, card) {
			match = true
			break
		}
		if !match do return
	}
	if library[0] != '/' && strings.contains_rune(library, '/') {
		library = strings.concatenate({folder, "/", library}, context.temp_allocator)
	}
	for known in found[:count^] do if known == library do return
	found[count^] = library
	count^ += 1
}

// These files are JSON, but only two of their texts matter.
@(private = "file")
value_of :: proc(text, name: string) -> string {
	_, _, rest := strings.partition(text, name)
	colon, _, quoted := strings.partition(rest, `"`)
	value, end, _ := strings.partition(quoted, `"`)
	return end != "" && strings.contains_rune(colon, ':') ? value : ""
}

// With several cards, as in many laptops, ask each driver what it has. That takes
// time, and one card needs no question. Its usual driver has the shortest name,
// and those for older cards add something to it.
@(private = "file")
order_drivers :: proc(list: []string, cards: int) -> []string {
	if len(list) < 2 do return list
	scores: [MOST_DRIVERS]int
	for library, i in list do scores[i] = cards > 1 ? best_card(library) : -len(library)
	for i in 1 ..< len(list) {
		for j := i; j > 0 && scores[j] > scores[j - 1]; j -= 1 {
			scores[j], scores[j - 1] = scores[j - 1], scores[j]
			list[j], list[j - 1] = list[j - 1], list[j]
		}
	}
	return list
}

@(private = "file")
best_card :: proc(library: string) -> (score: int) {
	fn: Dispatch
	lib, get, opened := open_driver(library)
	if !opened do return
	defer dynlib.unload_library(lib)
	if !load_global(&fn, get) do return
	app := vk.ApplicationInfo {
		sType      = .APPLICATION_INFO,
		apiVersion = vk.API_VERSION_1_3,
	}
	info := vk.InstanceCreateInfo {
		sType            = .INSTANCE_CREATE_INFO,
		pApplicationInfo = &app,
	}
	instance: vk.Instance
	if fn.CreateInstance(&info, nil, &instance) != .SUCCESS do return
	load_instance(&fn, get, instance)
	defer fn.DestroyInstance(instance, nil)
	devices: [8]vk.PhysicalDevice
	count := u32(len(devices))
	res := fn.EnumeratePhysicalDevices(instance, &count, &devices[0])
	if res != .SUCCESS && res != .INCOMPLETE do return
	for device in devices[:count] {
		about: vk.PhysicalDeviceProperties
		fn.GetPhysicalDeviceProperties(device, &about)
		if about.apiVersion >= vk.API_VERSION_1_3 do score = max(score, card_score(about.deviceType))
	}
	return
}
