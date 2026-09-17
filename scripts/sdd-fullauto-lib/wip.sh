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
#
# `--binary` is MANDATORY on the diff (B-1, measured): without it a modified
# binary is recorded as a textual "Binary files ... differ" placeholder instead
# of its payload, so the patch cannot apply at restore time — and because a
# patch is all-or-nothing, every TEXT change in the same snapshot is lost with
# it. Capture still returned 0 in that state: a snapshot that looked healthy
# until the moment it was needed. `git apply` needs no matching flag (measured
# on git 2.55: a GIT binary patch section applies as-is).
#
# Reporting contract: `fa_wip_capture` prints data to stdout (see below) and
# nothing to stderr on success; `fa_wip_restore` keeps stdout free and reports
# every outcome it has to talk about on stderr via fa_log/fa_warn.
# shellcheck shell=bash

# label 白名单（B-4）。label 是 <dest>/<label>.wip.patch 这类路径的组成部分，不校验时
# `label="../victim"` 会拼出 $dest **之外**的路径并把它截断（实测：rc=0，$dest 外的
# 哨兵文件被 patch 内容覆盖）。规则与 backup.sh 同一套：空 / . / .. / 含
# [A-Za-z0-9._-] 之外的字符一律拒绝。
# 刻意定义在本文件内而不是调用 common.sh 的共享实现：Task 1 正在加共享 helper，
# "收敛成共享 fa_label_ok" 已登记为 deferred，本文件不依赖它。
fa_wip_label_ok() {
  case "$1" in
    ''|.|..) return 1 ;;
    *[!A-Za-z0-9._-]*) return 1 ;;
  esac
  return 0
}

# -> stdout "<patch>\t<tar>\t<count>" ; 0 / 2 / 3
fa_wip_capture() {
  local dest label root patch tar_p tar_list count
  [ $# -eq 2 ] || return 2
  dest=$1
  label=$2
  fa_wip_label_ok "$label" || return 2
  root=$(fa_repo_root) || return 1
  mkdir -p "$dest" 2>/dev/null || return 3
  [ -w "$dest" ] || return 3

  patch="$dest/$label.wip.patch"
  tar_p="$dest/$label.untracked.tar"
  tar_list="$dest/$label.untracked.list"

  git -C "$root" diff --binary HEAD > "$patch" 2>/dev/null || return 1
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
#
# 还原后的改动一律是未 staged 状态 —— 备份的目的是内容不丢，不是复刻 index。
#
# 两半是**独立**的（B-5）：patch 冲突不得连带丢掉 untracked tar —— 两边都尝试，
# 各自报告结果，任一半真失败才 rc=1。"能救回来的先救回来"。
#
# untracked 走侧舱解包（B-3）：tar 只解到 $dest 下的临时目录，再由我们逐个搬回目标，
# **目标已存在的一律不动**并逐条告警。这是恢复工具，不是"用旧快照覆盖你更新的工作"
# 的工具；被跳过的成员内容仍完整留在 tar 里，随时可取回。判定只看"目标是否存在"
# （不比较 mtime）：同名文件存在即让位给用户当前的版本。
#
# B-2: 目标必须是仓库**根**。传子目录时根级文件会被静默跳过、untracked 会落到错误
# 位置，却仍返回 0 —— 半途而废比直接拒绝更危险，故显式拒绝并给出诊断。
# 0 / 1 / 2
fa_wip_restore() {
  local dest label repo patch tar_p stage scratch member
  local n_restored n_skipped rc_half got_root want_root
  [ $# -eq 3 ] || return 2
  dest=$1
  label=$2
  repo=$3
  fa_wip_label_ok "$label" || return 2
  [ -d "$repo" ] || return 1

  # 两侧都经 cd + pwd -P 归一化后再比，避免 C:/ vs /c/ 这类字符串不等（G5/N-4）。
  got_root=$( cd "$repo" && fa_repo_root ) || {
    fa_warn "restore target is not inside a git repo: $repo"
    return 1
  }
  want_root=$( cd "$repo" && pwd -P ) || return 1
  [ "$got_root" = "$want_root" ] || {
    fa_warn "restore target must be the repo root: $repo resolves to $want_root, but this repo's root is $got_root"
    return 1
  }

  patch="$dest/$label.wip.patch"
  tar_p="$dest/$label.untracked.tar"
  rc_half=0

  # ---- 第一半：已跟踪改动 ----
  if [ -s "$patch" ]; then
    if git -C "$repo" apply --whitespace=nowarn --binary "$patch" >/dev/null 2>&1; then
      fa_log "restored tracked changes: $patch"
    else
      fa_warn "patch did NOT apply, tracked changes NOT restored: $patch"
      rc_half=1
    fi
  fi

  # ---- 第二半：untracked（无论第一半成败都尝试，B-5）----
  if [ -f "$tar_p" ]; then
    stage="$dest/.$label.stage"
    scratch="$dest/.$label.members"
    rm -rf "$stage" 2>/dev/null
    rm -f "$scratch" 2>/dev/null
    if ! mkdir -p "$stage" 2>/dev/null; then
      fa_warn "untracked NOT restored: cannot create staging dir $stage"
      rc_half=1
    elif ! tar -xf "$tar_p" -C "$stage" >/dev/null 2>&1; then
      fa_warn "untracked NOT restored: tar could not be unpacked: $tar_p"
      rc_half=1
    elif ! tar -tf "$tar_p" > "$scratch" 2>/dev/null; then
      fa_warn "untracked NOT restored: cannot list members of $tar_p"
      rc_half=1
    else
      n_restored=0
      n_skipped=0
      while IFS= read -r member; do
        [ -n "$member" ] || continue
        case "$member" in
          */) continue ;;                               # 目录成员：git ls-files 不产，纯防御
          /*|..|../*|*/../*|*/..)                       # 路径穿越：绝不搬出目标之外
            fa_warn "refused unsafe tar member (path escapes target): $member"
            rc_half=1
            continue
            ;;
        esac
        if [ -e "$repo/$member" ]; then
          n_skipped=$((n_skipped + 1))
          fa_warn "left alone, your copy kept (target already exists): $member"
          continue
        fi
        mkdir -p "$repo/$(dirname "$member")" 2>/dev/null
        if mv "$stage/$member" "$repo/$member" 2>/dev/null; then
          n_restored=$((n_restored + 1))
        else
          fa_warn "could not put restored file back in place: $member"
          rc_half=1
        fi
      done < "$scratch"
      fa_log "untracked: restored $n_restored, left $n_skipped alone (left-alone copies remain inside $tar_p)"
    fi
    rm -rf "$stage" 2>/dev/null
    rm -f "$scratch" 2>/dev/null
  fi

  return "$rc_half"
}
