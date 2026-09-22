#!/usr/bin/env bash
# Capture and restore uncommitted work for SDD --fullauto.
#
# Why this exists: a bundle only carries committed history. A fullauto session
# that starts on top of uncommitted work, and then loses that work to a bad
# `git checkout`/`reset --hard`, has no recovery path. This module is it.
#
# `git diff HEAD` covers staged AND unstaged changes to tracked files
# (measured). Untracked files are not in any diff, so they are listed with
# `git ls-files -o -z --exclude-standard` and packed with tar. We deliberately
# do NOT use `git add -N` to fold untracked files into the diff — that would
# mutate the user's index, which is beyond this tool's authority.
#
# The untracked list is NUL-delimited from git to tar, and that is load-bearing
# rather than stylistic (T3-1, measured): with git's *default*
# `core.quotePath=true`, `git ls-files -o` without `-z` C-quotes every name that
# is not plain ASCII — `密钥文件.txt` comes back as `"\345\257\206..."`, a path
# that exists on no disk. tar then fails on the whole list, and capture used to
# return 1 with an empty stderr: a single CJK-named file silently killed the
# entire snapshot. Only machines that have opted out (this one has
# `core.quotePath=false` globally) hid it.
#
# The restore half had the same disease from the other end: `tar -tf` escapes
# non-printable / high bytes when the locale makes them unprintable (measured:
# `LC_ALL=C tar -tf` prints that same `\345\257\206` for a CJK member), so the
# member name would not match anything on disk. Restore therefore enumerates
# the *unpacked* files with `find . ! -type d -print0` and never trusts tar's
# listing; that is NUL-delimited too, so names holding a newline stay one name.
#
# Convention: `<label>.untracked.list` holds raw `git ls-files -z` records — one
# name per NUL, trailing NUL included — and the printed count is the number of
# NUL bytes, not of lines (`wc -l` counts no records at all in that file).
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
  # `-z`：名字逐字节落盘，不受 core.quotePath 与语言环境影响（见文件头 T3-1）。
  git -C "$root" ls-files -o -z --exclude-standard > "$tar_list" 2>/dev/null || return 1

  # 清单是 NUL 记录而不是行：`wc -l` 在这份文件上恒为 0（无换行可数），
  # 数 NUL 字节才是记录数 —— git -z 给每条记录都补尾 NUL，最后一条也是。
  count=$(tr -cd '\000' < "$tar_list" 2>/dev/null | wc -c | tr -d '[:space:]')
  [ -n "$count" ] || count=0

  # 空清单也要产出合法的 tar（实测 tar --null -cf x.tar -T <空文件> 可用），
  # 否则还原路径上要到处判空。
  # `--null` 让 tar 按 NUL 读清单（并隐含 --verbatim-files-from）。
  # 失败必须出声：把 tar 的失败整个吞掉正是 T3-1 里"快照静默挂掉"的另一半。
  ( cd "$root" && tar --null -cf "$tar_p" -T "$tar_list" ) >/dev/null 2>&1 \
    || { fa_warn "untracked list could not be packed (tar failed): $tar_list"; return 1; }

  printf '%s\t%s\t%s\n' "$patch" "$tar_p" "$count"
  return 0
}

# 把仓库内一个（很可能被 gitignore 的）目录打进 <dest>/<label>.<name>.tar。
#
# 存在的理由见 prepare 的第 5b 步：bundle 只装已提交历史，`git ls-files -o
# --exclude-standard` 看不见被忽略的路径，`git status -uall` 也不报它们 —— SDD 工作目录
# （`.superpowers/`，本仓库是 `.superpowers/sdd/.gitignore` 里一行 `*`）在每一层都是
# 隐形的，而 `parked.md` 正是这整套机制把人接回来的那条通道。
#
# 成员名是**仓库相对**路径（`-C "$root"` + 相对 srcdir 收集），所以还原有确定落位：
#   mkdir -p /tmp/sdd-recover && tar -xf '<tar>' -C /tmp/sdd-recover
# 刻意**不**在还原路径上自动覆盖：那是恢复工具，不是"用旧快照盖掉你更新的工作"的工具。
#
# srcdir 不在仓库内 → 2（用法错）：成员名一旦不是仓库相对的，"还原到哪"就没有答案。
# srcdir 解析后就是仓库根、或里面还有 .git → 2：那是"把整个仓库打进备份"，不是快照工作目录。
# srcdir 不存在 → 0 且 stdout 为空行 + 一条 fa_warn（"这一类东西没有"不是错误，但也不能
#   与"你配的目录打错了"长得一模一样 —— 后者意味着什么都没快照）。
# -> stdout tar 路径（或空行）；0 / 1 / 2 / 3
fa_wip_pack_dir() {
  local dest label srcdir name root rel tar_p sres rres
  [ $# -eq 4 ] || return 2
  dest=$1
  label=$2
  srcdir=$3
  name=$4
  fa_wip_label_ok "$label" || return 2
  case "$name" in
    ''|.|..) return 2 ;;
    *[!A-Za-z0-9._-]*) return 2 ;;
  esac
  # 目录不存在 = 这个仓库没有 SDD 工作目录 = 没有东西会丢（空值进清单，契约不变）。
  # 但**不出声是不行的**：`SDD_FULLAUTO_STATE_DIR` 打错一个字母时，"这一类东西没有"与
  # "你配的那个目录没找到、什么都没快照"长得一模一样，而后者的代价是整份 SDD 工作目录
  # （`parked.md` 那条人机通道）不在备份里（2026-09-22 复评实测：设了但不存在 = 静默 no-op）。
  [ -d "$srcdir" ] || { fa_warn "state dir does not exist, nothing was snapshotted: $srcdir"; printf '\n'; return 0; }
  root=$(fa_repo_root) || return 1
  case "$srcdir" in
    "$root"/*) rel=${srcdir#"$root"/} ;;
    *) return 2 ;;
  esac
  # `SDD_FULLAUTO_STATE_DIR=./` 会拼出 "$root/./"，rel 解析成 "."，于是 tar 把**整个仓库**
  # 打进去（实测 47 个 .git/… 成员、无任何告警）：它不是"仓库根之外"，所以躲过了调用方
  # 那条白名单（那条只挡绝对路径与 `..`）。判据落在**解析后的落点**上，不在拼写上。
  sres=$( cd "$srcdir" 2>/dev/null && pwd -P ) || return 2
  rres=$( cd "$root" 2>/dev/null && pwd -P ) || return 1
  if [ "$(fa_path_fold "$sres")" = "$(fa_path_fold "$rres")" ]; then
    fa_warn "state dir resolves to the repository root — refusing to pack the whole repo: $srcdir"
    return 2
  fi
  case "$(fa_path_fold "$sres")" in
    "$(fa_path_fold "$rres")/.git"|"$(fa_path_fold "$rres")/.git"/*)
      fa_warn "state dir is inside this repo's .git — refusing to pack it: $srcdir"
      return 2
      ;;
  esac
  if [ -e "$sres/.git" ]; then
    fa_warn "state dir contains a .git — refusing to pack it: $srcdir"
    return 2
  fi
  mkdir -p "$dest" 2>/dev/null || return 3
  [ -w "$dest" ] || return 3
  tar_p="$dest/$label.$name.tar"
  rm -f "$tar_p" 2>/dev/null
  # 失败必须出声（与 fa_wip_capture 的 untracked tar 同一裁决：把 tar 的失败吞掉正是
  # "快照静默挂掉"的形态）。
  tar -C "$root" -cf "$tar_p" "$rel" >/dev/null 2>&1 \
    || { fa_warn "state dir could not be packed (tar failed): $srcdir"; return 1; }
  [ -s "$tar_p" ] || { fa_warn "state dir tar is empty: $tar_p"; return 1; }
  printf '%s\n' "$tar_p"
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
# 成员清单用 `find . ! -type d -print0` 从**解出来的文件**里枚举，不用 `tar -tf`：
# tar 的列表输出会随语言环境转义非 ASCII 名字（LC_ALL=C 时 密钥.txt 变 \345\...），
# 那样枚举出来的名字在磁盘上不存在。NUL 分隔同时让带换行的名字保持一条。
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
    elif ! ( cd "$stage" && find . ! -type d -print0 ) > "$scratch" 2>/dev/null; then
      fa_warn "untracked NOT restored: cannot enumerate the unpacked files in $stage"
      rc_half=1
    else
      n_restored=0
      n_skipped=0
      # NUL 分隔读（T3-1/T3-2）：名字里带换行也不会被劈成两条。
      while IFS= read -r -d '' member; do
        member=${member#./}
        [ -n "$member" ] || continue
        case "$member" in
          */) continue ;;                               # 目录成员：find -type d 已排除，纯防御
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
