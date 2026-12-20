#+test
package gpu

import "../headless"
import "../platform"
import "core:math"
import NS "core:sys/darwin/Foundation"
import "core:testing"
import MTL "vendor:darwin/Metal"

// Exercise the same shader and buffer bindings as presentation. Distinct
// corner colours catch a flipped viewport, BGRA mixups and clip errors.
@(test)
metal_pixels :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	width  :: 64
	height :: 32
	win := platform.Window {
		width  = width,
		height = height,
		scale  = platform.SCALE_UNIT,
	}
	r: Renderer
	sheet := []u8{0, 255}
	if !testing.expect(t, init_renderer(&r, &win, 2, sheet)) do return
	defer destroy_renderer(&r)
	r.clear_color = {0, 0, 0, 1}
	image := []u8{0, 0, 255, 255}
	if !testing.expect(t, queue_picture(&r, image, 3, 1, 1, 1)) do return
	desc :=
		MTL.TextureDescriptor.texture2DDescriptorWithPixelFormat(
			.BGRA8Unorm_sRGB,
			width,
			height,
			false,
		)
	desc->setUsage({.RenderTarget})
	target := r.device->newTextureWithDescriptor(desc)
	if !testing.expect(t, target != nil) do return
	defer release(target)
	mapped := map_quads(&r)
	mapped[0] = {
			rect          = {0, 0, 32, 16},
			color         = pack_hex(0xff0000),
			corner_radius = 6,
		}
	mapped[1] = {
			rect  = {32, 0, 32, 16},
			color = pack_hex(0x00ff00),
			flags = QUAD_FLAG_GLYPH,
			uv    = {0, 0, 2, 1},
		}
	mapped[2] = {
			rect  = {0, 16, 32, 16},
			color = pack_hex(0xffffff),
			flags = QUAD_FLAG_RGBA,
			uv    = {
				3.5 / PICTURE_SIDE,
				1.5 / PICTURE_SIDE,
				3.5 / PICTURE_SIDE,
				1.5 / PICTURE_SIDE,
			},
		}
	mapped[3] = {
			rect       = {32, 16, 32, 16},
			color      = pack_hex(0xffffff),
			clip_index = 1,
		}
	copy(
		r.slots[0].rects,
		[]headless.Rect {
			{0, 0, width, height},
			{32, 16, 16, 16},
		},
	)
	cmd := r.queue->commandBuffer()
	if !testing.expect(t, encode_frame(&r, cmd, target, 4)) do return
	if desc->storageMode() == .Managed {
		blit := cmd->blitCommandEncoder()
		if !testing.expect(t, blit != nil) do return
		blit->synchronizeTexture(target, 0, 0)
		blit->endEncoding()
	}
	cmd->commit()
	cmd->waitUntilCompleted()
	if !testing.expect(t, cmd->status() == .Completed) do return
	pixels: [height][width][4]u8
	target->getBytes(
		&pixels,
		width * 4,
		{size = {width, height, 1}},
		0,
	)
	black := [4]u8{0, 0, 0, 255}
	for y in 0 ..< height {
		for x in 0 ..< width {
			want := black
			switch {
			case y < 16 && x < 32:
				dx, dy :=
					max(0, abs(f32(x) - 15.5) - 10),
					max(0, abs(f32(y) - 7.5) - 2)
				t0 := clamp(
					6.5 - math.sqrt(dx * dx + dy * dy),
					0,
					1,
				)
				cov := t0 * t0 * (3 - 2 * t0)
				srgb :=
					cov <= 0.0031308 ? 12.92 * cov : 1.055 * math.pow(cov, 1 / 2.4) - 0.055
				want[2] = u8(srgb * 255 + 0.5)
			case y < 16:
				if x >= 48 do want = {0, 255, 0, 255}
			case x < 32:
				want = {255, 0, 0, 255}
			case x < 48:
				want = {255, 255, 255, 255}
			}
			actual := pixels[y][x]
			ok := actual == want
			if y < 16 &&
			   x < 32 &&
			   want[2] != 0 &&
			   want[2] != 255 {
				ok =
					actual[0] == 0 &&
					actual[1] == 0 &&
					actual[3] == 255 &&
					abs(int(actual[2]) - int(want[2])) <= 2
			}
			if !testing.expectf(t, ok, "at %d,%d: %v, expected %v", x, y, pixels[y][x], want) do return
		}
	}
}
