#!/usr/bin/env bash
# Both backends use these GLSL sources. glslc and SPIRV-Cross are
# needed only when changing a shader, never to build an application.
set -euo pipefail
cd "$(dirname "$0")"
for stage in vert frag; do
    glslc "ui.$stage" -o "ui.$stage.spv"
    spirv-val "ui.$stage.spv"
done

# Metal's viewport runs down from the top. Match Vulkan's clip space
# once in the vertex stage and preserve the fragment texture bindings.
spirv-cross ui.vert.spv --msl --msl-version 20100 --flip-vert-y \
    --rename-entry-point main ui_vert vert |
    sed -e 's/[[:blank:]]*$//' -e '${/^$/d;}' > ui.vert.metal
spirv-cross ui.frag.spv --msl --msl-version 20100 --msl-decoration-binding \
    --rename-entry-point main ui_frag frag |
    sed -e 's/[[:blank:]]*$//' -e '${/^$/d;}' > ui.frag.metal
