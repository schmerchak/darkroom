#!/bin/sh
# build the app and wrap it in a minimal bundle; a path argument opens
# that image. DARKROOM_STARTUP=<file> has the app write its launch timings
# there once darktable has started and the image is on screen.
# DARKROOM_AUTOMATION=<socket> turns the test-only automation channel on
# (apple/scripts/appstate); with it, or with BACKGROUND=1, the app opens
# in the background (open -g) and does not take the keyboard focus; an
# automation run also neither restores nor saves the window's state
# (-ApplePersistenceIgnoreState), so a test's window never becomes the
# user's. DARKROOM_HOME=<directory> is its home instead of the user's, with a
# library of its own (the preferences stay the user's). an automation run or a
# benchmark without one gets a temporary one from the app (TestHome.swift)
set -e
cd "$(dirname "$0")"
config=${CONFIG:-release}
swift build -c "$config"
app=.build/Darkroom.app
mkdir -p "$app/Contents/MacOS"
cp ".build/$config/Darkroom" "$app/Contents/MacOS/Darkroom"
# automation runs load it, to play no alert sound (AlertMute.swift)
mkdir -p "$app/Contents/Frameworks"
cp ".build/$config/libAlertMute.dylib" "$app/Contents/Frameworks/"
# the app icon: actool turns the Icon Composer document into Assets.car
# (plus an .icns for older readers); it takes a second, so only when stale
mkdir -p "$app/Contents/Resources"
if [ ! -f "$app/Contents/Resources/Assets.car" ] || \
   [ -n "$(find Darkroom.icon -newer "$app/Contents/Resources/Assets.car")" ]; then
  # actool resolves relative paths against its own working directory,
  # not ours, so hand it absolute ones
  xcrun actool "$PWD/Darkroom.icon" --compile "$PWD/$app/Contents/Resources" \
    --platform macosx --minimum-deployment-target 27.3 --app-icon Darkroom \
    --output-partial-info-plist "$PWD/.build/icon-partial.plist" >/dev/null
fi
# version as Apple shows it in About: "2026.12.22 (001)"
vb=$(scripts/build-number .build/build-number "$app/Contents/MacOS/Darkroom")
version=${vb% *} build=${vb#* }
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>local.darktable.darkroom</string>
  <key>CFBundleName</key><string>Darkroom</string>
  <key>CFBundleExecutable</key><string>Darkroom</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$version</string>
  <key>CFBundleVersion</key><string>$build</string>
  <key>CFBundleIconName</key><string>Darkroom</string>
  <key>CFBundleIconFile</key><string>Darkroom</string>
  <key>LSMinimumSystemVersion</key><string>27.3</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSDesktopFolderUsageDescription</key><string>You chose a folder there. Darkroom shows its photos, and writes nothing unless you edit, rate or label one, put it in an album, or move it to the Trash.</string>
  <key>NSDocumentsFolderUsageDescription</key><string>You chose a folder there. Darkroom shows its photos, and writes nothing unless you edit, rate or label one, put it in an album, or move it to the Trash.</string>
  <key>NSDownloadsFolderUsageDescription</key><string>You chose a folder there. Darkroom shows its photos, and writes nothing unless you edit, rate or label one, put it in an album, or move it to the Trash.</string>
  <key>NSRemovableVolumesUsageDescription</key><string>You chose a folder there. Darkroom shows its photos, and writes nothing unless you edit, rate or label one, put it in an album, or move it to the Trash.</string>
  <key>NSNetworkVolumesUsageDescription</key><string>You chose a folder there. Darkroom shows its photos, and writes nothing unless you edit, rate or label one, put it in an album, or move it to the Trash.</string>
  <key>NSPhotoLibraryUsageDescription</key><string>Darkroom copies the originals of the photos you choose. It doesn’t change or delete anything in Photos.</string>
  <key>NSPhotoLibraryAddUsageDescription</key><string>Darkroom adds the photos you export to Photos as new photos.</string>
</dict></plist>
PLIST
codesign --force --sign - "$app" >/dev/null 2>&1
# by path: other apps are named Darkroom too
exe="$PWD/$app/Contents/MacOS/Darkroom"
pkill -f "^$exe" && while pgrep -f "^$exe" >/dev/null; do sleep 0.1; done || true
bg=
if [ -n "$DARKROOM_AUTOMATION" ] || [ "$BACKGROUND" = 1 ]; then bg=-g; fi
# the last of open's options: what follows goes to the app
appargs=
if [ -n "$DARKROOM_AUTOMATION" ]; then appargs="--args -ApplePersistenceIgnoreState YES"; fi
if [ -n "$1" ]; then
  open $bg -a "$PWD/$app" --env DARKROOM_OPEN="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")" \
    ${DARKROOM_BENCH:+--env DARKROOM_BENCH="$DARKROOM_BENCH"} \
    ${DARKROOM_BENCH_MODE:+--env DARKROOM_BENCH_MODE="$DARKROOM_BENCH_MODE"} \
    ${DARKROOM_BENCH_WINDOW:+--env DARKROOM_BENCH_WINDOW="$DARKROOM_BENCH_WINDOW"} \
    ${DARKROOM_BENCH_FILM:+--env DARKROOM_BENCH_FILM="$DARKROOM_BENCH_FILM"} \
    ${DARKROOM_BENCH_ZOOM:+--env DARKROOM_BENCH_ZOOM="$DARKROOM_BENCH_ZOOM"} \
    ${DARKROOM_BENCH_DRAG:+--env DARKROOM_BENCH_DRAG="$DARKROOM_BENCH_DRAG"} \
    ${DTENGINE_OPENCL:+--env DTENGINE_OPENCL="$DTENGINE_OPENCL"} \
    ${DARKROOM_STARTUP:+--env DARKROOM_STARTUP="$DARKROOM_STARTUP"} \
    ${DARKROOM_AUTOMATION:+--env DARKROOM_AUTOMATION="$DARKROOM_AUTOMATION"} \
    ${DARKROOM_HOME:+--env CFFIXED_USER_HOME="$DARKROOM_HOME"} \
    ${DTENGINE_DEBUG:+--env DTENGINE_DEBUG="$DTENGINE_DEBUG" --stdout "$DARKROOM_LOG" --stderr "$DARKROOM_LOG"} \
    $appargs
else
  open $bg -a "$PWD/$app" ${DARKROOM_STARTUP:+--env DARKROOM_STARTUP="$DARKROOM_STARTUP"} \
    ${DARKROOM_AUTOMATION:+--env DARKROOM_AUTOMATION="$DARKROOM_AUTOMATION"} \
    ${DARKROOM_HOME:+--env CFFIXED_USER_HOME="$DARKROOM_HOME"} $appargs
fi
