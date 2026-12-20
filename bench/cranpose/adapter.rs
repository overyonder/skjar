// Use the same scene, dataset, layout decisions and frame clock as the other
// native-canvas ports. Only this benchmark links Rust.
use perf_data::*;
mod grid {
    include!(concat!(env!("PERF_ROOT"), "/wall-canvas/grid.rs"));
}
use grid::{BAR, Grid, HEADER};

mod painter {
    include!(concat!(env!("PERF_ROOT"), "/native-canvas/painter.rs"));
}
use painter::*;
mod assets {
    include!(concat!(env!("PERF_ROOT"), "/native-canvas/assets.rs"));
}
mod gauntlet {
    include!(concat!(env!("PERF_ROOT"), "/native-canvas/gauntlet.rs"));
}
use gauntlet::Gauntlet;
mod chat {
    include!(concat!(env!("PERF_ROOT"), "/native-canvas/chat.rs"));
}
mod patchwork {
    include!(concat!(env!("PERF_ROOT"), "/native-canvas/patchwork.rs"));

    // Share the upstream tile painter between Patchwork and Still Wall.
    pub(super) fn wall(p: &mut impl Painter, b: Box2, i: usize) {
        tile(p, b, i, b.h, wall_fill_rgb(i), 255);
    }
}
use patchwork::Patchwork;
mod workload {
    include!(concat!(env!("PERF_ROOT"), "/native-canvas/workload.rs"));
}

unsafe extern "C" {
    fn sk_rect(x: f32, y: f32, w: f32, h: f32, ink: u32, alpha: u8, radius: f32);
    fn sk_upload(rgba: *const u8, y: usize, w: usize, h: usize);
    fn sk_image(x: f32, y: f32, w: f32, h: f32, src_y: usize, src_w: usize, src_h: usize);
    fn sk_outline(x: f32, y: f32, w: f32, h: f32, radius: f32, width: f32, ink: u32);
    fn sk_begin_layer(slot: usize, x: f32, y: f32, w: f32, h: f32) -> bool;
    fn sk_end_layer(slot: usize);
    fn sk_size(s: *const u8, len: usize, em: f32, face: u8, width: f32, result: *mut f32);
    fn sk_text(
        x: f32,
        y: f32,
        w: f32,
        h: f32,
        s: *const u8,
        len: usize,
        em: f32,
        face: u8,
        rgb: u32,
        wrap: bool,
    );
    fn sk_path(points: *const [f32; 2], n: usize, rgb: u32, width: f32, bottom: f32);
    fn sk_clip(x: f32, y: f32, w: f32, h: f32);
    fn sk_pop_clip();
    fn sk_rotate(x: f32, y: f32, degrees: f32);
    fn sk_pop_rotation();
}

fn rgb([r, g, b]: Rgb) -> u32 {
    u32::from_be_bytes([0, r, g, b])
}

struct Tile {
    y: usize,
    w: usize,
    h: usize,
}
struct Canvas<'a>(f32, &'a assets::Pictures<Tile>);

impl Painter for Canvas<'_> {
    fn scale(&self) -> f32 {
        self.0
    }
    fn rect(&mut self, b: Box2, ink: Rgb, a: u8, r: f32) {
        unsafe { sk_rect(b.x, b.y, b.w, b.h, rgb(ink), a, r) }
    }
    fn image(&mut self, b: Box2, id: ImageId, radius: f32) {
        debug_assert!(radius == 0. || b.w == radius * 2.);
        let tile = self.1.get(id);
        unsafe { sk_image(b.x, b.y, b.w, b.h, tile.y, tile.w, tile.h) }
    }
    fn size(&mut self, s: &str, f: Font, width: Option<f32>) -> (f32, f32) {
        let mut size = [0.; 2];
        unsafe {
            sk_size(
                s.as_ptr(),
                s.len(),
                f.size,
                f.face as u8,
                width.unwrap_or(0.),
                size.as_mut_ptr(),
            )
        }
        (size[0], size[1])
    }
    fn text(&mut self, b: Box2, s: &str, f: Font, wrap: bool) {
        unsafe {
            sk_text(
                b.x,
                b.y,
                b.w,
                b.h,
                s.as_ptr(),
                s.len(),
                f.size,
                f.face as u8,
                rgb(f.color),
                wrap,
            )
        }
    }
    fn path(&mut self, points: &[(f32, f32)], ink: Rgb, stroke: f32, bottom: Option<f32>) {
        // Rust tuples have no C layout guarantee.
        fn path<const N: usize>(points: &[(f32, f32)], ink: Rgb, stroke: f32, bottom: f32) {
            assert_eq!(points.len(), N);
            let vertices: [[f32; 2]; N] = std::array::from_fn(|i| points[i].into());
            unsafe { sk_path(vertices.as_ptr(), N, rgb(ink), stroke, bottom) }
        }
        match bottom {
            Some(y) => path::<GAUNTLET_SPARK_POINTS>(points, ink, stroke, y),
            None => path::<PATCHWORK_CHART_POINTS>(points, ink, stroke, f32::NEG_INFINITY),
        }
    }
    fn clipped(&mut self, b: Box2, draw: impl FnOnce(&mut Self)) {
        unsafe { sk_clip(b.x, b.y, b.w, b.h) }
        draw(self);
        unsafe { sk_pop_clip() }
    }
    fn rotated(&mut self, (x, y): (f32, f32), degrees: f32, draw: impl FnOnce(&mut Self)) {
        unsafe { sk_rotate(x, y, degrees) }
        draw(self);
        unsafe { sk_pop_rotation() }
    }
    fn cached(&mut self, slot: usize, b: Box2, draw: impl FnOnce(&mut Self)) {
        if unsafe { sk_begin_layer(slot, b.x, b.y, b.w, b.h) } {
            draw(self);
            unsafe { sk_end_layer(slot) }
        }
    }
}

pub struct Scene {
    work: Option<workload::Workload>,
    frame: FrameIndex,
    pictures: assets::Pictures<Tile>,
}

#[unsafe(no_mangle)]
pub extern "C" fn scene_sizes(scale: &mut f32, tile_height: &mut f32) {
    perf_data::log_to_stdout();
    let load = launch();
    *scale = gauntlet_tier(load.tier).scale;
    *tile_height = if load.scenario == Scenario::Gauntlet {
        0.
    } else {
        wall_tier(load.tier).tile_height
    };
}

#[unsafe(no_mangle)]
pub extern "C" fn open_scene() -> *mut Scene {
    let load = launch();
    let mut y = 0;
    let pictures = assets::Pictures::new(load.scenario, |mut img| {
        let (w, h) = (img.w as usize, img.h as usize);
        if load.scenario == Scenario::Gauntlet {
            // Bake the round avatar mask once at the source resolution.
            let radius = w as f32 / 2.;
            for (i, pixel) in img.rgba.chunks_exact_mut(4).enumerate() {
                let dx = (i % w) as f32 + 0.5 - radius;
                let dy = (i / w) as f32 + 0.5 - radius;
                pixel[3] = (255. * (radius + 0.5 - dx.hypot(dy)).clamp(0., 1.)) as u8;
            }
        }
        assert_eq!(img.rgba.len(), w * h * 4);
        let tile = Tile { y, w, h };
        unsafe { sk_upload(img.rgba.as_ptr(), y, w, h) }
        y += h;
        tile
    });
    Box::into_raw(Box::new(Scene {
        work: workload::Workload::new(load),
        frame: FrameIndex::new(load.freeze),
        pictures,
    }))
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn close_scene(scene: *mut Scene) {
    unsafe { drop(Box::from_raw(scene)) }
}

fn wall(p: &mut Canvas, area: Box2, k: u32) {
    let t = wall_tier(launch().tier);
    let grid = Grid::new(t, area.w, area.h);
    let cell = |i| {
        let (x, y) = grid.origin(i);
        area.at(x, y, t.tile_width, t.tile_height)
    };
    p.cached(0, area, |p| {
        for i in 0..grid.tiles {
            patchwork::wall(p, cell(i), i);
        }
    });
    let b = cell(wall_cursor(k, grid.tiles));
    unsafe {
        sk_outline(
            b.x,
            b.y,
            b.w,
            b.h,
            WALL_CORNER,
            WALL_CURSOR_WIDTH,
            rgb(WALL_INK_RGB),
        )
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn draw_scene(scene: &mut Scene, w: f32, h: f32, density: f32) -> u32 {
    let previous = scene.frame.get();
    scene.frame.advance();
    let k = scene.frame.get();
    let mut p = Canvas(density, &scene.pictures);
    let scenario = launch().scenario;
    let bg = if scenario == Scenario::Gauntlet {
        GAUNTLET_BACKGROUND_RGB
    } else {
        WALL_BACKGROUND_RGB
    };
    p.rect(Box2::new(0., 0., w, h), bg, 255, 0.);
    p.rect(Box2::new(0., 0., w, HEADER), BAR, 255, 0.);
    let title = Font::bold(20., WHITE);
    let (_, line) = p.size(scenario.title(), title, None);
    p.text(
        Box2::new(16., (HEADER - line) / 2., w - 32., line),
        scenario.title(),
        title,
        false,
    );
    let mut top = HEADER;
    if scenario != Scenario::Gauntlet {
        let clock = Font::regular(WALL_CLOCK_TEXT, WALL_INK_RGB);
        let (_, line) = p.size("0", clock, None);
        let area = Box2::new(8., top + (WALL_CLOCK_HEIGHT - line) / 2., w - 16., line);
        p.text(area, &wall_clock(k), clock, false);
        top += WALL_CLOCK_HEIGHT;
    }
    let body = Box2::new(0., top, w, h - top);
    if let Some(work) = &mut scene.work {
        work.draw(&mut p, body, k, k != previous);
    } else {
        wall(&mut p, body, k);
    }
    k
}
