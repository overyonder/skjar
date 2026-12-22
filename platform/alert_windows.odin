package platform

import w "core:sys/windows"

// Tell the user about a failure when there is no renderer to draw it.
// Returns once they dismiss the dialog.
show_error :: proc(title, text: string) {
	w.MessageBoxW(
		nil,
		w.utf8_to_wstring(text),
		w.utf8_to_wstring(title),
		w.MB_OK | w.MB_ICONERROR | w.MB_SETFOREGROUND,
	)
}
