#!/bin/bash
set -euo pipefail

DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" && pwd )"
cd "$DIR"

DART_BIN="dart"
if [ -x "/home/geonix/Build/flutter/bin/dart" ]; then
    DART_BIN="/home/geonix/Build/flutter/bin/dart"
fi

BIN="$DIR/bin/myou-proxy-server"
NEEDS_BUILD=0

if [ ! -x "$BIN" ]; then
    NEEDS_BUILD=1
elif [ "$DIR/bin/main.dart" -nt "$BIN" ] || [ -n "$(find "$DIR/lib" -name '*.dart' -newer "$BIN" -print -quit)" ]; then
    NEEDS_BUILD=1
fi

if [ "$NEEDS_BUILD" -eq 1 ]; then
    echo "Compiling $BIN..."
    "$DART_BIN" compile exe "$DIR/bin/main.dart" -o "$BIN"
fi

exec "$BIN" "$@"
