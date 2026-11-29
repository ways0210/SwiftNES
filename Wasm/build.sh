#!/bin/sh
# Builds the SwiftNES core as WebAssembly and copies it to ../Web/swiftnes.wasm.
#
# Needs a swift.org toolchain (Xcode's can't target Wasm) and the matching
# Wasm Swift SDK, both the same version. See "WebAssembly" in ../README.md.
#
#   ./build.sh            # release build
#   SWIFT=/path/to/swift ./build.sh
set -eu

cd "$(dirname "$0")"

VERSION="${SWIFT_VERSION:-6.4.3}"
TOOLCHAIN="$HOME/Library/Developer/Toolchains/swift-$VERSION-RELEASE.xctoolchain"
SWIFT="${SWIFT:-$TOOLCHAIN/usr/bin/swift}"
SDK="${SWIFT_SDK:-swift-$VERSION-RELEASE_wasm}"

if [ ! -x "$SWIFT" ]; then
    echo "error: no Swift toolchain at $SWIFT" >&2
    echo "Install swift-$VERSION-RELEASE from swift.org (or set SWIFT=)." >&2
    exit 1
fi
if ! "$SWIFT" sdk list | grep -qx "$SDK"; then
    echo "error: the Swift SDK $SDK isn't installed. Run:" >&2
    echo "  $SWIFT sdk install <url of swift-$VERSION-RELEASE_wasm.artifactbundle.tar.gz> --checksum <sha256>" >&2
    exit 1
fi

"$SWIFT" build -c release --swift-sdk "$SDK" -Xlinker --strip-all

OUT=../Web/swiftnes.wasm
BUILT="$("$SWIFT" build -c release --swift-sdk "$SDK" --show-bin-path)/SwiftNESWasm.wasm"

if command -v wasm-opt >/dev/null 2>&1; then
    # Optional: binaryen shrinks the module by a further 20–30%.
    wasm-opt -O3 --enable-bulk-memory --enable-sign-ext --enable-nontrapping-float-to-int \
        --enable-mutable-globals "$BUILT" -o "$OUT"
else
    cp "$BUILT" "$OUT"
fi

echo "Wrote $(cd ../Web && pwd)/swiftnes.wasm ($(wc -c < "$OUT" | tr -d ' ') bytes)"
