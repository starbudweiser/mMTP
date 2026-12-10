#!/bin/zsh
# Compile, signe, notarise et prépare l'archive .zip de mMTP pour GitHub Releases.
set -euo pipefail
cd "$(dirname "$0")"

NO_INSTALL=1 NO_OPEN=1 ./build_app.sh

NOTARIZE="/Volumes/OWC 6To/TAF/DEV/_TOOLS/notarize_app.sh"
if [ ! -x "$NOTARIZE" ]; then
  echo "Script de notarisation introuvable : $NOTARIZE" >&2
  exit 1
fi

"$NOTARIZE" "mMTP.app"

VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "mMTP.app/Contents/Info.plist")
mkdir -p dist
ZIP="dist/mMTP-${VERSION}-macOS.zip"
rm -f "$ZIP"
/usr/bin/ditto -c -k --keepParent "mMTP.app" "$ZIP"
echo "Archive prête : $ZIP"
