# [![Skjár and the accent colours of 639 Tinted themes](.github/skjar.svg)](https://archivist.over-yonder.tech/?utm_source=github&utm_medium=organic-social&utm_campaign=skjar&utm_content=readme-banner)

| List rows | Visible rows | Quads | Buffer bytes |
| ---: | ---: | ---: | ---: |
| 641 | 9 | 220 | 14,112 |
| 10,000 | 9 | 220 | 14,112 |
| **1,000,000** | **9** | **220** | **14,112** |

**Skjár is an immediate-mode GUI toolkit for Odin.** We built it for [**Archivist**](https://archivist.over-yonder.tech/?utm_source=github&utm_medium=organic-social&utm_campaign=skjar&utm_content=readme-archivist), our game launcher. A shelf can hold hundreds of thousands of games. When you scroll, we work out which rows fit in the window and draw just those.

The [theme browser](example) has 641 entries. For the other two runs in the table we just repeated them. We counted the drawing data for the first nine rows and the scrollbar in a 688 × 432 viewport.

![Skjár’s theme browser showing nine rows, the ArcPLATO Dark palette and a text contrast ratio of 17.86 to 1](.github/themes.png)

## A million rows in Odin

Run `git clone https://github.com/overyonder/skjar.git` in an empty directory, then `odin run skjar/example`. Choose **1,000,000 rows** and hit **End** to jump to the bottom.

The window runs on Windows and Linux (Wayland or X11). It needs a Vulkan 1.3 GPU with dynamic rendering and synchronization2. The Wayland backend shares DMA-BUF images with the compositor. On Linux, install the development libraries for systemd, X11, Xrandr, Xext and Xrender. Gamepad support also uses libudev.

We ship the compiled shaders and the font. To reproduce the table without opening a window, run `odin run skjar/example -- --measure`. The list produces 220 quads of 64 bytes each and two 16-byte clip rectangles, one for the window and one for the rows.

## Minimal example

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
    s := fmt.tprint("Count ", count^)
    ink := ctx.theme.palette[.Text]
    skjar.push_text(ctx, 24, 84, s, ink)
}
```

Your program owns the count. Skjár passes the same pointer to `draw` on each frame. A stable, nonzero ID puts the button in the tab order. Set `ctx.animating = true` to request another frame while an animation runs. Otherwise the window can sleep until the next event.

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

See [how we draw Archivist in one Vulkan call](https://archivist.over-yonder.tech/vulkan-and-odin?utm_source=github&utm_medium=organic-social&utm_campaign=skjar&utm_content=readme-renderer#raw-vulkan) for the renderer and [the browser’s draw loop](example/main.odin) for an example of custom rows alongside stock buttons.

## ArcPLATO and Tinted Theming

[Skjár](https://www.germanic-lexicon-project.org/html/oi_cleasbyvigfusson/b0552.html) is an Old Norse word for a window. Each stripe beside the window in the banner shows the original accent colour of one of the 639 [Tinted Theming](https://github.com/tinted-theming/schemes) presets. ArcPLATO Dark and Light bring the total to 641.

For Nord, call `skjar.use_preset(&ctx.theme, "base16/nord", false)` in `draw`. The window changes colour on the next frame. You can look up the key and the `light` flag for any other preset in `skjar.TINTED`. Pass an empty key for ArcPLATO.

## Run the tests

We used Odin `dev-2026-12`. Inside the `skjar` directory, run `odin test headless -o:speed` and `odin test . -o:speed`. The tests cover scrolling and selection at different zoom levels, keyboard and pointer input across two windows, and text contrast across the Tinted themes.

[Skjár licence](LICENSE) · [Tinted Theming licence](tinted.odin) · [DejaVu Sans Mono licence](fonts/LICENSE)
