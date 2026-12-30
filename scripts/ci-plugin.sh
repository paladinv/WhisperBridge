#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$repo_root"

run_id="$(date -u +%Y%m%dT%H%M%SZ)-$$"
artifact_root="$repo_root/.build-artifacts/ci-plugin/$run_id"
# CI uses a fresh cache by default; set this path to a populated cache for offline local runs.
npm_cache_path="${WHISPERBRIDGE_NPM_CACHE_PATH:-$artifact_root/npm-cache}"
mkdir -p "$artifact_root/tmp" "$npm_cache_path" "$artifact_root/logs"
export TMPDIR="$artifact_root/tmp"

run_logged() {
  local name="$1"
  shift
  local status=0
  "$@" > "$artifact_root/logs/$name.log" 2>&1 || status=$?
  cat "$artifact_root/logs/$name.log"
  return "$status"
}

run_logged install npm ci --prefix plugin --cache "$npm_cache_path"
run_logged build npm --prefix plugin run build
run_logged tests npm --prefix plugin test

printf 'Plugin build and test logs: %s\n' "$artifact_root/logs"
