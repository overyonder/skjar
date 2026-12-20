#+test
package platform

import "../headless"
import w "core:sys/windows"
import "core:testing"

// A Win32 thread owns the queue. Interleave two windows' messages
// and let a single poll dispatch the lot, without a frame open in
// either window. Opt in on machines with a desktop session.
when #config(SKJAR_TEST_DISPLAY, false) {
	@(test)
	threaded_window_input :: proc(t: ^testing.T) {
		d: Dispatcher
		if !testing.expect(t, open_dispatcher(&d)) do return
		defer close_dispatcher(&d)
		a, b: Window
		if !testing.expect(t, open_window(&a, "First", "skjar-input", 320, 200) == .None) do return
		defer close_window(&a)
		if !testing.expect(t, open_window(&b, "Second", "skjar-input", 320, 200) == .None) do return
		defer close_window(&b)
		ia, ib: headless.Input
		bind_input(&a, &ia)
		bind_input(&b, &ib)
		attach(&d, &a)
		attach(&d, &b)
		testing.expect(t, dispatch(&d, 0))
		headless.reset_input(&ia)
		headless.reset_input(&ib)

		post :: proc(
			t: ^testing.T,
			win: ^Window,
			msg: u32,
			key: w.WPARAM,
		) {
			testing.expect(
				t,
				bool(
					w.PostMessageW(
						win.native.hwnd,
						msg,
						key,
						1,
					),
				),
			)
		}
		post(t, &b, w.WM_CHAR, 'i')
		post(t, &a, w.WM_KEYDOWN, w.VK_RETURN)
		post(t, &b, w.WM_KEYDOWN, w.VK_RETURN)
		post(t, &a, w.WM_CHAR, 'i')
		post(t, &a, w.WM_KEYUP, w.VK_RETURN)
		post(t, &b, w.WM_KEYUP, w.VK_RETURN)
		post(t, &a, w.WM_KEYDOWN, w.VK_LEFT)
		post(t, &b, w.WM_KEYDOWN, w.VK_RIGHT)
		testing.expect(t, dispatch(&d, 0))
		inputs := [2]^headless.Input{&ia, &ib}
		for input, n in inputs {
			testing.expect(t, headless.input_text(input) == "i")
			testing.expect(t, headless.pressed(input, .Enter))
			testing.expect(t, .Enter not_in input.keys_held)
			expected: headless.Key = .Left if n == 0 else .Right
			testing.expect(
				t,
				input.keys_held == headless.Key_Set{expected},
			)
			buf: [32]u8
			used := copy(buf[:], "Ka")
			caret: headless.Caret
			edit := headless.edit_input(
				input,
				buf[:],
				&used,
				&caret,
			)
			testing.expect(
				t,
				edit.submitted &&
				!headless.pressed(input, .Enter),
			)
			testing.expect(
				t,
				string(buf[:used]) ==
				("Ka" if n == 0 else "Kai"),
			)
		}

		headless.reset_input(&ia)
		post(t, &a, w.WM_CHAR, 0xd83d)
		post(t, &b, w.WM_CHAR, 'ð')
		post(t, &a, w.WM_CHAR, 0xde00)
		post(t, &a, w.WM_CLOSE, 0)
		testing.expect(t, poll_events(&b))
		testing.expect(t, a.should_close && !b.should_close)
		testing.expect(t, headless.input_text(&ia) == "😀")
		testing.expect(t, headless.input_text(&ib) == "ið")
		detach(&d, &a)
		headless.reset_input(&ib)
		post(t, &b, w.WM_CHAR, 'á')
		testing.expect(t, dispatch(&d, 0))
		testing.expect(t, headless.input_text(&ib) == "á")
		detach(&d, &b)
	}
}
