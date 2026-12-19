package platform

import "core:fmt"
import "core:os"
import "core:strings"
import w "core:sys/windows"

// The calling worker has no message loop. Complete the shell handoff
// before its COM apartment exits, without waiting for the browser.
open_link :: proc(
	_: ^os.Process,
	url: string,
	folder: bool,
) -> bool {
	if w.CoInitializeEx(nil, .APARTMENTTHREADED | .DISABLE_OLE1DDE) < 0 do return false
	defer w.CoUninitialize()
	target := url
	if folder do target, _ = strings.replace_all(url, "/", "\\", context.temp_allocator)
	info := w.SHELLEXECUTEINFOW {
		cbSize = size_of(w.SHELLEXECUTEINFOW),
		fMask  = w.SEE_MASK_NOASYNC | w.SEE_MASK_FLAG_NO_UI | w.SEE_MASK_UNICODE,
		lpFile = w.utf8_to_wstring(target),
		nShow  = w.SW_SHOWNORMAL,
	}
	if !w.ShellExecuteExW(&info) {
		fmt.eprintln(
			"Windows could not open the link",
			w.GetLastError(),
		)
		return false
	}
	return true
}
