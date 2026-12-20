package skjar

import "platform"

// Keep this in application state while the system dialog is open.
// A window accepts one request at a time and cancels it on close.
File_Request :: struct {
	owner:  ^Window,
	native: platform.File_Chooser,
}

choose_folder :: proc(
	w: ^Window,
	request: ^File_Request,
	dir := "",
) -> string {
	return start_picker(w, request, .Open_Folder, dir, "")
}

choose_file :: proc(
	w: ^Window,
	request: ^File_Request,
	dir := "",
) -> string {
	return start_picker(w, request, .Open_File, dir, "")
}

save_file :: proc(
	w: ^Window,
	request: ^File_Request,
	suggested: string,
	dir := "",
) -> string {
	return start_picker(w, request, .Save_File, dir, suggested)
}

@(private)
start_picker :: proc(
	w: ^Window,
	request: ^File_Request,
	mode: platform.Chooser_Mode,
	dir, suggested: string,
) -> string {
	if w == nil || w.desktop == nil do return "The window is closed."
	if w.picker != nil || request.owner != nil do return "A file picker is already open."
	issue := platform.open_chooser(
		&request.native,
		&w.native,
		dir,
		mode,
		suggested,
	)
	if issue == "" do w.picker, request.owner = request, w
	return issue
}

// The completion redraws the owning window. Copy a returned path out
// of the temporary allocator if it must outlive this frame.
finish :: proc(
	request: ^File_Request,
) -> (
	done: bool,
	path, issue: string,
) {
	if request.owner == nil do return
	done, path, issue = platform.finish_chooser(&request.native)
	if done {
		request.owner.picker = nil
		request.owner = nil
	}
	return
}

cancel :: proc(request: ^File_Request) {
	if request.owner == nil do return
	platform.close_chooser(&request.native)
	request.owner.picker = nil
	request.owner = nil
}
