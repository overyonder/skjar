// Use the same scene, dataset, layout decisions and frame clock as the other
// native-canvas ports. Only this benchmark links Rust.
use perf_data::{AVATAR_COUNT, AVATAR_SIZE, GAUNTLET_SPARK_POINTS, FrameIndex, Scenario};

mod painter {
    include!(concat!(env!("PERF_ROOT"), "/native-canvas/painter.rs"));
}
use painter::*;
mod gauntlet {
    include!(concat!(env!("PERF_ROOT"), "/native-canvas/gauntlet.rs"));
}

unsafe extern "C" {
    fn sk_rect(x: f32, y: f32, w: f32, h: f32, ink: u32, alpha: u8, radius: f32);
    fn sk_avatar(x: f32, y: f32, w: f32, h: f32, tile: usize);
    fn sk_size(s: *const u8, len: usize, em: f32, bold: bool, width: f32, result: *mut f32);
    fn sk_text(x: f32, y: f32, w: f32, h: f32, s: *const u8, len: usize, em: f32, bold: bool, rgb: u32, wrap: bool);
    fn sk_path(points: *const [f32; 2], n: usize, rgb: u32, width: f32, bottom: f32);
    fn sk_clip(x: f32, y: f32, w: f32, h: f32);
    fn sk_pop_clip();
    fn sk_rotate(x: f32, y: f32, degrees: f32);
    fn sk_pop_rotation();
}

fn rgb([r, g, b]: Rgb) -> u32 {
    u32::from_be_bytes([0, r, g, b])
}

struct Canvas(f32);

impl Painter for Canvas {
    fn scale(&self) -> f32 { self.0 }
    fn rect(&mut self, b: Box2, ink: Rgb, a: u8, r: f32) {
        unsafe { sk_rect(b.x, b.y, b.w, b.h, rgb(ink), a, r) }
    }
    fn image(&mut self, b: Box2, id: ImageId, radius: f32) {
        let ImageId::Avatar(i) = id else { unreachable!() };
        assert_eq!(b.w, radius * 2.);
        unsafe { sk_avatar(b.x, b.y, b.w, b.h, i % AVATAR_COUNT) }
    }
    fn size(&mut self, s: &str, f: Font, width: Option<f32>) -> (f32, f32) {
        let mut size = [0.; 2];
        unsafe {
            sk_size(s.as_ptr(), s.len(), f.size, f.face == Face::Bold, width.unwrap_or(0.), size.as_mut_ptr())
        }
        (size[0], size[1])
    }
    fn text(&mut self, b: Box2, s: &str, f: Font, wrap: bool) {
        unsafe {
            sk_text(b.x, b.y, b.w, b.h, s.as_ptr(), s.len(), f.size, f.face == Face::Bold, rgb(f.color), wrap)
        }
    }
    fn path(&mut self, points: &[(f32, f32)], ink: Rgb, stroke: f32, bottom: Option<f32>) {
        let vertices: [[f32; 2]; GAUNTLET_SPARK_POINTS] = std::array::from_fn(|i| points[i].into());
        assert_eq!(points.len(), vertices.len());
        unsafe { sk_path(vertices.as_ptr(), vertices.len(), rgb(ink), stroke, bottom.unwrap()) }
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
    fn cached(&mut self, _: usize, _: Box2, draw: impl FnOnce(&mut Self)) { draw(self) }
}

pub struct Scene {
    list: gauntlet::Gauntlet,
    frame: FrameIndex,
}

#[unsafe(no_mangle)]
pub extern "C" fn open_scene(scale: &mut f32, tiles: &mut [u8; 8*64*64*4]) -> *mut Scene {
    perf_data::log_to_stdout();
    let load = perf_data::desktop_gauntlet();
    assert_eq!(load.launch.scenario, Scenario::Gauntlet);
    assert_eq!(AVATAR_SIZE, 64);
    assert_eq!(AVATAR_COUNT, 8);
    *scale = load.tier.scale;
    for (i, tile) in tiles.chunks_exact_mut(64*64*4).enumerate() {
        tile.copy_from_slice(&perf_data::avatar_rgba(i));
    }
    Box::into_raw(Box::new(Scene {
        list: gauntlet::Gauntlet::new(),
        frame: FrameIndex::new(load.launch.freeze),
    }))
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn close_scene(scene: *mut Scene) {
    unsafe { drop(Box::from_raw(scene)) }
}

#[unsafe(no_mangle)]
pub extern "C" fn draw_scene(scene: &mut Scene, w: f32, h: f32, density: f32) -> u32 {
    scene.frame.advance();
    let k = scene.frame.get();
    let mut p = Canvas(density);
    assert!(p.scale() > 0.);
    p.rect(Box2::new(0., 0., w, h), perf_data::GAUNTLET_BACKGROUND_RGB, 255, 0.);
    p.rect(Box2::new(0., 0., w, 56.), [30, 42, 74], 255, 0.);
    let title = Font::bold(20., WHITE);
    let (_, line) = p.size("Gauntlet", title, None);
    p.text(Box2::new(16., (56. - line) / 2., w - 32., line), "Gauntlet", title, false);
    scene.list.draw(&mut p, Box2::new(0., 56., w, h - 56.), k);
    k
}
