# Skjár API and contracts

The application specifies what the interface does and how much space it occupies. Skjár handles the mechanics. A form, a custom control and a desktop with several windows all use ordinary Odin procedures and explicit state.

These are requirements for the public API. The examples show the intended call sites. Names and signatures can evolve while preserving the behaviour and [performance contract](#the-performance-contract). The [README](README.md#minimal-example) has runnable examples for the current build.

## 1. An entire application

```odin
package main

import ui "skjar"

App :: struct {
    name:       ui.Editor(64),
    remember:   bool,
    volume:     f32,
    greeted:    bool,
}

main :: proc() {
    app := App{volume = 0.8}

    ui.run({
        title = "Hello",
        id    = "hello",
        size  = {480, 360},
    }, &app, draw)
}

draw :: proc(f: ^ui.Frame, app: ^App) {
    c := ui.column(f, padding = 24, gap = 12)

    ui.heading(&c, "Welcome")

    name := ui.field(&c, &app.name, "Your name")

    ui.checkbox(&c, "Remember me", &app.remember)
    ui.slider(&c, "Volume", &app.volume)

    greet := ui.button(&c, "Say hello", .Primary)

    if name.changed do app.greeted = false

    if greet || name.submitted {
        app.greeted = true
    }

    if app.greeted {
        ui.text(&c, "Hello, ", ui.value(&app.name), "!")
    }
}
```

The application owns the form state between draws. Skjár passes the same state pointer and a frame for the current draw. Checkboxes and sliders update the supplied variables directly. A button reports activation once, so the caller can handle it in ordinary control flow.

`Editor(64)` stores 64 bytes of UTF-8 text inline along with its length, caret and selection. `value` borrows the occupied bytes until the next edit or the end of the editor’s lifetime. An edit that exceeds capacity reports `full` and preserves the previous text and selection. The field reports changes and submissions separately so a single input batch can do both.

`text` emits the parts of the greeting in order without constructing a combined string.

## 2. Layout

```odin
body := ui.column(f, padding = 20, gap = 16)

ui.heading(&body, "Settings")

row := ui.row(&body, gap = 12)

left  := ui.column(ui.take(&row, width = 220))
right := ui.column(ui.rest(&row))

ui.button(&left, "General")
ui.button(&left, "Appearance")
ui.button(&left, "Controllers")

ui.heading(&right, "Appearance")
ui.checkbox(&right, "Dark mode", &app.dark)
ui.slider(&right, "Interface scale", &app.scale)
```

A row or column is a stack-local cursor over the available rectangle. `take` reserves space along its axis and `rest` returns the remainder. Each container divides its own space as the application emits controls. Nested layouts need no tree, recursive measurement or second pass.

Callers that already know the bounds can pass them directly.

```odin
ui.button(f, {20, 40, 120, 36}, "Save")
ui.text(f, {20, 90}, "Changes saved")
```

Both forms use the same control implementation, including hit testing, focus, clipping and drawing. A custom control can use those same operations independently. Changing a label or translating the interface must leave control identity intact. Callers can supply stable IDs for repeated controls.

## 3. Windowing and the application loop

`run` wraps the explicit loop for one window. Both paths handle fonts, resizing, DPI changes, swapchain recreation and presentation callbacks. Failures return to the caller, and closing a window releases its resources.

```odin
desktop: ui.Desktop
ui.open(&desktop, "archivist") or_return
defer ui.close(&desktop)

library := ui.window(&desktop, {
    title = "Archivist",
    size  = {1440, 900},
}) or_return

settings := ui.window(&desktop, {
    title      = "Settings",
    size       = {640, 480},
    fixed_size = true,
}) or_return

for !desktop.quit {
    ui.wait(&desktop) or_return

    for w in ui.ready(&desktop) {
        f := ui.begin(w) or_return

        switch w {
        case library:  draw_library(f, app)
        case settings: draw_settings(f, app)
        }

        ui.present(f) or_return
    }
}
```

The desktop dispatches native events for all its windows. Each window owns its pending input, focus, rendering state and presentation schedule. Waiting for one window’s presentation must never discard another window’s input or block a ready window. On Windows, dispatching a thread’s messages must route every message to its destination even when that window has no frame open.

`ready` yields only windows with work that can draw now. `begin` borrows a frame for one window. `present` ends that borrow. Closing one window leaves the others usable, and closing the desktop releases any remaining windows.

```odin
ui.show(settings)
ui.hide(settings)
ui.set_title(library, "Archivist — Games")
ui.fullscreen(library, true)
ui.redraw(library)
ui.wake(&desktop)
```

`redraw` requests a frame for one window. A worker can use `wake` to interrupt the desktop wait when it has a result. With no work pending, `wait` sleeps until an event, a wakeup or the earliest requested deadline. Hidden and minimised windows sleep until they can draw again. Call `redraw_after(w, delay)` to schedule a draw. Multiple requests keep the earliest deadline. Keep the desktop and its application ID alive at a stable address. Use the opening thread for dispatch and drawing. Join workers before closing the desktop.

## 4. Platform events and input

The common path reads a per-window snapshot. A press is an edge, a held key reflects the current state, and scroll is a delta. A press and release between draws must still register as a press.

```odin
if ui.pressed(f, .Escape) do close_menu(app)
if ui.held(f, .Shift) do extend_selection(app)
if ui.shortcut(f, {.Ctrl, .S}) do save(app)

mouse := ui.mouse(f)

if mouse.left.pressed {
    select_at(mouse.position)
}

scroll(app, mouse.scroll.y)
```

Use `ui.open(&desktop, "archivist", events = true)` to collect typed events. The default loop allocates no event log. Read the events after `wait`, before drawing the ready windows. Each carries its destination and preserves its position in the native event stream.

```odin
for event in ui.events(&desktop) {
    #partial switch e in event.data {
    case ui.Key_Down:
        handle_key(e.key, e.modifiers)

    case ui.Text_Input:
        insert_text(e.text)

    case ui.Composition:
        show_preedit(e.text) // "" clears the preedit

    case ui.Files_Dropped:
        import_files(e.paths)

    case ui.Close_Request:
        if confirm_close(event.window) do ui.close(event.window)
    }
}
```

The snapshot and event stream describe the same input. Reading an event doesn’t apply it again. A window keeps pending input until it can process it. The event slice, text and paths are borrowed until the next `wait` or desktop close. Copy them before handing them to a worker. When logging is enabled, ignoring a close request leaves the window open. Otherwise `wait` handles the request automatically.

Text editing uses native keyboard layouts, Unicode input, composition and clipboard operations. Preserve the order of committed text, key transitions and changes of focus. With `Ka` in a field, typing `i` and pressing Enter must submit `Kai` whether both events arrive together or in separate batches. Reversing the events must submit `Ka`.

Focused fields handle and consume `Ctrl` or `Cmd` with `C`, `X` and `V` (without `Alt`). `.Read_Only` allows copy only. `.Password` blocks copy and cut. Single-line fields paste up to the first `\r` or `\n`. Cut deletes the selection only if writing to the native clipboard succeeds.

| Linux clipboard | Limit |
|---|---|
| Wait for another client, with later edits queued | 2 seconds |
| UTF-8 per transfer | 16 MiB, or the X11 server’s smaller request limit on copy |
| Selection ownership | Until the window closes or another client takes ownership |

When a focused field consumes Enter, the same press cannot also activate a default button or an application shortcut.

## 5. Controllers

Set `controller = .Input` in the window options to read physical button positions, triggers and sticks. The default `.Disabled` opens no devices and starts no controller worker. The focused window receives the active device's report. Stick coordinates run from −1 to 1, positive right and down. The two `triggers` values run from released (0) to fully depressed (1).

```odin
pad := ui.active_controller(f)

if .South in pad.pressed do jump()
if .Left_Trigger in pad.held do aim()

move_player(pad.left_stick)
rotate_camera(pad.right_stick)
```

An application can instead bind its own actions to keys and semantic controller buttons. Skjár resolves Accept and Cancel using the active controller’s convention.

```odin
Action :: enum {
    Search,
    Launch,
    Back,
    Settings,
}

bindings := [Action]ui.Binding{
    .Search = {
        key = .F,
        modifiers = {.Ctrl},
        pad = .Right_Trigger,
    },
    .Launch = {key = .Enter, pad = .Accept},
    .Back = {key = .Escape, pad = .Cancel},
    .Settings = {key = .F5, pad = .Start},
}
```

The application supplies the typed binding table once for the action scope shared by `f` and `footer`. Both action handling and visible hints use that table. Changing a binding or switching devices updates the prompt and the control together.

```odin
a := ui.actions(f, &bindings)
if ui.take_action(a, .Search) do open_search(app)
if ui.take_action(a, .Launch) do launch_selected(app)
if ui.take_action(a, .Back) do go_back(app)

ui.hint(&footer, a, .Search, "Search")
ui.hint(&footer, a, .Launch, "Play")
```

The action scope borrows the frame and the binding table. Check actions after drawing the controls that get first use of input. `take_action` consumes a matching activation once. Use `.Navigate` for automatic directional focus and right-stick scrolling. Arrows repeat after 335 ms, then every 85 ms. An activation does not repeat. Disconnecting a controller clears the held state. Keyboard or pointer input switches the hints back to keys.

`.Keyboard` also opens the onscreen keyboard when a controller selects a field. The keyboard sends edits through the same input stream. Embedded apps can call `controller_input(f, &state, sample, .Keyboard)` after starting a frame and `finish_controller(f)` after drawing. A headless test can supply the same sample and timestamp.

## 6. Lists, tables and large datasets

```odin
rows := ui.rows(&body, &app.list, len(games), height = 48)
defer ui.end_rows(&rows)

for i in rows.first ..< rows.end {
    game := &games[i]

    row := ui.row(&rows, i, id = game.id)

    ui.image(&row, game.cover)
    ui.text(&row, game.title)
    ui.text(&row, game.year, .Muted)

    if row.pressed do select_game(app, i)
}
```

`rows` computes the half-open visible range directly from the viewport, row height and scroll position. `end_rows` restores the clip and layout. Only visible records incur per-row work, including input, text and image requests. Jumping to the last page of a million records must skip all preceding rows.

The application supplies a stable data ID. Focus and selection follow the record when the application sorts or filters the list. An index locates the record for this draw. Tables and grids use the same rule on both axes.

## 7. Everything else

| Area | Example |
|---|---|
| Themes | `ui.theme(f, .Dark)` |
| Typography | `ui.text(&c, title, .Heading)` |
| Colours | `ui.rect(f, bounds, .Accent)` |
| Images | `ui.image(&c, cover, fit = .Contain)` |
| Tooltips | `ui.tooltip(f, "Launch the selected game")` |
| Dialogs | `ui.confirm(f, &dialog, "Delete game?")` |
| File pickers | `ui.choose_folder(window, &request)` |
| Animation | `ui.animate(f, &tween, target, duration)` |
| Focus | `ui.focus(f, Search_Field)` |
| Scheduling | `ui.redraw_after(window, duration)` |
| Custom drawing | `ui.line(f, a, b, .Border, width = 2)` |
| Headless testing | `ui.frame(&context, size, &input, now)` |

Themes and drawing use typed values. Dialogs, file requests and motion keep their state in caller-owned storage. Animation schedules the next redraw only while active. A headless frame accepts explicit size, input and time so the same control logic can run deterministically without a native window or GPU.

Keep direct access to the renderer, mapped quad buffers, font baking, image streaming and platform facilities. Backend-specific implementation details stay private.

### File pickers

Use `ui.choose_folder(w, &app.picker, dir = "")`, `ui.choose_file(w, &app.picker, dir = "")` or `ui.save_file(w, &app.picker, suggested, dir = "")`. Each returns `""` on success or an error message if the picker can’t open.

Keep `File_Request` at a stable address until `ui.finish` returns `done == true`, you call `ui.cancel(&app.picker)` or the owning window closes. A window permits one open picker at a time.

```odin
// App field — picker: ui.File_Request
w := f.window

if ui.button(&c, "Open folder") {
    if issue := ui.choose_folder(w, &app.picker, app.last_dir); issue != "" {
        app.status = issue
    }
}

if done, path, issue := ui.finish(&app.picker); done {
    if issue != "" {
        app.status = issue
    } else if path != "" {
        set_folder(app, strings.clone(path))
    }
}
```

Completion wakes the owning window. `path == ""` with `issue == ""` means the user cancelled. Skjár allocates the path in `context.temp_allocator`. Copy it if it must outlive the frame.

### Animation

Keep a `ui.Tween` in application state (starting at `0` when zero-initialised) and call `ui.animate(f, &tween, target, duration)` each draw.

```odin
// App field — opacity: ui.Tween
alpha := ui.animate(f, &app.opacity, app.open ? 1 : 0, 150 * time.Millisecond)
```

## The performance contract

- Zero steady-state allocations in widget and layout code.
- No retained widget hierarchy, reflection or runtime styling language.
- No hashing labels to establish widget identity.
- No additional layout passes or unnecessary data copies.
- No mandatory controller processing, event logging or animation work when unused.
- Preserve direct GPU buffer emission, batching and visible-only traversal.
- Sleep indefinitely when idle and wake on actual work.

Ergonomic changes must have zero performance cost. Compare equivalent call sites built with the same Odin compiler, target and `-o:speed`. For a change in spelling or grouping alone, require equivalent generated instructions. Check the layout arithmetic, argument passing and emitted calls, allowing for compiler-generated labels.

For changes to the work itself, compare the existing and proposed implementations under the same workload on the same hardware. A repeatable regression fails the contract even if both builds meet the frame deadline.

- Replay identical input through equivalent high-level and direct calls. Compare state transitions, emitted quads and clips. Exercise text submission across batch boundaries, two windows drawing at different rates, controller switching and idle wakeups.
- Run `odin run example -- --measure` with the same viewport and visible content at 641, 10,000 and 1,000,000 rows. Check that row visits and drawing data stay constant as the dataset grows.
- Run both [widget benchmarks](README.md#run-the-tests) with steady-state allocations disabled. Compare CPU time, time to the GPU fence, presentation intervals and missed frames. Measure input latency and idle wakeups separately for changes to dispatch or scheduling.
