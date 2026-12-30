#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$repo_root"

run_id="$(date -u +%Y%m%dT%H%M%SZ)-$$"
artifact_root="$repo_root/.build-artifacts/ci/$run_id"
# Fresh package caches keep CI reproducible; path overrides support offline local runs.
source_packages_path="${WHISPERBRIDGE_SOURCE_PACKAGES_PATH:-$artifact_root/SourcePackages}"
package_cache_path="${WHISPERBRIDGE_PACKAGE_CACHE_PATH:-$artifact_root/PackageCache}"
mkdir -p "$artifact_root/DerivedData" "$source_packages_path" "$package_cache_path" \
  "$artifact_root/module-cache" "$artifact_root/sdk-cache" "$artifact_root/tmp" "$artifact_root/home" \
  "$artifact_root/xdg-cache" "$artifact_root/results" "$artifact_root/logs"

export TMPDIR="$artifact_root/tmp"
export CFFIXED_USER_HOME="$artifact_root/home"
export XDG_CACHE_HOME="$artifact_root/xdg-cache"
export CLANG_MODULE_CACHE_PATH="$artifact_root/module-cache"
export SWIFT_MODULE_CACHE_PATH="$artifact_root/module-cache"
export SWIFTPM_MODULECACHE_OVERRIDE="$artifact_root/module-cache"
export SDK_STAT_CACHE_DIR="$artifact_root/sdk-cache"

common=(
  -IDEPackageSupportDisableManifestSandbox=1
  -IDEPackageSupportDisablePluginExecutionSandbox=1
  -project "$repo_root/WhisperBridge.xcodeproj"
  -destination 'platform=macOS'
  -derivedDataPath "$artifact_root/DerivedData"
  -clonedSourcePackagesDirPath "$source_packages_path"
  -packageCachePath "$package_cache_path"
  -disableAutomaticPackageResolution
  -skipPackagePluginValidation
  CODE_SIGNING_ALLOWED=NO
  COMPILER_INDEX_STORE_ENABLE=NO
  'OTHER_SWIFT_FLAGS=$(inherited) -disable-sandbox'
  "CLANG_MODULE_CACHE_PATH=$CLANG_MODULE_CACHE_PATH"
  "SWIFT_MODULE_CACHE_PATH=$SWIFT_MODULE_CACHE_PATH"
  "SWIFTPM_MODULECACHE_OVERRIDE=$SWIFTPM_MODULECACHE_OVERRIDE"
  "SDK_STAT_CACHE_DIR=$SDK_STAT_CACHE_DIR"
)

run_logged() {
  local name="$1"
  shift
  xcodebuild "${common[@]}" "$@" 2>&1 | tee "$artifact_root/logs/$name.log"
}

run_logged resolve-app -scheme WhisperBridge -resolvePackageDependencies
run_logged resolve-cli -scheme WhisperBridgeCLI -resolvePackageDependencies
run_logged app-build -scheme WhisperBridge -configuration Debug -resultBundlePath "$artifact_root/results/app-build.xcresult" build
run_logged cli-build -scheme WhisperBridgeCLI -configuration Release -resultBundlePath "$artifact_root/results/cli-build.xcresult" build

helper_path="$artifact_root/DerivedData/Build/Products/Release/WhisperBridgeCLI"
helper_architectures="$(lipo -archs "$helper_path")"
if [[ " $helper_architectures " != *" arm64 "* ]]; then
  printf 'The packaged helper must include arm64; found: %s\n' "$helper_architectures" >&2
  exit 1
fi
set +e
printf '{"version":3,"action":"inspect_audio"}\n' | "$helper_path" > "$artifact_root/logs/helper-v3-preflight.log" 2>&1
helper_status=$?
set -e
if [[ "$helper_status" -ne 2 ]] || ! rg -q '"code":"malformed_request"' "$artifact_root/logs/helper-v3-preflight.log"; then
  printf 'The built helper did not accept the protocol v3 preflight request. See %s\n' "$artifact_root/logs/helper-v3-preflight.log" >&2
  exit 1
fi

run_logged unit-tests -scheme WhisperBridge -configuration Debug -resultBundlePath "$artifact_root/results/unit-tests.xcresult" -only-testing:WhisperBridgeTests test

printf 'Native build and unit test logs: %s\n' "$artifact_root/logs"
