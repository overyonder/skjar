#+private
package platform

import NS "vendor:darwin/AppKit"

// macOS keeps its own three buttons, at the left of the program's bar, and its own edges.
MAC_BUTTONS :: 78

// A press on the bar moves the window. A second one does what the person has
// chosen in System Settings.
mac_bar_press :: proc(win: ^Window, event: ^NS.Event) -> bool {
	i := win.input
	if frame_part(win, i.mouse_x, i.mouse_y) != .Bar do return false
	// Lets an open menu close
	button_event(win, .Left, true, false)
	button_event(win, .Left, false, false)
	window := win.native.window
	if event->clickCount() != 2 {
		window->performWindowDragWithEvent(event)
		return true
	}
	choice := NS.UserDefaults.standardUserDefaults()->stringForKey(NS.AT("AppleActionOnDoubleClick"))
	action := choice == nil ? "Maximize" : choice->odinString()
	switch action {
	case "None":
	case "Minimize": window->performMiniaturize(nil)
	case:            window->performZoom(nil)
	}
	return true
}

_minimize :: proc(win: ^Window) {
	NS.scoped_autoreleasepool()
	win.native.window->miniaturize(nil)
}

_set_maximized :: proc(win: ^Window, on: bool) {
	NS.scoped_autoreleasepool()
	window := win.native.window
	if window->isZoomed() != on do window->zoom(nil)
}
