#!/bin/bash
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
JNI_DIR="$DIR/android/app/src/main/jniLibs"
REF_JNI="/home/geonix/Build/wtt-youtube-organizer/frontend/android/app/src/main/jniLibs"

if [ -f "$JNI_DIR/arm64-v8a/libmpv.so" ] && [ -f "$JNI_DIR/armeabi-v7a/libmpv.so" ]; then
    echo "MPV v0.41 native libraries already present in $JNI_DIR"
    exit 0
fi

if [ -d "$REF_JNI/arm64-v8a" ] && [ -f "$REF_JNI/arm64-v8a/libmpv.so" ]; then
    echo "Copying patched MPV v0.41 native libraries from $REF_JNI..."
    mkdir -p "$JNI_DIR"
    cp -a "$REF_JNI/." "$JNI_DIR/"
    exit 0
fi

echo "Downloading and patching MPV v0.41 native libraries..."
export JNI_DIR
python3 - << 'PYEOF'
import urllib.request, zipfile, io, os

target_dir = os.environ['JNI_DIR']
abis = ['armeabi-v7a', 'arm64-v8a', 'x86_64']

for abi in abis:
    abi_dir = os.path.join(target_dir, abi)
    os.makedirs(abi_dir, exist_ok=True)
    url = f'https://github.com/mpv-android/mpv-android/releases/download/2026-09-17/app-default-{abi}-release.apk'
    req = urllib.request.Request(url, headers={'User-Agent': 'Mozilla/5.0'})
    with urllib.request.urlopen(req) as resp:
        data = resp.read()
    z = zipfile.ZipFile(io.BytesIO(data))
    for name in z.namelist():
        if name.startswith(f'lib/{abi}/') and name.endswith('.so'):
            out_path = os.path.join(abi_dir, os.path.basename(name))
            with open(out_path, 'wb') as f:
                f.write(z.read(name))

    helper_url = f'https://github.com/media-kit/libmpv-android-video-build/releases/download/v1.1.11/default-{abi}.jar'
    req_h = urllib.request.Request(helper_url, headers={'User-Agent': 'Mozilla/5.0'})
    with urllib.request.urlopen(req_h) as resp:
        data_h = resp.read()
    zh = zipfile.ZipFile(io.BytesIO(data_h))
    for name in zh.namelist():
        if 'libmediakitandroidhelper.so' in name:
            out_path = os.path.join(abi_dir, 'libmediakitandroidhelper.so')
            with open(out_path, 'wb') as f:
                f.write(zh.read(name))

with open(os.path.join(target_dir, "armeabi-v7a/libmpv.so"), "r+b") as f:
    f.seek(0x318998)
    f.write(bytes.fromhex("2000a0e3"))

with open(os.path.join(target_dir, "arm64-v8a/libmpv.so"), "r+b") as f:
    f.seek(0x401928)
    f.write(bytes.fromhex("04048052"))

with open(os.path.join(target_dir, "x86_64/libmpv.so"), "r+b") as f:
    f.seek(0x3fd58d)
    f.write(bytes.fromhex("41b820000000"))
PYEOF
chmod +x "$JNI_DIR"/*/*.so 2>/dev/null || true
echo "MPV v0.41 setup complete!"
