# [![Skjár, a blue window and a longship at dusk](.github/skjar.svg)](https://archivist.over-yonder.tech/tools?utm_source=github&utm_medium=organic-social&utm_campaign=archivist-tools&utm_content=skjar-banner#skjar)

**Skjár** is a native desktop GUI toolkit for Odin. We limit the widget set to controls that fit in one layout pass and one Vulkan draw call. At 144 Hz, a frame lasts 6.94 ms. In our test with 576 controls, the GPU finished within 0.317 ms of frame start at the 99th percentile, including CPU time.

Skjár leaves out flexbox. Each row or column divides its space into proportional boxes without measuring its children first. The toolkit keeps no widget tree, and its widget and layout code makes no steady-state allocations. Skjár draws text from a baked font atlas and rounds corners in the shader. That lets the Vulkan renderer batch labels, borders and controls together. When nothing changes, the window sleeps. See the [performance contract](API.md#the-performance-contract) or [run the benchmark](#run-the-tests).

Skjár uses Vulkan 1.3 on Windows and Linux. You can also use [`skjar/headless`](headless) with your own renderer.

[Try the theme browser](https://skjar.dev/themes/) or [build a window in Odin](https://skjar.dev/tutorial/).

Skjár lays out and draws only the rows in view. In the [native theme browser](example), drawing nine rows and a scrollbar takes the same work whether the list holds 641 entries or a million.

| List rows | Visible rows | Quads | Buffer bytes |
| ---: | ---: | ---: | ---: |
| 641 | 9 | 220 | 14,112 |
| 10,000 | 9 | 220 | 14,112 |
| **1,000,000** | **9** | **220** | **14,112** |

![Skjár's theme browser showing nine rows, the ArcPLATO Dark palette and a text contrast ratio of 17.86 to 1](.github/themes.png)

## A million rows in Odin

Run `git clone https://github.com/overyonder/skjar.git` in an empty directory, then `odin run skjar/example`. Choose **1,000,000 rows** and hit **End** to jump to the bottom.

Skjár's window backend runs on Windows and Linux (Wayland or X11). It uses a dedicated or integrated GPU with Vulkan 1.3, dynamic rendering and `synchronization2`. Without one it falls back to a software Vulkan driver. To be sure there is one, ship SwiftShader's `vk_swiftshader.dll` or `libvk_swiftshader.so` beside your program. On Linux you can build without installing any development libraries, because Skjár speaks Wayland, X11 and D-Bus itself. The finished program needs the C library and the graphics driver.

We ship the compiled shaders and the font. To reproduce the table without opening a window, run `odin run skjar/example -- --measure`. The list produces 220 quads of 64 bytes each and two 16-byte clip rectangles, one for the window and one for the rows.

## Try the widgets

Run `odin run skjar/example -- --widgets` to open [the gallery](example/widgets.odin). Drag the dial and the range handles to change the plot. In **Table**, sort the 641 themes, resize a column or select a cell and press **Enter** to edit it. **Editor** opens a copy of the theme browser's source. Your edits stay in memory.

![Skjár's waveform controls, calendar and time picker](.github/widgets.png)

In [**Palettes**](.github/palettes.png), drag either scrollbar, use **Shift** with the wheel to move sideways or press **End** to reach the last palette. Click a card to change the gallery's theme.

The [example](example/widgets.odin) keeps a `headless.Scroll_Pane` and passes the sheet's width and height to `skjar.scroll_pane`. It returns the viewport and two pixel offsets. The gallery clips to that viewport and calls `headless.visible_rows` on each axis to find the cards to draw. Both scrollbars together use four quads.

All the widgets in the gallery share one Vulkan draw call. [Time 576 controls on your GPU](#run-the-tests).

## Minimal example

The [counter tutorial](tutorial/counter) uses `ui.run` with an application struct and a draw procedure. This example uses the lower-level interface to place the controls directly. See [the API and performance contracts](API.md) for the design of both interfaces.

Save this as `main.odin` beside the `skjar` directory and run `odin run .`. Click the button or press **Tab** and **Enter**. Press **Esc** to close the window.

```odin
package main

import "core:fmt"
import "core:os"
import "skjar"

main :: proc() {
    count := 0
    if !skjar.run(
        "Counter", "counter",
        320, 160, &count, draw,
    ) {
        os.exit(1)
    }
}

draw :: proc(
    ctx: ^skjar.Context, count: ^int,
) {
    if skjar.button(
        ctx, 24, 24, 160, 40,
        "Add one", id = 1,
    ) {
        count^ += 1
    }
    s := fmt.tprint("Count", count^)
    ink := ctx.theme.palette[.Text]
    skjar.push_text(ctx, 24, 84, s, ink)
}
```

Your program owns the count. Skjár passes the same pointer to `draw` on each frame. A stable, nonzero ID puts the button in the tab order. Set `ctx.animating = true` to request another frame while an animation runs. Otherwise the window can sleep until the next event.

## A row and a paragraph

Add `import "skjar/headless"` to the counter. This version of `draw` gives the button one third of the available width and the text the other two thirds.

```odin
draw :: proc(ctx: ^skjar.Context, count: ^int) {
    area := headless.inset({0, 0, ctx.width, ctx.height}, 16, 16)
    row := headless.strip(area, .Horizontal, 2, gap = 12, weight = 3)
    a := headless.take(&row, 1)
    b := headless.take(&row, 2)
    if skjar.button(ctx, a.x, a.y, a.w, 40, "Add one", id = 1) {
        count^ += 1
    }
    message := fmt.tprintf("The current count is %d.", count^)
    block := skjar.wrap(ctx, message, b.w)
    y := b.y + 18
    skjar.paragraph(ctx, b.x, &y, block, ctx.theme.palette[.Text])
}
```

The parent gives the row its bounds, the gap and the total weight. Every `take` moves along by one cell, and nothing inside a cell has to say how big it is. If you want one with a fixed width, add that to the strip's `fixed` total and take the cell with a weight of zero.

`wrap` works out where the lines break in this frame. You can use `block.count` to size a scroll area, and then you give the same block to `paragraph` and it draws it. Don't free the string before that. If you want proportional text, the fourth argument to `wrap` is a baked `^skjar.Font`.

## Headless input

The widgets call [`skjar/headless`](headless) for hit testing, clipping, keyboard focus, scrolling, zoom and column resizing. You can import that package on its own. It has no window or graphics dependencies.

Replace `main.odin` with this example and run `odin run .` again. It prints `1000000` for a click in the bottom row of the last page.

```odin
package main

import "core:fmt"
import ui "skjar/headless"

main :: proc() {
    frame: ui.Frame
    defer ui.destroy_frame(&frame)

    input := ui.Input{
        mouse_pressed = true,
        press_x = 20,
        press_y = 420,
    }
    ui.begin_frame(
        &frame, &input, 688, 432, {},
    )

    rows :: 1_000_000
    stride :: 48
    h := frame.height
    scroll := rows * stride - int(h)
    first, end, y := ui.visible_rows(
        scroll, h, stride, rows,
    )
    for i in first ..< end {
        id := u64(i + 1)
        row := ui.pressable(
            &frame, 0, y,
            frame.width, stride, id,
        )
        if row.pressed {
            fmt.println(id)
        }
        y += stride
    }
}
```

Keep the scroll offset in whole pixels. At row one million, the list is 48 million pixels tall and a 32-bit float can no longer distinguish adjacent pixels. `visible_rows` does the division in integers and returns a small floating-point offset for the first visible row.

Read about [the Vulkan renderer in Archivist](https://archivist.over-yonder.tech/vulkan-and-odin?utm_source=github&utm_medium=organic-social&utm_campaign=archivist-tools&utm_content=skjar-renderer#raw-vulkan) or see how we put custom rows alongside stock buttons in [the browser's draw loop](example/main.odin).

## ArcPLATO and Tinted Theming

Skjár includes ArcPLATO Dark and Light and 639 [Tinted Theming](https://github.com/tinted-theming/schemes) presets. [Preview all 641 themes](https://skjar.dev/themes/).

For Nord, call `skjar.use_preset(&ctx.theme, "base16/nord", false)` in `draw`. The window changes colour on the next frame. You can look up the key and the `light` flag for any other preset in `skjar.TINTED`. Pass an empty key for ArcPLATO.

## Run the tests

Inside the `skjar` directory, run `odin test headless -o:speed` and `odin test . -o:speed` (tested with Odin `dev-2026-12`). The tests cover scrolling and selection at different zoom levels, keyboard and pointer input across two windows, and text contrast across the Tinted themes.

On a Wayland display with presentation feedback, use at least 1440 × 900 logical pixels at 144 Hz or faster. From the Skjár directory, run `odin run bench -o:speed -define:PROFILE_UI=true`. Add `-define:SKJAR_MIXED=true` for twelve kinds of controls, including plots, range sliders and spinners.

Both [benchmarks](bench) redraw 576 controls for 2,880 frames and disable allocations in the widget loop after 72 frames. They measure CPU time to build the frame, elapsed time from frame start until the GPU fence signals and the interval between presentations. A discarded frame or a sample over 1/144 second fails the run.

We built Skjár for [Archivist](https://archivist.over-yonder.tech/?utm_source=github&utm_medium=organic-social&utm_campaign=archivist-tools&utm_content=skjar-product). [See how Archivist uses Skjár, Hæshr and Kambr](https://archivist.over-yonder.tech/tools?utm_source=github&utm_medium=organic-social&utm_campaign=archivist-tools&utm_content=skjar-readme).

[Skjár licence](LICENSE) · [Tinted Theming licence](tinted.odin) · [DejaVu Sans Mono licence](fonts/LICENSE)
