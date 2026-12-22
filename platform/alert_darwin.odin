package platform

import NS "vendor:darwin/AppKit"

foreign import CoreFoundation "system:CoreFoundation.framework"
foreign CoreFoundation {
	CFUserNotificationDisplayAlert :: proc(timeout: f64, flags: uint, icon, sound, localization: rawptr, title, text, button, alternate, other: ^NS.String, response: ^uint) -> i32 ---
}

// Tell the user about a failure when there is no renderer to draw it.
// Returns once they dismiss the dialog.
show_error :: proc(_: ^Window, title, text: string) {
	head := NS.String.alloc()->initWithOdinString(title)
	body := NS.String.alloc()->initWithOdinString(text)
	defer head->release()
	defer body->release()
	response: uint
	CFUserNotificationDisplayAlert(0, 0, nil, nil, nil, head, body, nil, nil, nil, &response)
}
