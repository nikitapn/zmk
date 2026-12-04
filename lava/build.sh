#!/usr/bin/env bash
# Builds ZMK's model.wasm for LavaEditor.
#   ./build.sh            build lava/model.wasm
#   ./build.sh --install  and copy it with extension.json into the editor's
#                         extensions folder (${XDG_DATA_HOME:-~/.local/share}/lavaeditor/extensions/zmk)
#   ./build.sh --link     and link them there instead, so each rebuild
#                         reloads the extension in a running editor
set -euo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"
SDK="${SWIFT_WASM_SDK:-swift-6.4.3-RELEASE_wasm}"
MAX_BYTES="${LAVA_WASM_MAX_BYTES:-16777216}"

swift build \
    --package-path "$DIR" \
    --build-system native \
    --swift-sdk "$SDK" \
    -c release \
    --product ZMKModel \
    -Xswiftc -Xclang-linker -Xswiftc -mexec-model=reactor \
    -Xlinker --export=lava_start \
    -Xlinker --export=lava_alloc \
    -Xlinker --export=lava_free \
    -Xlinker --export=lava_event \
    -Xlinker --strip-all

cp "$DIR/.build/wasm32-unknown-wasip1/release/ZMKModel.wasm" "$DIR/model.wasm"
SIZE="$(wc -c < "$DIR/model.wasm")"
echo "ZMK: built $DIR/model.wasm ($SIZE bytes)"
if [ "$SIZE" -gt "$MAX_BYTES" ]; then
    echo "ZMK: model.wasm is over $MAX_BYTES bytes" >&2
    exit 1
fi

BASE="${XDG_DATA_HOME:-$HOME/.local/share}/lavaeditor/extensions/zmk"
case "${1:-}" in
    --install)
        mkdir -p "$BASE"
        rm -f "$BASE/extension.json" "$BASE/model.wasm"
        cp "$DIR/extension.json" "$DIR/model.wasm" "$BASE/"
        echo "ZMK: installed to $BASE"
        ;;
    --link)
        mkdir -p "$BASE"
        ln -sf "$DIR/extension.json" "$BASE/extension.json"
        ln -sf "$DIR/model.wasm" "$BASE/model.wasm"
        echo "ZMK: linked into $BASE"
        ;;
esac
