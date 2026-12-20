# The Skjár API

You say what the interface does and how much room each part of it gets, and Skjár does the rest. A form, a control of your own and a desktop with several windows are all ordinary Odin procedures. You keep the state, in whatever structs you like.

The examples show how your code should look when you call it. A name or an argument may still change, but what it does won't, and neither will the [performance contract](#the-performance-contract).

If you'd rather start with something that runs, there's a [short example in the README](README.md#minimal-example) and a [counter](tutorial/counter).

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

The form lives in your `App`, and Skjár gives you the same pointer back every time it wants something drawn, along with a frame to draw in. Checkboxes and sliders write straight to the variables you hand them. A button is true once for each click, so an ordinary `if` is all you need.

`Editor(64)` is a text box with room for 64 bytes of UTF-8. The text is right there in the struct with its length, the caret and the selection. When you call `value` you're looking at those same bytes, so they're only good until somebody types something else or the editor goes away. If you paste in more than will fit, you get `full` and the old text and selection stay as they were. `changed` and `submitted` are separate, because somebody can type a letter and press Enter before you've drawn the next frame.

You can give `text` as many pieces as you like. It draws them one after another and never has to join them up into a new string.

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

A row or a column only has to remember how much of its rectangle is left. It's a small struct and it lives on the stack. `take` cuts a piece off for you, going along the row or down the column, and `rest` is whatever you haven't used. In the example the buttons on the left get 220 and everything else goes on the right. You're dividing up the space as you draw, so there's no tree, nothing has to be measured first and nothing gets laid out twice, however many rows and columns you put inside each other.

Sometimes you already know where a thing goes. Then you don't need a row or a column at all:

```odin
ui.button(f, {20, 40, 120, 36}, "Save")
ui.text(f, {20, 90}, "Changes saved")
```

It's the same button either way, with the same code for clicks, focus, clipping and drawing. You can call those parts yourself if you're making a control of your own. You can change a label or translate the whole interface, and Skjár still knows which control is which. If you draw the same control in a loop, give each one an ID.

## 3. Windowing and the application loop

`run` is this loop, written for you, for a program with one window. Whichever one you use, Skjár looks after the fonts, resizing, DPI changes, the swapchain and the callbacks that say when a frame has been shown. If something fails you get the error back, and when a window closes everything it was using is freed.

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

One desktop looks after all of your windows. Each of them has its own input, its own focus, its own rendering state and its own turn on the screen. While one window waits for its turn, the others still get their input and can still draw. Windows hands us the messages for every window on a thread together, so we pass each one on to the window it belongs to, even if that window hasn't got a frame open.

`ready` goes through the windows that have something to draw and can draw it now. `begin` lends you a frame for one of them and `present` takes it back. You can close one window and carry on using the rest. Closing the desktop closes any that are left.

```odin
ui.show(settings)
ui.hide(settings)
ui.set_title(library, "Archivist: Games")
ui.fullscreen(library, true)
ui.redraw(library)
ui.wake(&desktop)
```

`redraw` asks for a new frame in one window. If a worker thread has finished something, it can call `wake` and `wait` will return. When there's nothing to do, `wait` sleeps until there's an event, somebody calls `wake` or it's time for a frame you asked for with `redraw_after(w, delay)`. If you've asked for several, the earliest one counts. A hidden or minimised window sleeps until it can draw again.

There are a few things to be careful about. The desktop and its application ID have to stay at the same address for as long as they're in use. Do all your waiting and drawing on the thread that opened the desktop, and join your workers before you close it.

## 4. Platform events and input

In a game you'd ask whether Shift is down right now, and in a menu you'd ask whether somebody just hit Escape. That's `held` and `pressed`, and you ask them about one window. `scroll` is how far the wheel has gone since the last draw. Some people are very quick, so a key that goes down and up again between two draws still counts as a press.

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

A text editor needs more than that, because the order matters. Open the desktop with `ui.open(&desktop, "archivist", events = true)` and we'll keep every event for you. We don't keep them otherwise. You read them after `wait` and before you draw, and you get them in the order they happened, with the window that each one was for.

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

It's the same input whichever way you read it. You can go through all of the events and `pressed` will still work afterwards. A window that isn't ready to draw hangs on to its input until it is. We reuse the memory for the events and for any text and file paths in them the next time you call `wait`, and it's gone when you close the desktop. If a worker needs something, give it a copy.

When you've asked for events, nobody can close a window except you. Somebody clicks the X, you get a `Close_Request`, and if you ignore it the window stays where it is. Without events, `wait` closes it for you.

Typing goes through the system's own keyboard layouts, so accents, Chinese and Japanese input and the clipboard all work. Text, keys and changes of focus stay in the order they came in. Say there's `Ka` in a field and you type `i` and press Enter. You'll submit `Kai`, even if both of them arrive at once. If you press Enter first, you'll submit `Ka`.

A field with the focus keeps `Ctrl` or `Cmd` with `C`, `X` and `V` for itself, unless `Alt` is down as well. You can copy out of a `.Read_Only` field and that's all. With `.Password` you can paste, and you can't copy or cut. If you copy a whole page and paste it into a field with one line, you only get the first line, up to the `\r` or `\n`. When you cut something, it isn't deleted until it's safely on the clipboard.

| Linux clipboard | Limit |
|---|---|
| Wait for another client, with later edits queued | 2 seconds |
| UTF-8 per transfer | 16 MiB, or the X11 server's smaller request limit on copy |
| Selection ownership | Until the window closes or another client takes ownership |

If you press Enter in a field and the field wants it, that's the end of it. It won't press the default button too, or set off one of your shortcuts.

## 5. Controllers

Controllers are off unless you ask for them. `.Disabled` is the default, and with that we don't open any devices or start a thread for them. Put `controller = .Input` in the window's options and you can read the buttons, triggers and sticks. The buttons go by where they are on the pad. Only the window with the focus hears from it, and if there are two plugged in you get the one that's being used. Sticks go from −1 to 1, and right and down are positive. The two `triggers` go from 0 when you're not touching them to 1 when they're all the way down.

```odin
pad := ui.active_controller(f)

if .South in pad.pressed do jump()
if .Left_Trigger in pad.held do aim()

move_player(pad.left_stick)
rotate_camera(pad.right_stick)
```

Or you can make a list of the things people can do in your program and give each one a key and a button. Accept and Cancel aren't in the same place on every controller, so Skjár works out which is which on the one you're holding.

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

You give Skjár that table once, and `f` and `footer` both use it here. The hints on the screen come out of the same table as the buttons, so if you change a binding or pick up a different controller, both of them change together.

```odin
a := ui.actions(f, &bindings)
if ui.take_action(a, .Search) do open_search(app)
if ui.take_action(a, .Launch) do launch_selected(app)
if ui.take_action(a, .Back) do go_back(app)

ui.hint(&footer, a, .Search, "Search")
ui.hint(&footer, a, .Launch, "Play")
```

Check your actions last, after you've drawn anything that ought to get the input first. `take_action` uses up the press, so nothing else will see it. `ui.actions` only borrows the frame and the table, so keep them both around until you've finished.

With `.Navigate`, people can move between your controls with the directions and scroll with the right stick, and you don't have to write any of it. If you hold a direction it repeats after 335 ms and then every 85 ms. Accept doesn't repeat. If the controller's unplugged then nothing is held any more, and as soon as somebody touches the keyboard or mouse the hints go back to keys.

`.Keyboard` does all that and brings up a keyboard on the screen when you pick a text field with a controller. What you type on it goes in the same way as real typing. If Skjár is running inside something else, call `controller_input(f, &state, sample, .Keyboard)` when you've started a frame and `finish_controller(f)` once you've drawn it. You can do that without a window too, with a sample and a time that you've made up.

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

`rows` tells you which rows are on the screen, from `first` up to `end`, and you draw those and leave out the rest. It works that out from the row height and how far you've scrolled, so if you have a million games and jump to the last page, none of the others get looked at. They don't ask for their pictures or their text either. Remember to call `end_rows` afterwards.

Give each row an ID that belongs to the thing it shows, like `game.id` here. Then you can sort the list or filter it and the same game is still selected. `i` only tells you where it is this time. Tables and grids work the same way, across as well as down.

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

Colours and sizes in a theme are ordinary typed values. Dialogs, file pickers and animations keep what they need in a variable of yours. An animation only asks for another frame while it's still moving. With a headless frame you choose the size, the input and the time, so you can run the same controls without a window or a graphics card and get the same answer every time.

If you need more than this, you can use the renderer, its quad buffers, the font baker, image streaming and the platform code directly. What goes on inside each backend is private.

### File pickers

There are three of them: `ui.choose_folder(w, &app.picker, dir = "")`, `ui.choose_file(w, &app.picker, dir = "")` and `ui.save_file(w, &app.picker, suggested, dir = "")`. If you get `""` back then it's opened. If it couldn't open, you get a message that says why.

Don't move the `File_Request` while the picker's open. You can have it back when `ui.finish` says `done`, when you've called `ui.cancel(&app.picker)` or when the window has closed. Each window can only have one picker open at a time.

```odin
// App field, picker: ui.File_Request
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

Your window wakes up when somebody has chosen. If `path` and `issue` are both `""` then they pressed Cancel. The path is in `context.temp_allocator`, so copy it if you want it after this frame.

### Animation

Put a `ui.Tween` in your `App`. It starts at `0` if you haven't set it to anything. Then call `ui.animate(f, &tween, target, duration)` every time you draw.

```odin
// App field, opacity: ui.Tween
alpha := ui.animate(f, &app.opacity, app.open ? 1 : 0, 150 * time.Millisecond)
```

## The performance contract

Once your window is up, our widget and layout code doesn't allocate anything. There's no tree of widgets to keep up to date, no reflection and no style sheet to read, and we don't hash your labels to find out which button is which. Everything is laid out once per frame, nothing gets copied that doesn't have to be, and it goes in batches straight into a buffer that the graphics card can read.

You only pay for what you can see, so a list with a million rows takes no longer to draw than one with fifty. If you don't use controllers, events or animation, none of that code runs. A window with nothing to do goes to sleep for as long as it takes, and wakes up when there's work.

Making the API nicer to use must have zero performance cost. Say you've only moved the wording around. The compiler has to put out the same instructions it did before, with `-o:speed` and the same target. If you've changed how something works, we give the old one and the new one the same work on the same machine and time them. When the new one is slower every time it fails the contract, and it doesn't matter that it still makes every frame.

You can check this for yourself. `odin run example -- --measure` counts the quads for the theme browser, and you'll get the same number with 641 rows, 10,000 or 1,000,000. There are also two [benchmarks](README.md#run-the-tests) that time every frame and fail if one is late. They give you the CPU time, the time until the graphics card has finished, the gaps between frames and how many were missed.

When we change something ourselves, we send the same input through the `ui` calls and the direct ones and compare the quads and clips that come out. We try it with text that arrives in two halves, two windows drawing at different speeds, somebody picking up a controller and a window waking from sleep. If the change has to do with input or waiting, we time those too.
