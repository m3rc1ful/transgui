#!/bin/bash
# Builds "Transmission Remote GUI.app" for Apple silicon and packs it in a dmg.
#
# Environment:
#   LAZARUS_DIR        Lazarus checkout (default: ~/lazarus)
#   CODESIGN_IDENTITY  signing identity (default: "-", an ad-hoc signature)

set -euxo pipefail

cd "$(dirname "$0")"
root="$(cd ../.. && pwd)"

min_macos="27.0"
prog_ver="$(cat "$root/VERSION.txt")"
appname="Transmission Remote GUI"
lazarus_dir="${LAZARUS_DIR:-$HOME/lazarus}"
identity="${CODESIGN_IDENTITY:--}"
release="$root/Release"
dmg="$release/transgui-$prog_ver-macos-arm64.dmg"

if [ -z "${CI-}" ]; then
  ./install_deps.sh
fi

openssl_dir="$(brew --prefix openssl@3)"
fpc="$(brew --prefix fpc)/bin/fpc"
build="$(git -C "$root" rev-parse --short HEAD)"

work="$(mktemp -d)"
trap 'mv -f "$work/about.lfm" "$root/about.lfm"; rm -rf "$work"' EXIT
cp "$root/about.lfm" "$work/about.lfm"
sed -i '' "s/'Version %s'/'Version %s Build $build'#13#10'Compiled by: $("$fpc" -iV), Lazarus v$("$lazarus_dir/lazbuild" -v | tail -n 1)'/" "$root/about.lfm"

# Free Pascal reads the minimum macOS version from this variable
export MACOSX_DEPLOYMENT_TARGET="$min_macos"
rm -f "$root/units/transgui"
# Chained fixups, the default for recent macOS targets, need aligned pointers.
# Free Pascal's FPC_THREADVARTABLES is packed, so use classic fixups instead.
# -OoNOSIZE undoes -Os from transgui.lpi: with it, Free Pascal's arm64 compiler
# copies 4 times too much for some records and overwrites the stack (cgcpu.pas,
# g_concatcopy: "len div size*2" iterations instead of "len div (size*2)").
"$lazarus_dir/lazbuild" -B "$root/transgui.lpi" --lazarusdir="$lazarus_dir" --compiler="$fpc" \
  --os=darwin --cpu=aarch64 --widgetset=cocoa --opt="-XR$(xcrun --show-sdk-path) -k-no_fixup_chains -OoNOSIZE"

image="$work/image"
app="$image/$appname.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Frameworks" "$app/Contents/Resources/lang"

mv "$root/units/transgui" "$app/Contents/MacOS/transgui"
# Only debug info: function names keep crash reports readable
strip -S "$app/Contents/MacOS/transgui"
cp "$root"/lang/transgui.* "$app/Contents/Resources/lang"
cp transgui.icns "$app/Contents/Resources"
# The layered icon, which macOS renders in its light, dark and tinted styles.
# Only Xcode can compile it. Without Xcode the app keeps the plain .icns.
icon_name=""
if xcrun --find actool > /dev/null 2>&1; then
  xcrun actool "$PWD/transgui.icon" --compile "$work" --platform macosx --target-device mac \
    --minimum-deployment-target "$min_macos" --app-icon transgui \
    --output-partial-info-plist "$work/icon.plist" --errors --warnings
  cp "$work/Assets.car" "$app/Contents/Resources"
  icon_name="transgui"
fi
cp "$root/LICENSE" "$app/Contents/Resources/LICENSE"
cp PkgInfo "$app/Contents"
sed -e "s/@prog_ver@/$prog_ver/" -e "s/@min_macos@/$min_macos/" Info.plist > "$app/Contents/Info.plist"
if [ -n "$icon_name" ]; then
  plutil -insert CFBundleIconName -string "$icon_name" "$app/Contents/Info.plist"
fi
plutil -lint "$app/Contents/Info.plist"

# macOS has no public OpenSSL, so HTTPS connections need a bundled copy
frameworks="$app/Contents/Frameworks"
for lib in libcrypto.3.dylib libssl.3.dylib; do
  cp "$openssl_dir/lib/$lib" "$frameworks"
  chmod u+w "$frameworks/$lib"
  install_name_tool -id "@rpath/$lib" "$frameworks/$lib"
done
crypto_ref="$(otool -L "$frameworks/libssl.3.dylib" | awk '/libcrypto/ {print $1}')"
install_name_tool -change "$crypto_ref" "@loader_path/libcrypto.3.dylib" "$frameworks/libssl.3.dylib"
cp "$openssl_dir/LICENSE.txt" "$app/Contents/Resources/LICENSE.OpenSSL.txt"

# Apple silicon refuses to run unsigned code; sign the inner libraries first
codesign --force --sign "$identity" "$frameworks"/*.dylib
codesign --force --sign "$identity" "$app"

# Checks: everything is arm64-only, self-contained and correctly signed
codesign --verify --deep --strict --verbose=2 "$app"
for bin in "$app/Contents/MacOS/transgui" "$frameworks"/*.dylib; do
  test "$(lipo -archs "$bin" | xargs)" = "arm64"
  if otool -L "$bin" | tail -n +2 | grep -E '/opt/homebrew|/usr/local'; then
    echo >&2 "$bin links to a library outside the bundle"
    exit 1
  fi
done
vtool -show-build "$app/Contents/MacOS/transgui" | grep -E "minos $min_macos\$"

cp "$root/history.txt" "$root/README.md" "$image"
ln -s /Applications "$image/Applications"

mkdir -p "$release"
hdiutil create -ov -volname "transgui-v$prog_ver" -format UDZO -fs APFS -srcfolder "$image" "$dmg"

if [ -z "${CI-}" ]; then
  open "$dmg"
fi
