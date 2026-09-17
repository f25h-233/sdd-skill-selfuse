#!/usr/bin/env bash
# Shared helpers for the SDD --fullauto scripts.
# Source this file; defining functions and two constants is its only effect.
#
# No Python and no jq (G1/G2): on this machine the only Python is a native
# Windows build that cannot read Git Bash POSIX paths, and jq is absent.
# shellcheck shell=bash

FA_TIER1_DEFAULT="/e/SDD-backups"
FA_TIER2_DEFAULT="/d/SDD-backups-fallback"

fa_log()  { printf '[sdd-fullauto] %s\n' "$*" >&2; }
fa_warn() { printf '[sdd-fullauto] WARN: %s\n' "$*" >&2; }
fa_die()  { printf '[sdd-fullauto] FATAL: %s\n' "$*" >&2; exit 1; }

# G5/N-4: `git rev-parse --show-toplevel` yields "C:/..." while mktemp/pwd
# yield "/tmp/...". The strings are never equal, so every path comparison in
# this project would silently fail. Normalise through cd + pwd -P, which is
# POSIX and therefore works on macOS/Linux too (cygpath would not).
fa_repo_root() {
  local r
  r=$(git rev-parse --show-toplevel 2>/dev/null) || return 1
  [ -n "$r" ] || return 1
  ( cd "$r" && pwd -P )
}

fa_repo_name() {
  local r
  r=$(fa_repo_root) || return 1
  basename "$r"
}

# 离盘 tier。基目录不存在 = 该 tier 不可用（移动盘没插），不是错误。
fa_tier1_dir() {
  local base name
  base=${SDD_FULLAUTO_TIER1:-$FA_TIER1_DEFAULT}
  name=$(fa_repo_name) || return 1
  [ -d "$base" ] || return 1
  printf '%s/%s\n' "${base%/}" "$name"
}

# 兜底 tier。恒返回路径 —— 目录本身可以尚不存在，由 fa_tier_ensure 建。
# 双写（而非降级分支）的理由见 SPEC §3 D2。
fa_tier2_dir() {
  local base name
  base=${SDD_FULLAUTO_TIER2:-$FA_TIER2_DEFAULT}
  name=$(fa_repo_name) || return 1
  printf '%s/%s\n' "${base%/}" "$name"
}

# 可用 tier 列表，每行一个，tier1 在前。恒 0，至少一行。
fa_tiers() {
  local d
  if d=$(fa_tier1_dir); then
    printf '%s\n' "$d"
  fi
  fa_tier2_dir
  return 0
}

# 建目录 + 写/校验 .repo-root 标记。两道拒绝，都是防"静默错误备份"：
#  1) 备份目录落在工作区内 —— `git add -A` 会把整份备份（含 bare mirror）
#     一并提交并推送。这正是本项目存在的理由（SPEC §3 D1 自造泄露），
#     所以必须在此拦死，而不是写进文档靠人自觉。
#  2) 目录已属于另一个仓库 —— 两个同名仓库会互相覆盖备份。
fa_tier_ensure() {
  local dir expected actual parent
  [ $# -eq 1 ] || return 2
  dir=$1
  expected=$(fa_repo_root) || return 1

  # 归一化（目录可能尚不存在，所以归一化其父目录）
  parent=$(dirname "$dir")
  mkdir -p "$parent" 2>/dev/null || return 3
  dir="$( cd "$parent" && pwd -P )/$(basename "$dir")"

  case "$dir" in
    "$expected"|"$expected"/*)
      fa_warn "backup dir must live outside the working tree: $dir"
      return 3
      ;;
  esac

  mkdir -p "$dir" 2>/dev/null || return 3
  [ -w "$dir" ] || return 3
  if [ -f "$dir/.repo-root" ]; then
    actual=$(cat "$dir/.repo-root")
    if [ "$actual" != "$expected" ]; then
      fa_warn "backup dir belongs to another repo: $dir (holds $actual, want $expected)"
      return 3
    fi
  else
    printf '%s\n' "$expected" > "$dir/.repo-root" || return 3
  fi
  return 0
}
