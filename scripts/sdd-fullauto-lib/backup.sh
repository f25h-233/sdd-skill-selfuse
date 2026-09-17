#!/usr/bin/env bash
# Backup primitives for SDD --fullauto. Sourcing this file defines functions
# only; it has no side effects.
#
# INTEGRITY (SPEC §6 N-1, measured on this machine): `git bundle verify` is
# NOT an integrity check. A bundle truncated to 100 bytes passes verify with
# exit 0 while cloning it dies with "early EOF". The only reliable check is a
# real clone followed by `git fsck` and a HEAD comparison — that is
# fa_backup_drill, and every caller must treat it as required, not optional.
# shellcheck shell=bash

# -> stdout bundle 路径 ; 0 / 2 / 3 / 4
fa_backup_create() {
  local dest label root out
  [ $# -eq 2 ] || return 2
  dest=$1
  label=$2
  root=$(fa_repo_root) || return 1
  mkdir -p "$dest" 2>/dev/null || return 3
  [ -w "$dest" ] || return 3
  out="$dest/$label.bundle"
  rm -f "$out" 2>/dev/null
  git -C "$root" bundle create "$out" --all >/dev/null 2>&1 || return 4
  [ -s "$out" ] || return 4
  printf '%s\n' "$out"
  return 0
}

# 廉价预检，**不是完整性判据**（见文件头）。0 / 2 / 5
fa_backup_verify() {
  local b
  [ $# -eq 1 ] || return 2
  b=$1
  [ -f "$b" ] || return 5
  git bundle verify "$b" >/dev/null 2>&1 || return 5
  return 0
}

# 恢复演练：clone 到临时目录 + fsck --full + HEAD 与期望值比对。
# 成功时打印复原出的 HEAD sha。0 / 2 / 6
fa_backup_drill() {
  local bundle tmpdir want got
  [ $# -eq 3 ] || return 2
  bundle=$1
  tmpdir=$2
  want=$3
  [ -f "$bundle" ] || return 6
  mkdir -p "$tmpdir" 2>/dev/null || return 6
  rm -rf "$tmpdir/drill" 2>/dev/null
  git clone --quiet "$bundle" "$tmpdir/drill" >/dev/null 2>&1 || return 6
  git -C "$tmpdir/drill" fsck --full >/dev/null 2>&1 || return 6
  got=$(git -C "$tmpdir/drill" rev-parse HEAD 2>/dev/null) || return 6
  [ "$got" = "$want" ] || return 6
  printf '%s\n' "$got"
  return 0
}

# 最新 bundle（按 mtime）。0 / 2 / 7
fa_backup_latest() {
  local dest f newest
  [ $# -eq 1 ] || return 2
  dest=$1
  [ -d "$dest" ] || return 7
  newest=""
  for f in "$dest"/*.bundle; do
    [ -f "$f" ] || continue
    if [ -z "$newest" ] || [ "$f" -nt "$newest" ]; then
      newest=$f
    fi
  done
  [ -n "$newest" ] || return 7
  printf '%s\n' "$newest"
  return 0
}

# 最新 bundle 距今秒数。0 / 2 / 7
fa_backup_age() {
  local latest now mtime
  [ $# -eq 1 ] || return 2
  latest=$(fa_backup_latest "$1") || return 7
  now=$(date +%s)
  mtime=$(stat -c %Y "$latest" 2>/dev/null) \
    || mtime=$(stat -f %m "$latest" 2>/dev/null) \
    || return 7
  printf '%s\n' "$((now - mtime))"
  return 0
}
