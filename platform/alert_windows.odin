package platform

import w "core:sys/windows"

// Tell the user about a failure when there is no renderer to draw it.
// Returns once they dismiss the dialog.
show_error :: proc(win: ^Window, title, text: string) {
	w.MessageBoxW(
		win.native.hwnd, // Keep the dialog in front of the empty window
		w.utf8_to_wstring(text),
		w.utf8_to_wstring(title),
		w.MB_OK | w.MB_ICONERROR | w.MB_SETFOREGROUND,
	)
}
