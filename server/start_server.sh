#!/bin/bash
set -euo pipefail

DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" && pwd )"
cd "$DIR"

BIN="$DIR/bin/myou-proxy-server"
NEEDS_BUILD=0

if [ ! -x "$BIN" ]; then
    NEEDS_BUILD=1
elif [ "$DIR/bin/main.dart" -nt "$BIN" ] || [ -n "$(find "$DIR/lib" -name '*.dart' -newer "$BIN" -print -quit)" ]; then
    NEEDS_BUILD=1
fi

if [ "$NEEDS_BUILD" -eq 1 ]; then
    if [ -n "${DART_BIN:-}" ] && [ ! -x "$DART_BIN" ]; then
        DART_BIN="$(command -v "$DART_BIN" 2>/dev/null || true)"
    fi
    if [ -z "${DART_BIN:-}" ]; then
        if command -v dart >/dev/null 2>&1; then
            DART_BIN="$(command -v dart)"
        else
            for candidate in "${FLUTTER_ROOT:+$FLUTTER_ROOT/bin/dart}" "${HOME:+$HOME/Build/flutter/bin/dart}" "${HOME:+$HOME/flutter/bin/dart}"; do
                if [ -n "$candidate" ] && [ -x "$candidate" ]; then
                    DART_BIN="$candidate"
                    break
                fi
            done
        fi
    fi
    if [ -z "${DART_BIN:-}" ] || [ ! -x "$DART_BIN" ]; then
        echo "Error: dart binary not found. Add dart to PATH, set DART_BIN, or set FLUTTER_ROOT." >&2
        exit 1
    fi
    echo "Compiling $BIN..."
    "$DART_BIN" compile exe "$DIR/bin/main.dart" -o "$BIN"
fi

exec "$BIN" "$@"
