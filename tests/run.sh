#!/usr/bin/env bash
# Run every tests/test-*.sh and print a pass/fail summary.
# Usage: bash tests/run.sh [name-filter]
set -uo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
filter=${1:-}

total_pass=0
total_fail=0
files_run=0

for f in "$here"/test-*.sh; do
  [ -f "$f" ] || continue
  if [ -n "$filter" ]; then
    case "$(basename "$f")" in
      *"$filter"*) ;;
      *) continue ;;
    esac
  fi
  printf '\n=== %s ===\n' "$(basename "$f")"
  out=$(bash "$f" 2>&1)
  rc=$?
  printf '%s\n' "$out"
  p=$(printf '%s\n' "$out" | grep -c '^  ok ')
  fl=$(printf '%s\n' "$out" | grep -c '^  FAIL ')
  total_pass=$((total_pass + p))
  total_fail=$((total_fail + fl))
  files_run=$((files_run + 1))
  if [ "$rc" -ne 0 ]; then
    printf '  (file exited %s)\n' "$rc"
  fi
done

printf '\n=== TOTAL: %s passed, %s failed, %s files ===\n' \
  "$total_pass" "$total_fail" "$files_run"

if [ "$files_run" -eq 0 ]; then
  printf 'no test files matched filter: %s\n' "$filter" >&2
  exit 1
fi
if [ "$total_fail" -ne 0 ]; then
  exit 1
fi
exit 0
