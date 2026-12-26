#+test
package skjar

import "core:testing"
import "core:thread"
import "core:time"
import "gpu"
import h "headless"
import p "platform"
import NS "vendor:darwin/AppKit"
import GC "vendor:darwin/GameController"

@(private)
draw_windows :: proc(t: ^testing.T, d: ^Desktop, n: int) {
	if !testing.expect(t, wait(d)) do return
	batch := ready(d)
	testing.expect(t, len(batch) == n)
	for w in batch {
		r := &w.renderer
		slot := r.frame_index
		before := r.sequence
		f, ok := begin(w)
		if !testing.expect(t, ok) do return
		push_text(f, 8, 32, "Skjár", 0xffffff)
		if !testing.expect(t, present(f)) do return
		testing.expect(t, r.sequence > before)
		testing.expect(t, gpu.wait_frame(r, slot, 2*time.Second))
	}
}

@(private)
send_key :: proc(
	w: ^Window,
	text: ^NS.String,
	code: u16,
	flags := NS.EventModifierFlags{},
) {
	win := w.native.native.window
	for kind in ([2]NS.EventType{.KeyDown, .KeyUp}) {
		mods := kind == .KeyDown ? flags : NS.EventModifierFlags{}
		e := NS.Event.keyEventWithType(
			kind, {}, mods, 0, win->windowNumber(), nil,
			text, text, false, code,
		)
		win->sendEvent(e)
	}
}

@(private)
window_input :: proc(t: ^testing.T, a, b: ^Window) {
	// The first editor submits before the letter arrives.
	// The other receives the same events in reverse order.
	send_key(b, NS.AT("i"), 34)
	send_key(a, NS.AT("\r"), 36)
	send_key(b, NS.AT("\r"), 36)
	send_key(a, NS.AT("i"), 34)
	for w, i in ([2]^Window{a, b}) {
		text: [16]u8
		n := copy(text[:], "Ka")
		caret: h.Caret
		edit := h.edit_input(&w.input, text[:], &n, &caret)
		testing.expect(t, edit.submitted)
		testing.expect(t, .Enter not_in w.input.keys_held)
		want := i == 0 ? "Ka" : "Kai"
		testing.expect(t, string(text[:n]) == want)
		h.reset_input(&w.input)
	}

	// Command was already released by the time this frame drew.
	send_key(b, NS.AT("f"), 3, {.Command})
	testing.expect(t, h.shortcut(&b.input, .F))
	testing.expect(t, !b.input.command_down)
	testing.expect(t, !h.shortcut(&a.input, .F))

	client := (^NS.TextInputClient)(a.native.native.view)
	client->setMarkedText(NS.AT("e"), {1, 0}, {})
	testing.expect(t, client->hasMarkedText())
	testing.expect(t, h.input_text(&a.input) == "")
	text := NS.String.alloc()->initWithOdinString("é😀")
	defer text->release()
	client->insertText(text, {})
	testing.expect(t, !client->hasMarkedText())
	testing.expect(t, h.input_text(&a.input) == "é😀")
	testing.expect(t, h.input_text(&b.input) == "")

	win := b.native.native.window
	now := NS.ProcessInfo.processInfo()->systemUptime()
	click := [2]NS.EventType{.LeftMouseDown, .LeftMouseUp}
	for kind in click {
		e := NS.Event.mouseEventWithType(
			kind, {47, 100}, {}, now, win->windowNumber(),
			nil, 10, 1, 1,
		)
		win->sendEvent(e)
	}
	testing.expect(t, !a.input.mouse_pressed)
	testing.expect(t, b.input.mouse_pressed)
	testing.expect(t, b.input.mouse_released)
	testing.expect(t, b.input.press_x == 47)
	y := f32(b.native.height) - 100
	testing.expect(t, b.input.press_y == y)
}

@(private)
shared_pad :: proc(t: ^testing.T, a, b: ^Window) {
	left, right: p.Gamepads
	defer p.close_gamepads(&left)
	defer p.close_gamepads(&right)
	prev := p.read_gamepads(&left, &a.native, true, true)
	p.read_gamepads(&right, &b.native, true, true)
	pad := GC.Controller.controllerWithExtendedGamepad()
	g := pad->extendedGamepad()
	g->buttonA()->setValue(1)
	notes := NS.NotificationCenter.defaultCenter()
	notes->postNotificationName(
		GC.ControllerDidConnectNotification, pad,
	)
	// Existing devices retain ownership until a fresh press.
	first := p.read_gamepads(&left, &a.native, true, true)
	other := p.read_gamepads(&right, &b.native, true, true)
	if !prev.connected {
		testing.expect(t, first == other && first.connected)
		testing.expect(t, first.held == {.South})
		testing.expect(t, first.pressed == {})
	}
	p.close_gamepads(&left)
	testing.expect(t, g->valueChangedHandler() != nil)
	notes->postNotificationName(
		GC.ControllerDidDisconnectNotification, pad,
	)
	after := p.read_gamepads(&right, &b.native, true, true)
	testing.expect(t, after.connected == prev.connected)
	testing.expect(t, g->valueChangedHandler() == nil)
}

@(private)
cancel_sheet :: proc(t: ^testing.T, w: ^Window) {
	outputs := p.marquee_count(&w.native)
	testing.expect(t, outputs > 0)
	for i in 0 ..< outputs {
		name, _ := p.marquee_connector(&w.native, i)
		testing.expect(t, name != "")
	}
	request := new(File_Request)
	defer free(request)
	issue := choose_folder(w, request)
	if !testing.expect(t, issue == "", issue) do return
	defer cancel(request)
	sheet := w.native.native.window->attachedSheet()
	if !testing.expect(t, sheet != nil) do return
	(^NS.SavePanel)(sheet)->cancel(nil)
	start := time.tick_now()
	for time.tick_since(start) < 4*time.Second {
		done, path, problem := finish(request)
		if done {
			testing.expect(t, path == "" && problem == "")
			testing.expect(t, w.picker == nil)
			return
		}
		ok := p.wait_events(&w.native, timeout_ms = 50)
		if !testing.expect(t, ok) do return
	}
	testing.expect(t, false, "The folder sheet did not close")
}

@(private)
wake_from_worker :: proc(t: ^testing.T, w: ^Window) {
	d := w.desktop
	worker := thread.create_and_start_with_poly_data(d, wake)
	if !testing.expect(t, worker != nil) do return
	thread.join(worker)
	thread.destroy(worker)
	testing.expect(t, d.dispatcher.native.wake != 0)
	redraw_after(w, time.Second)
	testing.expect(t, wait(d))
	testing.expect(t, d.dispatcher.native.wake == 0)
}

// AppKit owns the main thread. Use -define:ODIN_TEST_INLINE=true
// alongside -define:SKJAR_TEST_DISPLAY=true on a Mac desktop.
when #config(SKJAR_TEST_DISPLAY, false) {
	#assert(testing.INLINE, "AppKit needs ODIN_TEST_INLINE=true")

	@(test)
	appkit_windows :: proc(t: ^testing.T) {
		NS.scoped_autoreleasepool()
		d: Desktop
		started := open(&d, "skjar", events = true)
		if !testing.expect(t, started) do return
		defer close(&d)
		a, ok := window(&d, {title = "One", size = {440, 280}})
		if !testing.expect(t, ok) do return
		b, opened := window(&d, {
			title = "Two", size = {360, 260}, own_frame = true,
		})
		if !testing.expect(t, opened) do return
		draw_windows(t, &d, 2)
		window_input(t, a, b)
		shared_pad(t, a, b)
		set_title(a, "Skjár")
		win := a.native.native.window
		win->setContentSize({500, 310})
		hide(b)
		draw_windows(t, &d, 1)
		testing.expect(t, win->title()->odinString() == "Skjár")
		keys, clicks, letters := 0, 0, 0
		marked, committed, resized := false, false, false
		for e in events(&d) {
			#partial switch v in e.data {
			case Key_Down:
				if v.key == .I || v.key == .Enter do keys += 1
			case Text_Input:
				if v.text == "i" do letters += 1
				committed |= e.window == a && v.text == "é😀"
			case Pointer_Button:
				testing.expect(t, e.window == b)
				clicks += 1
			case Composition:
				marked |= e.window == a && v.text == "e"
			case Resized:
				resized |= e.window == a && v.size == {500, 310}
			}
		}
		testing.expect(t, keys == 4 && letters == 2)
		testing.expect(t, clicks == 2 && resized)
		testing.expect(t, marked && committed)
		show(b)
		redraw(a)
		draw_windows(t, &d, 2)

		wake_from_worker(t, b)

		win->performClose(nil)
		redraw(b)
		if !testing.expect(t, wait(&d)) do return
		requested := false
		for e in events(&d) {
			if _, yes := e.data.(Close_Request); yes {
				requested = e.window == a
			}
		}
		if !testing.expect(t, requested && a.desktop == &d) do return
		close(a)
		if !testing.expect(t, !d.quit && b.desktop == &d) do return
		redraw(b)
		draw_windows(t, &d, 1)
		cancel_sheet(t, b)
		request := new(File_Request)
		defer free(request)
		issue := save_file(b, request, "Skjár.txt")
		testing.expect(t, issue == "")
		close(b)
		testing.expect(t, request.owner == nil && d.quit && !d.failed)
	}
}
