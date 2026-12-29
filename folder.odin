package skjar

import "base:runtime"
import "core:mem/virtual"
import "core:os"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:thread"
import "headless"
import "platform"

// Directories always participate. Enable files, optionally restricting
// them to a suffix. Put a preferred download ahead of alternate names.
Folder_Filter :: struct {
	files, hidden:     bool,
	suffix, preferred: string,
}

Directory :: struct {
	folder:  string,
	entries: []os.File_Info,
	rows:    []u32,
	list:    headless.List,
	issue:   string,
	pending: bool,
	source:  ^Directory_Read,
}

@(private)
Directory_Read :: struct {
	arena:                virtual.Arena,
	win:                  ^platform.Window,
	lock:                 sync.Mutex,
	done, cancelled:      bool,
	dir:                  string,
	filter:               Folder_Filter,
	entries:              []os.File_Info,
	order, matches, rows: []u32,
	issue:                string,
}

@(private)
index_folder :: proc(src: ^Directory_Read, prefix: string) {
	if prefix == "" && src.filter.hidden {
		src.rows = src.order
		return
	}
	if src.matches == nil do src.matches = make([]u32, len(src.order), virtual.arena_allocator(&src.arena))
	show := src.filter.hidden || strings.has_prefix(prefix, ".")
	n := 0
	for id in src.order {
		name := src.entries[id].name
		if !show && name[0] == '.' do continue
		if prefix != "" && (len(name) < len(prefix) || !strings.equal_fold(name[:len(prefix)], prefix)) do continue
		src.matches[n] = id
		n += 1
	}
	src.rows = src.matches[:n]
}

@(private)
read_directory :: proc(src: ^Directory_Read) {
	allocator := virtual.arena_allocator(&src.arena)
	files, err := os.read_all_directory_by_path(
		src.dir,
		allocator,
	)
	if err != nil {
		src.issue = "Cannot open this folder."
		return
	}
	src.entries = files
	f := src.filter
	// Discard ineligible entries before sorting just the indices.
	order := make([]u32, len(files), allocator)
	n := 0
	for &item, i in files {
		if item.name == "" do continue
		if item.type != .Directory {
			if !f.files || item.type != .Regular do continue
			if f.suffix != "" && item.name != f.preferred && !strings.has_suffix(item.name, f.suffix) do continue
		}
		order[n] = u32(i)
		n += 1
	}
	src.order = order[:n]
	slice.sort_by_with_data(src.order, proc(i, j: u32, data: rawptr) -> bool {
			s := (^Directory_Read)(data)
			a, b := &s.entries[i], &s.entries[j]
			prefer := s.filter.preferred
			if a.type != b.type do return (a.type == .Directory) == (prefer == "")
			if prefer != "" && a.type == .Regular {
				if b.name == prefer do return false
				if a.name == prefer do return true
			}
			return a.name < b.name
		}, src)
	index_folder(src, "")
}

@(private)
free_directory :: proc(src: ^Directory_Read) {
	virtual.arena_destroy(&src.arena)
	free(src, runtime.default_allocator())
}

@(private)
read_directory_worker :: proc(src: ^Directory_Read) {
	read_directory(src)
	sync.mutex_lock(&src.lock)
	if src.cancelled {
		sync.mutex_unlock(&src.lock)
		free_directory(src)
		return
	}
	src.done = true
	platform.wake_window(src.win)
	sync.mutex_unlock(&src.lock)
}

// The worker owns an independent request. Closing or changing a
// slow folder never waits for a file server, nor can an old reply
// overwrite the current selection or wake a destroyed window.
close_directory :: proc(d: ^Directory) {
	if src := d.source; src != nil {
		sync.mutex_lock(&src.lock)
		done := src.done
		src.cancelled = true
		sync.mutex_unlock(&src.lock)
		if done do free_directory(src)
	}
	delete(d.folder)
	d^ = {}
}

// Call after a window wake and before drawing. All names and paths
// are borrowed until the next open_directory or close_directory.
update_directory :: proc(d: ^Directory) -> bool {
	if !d.pending do return false
	src := d.source
	sync.mutex_lock(&src.lock)
	defer sync.mutex_unlock(&src.lock)
	if !src.done do return false
	d.entries, d.rows, d.issue =
		src.entries, src.rows, src.issue
	d.pending = false
	return true
}

// Give a window for asynchronous reads. Without a window, opening
// finishes synchronously for tools and preloaded data.
open_directory :: proc(
	d: ^Directory,
	dir: string,
	filter := Folder_Filter{},
	win: ^platform.Window = nil,
) {
	location := strings.clone(dir)
	src := new(Directory_Read, runtime.default_allocator())
	src.arena.flags = {.Single_Thread}
	if virtual.arena_init_growing(&src.arena) != nil {
		free(src, runtime.default_allocator())
		close_directory(d)
		d.folder, d.issue =
			location, "Insufficient memory to browse folders."
		return
	}
	allocator := virtual.arena_allocator(&src.arena)
	src.dir = strings.clone(dir, allocator)
	src.filter = filter
	src.filter.suffix = strings.clone(filter.suffix, allocator)
	src.filter.preferred = strings.clone(
		filter.preferred,
		allocator,
	)
	src.win = win
	close_directory(d)
	d.folder, d.source, d.pending = location, src, true
	if win != nil {
		context.allocator = runtime.default_allocator()
		if thread.create_and_start_with_poly_data(src, read_directory_worker, self_cleanup = true) != nil do return
		src.issue = "Cannot start the folder reader."
	} else do read_directory(src)
	src.done = true
	update_directory(d)
}

// Reuse the same index and directory read for each path prefix.
filter_directory :: proc(d: ^Directory, prefix: string) {
	if d.source == nil || d.pending || d.issue != "" do return
	index_folder(d.source, prefix)
	d.rows = d.source.rows
	d.list = {
		selected = -1,
	}
}

File_Action :: struct {
	picked:                ^os.File_Info,
	cancel, parent, moved: bool,
	hint:                  string,
}

// The address editor keeps its own Home, End, Backspace and Enter
// keys in completion mode. Scroll work is bounded by the viewport.
folder_list :: proc(
	ctx: ^Context,
	d: ^Directory,
	r: headless.Rect,
	font: ^Font = nil,
	stride := 38,
	completing := false,
	accept := false,
	empty := "No matching entries",
	file_tone: Tag = .Text,
) -> (
	a: File_Action,
) {
	p := &ctx.theme.palette
	n := len(d.rows)
	enter := accept
	list := &d.list
	for key in headless.input_keys(ctx.input) {
		#partial switch key {
		case .Escape:
			a.cancel = !completing
		case .Backspace:
			a.parent = !completing
		case .Enter:
			enter |= !completing
		case .Home, .End:
			if !completing do a.moved |= headless.move(list, key, n, stride, r.h)
		case .Up, .Down, .Page_Up, .Page_Down:
			a.moved |= headless.move(list, key, n, stride, r.h)
		}
	}
	if n == 0 {
		title :=
			d.pending ? "Reading folder…" : d.issue != "" ? d.issue : empty
		label(
			ctx,
			{r.x, r.y, r.w, min(54, r.h)},
			title,
			p[.Secondary],
			font,
			.Center,
		)
		return
	}
	if enter && !a.cancel && !a.parent do a.picked = &d.entries[d.rows[clamp(list.selected, 0, n - 1)]]
	v := rows(ctx, list, r, n, stride)
	headless.push_clip(ctx, r.x, r.y, v.area.w, r.h)
	defer headless.pop_clip(ctx)
	for i in v.first ..< v.end {
		f := &d.entries[d.rows[i]]
		dir := f.type == .Directory
		cell := row_rect(&v, i, 2)
		if ctx.reader != nil do headless.describe(ctx, .Button, f.name, i == list.selected)
		s := headless.pressable(
			ctx,
			cell.x,
			cell.y,
			cell.w,
			cell.h,
		)
		highlight(
			ctx,
			cell.x,
			cell.y,
			cell.w,
			cell.h,
			s.hovered,
			i == list.selected,
			4,
			u64(i),
		)
		body := headless.inset(cell, 14, 0)
		if dir {
			chevron(
				ctx,
				body.x + body.w - 8,
				body.y + body.h / 2 - 5,
				p[.Secondary],
			)
			body.w -= 20
		}
		if label(ctx, body, f.name, dir ? p[.Text] : p[file_tone], font) && s.hovered do a.hint = f.name
		if s.pressed {
			list.selected = i
			a.picked = f
		}
	}
	return
}

file_field :: proc(
	ctx: ^Context,
	r: headless.Rect,
	buf: []u8,
	used: ^int,
	focused: ^bool,
	c: ^headless.Caret,
	hint: string,
	font: ^Font = nil,
	caption := "Browse…",
) -> (
	edit: headless.Edit,
	browse: bool,
) {
	b, rest := headless.partition(
		r,
		.Horizontal,
		min(116, r.w / 2),
		true,
	)
	rest.w -= 12
	edit = field(ctx, rest, buf, used, focused, c, hint, font)
	browse = button(
		ctx,
		b.x,
		b.y,
		b.w,
		b.h,
		caption,
		font = font,
	)
	return
}

folder_location :: proc(
	ctx: ^Context,
	r: headless.Rect,
	dir: string,
	font: ^Font = nil,
	small: ^Font = nil,
) -> bool {
	b, rest := headless.partition(
		r,
		.Horizontal,
		min(88, r.h * 1.8),
	)
	field_text(
		ctx,
		small,
		rest.x + 14,
		rest.y + rest.h / 2 + 5,
		max(0, rest.w - 14),
		dir,
		false,
		ctx.theme.palette[.Secondary],
	)
	return button(ctx, b.x, b.y, b.w, b.h, "Up", font = font)
}

// A complete in-window browser. Keep application choices such as
// path validation and the selected file's format with the consumer.
folder_browser :: proc(
	ctx: ^Context,
	d: ^Directory,
	r: headless.Rect,
	allow_folder: bool,
	save_as := false,
	font: ^Font = nil,
) -> (
	a: File_Action,
	use_folder, native: bool,
) {
	header, body := headless.partition(r, .Vertical, 38)
	extra := allow_folder || save_as
	w := min(f32(130), r.w / (save_as ? 4 : 3))
	stack := extra && r.w < (save_as ? 668 : 510)
	actions := header
	if stack {
		body.y += 10
		body.h -= 10
		actions, body = headless.partition(body, .Vertical, 38)
	}
	cancel := button(
		ctx,
		actions.x + actions.w - w,
		actions.y,
		w,
		actions.h,
		"Cancel",
		font = font,
	)
	actions.w -= w + 10
	if allow_folder {
		use_folder = button(
			ctx,
			actions.x + actions.w - w,
			actions.y,
			w,
			actions.h,
			"Use folder",
			primary = true,
			font = font,
			enabled = !d.pending && d.issue == "",
		)
		actions.w -= w + 10
	}
	if save_as {
		native = button(
			ctx,
			actions.x + actions.w - w,
			actions.y,
			w,
			actions.h,
			"Save as…",
			font = font,
		)
		actions.w -= w + 10
	}
	if !stack do header.w = actions.w
	up := folder_location(ctx, header, d.folder, font, font)
	body.y += 18
	body.h = max(0, body.h - 18)
	a = folder_list(ctx, d, body, font)
	a.parent |= up
	a.cancel |= cancel
	return
}
