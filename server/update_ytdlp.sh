#!/usr/bin/env bash
set -euo pipefail

SERVER_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TARGET="${SERVER_DIR}/bin/yt-dlp"
BASE_URL="https://github.com/yt-dlp/yt-dlp-nightly-builds/releases/latest/download"

usage() {
  cat <<EOF
Usage: $(basename "$0") [options]

Downloads, SHA-256 verifies, smoke-tests, and atomically installs the
project-local yt-dlp nightly zipapp.

Options:
  --target <path>      Destination path (default: ${SERVER_DIR}/bin/yt-dlp)
  --base-url <url>     Release base URL (default: GitHub yt-dlp nightly builds)
  -h, --help           Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --target)
      [[ $# -ge 2 ]] || { echo "Error: --target requires a value" >&2; exit 1; }
      TARGET="$2"
      shift 2
      ;;
    --base-url)
      [[ $# -ge 2 ]] || { echo "Error: --base-url requires a value" >&2; exit 1; }
      BASE_URL="${2%/}"
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "Error: unknown option '$1'" >&2
      usage >&2
      exit 1
      ;;
  esac
done

if [[ -z "$TARGET" ]]; then
  echo "Error: --target must not be empty" >&2
  exit 1
fi

target_dir="$(dirname "$TARGET")"
mkdir -p "$target_dir"

tmp_dir="$(mktemp -d "${target_dir}/.yt-dlp.tmp.XXXXXX")"
trap 'rm -rf "$tmp_dir"' EXIT

tmp_bin="${tmp_dir}/yt-dlp"
tmp_sums="${tmp_dir}/SHA2-256SUMS"

curl -fsSL --retry 3 --connect-timeout 15 --max-time 60 "${BASE_URL}/SHA2-256SUMS" -o "$tmp_sums"

expected_sha="$(awk '$2 == "yt-dlp" || $2 == "*yt-dlp" { print tolower($1); exit }' "$tmp_sums")"
if [[ ! "$expected_sha" =~ ^[0-9a-f]{64}$ ]]; then
  echo "Error: could not find valid SHA-256 entry for yt-dlp in SHA2-256SUMS" >&2
  exit 1
fi

if [[ -f "$TARGET" ]]; then
  existing_sha="$(sha256sum "$TARGET" | awk '{ print tolower($1) }')"
  if [[ "$existing_sha" == "$expected_sha" ]]; then
    current_version="unknown"
    if [[ -x "$TARGET" ]]; then
      current_version="$("$TARGET" --version 2>/dev/null || echo "unknown")"
    fi
    echo "yt-dlp is already up to date (${current_version})"
    exit 0
  fi
fi

curl -fsSL --retry 3 --connect-timeout 15 --max-time 120 "${BASE_URL}/yt-dlp" -o "$tmp_bin"

actual_sha="$(sha256sum "$tmp_bin" | awk '{ print tolower($1) }')"
if [[ "$actual_sha" != "$expected_sha" ]]; then
  echo "Error: SHA-256 mismatch for yt-dlp (expected=${expected_sha}, actual=${actual_sha})" >&2
  exit 1
fi

chmod 0755 "$tmp_bin"

new_version="$("$tmp_bin" --version)"
if [[ -z "$new_version" ]]; then
  echo "Error: downloaded yt-dlp --version returned empty output" >&2
  exit 1
fi

python3 -c '
import os, sys, zipfile
p = os.path.realpath(sys.argv[1])
assert zipfile.is_zipfile(p), "downloaded yt-dlp is not a Python zipapp"
sys.path.insert(0, p)
import yt_dlp
assert os.path.realpath(yt_dlp.__file__).startswith(p + os.sep), "yt_dlp did not load from downloaded zipapp"
from yt_dlp.extractor.youtube._video import YoutubeIE
assert hasattr(YoutubeIE, "_mark_watched"), "YoutubeIE._mark_watched missing"
' "$tmp_bin"

mv -f "$tmp_bin" "$TARGET"
echo "Updated yt-dlp -> ${new_version} (${TARGET})"
