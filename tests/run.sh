#!/usr/bin/env bash
# Run every tests/test-*.sh and print a pass/fail summary.
# Usage: bash tests/run.sh [name-filter]
#
# The accounting here is deliberately paranoid, because this file is the gate
# every other task's "green" is read through. Three ways a broken test file
# used to slip through as a pass (all measured 2026-09-17):
#   1. exiting non-zero while printing no FAIL line (crash / syntax error)
#   2. printing zero assertions at all (empty / no-op / skip-only test file —
#      a file that only skips checks nothing, so skips never satisfy the gate)
#   3. writing "  ok ..." to stderr — stderr used to be merged into stdout
#      before counting, so a test could forge its own pass
# All three now count as failures.
set -uo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
filter=${1:-}
tmpd=$(mktemp -d)
trap 'rm -rf "$tmpd"' EXIT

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
  # 两路分开：只有 stdout 参与计数，否则测试可以用 stderr 伪造一个 "  ok"。
  bash "$f" > "$tmpd/out" 2> "$tmpd/err"
  rc=$?
  out=$(cat "$tmpd/out")
  err=$(cat "$tmpd/err")
  [ -n "$out" ] && printf '%s\n' "$out"
  [ -n "$err" ] && printf '%s\n' "$err"

  p=$(printf '%s\n' "$out" | grep -c '^  ok ')
  fl=$(printf '%s\n' "$out" | grep -c '^  FAIL ')
  sk=$(printf '%s\n' "$out" | grep -c '^  skip ')

  # 闸门完整性：下面两种情况必须计为失败，否则坏测试文件会被静默放行。
  if [ "$rc" -ne 0 ] && [ "$fl" -eq 0 ]; then
    fl=$((fl + 1))
    printf '  FAIL %s (file exited %s without reporting any FAIL)\n' "$(basename "$f")" "$rc"
  fi
  # A-1：skip 不算断言。只跳过的文件什么都没检查，在闸门上与"空文件"无法区分，
  # 所以这里只看 p + fl。sk 仍然统计，仅用于把消息说清楚。
  if [ "$((p + fl))" -eq 0 ]; then
    fl=$((fl + 1))
    if [ "$sk" -gt 0 ]; then
      printf '  FAIL %s (file ran zero assertions (only skips))\n' "$(basename "$f")"
    else
      printf '  FAIL %s (file ran zero assertions)\n' "$(basename "$f")"
    fi
  fi

  total_pass=$((total_pass + p))
  total_fail=$((total_fail + fl))
  files_run=$((files_run + 1))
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
