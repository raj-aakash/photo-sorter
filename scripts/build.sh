#!/bin/zsh
# Builds "build/Photo Sorter.app" for Apple silicon and Intel. Needs only Apple's Command Line Tools.
set -e
cd "${0:A:h}/.."
APP="build/Photo Sorter.app"; rm -rf "$APP"; mkdir -p "$APP/Contents/"{MacOS,Resources}
pids=()
for a in arm64 x86_64; do swiftc -O -swift-version 5 -parse-as-library -target $a-apple-macos14 Sources/PhotoSorter/*.swift -o build/PhotoSorter-$a & pids+=($!); done
for p in $pids; do wait $p; done
lipo -create build/PhotoSorter-{arm64,x86_64} -output "$APP/Contents/MacOS/PhotoSorter"; rm build/PhotoSorter-{arm64,x86_64}
cp Resources/Info.plist "$APP/Contents/"; cp Resources/AppIcon.icns "$APP/Contents/Resources/"
codesign --force --options runtime --sign - "$APP"
codesign --verify --strict "$APP"
echo "Built $APP"
