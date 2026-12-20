package main

import "base:runtime"
import "core:fmt"
import "core:time"
import "core:thread"
import "core:sync"
import NS "vendor:darwin/AppKit"
import GC "vendor:darwin/GameController"
import ui "org:skjar"
import p "org:skjar/platform"
import gpu "org:skjar/gpu"
import h "org:skjar/headless"

foreign import fake "system:GameController.framework"
foreign fake {
	deliver :: proc "c" (profile: ^GC.ExtendedGamepad, value: ^GC.ControllerElement) ---
}

send_key :: proc(w: ^ui.Window, text: ^NS.String, code: u16) {
	win := w.native.native.window
	for kind in ([2]NS.EventType{.KeyDown,.KeyUp}) {
		e := NS.Event.keyEventWithType(kind,{}, {}, 0,win->windowNumber(),nil,text,text,false,code)
		win->sendEvent(e)
	}
}

input :: proc(a,b: ^ui.Window) -> bool {
	NS.scoped_autoreleasepool()
	h.reset_input(&a.input)
	h.reset_input(&b.input)
	send_key(b,NS.AT("i"),34)
	send_key(a,NS.AT("\r"),36)
	send_key(b,NS.AT("\r"),36)
	send_key(a,NS.AT("i"),34)
	for w,i in ([2]^ui.Window{a,b}) {
		fmt.println("CHECK event",i,h.input_keys(&w.input),h.input_text(&w.input))
		assert(h.input_text(&w.input) == "i")
		assert(h.pressed(&w.input,.Enter) && .Enter not_in w.input.keys_held)
		buf: [40]u8
		n := copy(buf[:],"Ka")
		caret: h.Caret
		edit := h.edit_input(&w.input,buf[:],&n,&caret)
		assert(edit.submitted && string(buf[:n]) == (i == 0 ? "Ka" : "Kai"))
		h.reset_input(&w.input)
	}
	client := (^NS.TextInputClient)(a.native.native.view)
	client->setMarkedText(NS.AT("e"),{1,0},{})
	assert(client->hasMarkedText() && h.input_text(&a.input) == "")
	commit:=NS.String.alloc()->initWithOdinString("é😀")
	defer commit->release()
	client->insertText(commit,{})
	assert(!client->hasMarkedText() && h.input_text(&a.input) == "é😀" && h.input_text(&b.input) == "")
	fmt.println("CHECK composition")
	win := b.native.native.window
	win->makeKeyAndOrderFront(nil)
	fmt.println("CHECK hit",win->isKeyWindow(),win->isVisible(),win->windowNumber(),b.native.native.view->hitTest({47,100})==b.native.native.view)
	for kind in ([2]NS.EventType{.LeftMouseDown,.LeftMouseUp}) {
		e := NS.Event.mouseEventWithType(kind,{47,100},{},NS.ProcessInfo.processInfo()->systemUptime(),win->windowNumber(),nil,10,1,1)
		win->sendEvent(e)
	}
	fmt.println("CHECK mouse",b.input.press_x,b.input.press_y,b.input.mouse_pressed,b.input.mouse_released)
	return b.input.mouse_pressed && b.input.mouse_released && b.input.press_x == 47 && b.input.press_y == f32(b.native.height)-100 && !a.input.mouse_pressed
}

gamepad :: proc(w: ^ui.Window) {
	NS.scoped_autoreleasepool()
	pads: p.Gamepads
	defer p.close_gamepads(&pads)
	state:=p.read_gamepads(&pads,&w.native,true,true)
	assert(!state.connected)
	pad:=GC.Controller.controllerWithExtendedGamepad()
	notes:=NS.NotificationCenter.defaultCenter()
	notes->postNotificationName(GC.ControllerDidConnectNotification,pad)
	state=p.read_gamepads(&pads,&w.native,true,true)
	fmt.println("CHECK gamepad connected",state.connected)
	assert(state.connected && state.pressed == {})
	g:=pad->extendedGamepad()
	g->buttonA()->setValue(1)
	deliver(g,auto_cast g->buttonA())
	g->rightThumbstick()->xAxis()->setValue(0.875)
	g->rightThumbstick()->yAxis()->setValue(-0.75)
	g->leftTrigger()->setValue(1)
	deliver(g,auto_cast g->leftTrigger())
	g->buttonA()->setValue(0)
	deliver(g,auto_cast g->buttonA())
	start:=time.tick_now()
	for {
		assert(p.wait_events(&w.native,timeout_ms=20))
		state=p.read_gamepads(&pads,&w.native,true,true)
		if .South in state.pressed || time.tick_since(start)>500*time.Millisecond do break
	}
	fmt.println("CHECK gamepad actions",state)
	assert(.South in state.pressed && .South not_in state.held && .Left_Trigger in state.held)
	assert(state.scroll.x > 0.5 && state.scroll.y > 0.5)
	notes->postNotificationName(GC.ControllerDidDisconnectNotification,pad)
	assert(!p.read_gamepads(&pads,&w.native,true,true).connected)
}

picker :: proc(w: ^ui.Window) {
	NS.scoped_autoreleasepool()
	total := p.marquee_count(&w.native)
	assert(total > 0)
	for i in 0..<total {
		name,inside:=p.marquee_connector(&w.native,i)
		fmt.println("CHECK screen",i,name,inside)
		assert(name!="")
	}
	chooser:p.File_Chooser
	defer p.close_chooser(&chooser)
	assert(p.open_chooser(&chooser,&w.native,"/tmp",.Open_Folder)=="")
	sheet := w.native.native.window->attachedSheet()
	assert(sheet != nil)
	(^NS.SavePanel)(sheet)->cancel(nil)
	start:=time.tick_now()
	for {
		done,path,issue:=p.finish_chooser(&chooser)
		if done {
			assert(path=="" && issue=="")
			break
		}
		assert(time.tick_since(start)<4*time.Second)
		assert(p.wait_events(&w.native,timeout_ms=50))
	}
	fmt.println("CHECK folder cancellation")
	assert(p.open_chooser(&chooser,&w.native,"/tmp",.Save_File,"Skjár.txt")=="")
	p.close_chooser(&chooser)
	fmt.println("CHECK save cancelled by app")
}

Notify :: struct {d: ^ui.Desktop, done:u32}
wake :: proc(t: ^thread.Thread) {
	q := (^Notify)(t.data)
	sync.atomic_store(&q.done,1)
	ui.wake(q.d)
}

run :: proc() -> bool {
	d: ui.Desktop
	ui.open(&d,"skjar-native",events=true) or_return
	defer ui.close(&d)
	fmt.println("CHECK opened")
	a:=ui.window(&d,{title="One",size={440,280}}) or_return
	b:=ui.window(&d,{title="Two",size={360,260},fixed_size=true}) or_return
	fmt.println("CHECK renderer",gpu.renderer_device_name(&a.renderer),gpu.presentation_name(&a.renderer),a.native.scale)
	counts: [2]int
	keys,texts,buttons,composed,resizes:=0,0,0,0,0
	notify:=Notify{d=&d}
	sent:=false
	mouse:=false
	start:=time.tick_now()
	for tick in 0..<400 {
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		ui.wait(&d) or_return
		for event in ui.events(&d) {
			#partial switch v in event.data {
			case ui.Key_Down:
				if v.key==.I || v.key==.Enter do keys+=1
			case ui.Text_Input:
				if v.text=="i" || v.text=="é😀" do texts+=1
			case ui.Composition: composed+=1
			case ui.Pointer_Button: buttons+=1
			case ui.Resized: resizes+=1
			}
		}
		for w in ui.ready(&d) {
			f:=ui.begin(w) or_return
			c:=ui.column(f,padding=20,gap=10)
			ui.heading(&c,"Hello, Skjár")
			ui.button(&c,"Go",.Primary)
			ui.text(&c,"Hello"," world")
			counts[int(w==b)]+=1
			ui.present(f) or_return
		}
		if tick==1 {
			mouse=input(a,b)
			gamepad(b)
			ui.set_title(a,"Skjár")
			a.native.native.window->setContentSize({500,310})
		}
		if tick==6 do ui.hide(b)
		if tick==9 do ui.show(b)
		if tick==24 {
			fmt.println("CHECK frames",counts,"events",keys,texts,buttons,composed,resizes)
			assert(a.native.width==500 && a.native.height==310 && resizes>0)
			assert(keys==4 && texts==3 && buttons==2 && composed>0 && mouse)
			assert(a.native.native.window->title()->odinString()=="Skjár")
			worker:=thread.create(wake)
			worker.data=&notify
			thread.start(worker)
			thread.join(worker)
			thread.destroy(worker)
			sent=true
			continue
		}
		if sent && tick>35 && counts.x>8 && counts.y>8 {
			assert(sync.atomic_load(&notify.done) == 1)
			for w in ([2]^ui.Window{a,b}) {
				for i in 0..<gpu.MAX_FRAMES_IN_FLIGHT do assert(gpu.wait_frame(&w.renderer,u32(i),2*time.Second))
				assert(w.renderer.validation_errs==0)
			}
			a.native.native.window->performClose(nil)
			ui.wait(&d) or_return
			closed:=false
			for event in ui.events(&d) {
				if _,ok:=event.data.(ui.Close_Request);ok && event.window==a do closed=true
			}
			assert(closed && !d.quit && a.desktop == &d)
			ui.close(a)
			assert(!d.quit && a.desktop == nil)
			picker(b)
			ui.close(b)
			assert(d.quit)
			fmt.println("CHECK passed",counts,time.tick_since(start))
			return true
		}
		ui.redraw_after(a,8*time.Millisecond)
		if !b.native.hidden do ui.redraw_after(b,12*time.Millisecond)
	}
	return false
}

main :: proc() {
	NS.scoped_autoreleasepool()
	assert(run())
}
