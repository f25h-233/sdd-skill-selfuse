#!/usr/bin/env bash
# Assertion + fixture helpers for the SDD --fullauto suite.
# Sourced by tests/test-*.sh; not runnable on its own.
# shellcheck shell=bash

FA_TEST_PASS=0
FA_TEST_FAIL=0
FA_TEST_CASE=""

# G12：所有临时目录都建在 FA_TMP_ROOT 之下，由 trap fa_cleanup EXIT 一次 rm -rf 收尾。
# 顶层赋值（而不是在 fa_tmp 里 append）是这里的要害：lib.sh 是被 source 的，
# 顶层在**调用方** shell 里执行；而每个调用点都是 $(fa_tmp) —— 命令替换会开子
# shell，Append 到数组的那一步在那里就丢了，于是 trap 醒来时列表恒为空，什么都
# 删不掉（F-1：实测每跑一次泄漏 3 个 /tmp/tmp.* git 仓库）。
# 一个 mktemp + 一条 rm -rf，比"登记表"少一个会自我失效的环节。
FA_TMP_ROOT=$(mktemp -d)

fa_cleanup() {
  if [ -n "${FA_TMP_ROOT:-}" ]; then
    rm -rf "$FA_TMP_ROOT"
  fi
  return 0
}

# 契约不变：stdout 打印一个路径，且该路径是一个真实存在的空目录。
# FA_TMP_ROOT 缺失或被删时**大声失败**，不再打印一个空行返回 0 —— 那会让调用者
# 拿到空路径 "" 并一路当作路径用下去（F3）。mktemp 自身失败同理，否则同样是
# "静默空路径" 这一种故障。
fa_tmp() {
  local d
  if [ -z "${FA_TMP_ROOT:-}" ] || [ ! -d "$FA_TMP_ROOT" ]; then
    printf 'fa_tmp: FA_TMP_ROOT is unset or missing (expected a live temp dir)\n' >&2
    return 1
  fi
  d=$(mktemp -d "$FA_TMP_ROOT/tmp.XXXXXX") || return 1
  printf '%s\n' "$d"
}

# 建一个一次性 git 仓库并返回**归一化**路径（G5：必须与 fa_repo_root 可比）。
# 全程用子 shell + cd，避免依赖 `git -C` 对 POSIX 路径的翻译行为。
make_tmp_repo() {
  local d
  d=$(fa_tmp)
  (
    cd "$d" || exit 1
    git init -q
    git config user.email "sdd-test@example.com"
    git config user.name  "sdd-test"
    git config commit.gpgsign false
    printf 'seed\n' > seed.txt
    git add -A
    git commit -qm "seed"
  ) >/dev/null 2>&1
  ( cd "$d" && pwd -P )
}

t_begin() { FA_TEST_CASE="$1"; }

t_ok() {
  FA_TEST_PASS=$((FA_TEST_PASS + 1))
  printf '  ok   %s\n' "$FA_TEST_CASE"
}

t_fail() {
  FA_TEST_FAIL=$((FA_TEST_FAIL + 1))
  printf '  FAIL %s\n' "$FA_TEST_CASE"
  printf '       %s\n' "$*"
}

assert_eq() {
  if [ "$1" = "$2" ]; then t_ok; else t_fail "expected [$2], got [$1]"; fi
}

assert_exit() {
  if [ "$1" = "$2" ]; then t_ok; else t_fail "expected exit $1, got $2"; fi
}

assert_contains() {
  case "$1" in
    *"$2"*) t_ok ;;
    *) t_fail "missing [$2] in: $1" ;;
  esac
}

assert_not_contains() {
  case "$1" in
    *"$2"*) t_fail "unexpected [$2] in: $1" ;;
    *) t_ok ;;
  esac
}

assert_file() {
  if [ -f "$1" ]; then t_ok; else t_fail "file not found: $1"; fi
}

assert_no_file() {
  if [ -e "$1" ]; then t_fail "file should not exist: $1"; else t_ok; fi
}

t_summary() {
  printf '  -- %s passed, %s failed --\n' "$FA_TEST_PASS" "$FA_TEST_FAIL"
  if [ "$FA_TEST_FAIL" -eq 0 ]; then return 0; else return 1; fi
}
