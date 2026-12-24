#+private
package platform

import "base:runtime"
import w "core:sys/windows"

/*
Windows keeps a program inside its own message loop for as long as someone holds
the bar or an edge of the window, or has its menu open. Nothing would be drawn in
that time. So messages are read on a stack of their own. While Windows is in that
loop, a timer and each new size hand control back to the program for one frame.
*/
Pump :: struct {
	program, messages: rawptr,
	thread:            w.DWORD,
	reading, quit:     bool,
	inside:            bool, // Windows is still in the middle of a message
}

pump: Pump
LOOP_TIMER :: 0x534B // Any number that the program's own timers don't use

foreign import kernel32 "system:Kernel32.lib"
foreign kernel32 {
	ConvertThreadToFiber :: proc "system" (param: rawptr) -> rawptr ---
	CreateFiber          :: proc "system" (stack: w.SIZE_T, start: proc "system" (param: rawptr), param: rawptr) -> rawptr ---
	SwitchToFiber        :: proc "system" (fiber: rawptr) ---
}

// Read everything that is waiting. True once Windows has asked the program to quit.
drain_messages :: proc() -> bool {
	thread := w.GetCurrentThreadId()
	if pump.thread == 0 {
		pump.thread = thread
		pump.program = ConvertThreadToFiber(nil)
		if pump.program != nil do pump.messages = CreateFiber(0, read_messages, nil)
	}
	if pump.thread != thread || pump.messages == nil do return read_waiting()
	pump.reading, pump.quit = true, false
	SwitchToFiber(pump.messages)
	pump.reading = false
	return pump.quit
}

// Called from a window's own procedure. Returns when the program next asks for
// messages. A message that the program sent itself gives nothing up.
yield_to_program :: proc() {
	if !pump.reading || w.GetCurrentThreadId() != pump.thread do return
	pump.inside = true
	SwitchToFiber(pump.program)
	pump.inside = false
}

@(private = "file")
read_messages :: proc "system" (_: rawptr) {
	context = runtime.default_context()
	for {
		pump.quit = read_waiting()
		SwitchToFiber(pump.program)
	}
}

@(private = "file")
read_waiting :: proc() -> bool {
	msg: w.MSG
	for w.PeekMessageW(&msg, nil, 0, 0, w.PM_REMOVE) {
		if msg.message == w.WM_QUIT do return true
		w.TranslateMessage(&msg)
		w.DispatchMessageW(&msg)
	}
	return false
}
