#!/usr/bin/env bash
# Run from the Skjár root with the paths to Cranpose and a build directory.
set -euo pipefail
root=$(cd "${1:?Path to the Cranpose checkout}/benchmarks/compose-vs-cranpose" && pwd)
out=${2:?Path to the build directory}
mkdir -p "$out/skjar-gauntlet"
out=$(cd "$out" && pwd)
manifest="${out:?}/skjar-gauntlet/Cargo.toml"
export PERF_ROOT="${root:?}"
test -f "$PERF_ROOT/native-canvas/gauntlet.rs"
if [[ -e "$manifest" ]] && ! grep -qxF '# Skjár Gauntlet build' "$manifest"; then
    echo "Refusing to overwrite $manifest" >&2
    exit 1
fi
cat >"$manifest" <<EOF
# Skjár Gauntlet build
[package]
name = "gauntlet"
edition = "2024"
publish = false
[lib]
crate-type = ["staticlib"]
path = "$PWD/bench/cranpose/adapter.rs"
[dependencies]
perf-data = { path = "$PERF_ROOT/perf-data" }
[profile.release]
panic = "abort"
codegen-units = 1
lto = true
[workspace]
EOF
cargo build --manifest-path "$manifest" --target-dir "$out/skjar-gauntlet" --release
odin build bench/cranpose -o:speed -out:"$out/skjar" \
    -define:SKJAR_QUADS=262144 -define:SKJAR_CLIPS=1024 \
    -extra-linker-flags:"-L$out/skjar-gauntlet/release"
