# Cranpose Gauntlet benchmark

This directory builds and runs the [Cranpose Gauntlet](https://github.com/samoylenkodmitry/Cranpose/tree/6b0199e4c0c7baf78a00eba2c682fa8b4a9a0ac8/benchmarks/compose-vs-cranpose) benchmark with Skjár as the renderer. A Rust adapter implements Cranpose’s painter using Skjár primitives while keeping the upstream frame clock, data, fonts, avatars and native canvas scene. Only this benchmark needs Cargo.

From the Skjár root on Linux, with Odin, Rust 2024 and the [example dependencies](../../README.md#a-million-rows-in-odin) installed, run

```sh
git clone https://github.com/samoylenkodmitry/Cranpose.git ../Cranpose
git -C ../Cranpose checkout --detach 6b0199e4c0c7baf78a00eba2c682fa8b4a9a0ac8
out=$(mktemp -d)
bash bench/cranpose/build.sh ../Cranpose "$out"
export PERF_FONTS="$PWD/../Cranpose/benchmarks/compose-vs-cranpose/fonts"
export PERF_SCENARIO=gauntlet PERF_TIER=16
PERF_FREEZE=120 "$out/skjar"
```

Close the window and run `"$out/skjar"` to animate. For a comparison, use the same 1280 × 820 client area, display scale, present mode and external counter for every app. Check frame 120 before timing. Line breaks, subpixel text, blending and rounding can differ across painters.

Tier 16 needs more space than the gallery. This build reserves 262,144 quads and 1,024 clips per frame. It submits the visible geometry in one draw. The application defaults remain 65,536 and 256.
