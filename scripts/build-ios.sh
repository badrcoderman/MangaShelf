#!/bin/bash
set -euo pipefail
project_root="$(cd "$(dirname "$0")/.." && pwd)"
if ! command -v xcodebuild >/dev/null 2>&1; then
  echo "Xcode on macOS is required. No IPA has been generated." >&2
  exit 2
fi
cd "$project_root"
export PATH="$HOME/.cargo/bin:$PATH"
mode="${1:-simulator}"
sdk_for_mode="iphoneos"
if [ "$mode" = "simulator" ]; then
  sdk_for_mode="iphonesimulator"
fi
sdk_ver=$(xcrun --sdk "$sdk_for_mode" --show-sdk-version 2>/dev/null || echo "27.2")
effective_target="27.2"
if [ "${sdk_ver%%.*}" = "26" ]; then
  effective_target="26.0"
fi
engine_options=()
app_engine_flag=()
if [ -n "${MSL_ENGINE_INPUTS:-}" ]; then
  if [ "$mode" != unsigned ]; then
    echo 'Prepared engine inputs currently require a fresh unsigned device build.' >&2
    exit 2
  fi
  python3 scripts/copy-ios-app-engine.py --inputs "$MSL_ENGINE_INPUTS" --check
  engine_options=(-xcconfig "$(dirname "$MSL_ENGINE_INPUTS")/Engine.xcconfig")
  app_engine_flag=(--app-engine)
fi

python3 scripts/build-rust-native.py --target host
host_rust_lib="$project_root/build/rust-lib/host/libmangashelf_native.a"

case "$mode" in
  simulator)
    python3 scripts/build-rust-native.py --target ios-sim
    python3 scripts/check_ui_resources.py
    swift test -Xlinker "$host_rust_lib"
    xcodebuild -project iOS/MangaShelf.xcodeproj -scheme MangaShelf \
      -configuration Debug -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' \
      -derivedDataPath build/DerivedData IPHONEOS_DEPLOYMENT_TARGET="$effective_target" CODE_SIGNING_ALLOWED=NO build
    ;;
  unsigned)
    # A fresh, task-owned build directory prevents stale signing files from
    # entering an archive intended for later sideload signing.
    python3 scripts/build-rust-native.py --target ios ${app_engine_flag[@]+"${app_engine_flag[@]}"}
    python3 scripts/check_ui_resources.py
    swift test -Xlinker "$host_rust_lib"
    mkdir -p build/Export
    unsigned_build="$(mktemp -d "$project_root/build/Unsigned-XXXXXX")"
    trap 'rc=$?; rm -rf -- "$unsigned_build"; exit "$rc"' EXIT
    xcodebuild -project iOS/MangaShelf.xcodeproj -scheme MangaShelf \
      -configuration Release -sdk iphoneos -destination 'generic/platform=iOS' \
      ${engine_options[@]+"${engine_options[@]}"} \
      -derivedDataPath "$unsigned_build" IPHONEOS_DEPLOYMENT_TARGET="$effective_target" \
      ARCHS=arm64 ONLY_ACTIVE_ARCH=NO \
      CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY='' build
    if [ -n "${MSL_ENGINE_INPUTS:-}" ]; then
      python3 scripts/copy-ios-app-engine.py --inputs "$MSL_ENGINE_INPUTS" \
        --app "$unsigned_build/Build/Products/Release-iphoneos/MangaShelf.app"
    fi
    python3 scripts/package_unsigned_ipa.py \
      "$unsigned_build/Build/Products/Release-iphoneos/MangaShelf.app" \
      build/Export/MangaShelf-unsigned.ipa
    ;;
  archive)
    : "${MANGASHELF_TEAM_ID:?Set MANGASHELF_TEAM_ID to your Apple development team.}"
    : "${MANGASHELF_BUNDLE_ID:?Set MANGASHELF_BUNDLE_ID to a bundle ID you control.}"
    python3 scripts/build-rust-native.py --target ios ${app_engine_flag[@]+"${app_engine_flag[@]}"}
    python3 scripts/check_ui_resources.py
    swift test -Xlinker "$host_rust_lib"
    xcodebuild -project iOS/MangaShelf.xcodeproj -scheme MangaShelf -configuration Release \
      -destination 'generic/platform=iOS' -archivePath build/MangaShelf.xcarchive \
      DEVELOPMENT_TEAM="$MANGASHELF_TEAM_ID" PRODUCT_BUNDLE_IDENTIFIER="$MANGASHELF_BUNDLE_ID" archive
    ;;
  export)
    : "${MANGASHELF_EXPORT_OPTIONS:?Set MANGASHELF_EXPORT_OPTIONS to your reviewed ExportOptions.plist.}"
    test -f "$MANGASHELF_EXPORT_OPTIONS"
    xcodebuild -exportArchive -archivePath build/MangaShelf.xcarchive \
      -exportPath build/Export -exportOptionsPlist "$MANGASHELF_EXPORT_OPTIONS"
    ;;
  *) echo "Usage: bash scripts/build-ios.sh [simulator|unsigned|archive|export]" >&2; exit 2 ;;
esac
