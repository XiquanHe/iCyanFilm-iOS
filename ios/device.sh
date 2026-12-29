#!/bin/bash
# iPhone deployment. No passwords, signing keys or Apple accounts are stored.
set -euo pipefail
cd "$(dirname "$0")"
if [ -z "${DEVELOPER_DIR:-}" ] && [ -d /Applications/Xcode.app/Contents/Developer ]; then
  export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
if ! xcrun --sdk iphoneos --show-sdk-path >/dev/null; then
  echo "iPhoneOS SDK 暂不可用。请检查上方提示，首次打开完整 Xcode 时需确认协议并安装必需组件。" >&2
  exit 2
fi
if ! xcodebuild -checkFirstLaunchStatus; then
  echo "Xcode 尚未完成初次设置。请在 Xcode 窗口中完成组件安装。" >&2
  exit 2
fi
project="iCyanFilm.xcodeproj"
settings=(-project "$project" -scheme iCyanFilm -configuration Debug)
if [ "${1:-}" = "--compile" ]; then
  xcodebuild "${settings[@]}" -destination 'generic/platform=iOS' -derivedDataPath build/phone CODE_SIGNING_ALLOWED=NO build
  exit
fi
id="${DEVICE_ID:-}"
if [ -z "$id" ]; then
  physical=$(xcodebuild "${settings[@]}" -showdestinations | awk '/Ineligible destinations/{exit} /platform:iOS,/{print}' | sed -nE 's/.*id:([A-Fa-f0-9-]{20,50}),.*/\1/p' | sort -u)
  if [ "$(printf '%s\n' "$physical" | grep -c .)" != 1 ]; then
    echo "没有唯一可调试的 iOS 设备。请解锁并信任此 Mac，在 Xcode 查看设备状态；多台设备时指定 DEVICE_ID。" >&2
    exit 3
  fi
  id="$physical"
fi
if [ -n "${TEAM_ID:-}" ]; then settings+=("DEVELOPMENT_TEAM=$TEAM_ID"); fi
if [ -n "${BUNDLE_ID:-}" ]; then settings+=("PRODUCT_BUNDLE_IDENTIFIER=$BUNDLE_ID"); fi
xcodebuild "${settings[@]}" -destination "platform=iOS,id=$id" -derivedDataPath build/phone -allowProvisioningUpdates -allowProvisioningDeviceRegistration build
app="$PWD/build/phone/Build/Products/Debug-iphoneos/iCyanFilm.app"
bundle=$(plutil -extract CFBundleIdentifier raw "$app/Info.plist")
xcrun devicectl device install app --device "$id" "$app"
launch=(device process launch --device "$id")
options=$(xcrun devicectl device process launch --help)
if [[ "$options" == *--terminate-existing* ]]; then launch+=(--terminate-existing); fi
if [[ "$options" == *--console* ]]; then launch+=(--console); fi
xcrun devicectl "${launch[@]}" "$bundle"
