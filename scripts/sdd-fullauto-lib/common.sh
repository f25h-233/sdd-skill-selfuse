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

# 该 tier 目录是否确为**本仓库**准备过（.repo-root 标记由 fa_tier_ensure 写入）。
# 同名仓库互相覆盖备份是静默的，而"bundle-fresh 在读另一个仓库的 tier 目录"尤其安静 ——
# 它照样能读到一份新鲜的 .bundle 并报 OK。0 / 1（1 含"目录不存在"与"标记是别人的"）/ 2
fa_tier_marker_ok() {
  local dir root actual
  [ $# -ge 1 ] && [ $# -le 2 ] || return 2
  dir=$1
  root=${2:-}
  [ -n "$dir" ] || return 1
  [ -f "$dir/.repo-root" ] || return 1
  actual=$(cat "$dir/.repo-root" 2>/dev/null)
  # 第二个参数（可选）= 调用方已经解析好的仓库根。调用方通常就在仓库里，但 G7 要求
  # 任何 cwd 都能用 —— 别让"从子目录调用"变成另一种答案。
  [ -n "$root" ] || root=$(fa_repo_root) || return 1
  [ "$actual" = "$root" ]
}

# ---------------------------------------------------------------------------
# 判据助手：preflight 与 audit 共用**同一份实现**。两个工具验的是同一块磁盘上的同一件
# 事，措辞与口径必须逐字一致 —— 否则同一天的两个工具会对同一份现场给出相反判决，而人
# 不知道信哪个（F8 实测：preflight 读 push URL、audit 读 fetch URL，一个合法配置
# `url.<base>.pushInsteadOf` 就能让两边结论相反）。
# 统一的返回约定：0 = 通过（stdout 是 OK 行的详情），1 = 不通过（stdout 是 FAIL 行的
# 详情），2 = 参数错。
# ---------------------------------------------------------------------------

# 一个 backup-tN 远端指向的东西**是不是一个真的镜像**。四问，缺一不可：
#   (a) 解析得成一个目录（远端指向不存在的路径 = 这条消息本身就是结论）；
#   (b) 不在工作区之内 —— 在工作区里的"镜像"会被 `git add -A` 一起提交并推出去；
#   (c) 就是本 tier 的 `<tier>/<repo>.git`（并且那个 tier 目录确为本仓库准备过）；
#   (d) 是 bare 仓库，且 HEAD 指向一个**存在**的 ref。
# 为什么必须问全：只比 sha 的版本实测被一句配置满足 ——
#   `git remote set-url backup-t2 <本仓库路径>` → `OK mirror-synced … (backup-t2=current)`、
#   audit exit 0，而磁盘上**根本没有镜像**。一个恰含那个 sha 的目录（clone、worktree、
#   fetch 中转）都能让它通过。
# (d) 的后半是 2026-09-22 实测的另一种形态：`git init --bare` 的 HEAD 指向
# init.defaultBranch（本机 = master），仓库分支是 main 时它指向一个不存在的 ref，
# `git clone` 只打一行 warning、**exit 0**、产出一棵只有 .git/ 的空树。
# -> stdout 空（通过）/ 原因（不通过）；0 / 1 / 2
fa_mirror_check() {
  local root rname url got want want_raw rn cmp bare hdr
  [ $# -eq 3 ] || return 2
  root=$1
  rname=$2
  url=$3
  case "$rname" in
    backup-t1|backup-t2) ;;
    *) printf 'unknown backup remote name: %s\n' "$rname"; return 1 ;;
  esac
  if [ -z "$url" ]; then
    printf '%s has no push URL — nothing would be mirrored\n' "$rname"
    return 1
  fi
  # (a) 归一化：git 交给我们的可能是 C:/… 形式（本机 MSYS 会把传给原生 git 的 POSIX
  # 路径翻成 Windows 形式），而 fa_tier*_dir 产出的是 /x/… 形式。字符串直比会假红。
  got=$( cd "$url" 2>/dev/null && pwd -P ) || got=""
  if [ -z "$got" ]; then
    printf '%s points at a path that is not a directory: %s\n' "$rname" "$url"
    return 1
  fi
  # (b) 工作区之内
  case "$got" in
    "$root"|"$root"/*)
      printf '%s lives INSIDE the working tree (%s) — that is the repository itself, not a backup\n' "$rname" "$got"
      return 1
      ;;
  esac
  # (c) 必须是本 tier 的 <tier>/<repo>.git，且 tier 目录确为本仓库准备过
  case "$rname" in
    backup-t1) want=$(fa_tier1_dir 2>/dev/null) || want="" ;;
    backup-t2) want=$(fa_tier2_dir 2>/dev/null) || want="" ;;
  esac
  if [ -z "$want" ]; then
    printf '%s: cannot derive the expected tier dir for %s\n' "$rname" "$rname"
    return 1
  fi
  if ! fa_tier_marker_ok "$want" "$root"; then
    printf '%s points into %s, which is not this repo'\''s tier dir (no matching .repo-root)\n' "$rname" "$want"
    return 1
  fi
  rn=$(fa_repo_name 2>/dev/null) || rn=""
  want_raw="${want%/}/$rn.git"
  cmp=$( cd "$want_raw" 2>/dev/null && pwd -P ) || cmp="$want_raw"
  if [ "$got" != "$cmp" ]; then
    printf '%s points at %s, not at this tier'\''s mirror %s\n' "$rname" "$got" "$cmp"
    return 1
  fi
  # (d) bare + HEAD 能解析
  bare=$(git -C "$got" rev-parse --is-bare-repository 2>/dev/null)
  if [ "$bare" != "true" ]; then
    printf '%s is not a bare repository (rev-parse --is-bare-repository=[%s])\n' "$rname" "$bare"
    return 1
  fi
  hdr=$(git -C "$got" symbolic-ref --quiet HEAD 2>/dev/null)
  if [ -z "$hdr" ]; then
    printf '%s has a detached HEAD (not a symbolic ref) — a clone of it cannot produce a working tree\n' "$rname"
    return 1
  fi
  if ! git -C "$got" rev-parse --verify --quiet "$hdr" >/dev/null 2>&1; then
    printf '%s has HEAD -> %s, which does not exist — git clone of it prints a warning, exits 0, and hands back an EMPTY working tree\n' "$rname" "$hdr"
    return 1
  fi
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
