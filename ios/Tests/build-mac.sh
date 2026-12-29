#!/bin/bash
# This local Mac build exercises the shared SwiftUI screens. It is never installed on iOS.
set -euo pipefail
cd "$(dirname "$0")"/..
a="../.tools/apple/ICyanLocal.app"
mkdir -p "$a/Contents/MacOS" "$a/Contents/Resources"
cat > "$a/Contents/Info.plist" <<'XML'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>ICyanLocal</string>
<key>CFBundleIdentifier</key><string>studio.luma.film.icyan.localmac</string>
<key>CFBundleDisplayName</key><string>青遇光影 · Mac 测试</string>
<key>CFBundleName</key><string>iCyan Film</string>
<key>CFBundleShortVersionString</key><string>7.2</string>
<key>CFBundleVersion</key><string>73</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleDevelopmentRegion</key><string>zh_CN</string>
<key>NSHighResolutionCapable</key><true/>
<key>LSMinimumSystemVersion</key><string>13.0</string>
<key>ATSApplicationFontsPath</key><string>.</string>
<key>NSLocalNetworkUsageDescription</key><string>在当前 Wi-Fi 下连接或重新连接你已选过的相机，用于实时取景、遥控拍照、浏览、下载和管理机身照片。</string>
<key>NSAppTransportSecurity</key><dict><key>NSAllowsLocalNetworking</key><true/></dict>
<key>NSPhotoLibraryUsageDescription</key><string>选取要编辑的照片。</string>
<key>NSPhotoLibraryAddUsageDescription</key><string>将你导出的成片添加至相册。</string>
</dict></plist>
XML
cp ../LICENSE.txt ../third_party/camera/LICENSE-*.txt ../app/src/main/assets/{film*.lut,fonts/*.ttf,*.txt,demo.jpg,releases.json} ../app/src/main/res/drawable-nodpi/wanderer_*.png "$a/Contents/Resources/"
clang++ -std=c++17 -O3 -mmacosx-version-min=13.0 -c Engine/FilmBridge.cpp -o ../.tools/apple/film.o
clang++ -std=c++17 -O3 -mmacosx-version-min=13.0 -c ../app/src/main/cpp/nikon_wifi.cpp -o ../.tools/apple/nikon_wifi.o
clang++ -std=c++17 -O3 -mmacosx-version-min=13.0 -c ../app/src/main/cpp/camera_wifi.cpp -o ../.tools/apple/camera_wifi.o
swiftc -target "$(uname -m)-apple-macosx13.0" -O -parse-as-library -import-objc-header Engine/FilmBridge.h Engine/*.swift ProjectKit/*.swift UI/*.swift -Xlinker ../.tools/apple/film.o -Xlinker ../.tools/apple/nikon_wifi.o -Xlinker ../.tools/apple/camera_wifi.o -Xlinker -lc++ -o "$a/Contents/MacOS/ICyanLocal"
codesign --force -s - "$a"
codesign --verify --strict --verbose=2 "$a"
