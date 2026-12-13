#!/bin/sh
# Builds KakaoTalkAdBlock.app, a universal (arm64 + x86_64) macOS app, and
# KakaoTalkAdBlock_macOS.zip for distribution.
set -eu

cd "$(dirname "$0")"

NAME=KakaoTalkAdBlock
APP="$NAME.app"
VERSION=$(sed -n 's/^const VERSION = "\(.*\)"$/\1/p' cmd/main.go)

export CGO_ENABLED=1
# Without it, clang targets the macOS version of the build machine. Recent Go
# releases need macOS 13 themselves.
export MACOSX_DEPLOYMENT_TARGET="${MACOSX_DEPLOYMENT_TARGET:-13.0}"

rm -rf "$APP" "${NAME}_macOS.zip"
mkdir -p "$APP/Contents/MacOS"

for arch in arm64 amd64; do
	case $arch in
	arm64) clang_arch=arm64 ;;
	amd64) clang_arch=x86_64 ;;
	esac
	GOOS=darwin GOARCH=$arch CC="clang -arch $clang_arch" \
		go build -o "$APP/Contents/MacOS/${NAME}_$arch" -ldflags "-s -w" ./cmd
done
lipo -create -output "$APP/Contents/MacOS/$NAME" \
	"$APP/Contents/MacOS/${NAME}_arm64" "$APP/Contents/MacOS/${NAME}_amd64"
rm "$APP/Contents/MacOS/${NAME}_arm64" "$APP/Contents/MacOS/${NAME}_amd64"

cat >"$APP/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleDevelopmentRegion</key>
	<string>en</string>
	<key>CFBundleExecutable</key>
	<string>$NAME</string>
	<key>CFBundleIdentifier</key>
	<string>io.github.blurfx.KakaoTalkAdBlock</string>
	<key>CFBundleInfoDictionaryVersion</key>
	<string>6.0</string>
	<key>CFBundleName</key>
	<string>$NAME</string>
	<key>CFBundlePackageType</key>
	<string>APPL</string>
	<key>CFBundleShortVersionString</key>
	<string>$VERSION</string>
	<key>CFBundleVersion</key>
	<string>$VERSION</string>
	<key>LSMinimumSystemVersion</key>
	<string>$MACOSX_DEPLOYMENT_TARGET</string>
	<key>LSUIElement</key>
	<true/>
	<key>NSHighResolutionCapable</key>
	<true/>
</dict>
</plist>
EOF

# Ad-hoc signature: required on Apple silicon, and gives the app a stable
# identity for the Accessibility permission until it is rebuilt.
codesign --force --sign - "$APP"
ditto -c -k --keepParent "$APP" "${NAME}_macOS.zip"
