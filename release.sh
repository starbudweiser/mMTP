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

VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "mMTP.app/Contents/Info.plist")
mkdir -p dist
DIST="$PWD/dist" "$NOTARIZE" "mMTP.app"

ZIP="dist/mMTP-${VERSION}-macOS.zip"
rm -f "$ZIP"
mv "dist/mMTP.zip" "$ZIP"
echo "Archive notarisée prête : $ZIP"
