#!/bin/zsh
# Construit « mMTP.app » dans le dossier du projet, la signe (Developer ID) puis l'installe dans
# ~/Applications/Applications Personnelles.
# NO_INSTALL=1 : ne pas installer ; NO_OPEN=1 : ne pas lancer.
# DEV=1 : édition de développement « mMTP Dev.app » (fr.stephan.mmtp.dev, données isolées dans
# « Application Support/mMTP Dev »), jamais installée dans ~/Applications.
set -euo pipefail
cd "$(dirname "$0")"

APP="mMTP.app"
if [ -n "${DEV:-}" ]; then
  APP="mMTP Dev.app"
  NO_INSTALL=1
fi
DEST="${INSTALL_DIR:-$HOME/Applications/Applications Personnelles}"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

TMPDIR="${TMPDIR:-/tmp}"
export CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-/tmp/mmtp-clang-cache}"

swift build -c release --disable-sandbox --scratch-path /tmp/mmtp-release
cp /tmp/mmtp-release/release/mMTP "$APP/Contents/MacOS/mMTP"

cp assets/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp Resources/Info.plist "$APP/Contents/Info.plist"

if [ -n "${DEV:-}" ]; then
  /usr/libexec/PlistBuddy \
    -c "Set :CFBundleIdentifier fr.stephan.mmtp.dev" \
    -c "Set :CFBundleName mMTP Dev" \
    -c "Set :CFBundleDisplayName mMTP Dev" \
    "$APP/Contents/Info.plist"
fi

for l in fr en es it; do
  mkdir -p "$APP/Contents/Resources/$l.lproj"
  cp "Resources/$l.lproj/InfoPlist.strings" "$APP/Contents/Resources/$l.lproj/InfoPlist.strings"
done

SIGN="/Volumes/OWC 6To/TAF/DEV/_TOOLS/sign_app.sh"
if [ -x "$SIGN" ]; then
  "$SIGN" "$APP"
else
  codesign --force --deep -s - "$APP"
fi

if [ -z "${NO_INSTALL:-}" ]; then
  mkdir -p "$DEST"
  pkill -x mMTP 2>/dev/null || true
  rm -rf "$DEST/$APP"
  cp -R "$APP" "$DEST/$APP"
  touch "$DEST/$APP"
  echo "Installée : $DEST/$APP"
fi

echo "OK : $APP"
