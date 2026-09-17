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

# -> stdout bundle 路径 ; 0 / 2(参数或 label 非法) / 3 / 4
fa_backup_create() {
  local dest label root out
  [ $# -eq 2 ] || return 2
  dest=$1
  label=$2

  # I1（安全）：label 是 CLI 可控输入（sdd-fullauto-prepare --label），却被直接拼进
  # out="$dest/$label.bundle" 并参与下一行的 rm -f。拼接的真相是 "$label" 后接**字面量**
  # ".bundle"，于是 label="../evil" 会构造出 $dest/../evil.bundle —— $dest **之外**的
  # 文件，先被 rm -f 删掉、再被 git bundle 覆写（实测 rc=0）。安全机制里不能留可控的
  # 破坏性原语。这里**拒绝**（2 = 用法错误），不清洗：静默改写 label 会让备份落在调用者
  # 没要求的名字下，比报错更糟。
  # 白名单字符集挡不住 "." / ".."（它们完全由合法字符组成），必须单独判。放行集同时
  # 排除 ':' —— 那在 Windows 上本来就不是合法文件名。
  case "$label" in
    ""|"."|"..") return 2 ;;
    *[!A-Za-z0-9._-]*) return 2 ;;
  esac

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
#
# I3（前提陷阱，不是缺陷；行为刻意不改）：`git bundle verify` 回答的是"这个 bundle 是否
# 适用于**当前这个**仓库"，所以它需要一个仓库上下文。在非 git 目录里调用，健康 bundle
# 也会返回 5 —— 返回值仍在契约内（5 = 校验不通过），但语义是**假阴性**，会误导读者。
# 本函数目前没有生产调用者，故只在此钉住前提：**必须在仓库内调用**（测试用例全部先
# `cd "$repo"` 再调它）。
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
