package platform

import "core:strings"
import "core:sync"
import w "core:sys/windows"
import "core:thread"

// The Shell may resolve slow network folders. The worker owns the
// apartment and its windows. Only the completed path crosses threads.
File_Chooser :: struct {
	window:           ^Window,
	worker:           ^thread.Thread,
	dir, path, issue: string,
	mode:             Chooser_Mode,
	suggested:        string,
	cancel:           w.HWND,
	closing, ready:   u32,
}

NO_CHOOSER :: "Couldn't open the Windows file picker. Enter the path instead."

cancel_dialog :: proc "system" (
	win: w.HWND,
	msg: u32,
	wp: w.WPARAM,
	lp: w.LPARAM,
) -> w.LRESULT {
	if msg == w.WM_APP {
		d := (^w.IFileDialog)(
			uintptr(w.GetWindowLongPtrW(win, w.GWLP_USERDATA)),
		)
		d.Close(d, w.HRESULT_FROM_WIN32(1223))
		return 0
	}
	return w.DefWindowProcW(win, msg, wp, lp)
}

pick_dialog :: proc(p: ^File_Chooser) -> string {
	if w.CoInitializeEx() < 0 do return NO_CHOOSER
	defer w.CoUninitialize()

	d: ^w.IFileDialog
	if w.CoCreateInstance(
		   p.mode == .Save_File ? w.CLSID_FileSaveDialog : w.CLSID_FileOpenDialog,
		   nil,
		   w.CLSCTX_INPROC_SERVER,
		   w.IID_IFileDialog,
		   cast(^rawptr)&d,
	   ) <
	   0 {
		return NO_CHOOSER
	}
	defer d.Release(cast(^w.IUnknown)d)
	options: w.FILEOPENDIALOGOPTIONS
	if d.GetOptions(d, &options) < 0 do return NO_CHOOSER
	options |=
		w.FOS_FORCEFILESYSTEM |
		w.FOS_NOCHANGEDIR |
		w.FOS_PATHMUSTEXIST
	switch p.mode {
	case .Open_Folder:
		options |= w.FOS_PICKFOLDERS
	case .Open_File:
		options |= w.FOS_FILEMUSTEXIST
	case .Save_File:
		options |= w.FOS_OVERWRITEPROMPT
		if p.suggested != "" && d.SetFileName(d, w.utf8_to_wstring(p.suggested)) < 0 do return NO_CHOOSER
	}
	if d.SetOptions(d, options) < 0 do return NO_CHOOSER
	if p.dir != "" {
		item: ^w.IShellItem
		if w.SHCreateItemFromParsingName(
			   w.utf8_to_wstring(p.dir),
			   nil,
			   w.IID_IShellItem,
			   cast(^rawptr)&item,
		   ) >=
		   0 {
			d.SetFolder(d, item)
			item.Release(cast(^w.IUnknown)item)
		}
	}

	// IFileDialog::Close must run in the same apartment as Show.
	class := w.WNDCLASSEXW {
		cbSize        = size_of(w.WNDCLASSEXW),
		lpfnWndProc   = cancel_dialog,
		hInstance     = p.window.native.instance,
		lpszClassName = w.L("SkjarChooser"),
	}
	if w.RegisterClassExW(&class) == 0 && !w.GetClassInfoExW(class.hInstance, class.lpszClassName, &class) do return NO_CHOOSER
	channel := w.CreateWindowExW(
		0,
		class.lpszClassName,
		nil,
		0,
		0,
		0,
		0,
		0,
		w.HWND_MESSAGE,
		nil,
		class.hInstance,
		nil,
	)
	if channel == nil do return NO_CHOOSER
	defer w.DestroyWindow(channel)
	w.SetWindowLongPtrW(
		channel,
		w.GWLP_USERDATA,
		w.LONG_PTR(uintptr(d)),
	)
	sync.atomic_store(&p.cancel, channel)
	defer sync.atomic_store(&p.cancel, nil)
	if sync.atomic_load(&p.closing) != 0 do return ""
	result := d.Show(cast(^w.IModalWindow)d, nil)
	if result == w.HRESULT_FROM_WIN32(1223) do return ""
	if result < 0 do return NO_CHOOSER
	item: ^w.IShellItem
	if d.GetResult(d, &item) < 0 do return NO_CHOOSER
	defer item.Release(cast(^w.IUnknown)item)
	path: w.LPWSTR
	if item.GetDisplayName(item, .FILESYSPATH, &path) < 0 do return "Choose a local file or a mounted folder."
	defer w.CoTaskMemFree(path)
	p.path =
		w.wstring_to_utf8(
			w.wstring(path),
			allocator = context.allocator,
		) or_else ""
	if p.path == "" do return "Couldn't read this Windows path."
	return ""
}

choose_path :: proc(p: ^File_Chooser) {
	p.issue = pick_dialog(p)
	sync.atomic_store(&p.ready, 1)
	w.PostMessageW(p.window.native.hwnd, w.WM_APP, 1, 0)
}

open_chooser :: proc(
	p: ^File_Chooser,
	win: ^Window,
	dir: string,
	mode: Chooser_Mode,
	suggested := "",
) -> string {
	close_chooser(p)
	if strings.contains_any(dir, "\x00\r\n") || strings.contains_any(suggested, "/\\\x00\r\n") do return "Enter a valid file name."
	p.window, p.dir, p.mode = win, strings.clone(dir), mode
	p.suggested = strings.clone(suggested)
	p.worker = thread.create_and_start_with_poly_data(
		p,
		choose_path,
	)
	if p.worker != nil do return ""
	close_chooser(p)
	return NO_CHOOSER
}

close_chooser :: proc(p: ^File_Chooser) {
	if p.worker != nil {
		sync.atomic_store(&p.closing, 1)
		if hwnd := sync.atomic_load(&p.cancel); hwnd != nil do w.PostMessageW(hwnd, w.WM_APP, 0, 0)
		thread.destroy(p.worker)
	}
	delete(p.path)
	delete(p.dir)
	delete(p.suggested)
	p^ = {}
}

finish_chooser :: proc(
	p: ^File_Chooser,
) -> (
	done: bool,
	file, issue: string,
) {
	if p.window == nil || sync.atomic_load(&p.ready) == 0 do return
	defer close_chooser(p)
	return true,
		strings.clone(p.path, context.temp_allocator),
		p.issue
}
