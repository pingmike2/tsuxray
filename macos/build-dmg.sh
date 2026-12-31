#!/bin/bash
# Rebuild TsuBasa.app (SwiftUI shell + split11 resources) and package a clean,
# properly ad-hoc-signed arm64 DMG.
#
# Fixes compared with the old Xcode "Make DMG" script:
#   - builds into a clean temp dir (no stale ~/Desktop/Yamabiko-dmg staging)
#   - strips local symbols from the Swift shell, core and panel
#   - removes compressed Go __DWARF sections (strip(1) does not handle __zdebug_*)
#   - signs nested tools FIRST, then the app bundle LAST (Info.plist gets bound)
#   - clears xattrs/.DS_Store/leftovers and verifies the mounted DMG before replace
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
APP_NAME="TsuBasa"
SCHEME="Yamabiko"
CORE_VERSION="314.03"
APP_VERSION="314.03-split1"
BUILD_NUMBER="38"
OUT="${1:-$HOME/Desktop/TsuBasa-${CORE_VERSION}-macOS-arm64-unofficial-changed-core.dmg}"
BACKUP_DIR="$ROOT/backup"

fail() { echo "ERROR: $*" >&2; exit 1; }
step() { echo "==> $*"; }

[ -f "$ROOT/Yamabiko.xcodeproj/project.pbxproj" ] || fail "run from YamabikoApp (project not found at $ROOT)"
[ -f "$ROOT/Yamabiko/Info.plist" ] || fail "missing Yamabiko/Info.plist"
PLIST_SHORT=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$ROOT/Yamabiko/Info.plist")
PLIST_BUILD=$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$ROOT/Yamabiko/Info.plist")
[ "$PLIST_SHORT" = "$APP_VERSION" ] || fail "Info.plist version is $PLIST_SHORT, expected $APP_VERSION"
[ "$PLIST_BUILD" = "$BUILD_NUMBER" ] || fail "Info.plist build is $PLIST_BUILD, expected $BUILD_NUMBER"
for f in yamabiko yamabiko-panel yamabiko-helper run-core.sh yamabiko.example.toml AppIcon.icns "安装说明.txt"; do
  [ -f "$ROOT/Yamabiko/Resources/$f" ] || fail "missing resource: Yamabiko/Resources/$f"
done
for f in LICENSE NOTICE; do
  [ -f "$ROOT/$f" ] || fail "missing license file: $f"
done

# Build yamabiko-panel from panel/ (embeds panel/index.html and the v13
# rules/groups fallback; talks to yamabiko 313.90's unix control socket).
if [ -f "$ROOT/panel/main.go" ]; then
  GO_BIN="${GO_BIN:-/Users/serok/Desktop/tsubasa/tsuxray-src/tsuxray/go/bin/go}"
  if [ ! -x "$GO_BIN" ]; then GO_BIN="$(command -v go || true)"; fi
  [ -n "$GO_BIN" ] && [ -x "$GO_BIN" ] || fail "go toolchain not found (set GO_BIN)"
  step "Building yamabiko-panel from panel/ ($APP_VERSION)"
  (cd "$ROOT/panel" && CGO_ENABLED=0 GOOS=darwin GOARCH=arm64 "$GO_BIN" build -trimpath -ldflags "-s -w" -o "$ROOT/Yamabiko/Resources/yamabiko-panel" .) || fail "yamabiko-panel build failed"
  chmod 755 "$ROOT/Yamabiko/Resources/yamabiko-panel"
  codesign --force --sign - --identifier org.afk-in-rl.yamabiko.panel "$ROOT/Yamabiko/Resources/yamabiko-panel" >/dev/null 2>&1
fi

WORK="$(mktemp -d "${TMPDIR:-/tmp}/yamabiko-dmg.XXXXXX")"
MNT="$WORK/mnt"
cleanup() {
  if [ -d "$MNT" ]; then hdiutil detach "$MNT" >/dev/null 2>&1 || true; fi
  rm -rf "$WORK"
}
trap cleanup EXIT

# Preserve the first untouched DMG shipped on the Desktop (run with no argument).
if [ "$OUT" = "$HOME/Desktop/TsuBasa-${CORE_VERSION}-macOS-arm64-unofficial-changed-core.dmg" ] && [ -f "$OUT" ] && [ ! -f "$BACKUP_DIR/$(basename "$OUT").orig" ]; then
  mkdir -p "$BACKUP_DIR"
  cp -p "$OUT" "$BACKUP_DIR/$(basename "$OUT").orig"
fi

step "Building $APP_NAME $APP_VERSION ($BUILD_NUMBER) Release (unsigned, clean temp dir)"
LOG="$WORK/xcodebuild.log"
if ! xcodebuild -project "$ROOT/Yamabiko.xcodeproj" -scheme "$SCHEME" -configuration Release \
      -derivedDataPath "$WORK/dd" OBJROOT="$WORK/obj" SYMROOT="$WORK/products" \
      clean build CODE_SIGNING_ALLOWED=NO >"$LOG" 2>&1; then
  tail -50 "$LOG" >&2
  fail "xcodebuild failed"
fi
grep -E "BUILD SUCCEEDED|error:" "$LOG" | tail -3 || true
APP="$WORK/products/Release/$APP_NAME.app"
[ -d "$APP" ] || fail "built app not found at $APP"

step "Cleaning bundle metadata and stripping binaries"
xattr -cr "$APP" 2>/dev/null || true
find "$APP" \( -name '.DS_Store' -o -name '._*' \) -delete
MAIN="$APP/Contents/MacOS/$APP_NAME"
CORE="$APP/Contents/Resources/yamabiko"
PANEL="$APP/Contents/Resources/yamabiko-panel"
for b in "$MAIN" "$CORE" "$PANEL"; do
  [ -f "$b" ] || fail "missing binary in app: $b"
  strip -x "$b" >/dev/null 2>&1 || true
done
# macOS strip(1) leaves Go's compressed __zdebug_* sections behind; remove the
# whole __DWARF segment and shift __LINKEDIT offsets with our Mach-O trimmer.
if [ "$(/usr/bin/otool -l "$CORE" | grep -c '__DWARF' || true)" -gt 0 ]; then
  python3 "$ROOT/tools/trim_dwarf.py" "$CORE" "$CORE.trim"
  mv "$CORE.trim" "$CORE"
fi
[ "$(/usr/bin/otool -l "$CORE" | grep -c '__DWARF' || true)" -eq 0 ] || fail "core still contains __DWARF"
[ "$(/usr/bin/otool -l "$MAIN" | grep -c '__DWARF' || true)" -eq 0 ] || fail "main binary contains __DWARF"
# Upstream yamabiko is PolyForm Noncommercial 1.0.0: ship LICENSE and NOTICE
# both inside the app bundle and at the root of the DMG.
cp "$ROOT/LICENSE" "$APP/Contents/Resources/LICENSE"
cp "$ROOT/NOTICE" "$APP/Contents/Resources/NOTICE"
chmod 755 "$CORE" "$PANEL" "$APP/Contents/Resources/run-core.sh" "$APP/Contents/Resources/yamabiko-helper" "$MAIN"
chmod 644 "$APP/Contents/Resources/yamabiko.example.toml" "$APP/Contents/Resources/AppIcon.icns" "$APP/Contents/Resources/安装说明.txt" "$APP/Contents/Resources/LICENSE" "$APP/Contents/Resources/NOTICE"
rm -f "$APP/Contents/Resources/Open-damaged.txt" "$APP/Contents/Resources/backup-"* 2>/dev/null || true

step "Signing nested tools, then the app bundle last (Info.plist bound)"
xattr -cr "$APP" 2>/dev/null || true
codesign --force --sign - --identifier org.afk-in-rl.yamabiko.core "$CORE" 2>&1 | tail -1
codesign --force --sign - --identifier org.afk-in-rl.yamabiko.panel "$PANEL" 2>&1 | tail -1
codesign --force --sign - "$APP" 2>&1 | tail -1
xattr -cr "$APP" 2>/dev/null || true

codesign --verify --deep --strict --verbose=2 "$APP"
SIGINFO="$(codesign -dv --verbose=4 "$APP" 2>&1)"
case "$SIGINFO" in *'Info.plist entries='*) ;; *) fail "Info.plist is not bound into the code signature" ;; esac
[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")" = "$APP_VERSION" ] || fail "built app version mismatch"
[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$APP/Contents/Info.plist")" = "$BUILD_NUMBER" ] || fail "built app build number mismatch"
[ "$(/usr/bin/otool -l "$CORE" | grep -c '__DWARF' || true)" -eq 0 ] || fail "core has __DWARF after strip"
"$CORE" -version | head -1
"$PANEL" -h 2>&1 | head -1 >/dev/null || true

step "Staging clean DMG contents"
STAGE="$WORK/dmgroot"
mkdir -p "$STAGE"
cp -R "$APP" "$STAGE/$APP_NAME.app"
xattr -cr "$STAGE/$APP_NAME.app" 2>/dev/null || true
cp "$ROOT/LICENSE" "$STAGE/LICENSE"
cp "$ROOT/NOTICE" "$STAGE/NOTICE"
ln -s /Applications "$STAGE/Applications"
cat > "$STAGE/Open-damaged.txt" <<'TXT'
如果 TsuBasa 提示“已损坏”无法打开：

1. 先把 TsuBasa.app 拖进「应用程序」，不要点「移到废纸篓」。

2. 打开「终端」执行：

xattr -cr /Applications/TsuBasa.app

3. 再打开 TsuBasa。

（如果仍不行，再执行：codesign --force --sign - /Applications/TsuBasa.app）
TXT
find "$STAGE" \( -name '.DS_Store' -o -name '._*' \) -delete
xattr -cr "$STAGE" 2>/dev/null || true

step "Creating compressed DMG"
OUT_IMG="$WORK/out.dmg"
hdiutil create -volname "$APP_NAME" -srcfolder "$STAGE" -ov -format UDZO -fs HFS+ "$OUT_IMG" >/dev/null
hdiutil verify "$OUT_IMG" >/dev/null

step "Verifying mounted DMG"
mkdir -p "$MNT"
hdiutil attach -nobrowse -readonly -mountpoint "$MNT" "$OUT_IMG" >/dev/null
[ -d "$MNT/$APP_NAME.app" ] || fail "app missing from DMG"
[ -L "$MNT/Applications" ] || fail "Applications link missing from DMG"
for f in LICENSE NOTICE; do
  [ -f "$MNT/$f" ] || fail "$f missing from DMG root"
  [ -f "$MNT/$APP_NAME.app/Contents/Resources/$f" ] || fail "$f missing from app bundle"
done
[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$MNT/$APP_NAME.app/Contents/Info.plist")" = "$APP_VERSION" ] || fail "DMG app version mismatch"
codesign --verify --deep --strict --verbose=2 "$MNT/$APP_NAME.app" >/dev/null
[ "$(/usr/bin/otool -l "$MNT/$APP_NAME.app/Contents/Resources/yamabiko" | grep -c '__DWARF' || true)" -eq 0 ] || fail "DMG core has __DWARF"
[ -z "$(find "$MNT/$APP_NAME.app" -name '.DS_Store' -o -name '._*' -o -name 'Open-damaged.txt' | head -1)" ] || fail "DMG app contains leftovers"
[ -z "$(strings -a "$MNT/$APP_NAME.app/Contents/MacOS/$APP_NAME" "$MNT/$APP_NAME.app/Contents/Resources/yamabiko" "$MNT/$APP_NAME.app/Contents/Resources/yamabiko-panel" | grep '/Users/serok' | head -1)" ] || fail "build path leaked in DMG binaries"
if [ -f "$ROOT/panel/index.html" ]; then
  python3 - "$MNT/$APP_NAME.app/Contents/Resources/yamabiko-panel" "$ROOT/panel/index.html" <<'PY' || fail "embedded panel HTML does not match panel/index.html"
import sys
b = open(sys.argv[1], "rb").read()
h = open(sys.argv[2], "rb").read()
s = b.find(b"<!DOCTYPE html>")
if s < 0 or b[s:s + len(h)] != h:
    raise SystemExit(1)
PY
fi
echo "mounted contents: $(ls "$MNT" | tr '\n' ' ')"
hdiutil detach "$MNT" >/dev/null

step "Installing DMG atomically to $OUT"
OUT_TMP="$OUT.tmp.$$"
cp "$OUT_IMG" "$OUT_TMP"
chmod 644 "$OUT_TMP"
mv -f "$OUT_TMP" "$OUT"

echo
echo "DONE: $OUT"
ls -lh "$OUT"
shasum -a 256 "$OUT"
