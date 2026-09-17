#!/usr/bin/env bash
# Capture and restore uncommitted work for SDD --fullauto.
#
# Why this exists: a bundle only carries committed history. A fullauto session
# that starts on top of uncommitted work, and then loses that work to a bad
# `git checkout`/`reset --hard`, has no recovery path. This module is it.
#
# `git diff HEAD` covers staged AND unstaged changes to tracked files
# (measured). Untracked files are not in any diff, so they are listed with
# `git ls-files -o --exclude-standard` and packed with tar. We deliberately do
# NOT use `git add -N` to fold untracked files into the diff — that would
# mutate the user's index, which is beyond this tool's authority.
# shellcheck shell=bash

# -> stdout "<patch>\t<tar>\t<count>" ; 0 / 2 / 3
fa_wip_capture() {
  local dest label root patch tar_p tar_list count
  [ $# -eq 2 ] || return 2
  dest=$1
  label=$2
  root=$(fa_repo_root) || return 1
  mkdir -p "$dest" 2>/dev/null || return 3
  [ -w "$dest" ] || return 3

  patch="$dest/$label.wip.patch"
  tar_p="$dest/$label.untracked.tar"
  tar_list="$dest/$label.untracked.list"

  git -C "$root" diff HEAD > "$patch" 2>/dev/null || return 1
  git -C "$root" ls-files -o --exclude-standard > "$tar_list" 2>/dev/null || return 1

  count=$(wc -l < "$tar_list" 2>/dev/null | tr -d '[:space:]')
  [ -n "$count" ] || count=0

  # 空清单也要产出合法的 tar（实测 tar -cf x.tar -T <空文件> 可用），
  # 否则还原路径上要到处判空。
  ( cd "$root" && tar -cf "$tar_p" -T "$tar_list" ) >/dev/null 2>&1 || return 1

  printf '%s\t%s\t%s\n' "$patch" "$tar_p" "$count"
  return 0
}

# 还原 patch + untracked 到 target_repo。
# 还原后的改动一律是未 staged 状态 —— 备份的目的是内容不丢，不是复刻 index。
# 0 / 1 / 2
fa_wip_restore() {
  local dest label repo patch tar_p
  [ $# -eq 3 ] || return 2
  dest=$1
  label=$2
  repo=$3
  [ -d "$repo" ] || return 1
  patch="$dest/$label.wip.patch"
  tar_p="$dest/$label.untracked.tar"

  if [ -s "$patch" ]; then
    git -C "$repo" apply --whitespace=nowarn "$patch" >/dev/null 2>&1 || return 1
  fi
  if [ -f "$tar_p" ]; then
    ( cd "$repo" && tar -xf "$tar_p" ) >/dev/null 2>&1 || return 1
  fi
  return 0
}
