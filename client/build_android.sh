#!/bin/bash
set -euo pipefail

DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" && pwd )"
cd "$DIR"

if [ -n "${FLUTTER_BIN:-}" ] && [ ! -x "$FLUTTER_BIN" ]; then
    FLUTTER_BIN="$(command -v "$FLUTTER_BIN" 2>/dev/null || true)"
fi
if [ -z "${FLUTTER_BIN:-}" ]; then
    if command -v flutter >/dev/null 2>&1; then
        FLUTTER_BIN="$(command -v flutter)"
    else
        for candidate in "${FLUTTER_ROOT:+$FLUTTER_ROOT/bin/flutter}" "${HOME:+$HOME/Build/flutter/bin/flutter}" "${HOME:+$HOME/flutter/bin/flutter}"; do
            if [ -n "$candidate" ] && [ -x "$candidate" ]; then
                FLUTTER_BIN="$candidate"
                break
            fi
        done
    fi
fi
if [ -z "${FLUTTER_BIN:-}" ] || [ ! -x "$FLUTTER_BIN" ]; then
    echo "Error: flutter binary not found. Add flutter to PATH, set FLUTTER_BIN, or set FLUTTER_ROOT." >&2
    exit 1
fi

ROOT_DIR="$(dirname "$DIR")"
TARGET_ABI=""
BUILD_TYPE="release"
DO_INSTALL=false
OUTPUT_NAME="myou-release.apk"
IS_TV=false

for arg in "$@"; do
    case "$arg" in
        --pixel9|--arm64)
            TARGET_ABI="android-arm64"
            OUTPUT_NAME="myou-arm64.apk"
            ;;
        --tv|--android-tv)
            TARGET_ABI="android-arm,android-arm64"
            OUTPUT_NAME="myou-tv.apk"
            IS_TV=true
            ;;
        --universal)
            TARGET_ABI=""
            OUTPUT_NAME="myou-universal.apk"
            ;;
        --x64|--emulator)
            TARGET_ABI="android-x64"
            OUTPUT_NAME="myou-x64.apk"
            ;;
        --debug)
            BUILD_TYPE="debug"
            OUTPUT_NAME="myou-debug.apk"
            ;;
        --install)
            DO_INSTALL=true
            ;;
        *)
            echo "Usage: ./build_android.sh [--arm64|--tv|--universal|--x64] [--debug] [--install]"
            exit 1
            ;;
    esac
done

"$DIR/download_mpv_v41.sh"

# Enforce InitializerIsolate on Android to prevent Dart FFI trampoline crash on 32-bit ARM
python3 - << 'PYEOF'
import glob
import os

pub_cache = os.environ.get("PUB_CACHE") or os.path.expanduser("~/.pub-cache")
pattern = os.path.join(
    pub_cache,
    "hosted",
    "pub.dev",
    "media_kit-*",
    "lib",
    "src",
    "player",
    "native",
    "core",
    "execmem_restriction.dart",
)
for p in glob.glob(pattern):
    with open(p) as f:
        src = f.read()
    if "Platform.isAndroid) return true;" not in src:
        src = src.replace(
            "bool _checkIfExecmemRestricted() {\n  if (Platform.isLinux || Platform.isAndroid) {",
            "bool _checkIfExecmemRestricted() {\n  if (Platform.isAndroid) return true;\n  if (Platform.isLinux || Platform.isAndroid) {",
        )
        with open(p, "w") as f:
            f.write(src)
PYEOF

BUILD_NAME="${BUILD_NAME:-1.0.0}"
BUILD_TIMESTAMP="$(date +%s)"
GIT_COMMIT="$(git -C "$ROOT_DIR" rev-parse --short HEAD 2>/dev/null || echo '')"

BUILD_ARGS=(
    "apk"
    "--$BUILD_TYPE"
    "--build-name=$BUILD_NAME"
    "--build-number=$BUILD_TIMESTAMP"
    "--dart-define=BUILD_TIMESTAMP=$BUILD_TIMESTAMP"
    "--dart-define=GIT_COMMIT=$GIT_COMMIT"
)
if [ -n "$TARGET_ABI" ]; then
    BUILD_ARGS+=("--target-platform" "$TARGET_ABI")
fi
if [ "$IS_TV" = true ]; then
    BUILD_ARGS+=("--dart-define=IS_TV=true")
fi

"$FLUTTER_BIN" build "${BUILD_ARGS[@]}"

mkdir -p "$ROOT_DIR/bin"
if [ "$BUILD_TYPE" = "release" ]; then
    SOURCE_APK="$DIR/build/app/outputs/flutter-apk/app-release.apk"
else
    SOURCE_APK="$DIR/build/app/outputs/flutter-apk/app-debug.apk"
fi
DEST_APK="$ROOT_DIR/bin/$OUTPUT_NAME"
cp "$SOURCE_APK" "$DEST_APK"
cat > "$ROOT_DIR/bin/.${OUTPUT_NAME}.version.json" << EOF
{"version_name": "$BUILD_NAME", "build_number": "$BUILD_TIMESTAMP", "git_commit": "$GIT_COMMIT", "timestamp": $BUILD_TIMESTAMP, "apk": "$OUTPUT_NAME"}
EOF
ls -lh "$DEST_APK"

if [ "$DO_INSTALL" = true ]; then
    adb install -r "$DEST_APK"
fi
