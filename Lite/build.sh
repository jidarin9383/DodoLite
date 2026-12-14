set -eu
cd "$(dirname "$0")/.."
bundle=build/DodoLite.app
identity=$(security find-identity -p codesigning | awk '/"DodoLite Local Signing"/ && !seen[$2]++ {print $2}')
requirement="identifier \"dev.darinji.DodoLite\" and certificate leaf = H\"$identity\""
if ! [[ "$identity" =~ ^[[:xdigit:]]{40}$ ]]; then
    echo "DodoLite Local Signing identity unavailable. Refusing ad hoc signing." >&2
    exit 1
fi
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
swiftc -O -module-cache-path build/ModuleCache DodoShot/Models/Screenshot.swift Lite/main.swift -o "$bundle/Contents/MacOS/DodoLite"
cp Lite/Info.plist "$bundle/Contents/"
cp LICENSE DodoShot/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.icns "$bundle/Contents/Resources/"
codesign --force --timestamp=none --sign "$identity" "$bundle"
codesign --verify --strict -R="$requirement" "$bundle"
