#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SRC_APP="$ROOT_DIR/build/lisannote.app"
DST_APP="/Applications/lisannote.app"

if [[ ! -d "$SRC_APP" ]]; then
  echo "build/lisannote.app not found; building first..."
  "$ROOT_DIR/scripts/build_app.sh"
fi

echo "Installing lisannote.app to /Applications..."
rm -rf "$DST_APP"
cp -R "$SRC_APP" "$DST_APP"

echo "Registering with LaunchServices..."
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$DST_APP"

echo "Setting lisannote as the default PDF and .lisannote viewer..."
/usr/bin/swift - << 'EOF'
import CoreServices
import Foundation

let bundleID = "com.lisannote.app" as CFString
let pdfStatus = LSSetDefaultRoleHandlerForContentType("com.adobe.pdf" as CFString, .all, bundleID)
let lisStatus = LSSetDefaultRoleHandlerForContentType("com.lisannote.document" as CFString, .all, bundleID)

if pdfStatus == noErr && lisStatus == noErr {
    print("Default handlers updated: .pdf and .lisannote -> com.lisannote.app")
} else {
    fputs("Warning: LaunchServices returned pdf=\(pdfStatus), lisannote=\(lisStatus)\n", stderr)
    exit(1)
}
EOF

echo "Done. Double-clicking any PDF will now open in lisannote."
