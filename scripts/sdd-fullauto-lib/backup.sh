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
  # 成功即清场。演练的落点由调用方给，而三个调用方给的都是 **tier 目录之内**
  # （prepare: <tier>/drill、preflight: <tier>/pf-drill）—— 留着它就等于在 tier 里
  # 多出一份完整拷贝，而且是永久的（实测：一次演练把 tier 从 58 880 KB 抬到
  # 117 776 KB）。本机 C:/D: 长期在 96–98%，翻倍的备份是实打实的代价。
  # **失败时保留现场**：那时的克隆是诊断材料（成因也已经由 _fa_drill_note 说出来了）。
  # 只删我们自己建的那一层（$tmpdir/drill），调用方给的暂存目录一律不动。
  rm -rf "$tmpdir/drill" 2>/dev/null
  printf '%s\n' "$got"
  return 0
}

# 演练失败的原因必须到人眼前：静默返回 6 会让"镜像压根克隆不动"与"克隆得动但 HEAD
# 不对"长得一模一样，而两者的处置完全不同。前缀与 common.sh 的 fa_warn 同形
# （backup.sh 不 source common.sh，所以不复用它）。
_fa_drill_note() { printf '[sdd-fullauto] mirror drill: %s\n' "$*" >&2; }

# 镜像恢复演练：bare 镜像 → clone 出真实的树 → fsck --full → HEAD 与期望值比对。
# 成功时打印复原出来的 HEAD sha。0 / 2 / 6
#
# 为什么镜像必须单独演练（2026-09-22 本机实测）：`git init --bare` 把 HEAD 写在
# init.defaultBranch 上（本机全局 = master），而被镜像的仓库分支常常是 main。
# `git push --mirror` 只创建 refs/heads/main，镜像的 HEAD 却指向一个**不存在**的
# refs/heads/master。此时：
#
#   $ git clone <mirror> out
#   warning: remote HEAD refers to nonexistent ref, unable to checkout
#   $ echo $?
#   0                      # 而 out/ 里只有 .git/，一棵空树
#
# 工具报告它做成了一件没做成的事 —— 正是本项目存在的理由所指的失效形态，而且它只会
# 在真正需要恢复的那天才翻开（镜像里装着整夜的提交，bundle 只是 prepare 时刻的旧快照）。
# 所以判据落在三件**可观测**的事上，缺一不可：
#   1) clone 得动；
#   2) 复原出来的 HEAD 等于期望值（空树的 HEAD 解析出来是字面量 "HEAD"，见 audit 注释）；
#   3) 工作树非空（只有 .git/ 的树不算恢复成功）。
# 第 3 条的已知边界：HEAD 的 tree 本身为空（一个没有任何文件的提交）时也会判 6 ——
# 那对本 harness 是无意义输入（没有已跟踪文件就没有可扫的密钥、没有可删的测试）。
fa_mirror_drill() {
  local mirror tmpdir want got bare err n
  [ $# -eq 3 ] || return 2
  mirror=$1
  tmpdir=$2
  want=$3
  [ -n "$mirror" ] || return 2
  [ -n "$want" ] || return 2
  [ -d "$mirror" ] || { _fa_drill_note "not a directory: $mirror"; return 6; }
  bare=$(git -C "$mirror" rev-parse --is-bare-repository 2>/dev/null)
  if [ "$bare" != "true" ]; then
    _fa_drill_note "not a bare repository (rev-parse --is-bare-repository=[$bare]): $mirror"
    return 6
  fi
  mkdir -p "$tmpdir" 2>/dev/null || {
    _fa_drill_note "cannot create the scratch dir: $tmpdir"
    return 6
  }
  rm -rf "$tmpdir/drill" 2>/dev/null
  if ! err=$(git clone --quiet "$mirror" "$tmpdir/drill" 2>&1); then
    _fa_drill_note "clone FAILED: git said: ${err:-<no output>}"
    return 6
  fi
  if ! git -C "$tmpdir/drill" fsck --full >/dev/null 2>&1; then
    _fa_drill_note "the clone does not pass fsck --full"
    return 6
  fi
  # 解析不出 HEAD（坏 refs、空仓库）与"HEAD 解析成别的提交"分开报：前者是"镜像不能
  # 用"，后者是"镜像落后"。这里的判据是前者，落后的判决归 mirror-synced。
  if ! got=$(git -C "$tmpdir/drill" rev-parse --verify --quiet HEAD 2>/dev/null); then
    _fa_drill_note "the clone has no resolvable HEAD — a clone of this mirror cannot produce a working tree"
    return 6
  fi
  if [ "$got" != "$want" ]; then
    _fa_drill_note "restored HEAD [$got] does not match the expected [$want]"
    return 6
  fi
  n=$( cd "$tmpdir/drill" 2>/dev/null && ls -A 2>/dev/null | grep -c -vx '.git' ) || n=0
  case "$n" in ''|*[!0-9]*) n=0 ;; esac
  if [ "$n" -eq 0 ]; then
    _fa_drill_note "the clone checked out an EMPTY working tree (only .git/) — the mirror's HEAD points at a ref that does not exist; git prints 'remote HEAD refers to nonexistent ref' and still exits 0"
    return 6
  fi
  # 成功即清场，理由与 fa_backup_drill 同（调用方给的落点在 tier 目录之内）。
  rm -rf "$tmpdir/drill" 2>/dev/null
  printf '%s\n' "$got"
  return 0
}

# 廉价可恢复性探测：clone + fsck --full + 工作树非空，**不比对 HEAD**。
# 成功时打印复原出来的 HEAD sha。0 / 2 / 6
#
# 与 fa_backup_drill 的分工：drill 回答"这份备份是不是**你要的那一份**"（HEAD 与期望
# 值相符），只能由 prepare/preflight 在"树还没动"的时刻问；probe 回答"这份**文件**还能
# 不能恢复"，整夜之后仍然可问 —— bundle 停在 prepare 时刻，与当天的 HEAD 本来就不该
# 相等，所以 audit 里绝不能拿 HEAD 去比。audit 此前**什么都没有**：`bundle-fresh` 只看
# mtime，于是一个被截断、被写坏、或者只是被 `touch` 过的 bundle 照样"新鲜"到早上。
fa_backup_probe() {
  local bundle tmpdir got err n
  [ $# -eq 2 ] || return 2
  bundle=$1
  tmpdir=$2
  [ -f "$bundle" ] || return 6
  mkdir -p "$tmpdir" 2>/dev/null || return 6
  rm -rf "$tmpdir/probe" 2>/dev/null
  if ! err=$(git clone --quiet "$bundle" "$tmpdir/probe" 2>&1); then
    _fa_drill_note "bundle probe: clone FAILED for ${bundle##*/}: ${err:-<no output>}"
    return 6
  fi
  git -C "$tmpdir/probe" fsck --full >/dev/null 2>&1 || {
    _fa_drill_note "bundle probe: the clone does not pass fsck --full: ${bundle##*/}"
    return 6
  }
  got=$(git -C "$tmpdir/probe" rev-parse --verify --quiet HEAD 2>/dev/null) || {
    _fa_drill_note "bundle probe: the clone has no resolvable HEAD: ${bundle##*/}"
    return 6
  }
  n=$( cd "$tmpdir/probe" 2>/dev/null && ls -A 2>/dev/null | grep -c -vx '.git' ) || n=0
  case "$n" in ''|*[!0-9]*) n=0 ;; esac
  if [ "$n" -eq 0 ]; then
    _fa_drill_note "bundle probe: the clone checked out an EMPTY working tree: ${bundle##*/}"
    return 6
  fi
  # 成功即清场。audit 每天早上都会探一次，落点是 <tier2>/probe（tier 目录之内）：
  # 不删就是每天在 tier 里留一份完整拷贝。与 fa_backup_drill 同一裁决。
  rm -rf "$tmpdir/probe" 2>/dev/null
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
#
# **未来的 mtime 一律判 7（= 没有可用的 bundle），并明说原因。** 这不是精度问题而是
# 极性错误（T2，2026-09-22 实测 −103377768）：新鲜度判据是
# `[ "$age" -lt "$max_age" ]`，它对负数**恒真**，于是"备份来自未来"这一状态会让
# **应当失败的闸门通过**。闸门在这里宁可红：一个 mtime 在未来的文件，要么是伪造
# （`touch -t 203001010000` 一行就能把过期 bundle 变"新鲜"），要么是时钟跳变 ——
# 两种都不该被读成"备份是新鲜的"。
# 负值不进 stdout（只留诊断）：调用方拿到一个负数再自己比，正是这一次要根除的形态。
fa_backup_age() {
  local latest now mtime age
  [ $# -eq 1 ] || return 2
  latest=$(fa_backup_latest "$1") || return 7
  now=$(date +%s)
  mtime=$(stat -c %Y "$latest" 2>/dev/null) \
    || mtime=$(stat -f %m "$latest" 2>/dev/null) \
    || return 7
  case "$now" in ''|*[!0-9]*) return 7 ;; esac
  case "$mtime" in ''|*[!0-9]*) return 7 ;; esac
  age=$((now - mtime))
  if [ "$age" -lt 0 ]; then
    if command -v fa_warn >/dev/null 2>&1; then
      fa_warn "newest bundle has a timestamp in the FUTURE (mtime $mtime > now $now, age ${age}s): $latest — refusing to call it fresh"
    fi
    return 7
  fi
  printf '%s\n' "$age"
  return 0
}
