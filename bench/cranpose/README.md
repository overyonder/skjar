# Cranpose benchmarks

Run [Cranpose’s three desktop benchmarks](https://github.com/samoylenkodmitry/Cranpose/tree/6b0199e4c0c7baf78a00eba2c682fa8b4a9a0ac8/benchmarks/compose-vs-cranpose) with Skjár as the renderer. The Rust adapter uses the upstream scenes, grid, data and frame clock. Only the benchmark needs Cargo.

| Scene | Tier | Changes each frame | Skjár reuses |
| --- | ---: | --- | --- |
| `gauntlet` | 16 | Feed, charts and rotating panels | No cached geometry |
| `patchwork` | 17 | Seven panels and the chat | Tile and chart geometry in the two static panels |
| `wall` | 20 | Clock and cursor | Geometry for 58,696 tiles |

From the Skjár root on Linux, with Odin, Rust 2024 and the [example dependencies](../../README.md#a-million-rows-in-odin) installed, run

```sh
git clone https://github.com/samoylenkodmitry/Cranpose.git ../Cranpose
git -C ../Cranpose checkout --detach 6b0199e4c0c7baf78a00eba2c682fa8b4a9a0ac8
out=$(mktemp -d)
bash bench/cranpose/build.sh ../Cranpose "$out"
export PERF_FONTS="$PWD/../Cranpose/benchmarks/compose-vs-cranpose/fonts"
export PERF_CHAT="$PWD/../Cranpose/benchmarks/compose-vs-cranpose/chat-assets"

PERF_SCENARIO=gauntlet PERF_TIER=16 PERF_FREEZE=120 "$out/skjar"
PERF_SCENARIO=patchwork PERF_TIER=17 PERF_FREEZE=120 "$out/skjar"
PERF_SCENARIO=wall PERF_TIER=20 PERF_FREEZE=120 "$out/skjar"
```

Close each window to advance to the next scene. Text wrapping, rounding and blending can vary between renderers.

For timing, omit `PERF_FREEZE=120`. Compare frame 120 at 1280 × 820 first. Use the same scale, presentation mode and external counter for each app.

Still Wall needs room for 58,696 tiles. The build script raises `SKJAR_QUADS` from 65,536 to 655,360 and `SKJAR_CLIPS` from 256 to 1,024 for the benchmark alone.
