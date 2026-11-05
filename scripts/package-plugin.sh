#!/bin/zsh
set -euo pipefail

SCRIPT_DIR="${0:A:h}"
PROJECT_ROOT="${SCRIPT_DIR:h}"
ARTIFACT_ROOT="$PROJECT_ROOT/.build-artifacts/plugin-package"
RUN_ID="$(date '+%Y%m%d-%H%M%S')"
DERIVED_DATA="$PROJECT_ROOT/.build-artifacts/DerivedData"
SOURCE_PACKAGES="$PROJECT_ROOT/.build-artifacts/SourcePackages"
PACKAGE_CACHE="$PROJECT_ROOT/.build-artifacts/plugin-package-cache"
MODULE_CACHE="$PROJECT_ROOT/.build-artifacts/plugin-module-cache"
SDK_CACHE="$PROJECT_ROOT/.build-artifacts/plugin-sdk-cache"
LOCAL_TMP="$PROJECT_ROOT/.build-artifacts/plugin-tmp"
LOCAL_HOME="$PROJECT_ROOT/.build-artifacts/plugin-home"
XDG_CACHE="$PROJECT_ROOT/.build-artifacts/plugin-xdg-cache"
PLUGIN_NATIVE="$PROJECT_ROOT/plugin/native/macos-arm64"
NEMO_BINARY_SHA256="04043537b8f74c0b9956d49326c919857a4af9427b28e180dbdbfb09c8292799"
RESULT_BUNDLE="$ARTIFACT_ROOT/WhisperBridgeCLI-build-$RUN_ID.xcresult"
RESULT_JSON="$ARTIFACT_ROOT/WhisperBridgeCLI-build-$RUN_ID.json"

mkdir -p "$ARTIFACT_ROOT" "$DERIVED_DATA" "$SOURCE_PACKAGES" "$PACKAGE_CACHE" "$MODULE_CACHE" "$SDK_CACHE" "$LOCAL_TMP" "$LOCAL_HOME" "$XDG_CACHE" "$PLUGIN_NATIVE/Frameworks"
[[ "$(shasum -a 256 "$PROJECT_ROOT/Vendor/nemo-speech/bin/nemo-speech" | cut -d ' ' -f 1)" == "$NEMO_BINARY_SHA256" ]] || {
  print -u2 "The pinned NeMo-Speech.cpp executable failed integrity verification."
  exit 1
}

export TMPDIR="$LOCAL_TMP/"
export CFFIXED_USER_HOME="$LOCAL_HOME"
export XDG_CACHE_HOME="$XDG_CACHE"
export CLANG_MODULE_CACHE_PATH="$MODULE_CACHE"
export SWIFT_MODULE_CACHE_PATH="$MODULE_CACHE"
export SWIFTPM_MODULECACHE_OVERRIDE="$MODULE_CACHE"
export SDK_STAT_CACHE_DIR="$SDK_CACHE"

xcodebuild \
  -IDEPackageSupportDisableManifestSandbox=1 \
  -IDEPackageSupportDisablePluginExecutionSandbox=1 \
  -project "$PROJECT_ROOT/WhisperBridge.xcodeproj" \
  -scheme WhisperBridgeCLI \
  -configuration Release \
  -destination "platform=macOS,arch=arm64" \
  -derivedDataPath "$DERIVED_DATA" \
  -clonedSourcePackagesDirPath "$SOURCE_PACKAGES" \
  -packageCachePath "$PACKAGE_CACHE" \
  -resultBundlePath "$RESULT_BUNDLE" \
  -disableAutomaticPackageResolution \
  -skipPackagePluginValidation \
  CODE_SIGNING_ALLOWED=NO \
  ARCHS=arm64 \
  ONLY_ACTIVE_ARCH=YES \
  COMPILER_INDEX_STORE_ENABLE=NO \
  OTHER_SWIFT_FLAGS='$(inherited) -disable-sandbox' \
  build > "$PROJECT_ROOT/.build-artifacts/plugin-build.log" 2>&1

xcrun xcresulttool get object --legacy \
  --path "$RESULT_BUNDLE" \
  --format json > "$RESULT_JSON"

rm -rf "$PLUGIN_NATIVE/Frameworks/whisper.framework"
rm -rf "$PLUGIN_NATIVE/Frameworks/WhisperBridgeCore.framework"
mkdir -p "$PLUGIN_NATIVE/Frameworks/whisper.framework/Versions/A"
cp "$DERIVED_DATA/Build/Products/Release/WhisperBridgeCLI" "$PLUGIN_NATIVE/WhisperBridgeCLI"
cp -R "$DERIVED_DATA/Build/Products/Release/WhisperBridgeCore.framework" "$PLUGIN_NATIVE/Frameworks/WhisperBridgeCore.framework"
rm -rf "$PLUGIN_NATIVE/mlx-swift_Cmlx.bundle"
cp -R "$DERIVED_DATA/Build/Products/Release/mlx-swift_Cmlx.bundle" "$PLUGIN_NATIVE/mlx-swift_Cmlx.bundle"
cp "$PROJECT_ROOT/Vendor/whisper.framework/Versions/A/whisper" "$PLUGIN_NATIVE/Frameworks/whisper.framework/Versions/A/whisper"
rm -rf "$PLUGIN_NATIVE/nemo-speech"
cp -R "$PROJECT_ROOT/Vendor/nemo-speech" "$PLUGIN_NATIVE/nemo-speech"
install_name_tool \
  -change "@rpath/whisper.framework/Versions/Current/whisper" \
  "@rpath/whisper.framework/Versions/A/whisper" \
  "$PLUGIN_NATIVE/WhisperBridgeCLI"
chmod 755 "$PLUGIN_NATIVE/WhisperBridgeCLI"

cd "$PROJECT_ROOT/plugin"
npm run build > "$PROJECT_ROOT/.build-artifacts/plugin-typescript-build.log" 2>&1
npm test > "$PROJECT_ROOT/.build-artifacts/plugin-test.log" 2>&1

print "Plugin runtime packaged at $PLUGIN_NATIVE"
