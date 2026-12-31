#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_NAME="lisannote"
BUILD_DIR="$ROOT_DIR/build"
APP_BUNDLE="$BUILD_DIR/$APP_NAME.app"
RES_SRC="$ROOT_DIR/Resources"

cd "$ROOT_DIR"

echo "Building $APP_NAME (release)..."
SPM_FLAGS=(--disable-sandbox --cache-path /tmp/lisannote-spm-cache --config-path /tmp/lisannote-spm-config --security-path /tmp/lisannote-spm-sec)
swift build -c release "${SPM_FLAGS[@]}"

BIN_PATH="$(swift build -c release "${SPM_FLAGS[@]}" --show-bin-path)/$APP_NAME"
if [[ ! -f "$BIN_PATH" ]]; then
  echo "Error: compiled binary not found at $BIN_PATH" >&2
  exit 1
fi

rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"

cp "$BIN_PATH" "$APP_BUNDLE/Contents/MacOS/$APP_NAME"
chmod +x "$APP_BUNDLE/Contents/MacOS/$APP_NAME"

build_icns() {
  local src_png="$1"
  local out_icns="$2"
  local tmp_dir
  tmp_dir="$(mktemp -d /tmp/lisannote-icon.XXXXXX)"

  for sz in 16 32 64 128 256 512; do
    sips -s format png -z "$sz" "$sz" "$src_png" --out "$tmp_dir/${sz}.png" >/dev/null
  done
  cp "$src_png" "$tmp_dir/1024.png"

  /usr/bin/python3 - "$tmp_dir" "$out_icns" << 'PYEOF'
import struct, sys, os
tmp_dir, out_icns = sys.argv[1], sys.argv[2]
entries = [
    (b"icp4", "16.png"),
    (b"icp5", "32.png"),
    (b"ic11", "32.png"),
    (b"icp6", "64.png"),
    (b"ic12", "64.png"),
    (b"ic07", "128.png"),
    (b"ic08", "256.png"),
    (b"ic13", "256.png"),
    (b"ic09", "512.png"),
    (b"ic14", "512.png"),
    (b"ic10", "1024.png"),
]
body = bytearray()
for ostype, fname in entries:
    with open(os.path.join(tmp_dir, fname), "rb") as f:
        data = f.read()
    body += ostype + struct.pack(">I", 8 + len(data)) + data
with open(out_icns, "wb") as out:
    out.write(b"icns" + struct.pack(">I", 8 + len(body)) + body)
PYEOF

  rm -rf "$tmp_dir"
}

if [[ -f "$RES_SRC/AppIcon-1024.png" ]]; then
  build_icns "$RES_SRC/AppIcon-1024.png" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
fi

if [[ -f "$RES_SRC/DocumentIcon-1024.png" ]]; then
  build_icns "$RES_SRC/DocumentIcon-1024.png" "$APP_BUNDLE/Contents/Resources/DocumentIcon.icns"
fi

cat > "$APP_BUNDLE/Contents/Info.plist" << 'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>lisannote</string>
    <key>CFBundleIdentifier</key>
    <string>com.lisannote.app</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>lisannote</string>
    <key>CFBundleDisplayName</key>
    <string>lisannote</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>0.1.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
    <key>CFBundleDocumentTypes</key>
    <array>
        <dict>
            <key>CFBundleTypeName</key>
            <string>PDF Document</string>
            <key>CFBundleTypeRole</key>
            <string>Viewer</string>
            <key>LSHandlerRank</key>
            <string>Alternate</string>
            <key>LSItemContentTypes</key>
            <array>
                <string>com.adobe.pdf</string>
            </array>
        </dict>
        <dict>
            <key>CFBundleTypeName</key>
            <string>lisannote Document</string>
            <key>CFBundleTypeRole</key>
            <string>Editor</string>
            <key>CFBundleTypeIconFile</key>
            <string>DocumentIcon</string>
            <key>LSHandlerRank</key>
            <string>Owner</string>
            <key>LSItemContentTypes</key>
            <array>
                <string>com.lisannote.document</string>
            </array>
        </dict>
    </array>
    <key>UTExportedTypeDeclarations</key>
    <array>
        <dict>
            <key>UTTypeIdentifier</key>
            <string>com.lisannote.document</string>
            <key>UTTypeDescription</key>
            <string>lisannote Annotated PDF Bundle</string>
            <key>UTTypeIconFile</key>
            <string>DocumentIcon</string>
            <key>UTTypeConformsTo</key>
            <array>
                <string>public.zip-archive</string>
                <string>public.data</string>
            </array>
            <key>UTTypeTagSpecification</key>
            <dict>
                <key>public.filename-extension</key>
                <array>
                    <string>lisannote</string>
                </array>
            </dict>
        </dict>
    </array>
</dict>
</plist>
EOF

codesign --force --deep --sign - "$APP_BUNDLE" >/dev/null 2>&1 || true
touch "$APP_BUNDLE"

echo "Built $APP_BUNDLE"
