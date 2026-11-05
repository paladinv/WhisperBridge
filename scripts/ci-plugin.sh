#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$repo_root"

run_id="$(date -u +%Y%m%dT%H%M%SZ)-$$"
artifact_root="$repo_root/.build-artifacts/ci-plugin/$run_id"
mkdir -p "$artifact_root/tmp" "$artifact_root/npm-cache" "$artifact_root/logs"
export TMPDIR="$artifact_root/tmp"

run_logged() {
  local name="$1"
  shift
  local status=0
  "$@" > "$artifact_root/logs/$name.log" 2>&1 || status=$?
  cat "$artifact_root/logs/$name.log"
  return "$status"
}

run_logged install npm ci --prefix plugin --cache "$artifact_root/npm-cache"
run_logged build npm --prefix plugin run build
run_logged tests npm --prefix plugin test

printf 'Plugin build and test logs: %s\n' "$artifact_root/logs"
