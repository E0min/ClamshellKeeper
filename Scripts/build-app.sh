#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CONFIG="${CONFIG:-release}"
APP_NAME="ClamshellKeeper"
BUILD_ROOT="$ROOT/build"
APP_DIR="$BUILD_ROOT/$APP_NAME.app"
PUBLISH_LOCK="$BUILD_ROOT/.$APP_NAME.publish.lock"
ICON_SOURCE="$ROOT/Assets/AppIcon.png"
APP_VERSION="${APP_VERSION:-$(tr -d '[:space:]' < "$ROOT/VERSION")}"
BUILD_NUMBER="${BUILD_NUMBER:-$(git -C "$ROOT" rev-list --count HEAD 2>/dev/null || /usr/bin/printf '1')}"
GIT_COMMIT="${GIT_COMMIT:-$(git -C "$ROOT" rev-parse --short=12 HEAD 2>/dev/null || /usr/bin/printf 'unknown')}"
CODE_SIGN_IDENTITY="${CODE_SIGN_IDENTITY:--}"

if [[ -n "$(git -C "$ROOT" status --porcelain --untracked-files=normal 2>/dev/null)" ]]; then
  GIT_COMMIT="${GIT_COMMIT}-dirty"
fi

mkdir -p "$BUILD_ROOT"
STAGING_ROOT="$(/usr/bin/mktemp -d "$BUILD_ROOT/.$APP_NAME.stage.XXXXXX")"
STAGING_APP_DIR="$STAGING_ROOT/$APP_NAME.app"
CONTENTS="$STAGING_APP_DIR/Contents"
MACOS="$CONTENTS/MacOS"
HELPERS="$CONTENTS/Helpers"
RESOURCES="$CONTENTS/Resources"
ICONSET="$STAGING_ROOT/AppIcon.iconset"

cleanup() {
  rm -rf "$STAGING_ROOT"
}
trap cleanup EXIT

cd "$ROOT"
swift build -c "$CONFIG" --product "$APP_NAME"
swift build -c "$CONFIG" --product ClamshellKeeperWatchdog
BIN_DIR="$(swift build -c "$CONFIG" --show-bin-path)"

mkdir -p "$MACOS" "$HELPERS" "$RESOURCES"
cp "$BIN_DIR/$APP_NAME" "$MACOS/$APP_NAME"
cp "$BIN_DIR/ClamshellKeeperWatchdog" "$HELPERS/ClamshellKeeperWatchdog"
chmod 0755 "$MACOS/$APP_NAME" "$HELPERS/ClamshellKeeperWatchdog"

if [[ ! -f "$ICON_SOURCE" ]]; then
  echo "Missing icon source: $ICON_SOURCE" >&2
  exit 1
fi

rm -rf "$ICONSET"
mkdir -p "$ICONSET"
/usr/bin/sips -z 16 16 "$ICON_SOURCE" --out "$ICONSET/icon_16x16.png" >/dev/null
/usr/bin/sips -z 32 32 "$ICON_SOURCE" --out "$ICONSET/icon_16x16@2x.png" >/dev/null
/usr/bin/sips -z 32 32 "$ICON_SOURCE" --out "$ICONSET/icon_32x32.png" >/dev/null
/usr/bin/sips -z 64 64 "$ICON_SOURCE" --out "$ICONSET/icon_32x32@2x.png" >/dev/null
/usr/bin/sips -z 128 128 "$ICON_SOURCE" --out "$ICONSET/icon_128x128.png" >/dev/null
/usr/bin/sips -z 256 256 "$ICON_SOURCE" --out "$ICONSET/icon_128x128@2x.png" >/dev/null
/usr/bin/sips -z 256 256 "$ICON_SOURCE" --out "$ICONSET/icon_256x256.png" >/dev/null
/usr/bin/sips -z 512 512 "$ICON_SOURCE" --out "$ICONSET/icon_256x256@2x.png" >/dev/null
/usr/bin/sips -z 512 512 "$ICON_SOURCE" --out "$ICONSET/icon_512x512.png" >/dev/null
/usr/bin/sips -z 1024 1024 "$ICON_SOURCE" --out "$ICONSET/icon_512x512@2x.png" >/dev/null
/usr/bin/iconutil -c icns "$ICONSET" -o "$RESOURCES/AppIcon.icns"

cat > "$CONTENTS/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>en</string>
  <key>CFBundleExecutable</key>
  <string>ClamshellKeeper</string>
  <key>CFBundleIdentifier</key>
  <string>dev.blocks.ClamshellKeeper</string>
  <key>CFBundleIconFile</key>
  <string>AppIcon</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>ClamshellKeeper</string>
  <key>CFBundleDisplayName</key>
  <string>ClamshellKeeper</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>$APP_VERSION</string>
  <key>CFBundleVersion</key>
  <string>$BUILD_NUMBER</string>
  <key>ClamshellKeeperGitCommit</key>
  <string>$GIT_COMMIT</string>
  <key>LSApplicationCategoryType</key>
  <string>public.app-category.utilities</string>
  <key>LSMinimumSystemVersion</key>
  <string>13.0</string>
  <key>LSMultipleInstancesProhibited</key>
  <true/>
  <key>LSUIElement</key>
  <true/>
  <key>NSHumanReadableCopyright</key>
  <string>Personal local utility.</string>
</dict>
</plist>
PLIST

/usr/bin/plutil -lint "$CONTENTS/Info.plist" >/dev/null
/usr/bin/codesign --force --sign "$CODE_SIGN_IDENTITY" "$HELPERS/ClamshellKeeperWatchdog" >/dev/null
/usr/bin/codesign --force --sign "$CODE_SIGN_IDENTITY" "$MACOS/$APP_NAME" >/dev/null
/usr/bin/codesign --force --sign "$CODE_SIGN_IDENTITY" "$STAGING_APP_DIR" >/dev/null
/usr/bin/codesign --verify --strict --verbose=2 "$STAGING_APP_DIR"

# Assemble in a unique directory. Serialize only the final publish so
# concurrent builds cannot delete or partially overwrite each other's bundle.
SWAP_SOURCE="$STAGING_ROOT/atomic-swap.c"
SWAP_TOOL="$STAGING_ROOT/atomic-swap"
cat > "$SWAP_SOURCE" <<'SOURCE'
#include <errno.h>
#include <stdio.h>
#include <string.h>

int main(int argc, char *argv[]) {
  if (argc != 3) {
    return 64;
  }
  if (renamex_np(argv[1], argv[2], RENAME_SWAP) == 0) {
    return 0;
  }
  fprintf(stderr, "atomic bundle swap failed: %s\n", strerror(errno));
  return 1;
}
SOURCE
CLANG="$(/usr/bin/xcrun --find clang)"
SDKROOT="$(/usr/bin/xcrun --sdk macosx --show-sdk-path)"
"$CLANG" -isysroot "$SDKROOT" -Os -Wall -Wextra -Werror "$SWAP_SOURCE" -o "$SWAP_TOOL"

exec 9>"$PUBLISH_LOCK"
/usr/bin/lockf -s -t 60 9

if [[ -e "$APP_DIR" ]]; then
  if ! "$SWAP_TOOL" "$STAGING_APP_DIR" "$APP_DIR"; then
    # Older or unusual file systems may not support RENAME_SWAP. The publish
    # lock still makes this rollback-capable fallback safe between builders.
    PREVIOUS_APP="$STAGING_ROOT/$APP_NAME.previous.app"
    /bin/mv "$APP_DIR" "$PREVIOUS_APP"
    if ! /bin/mv "$STAGING_APP_DIR" "$APP_DIR"; then
      /bin/mv "$PREVIOUS_APP" "$APP_DIR"
      exit 1
    fi
  fi
else
  /bin/mv "$STAGING_APP_DIR" "$APP_DIR"
fi

/usr/bin/codesign --verify --strict --verbose=2 "$APP_DIR"
echo "$APP_DIR"
