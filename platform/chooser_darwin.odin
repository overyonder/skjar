package platform

import "base:runtime"
import "core:os"
import "core:strings"
import NS "vendor:darwin/AppKit"

File_Chooser :: struct {
	request: ^Mac_Request,
}

@(private)
Mac_Request :: struct {
	ctx:           runtime.Context,
	window:        ^Window,
	panel:         ^NS.SavePanel,
	ready, chosen: bool,
}

NO_CHOOSER :: "Cannot open the system picker. Enter a path instead."

// Keep callback storage independent of the caller. AppKit can complete
// the cancellation after the originating window has gone away.
@(private)
sheet_complete :: proc "c" (
	user_data: rawptr,
	response: NS.ModalResponse,
) {
	r := (^Mac_Request)(user_data)
	context = r.ctx
	if r.window == nil {
		r.panel->release()
		free(r)
		return
	}
	r.chosen = response == NS.ModalResponseOK
	r.ready = true
	r.window.needs_redraw = true
	wake_window(r.window)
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
	if win == nil || win.native.window == nil do return NO_CHOOSER
	NS.scoped_autoreleasepool()
	panel: ^NS.SavePanel
	if mode == .Save_File {
		panel = NS.SavePanel.savePanel()
		if suggested != "" {
			name := NS.String.alloc()->initWithBytes(
				raw_data(suggested),
				NS.UInteger(len(suggested)),
				NS.UTF8StringEncoding,
			)
			defer name->release()
			panel->setNameFieldStringValue(name)
		}
	} else {
		open := NS.OpenPanel.openPanel()
		open->setCanChooseDirectories(mode == .Open_Folder)
		open->setCanChooseFiles(mode == .Open_File)
		open->setAllowsMultipleSelection(false)
		panel = (^NS.SavePanel)(open)
	}
	if panel == nil do return NO_CHOOSER
	if dir != "" {
		name := NS.String.alloc()->initWithBytes(
			raw_data(dir),
			NS.UInteger(len(dir)),
			NS.UTF8StringEncoding,
		)
		defer name->release()
		panel->setDirectoryURL(
			NS.URL.fileURLWithPath(name, true),
		)
	}
	panel->retain()
	r := new(Mac_Request)
	r^ = {
		ctx    = context,
		window = win,
		panel  = panel,
	}
	p.request = r
	block := NS.Block.createLocalWithParam(r, sheet_complete)
	defer block->release()
	panel->beginSheetModalForWindow(
		win.native.window,
		auto_cast block,
	)
	return ""
}

close_chooser :: proc(p: ^File_Chooser) {
	r := p.request
	if r == nil do return
	NS.scoped_autoreleasepool()
	p.request = nil
	r.window = nil
	if r.ready {
		r.panel->release()
		free(r)
	} else {
		r.panel->cancel(nil)
	}
}

finish_chooser :: proc(
	p: ^File_Chooser,
) -> (
	done: bool,
	file, issue: string,
) {
	r := p.request
	if r == nil || !r.ready do return
	NS.scoped_autoreleasepool()
	defer close_chooser(p)
	if !r.chosen do return true, "", ""
	path := r.panel->URL()->path()->odinString()
	if path == "" do return true, "", NO_CHOOSER
	return true, strings.clone(path, context.temp_allocator), ""
}

open_link :: proc(
	_: ^os.Process,
	url: string,
	folder: bool,
) -> bool {
	NS.scoped_autoreleasepool()
	name := NS.String.alloc()->initWithOdinString(url)
	defer name->release()
	target: ^NS.URL
	if folder {
		target = NS.URL.fileURLWithPath(name, true)
	} else {
		target = NS.URL.URLWithString(name)
	}
	return(
		target != nil &&
		NS.Workspace.sharedWorkspace()->openURL(target) \
	)
}
