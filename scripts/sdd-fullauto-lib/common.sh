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

# 渲染 hook 模板：把 __SDD_LIB_DIR__ 换成真实库目录，逐行写出去。
#
# 只走"匹配"，不走"替换串"。两个都实测过的坑：
#  * sed 的替换串里 `&` = 整个匹配文本，`|` 会顶掉分隔符。库路径含 `&` 时实测渲染出
#    lib="/d/has__SDD_LIB_DIR__x" —— 占位符被塞了回去，rc=0、无任何诊断。装出来的
#    hook 指向不存在的目录：pre-push 从此拒绝每一次推送，post-commit 静默停止镜像。
#  * bash 的 ${line//pat/repl} **同样如此**：patsub_replacement 自 bash 5.2 起默认
#    开启（本机 bash 5.3.15 实测 `&` → 匹配文本）。"改用 bash 替换"并不等于修好。
# 下面只用 ${var%%pat*} 与 ${var#*pat}：元字符只出现在**模式侧**，结果侧是纯粹的
# 变量拼接，没有任何解释通道，任何路径都原样落地。
#
# **全项目只有这一份实现。** prepare 用它装 hook，preflight 与 audit 用它渲染出"现在
# 应该长什么样"再与磁盘上的比对 —— 三处必须是同一个算法，否则校验会把**渲染自己的
# 错误**报成"hook 被篡改"，而那种假红会让人去改一个本来是对的 hook。
fa_render_hook() {
  local tpl=$1 libdir=$2 line rest out
  [ $# -eq 2 ] || return 2
  [ -r "$tpl" ] || return 1
  # 末行无换行也要处理：read 在 EOF 且无分隔符时返回非零，`|| [ -n "$line" ]` 把它接住。
  while IFS= read -r line || [ -n "$line" ]; do
    rest=$line
    out=""
    while case "$rest" in *__SDD_LIB_DIR__*) true ;; *) false ;; esac; do
      out="$out${rest%%__SDD_LIB_DIR__*}$libdir"
      rest=${rest#*__SDD_LIB_DIR__}
    done
    printf '%s\n' "$out$rest"
  done < "$tpl" || return 1
}

# 已安装的两个 hook 与"现在渲染出来的模板"逐字节比对。这是唯一能发现 hook 被篡改
# （包括 AI 自己顺手改掉）的判据 —— 篡改过的 hook 照样存在、照样可执行、照样能被
# `hook-post-commit` 那种"文件在不在"的检查放行。
# 措辞只声明"那两个**文件**与模板一致"，不声明"hook 是活的"：core.hooksPath 一旦被
# 设成别处，git 完全不看 .git/hooks，文件再正确也不会跑 —— 那一半由 fa_hooks_path_state
# 独立负责，两个判据都不替对方打包票。
# -> stdout 空 = 一致；否则以空格分隔的 "<hook>(<原因>)"；rc 0 / 1（有差异）/ 2
fa_hook_integrity() {
  local hdir=$1 libdir=$2 tpldir=$3 tmpf="" h tpl inst rc out=""
  [ $# -eq 3 ] || return 2
  tmpf=$(mktemp 2>/dev/null) || { printf ' all(no-temp-file)'; return 1; }
  for h in post-commit pre-push; do
    tpl="$tpldir/$h"
    inst="$hdir/$h"
    if [ ! -f "$tpl" ]; then out="$out $h(template-missing)"; continue; fi
    if [ ! -f "$inst" ]; then out="$out $h(not-installed)"; continue; fi
    if ! fa_render_hook "$tpl" "$libdir" > "$tmpf" 2>/dev/null; then
      out="$out $h(render-failed)"
      continue
    fi
    diff -q "$tmpf" "$inst" >/dev/null 2>&1
    rc=$?
    case "$rc" in
      0) ;;
      1) out="$out $h(MODIFIED)" ;;
      *) out="$out $h(cannot-compare rc=$rc)" ;;
    esac
  done
  rm -f "$tmpf" 2>/dev/null
  printf '%s' "$out"
  [ -z "$out" ] && return 0
  return 1
}

# core.hooksPath 的实际状态。git 一旦有它就**完全不看** .git/hooks：装在里面的两个
# hook 会集体失效（不镜像、不扫密钥），而"文件在不在/内容对不对/可不可执行"三条检查
# 照样全绿 —— 本项目反复出现的失败形状：全绿，但什么都没在跑。
#
# **判据是"unset 才算默认"，不是"空值算默认"。** 这两个状态 git 分得很清：
#   * unset（`git config --get` 退出 1）→ git 用 $GIT_DIR/hooks，安全，pass；
#   * **空串**（rc=0、stdout 为空）→ git 认为这个键**设置了**，整个 $GIT_DIR/hooks 被
#     忽略。实测：probe post-commit 在 core.hooksPath='' 下一次也没跑（marker 0 字节），
#     同一份仓库 --unset 之后立刻就跑（3 字节）。空串恰恰是"重置"这个键时最常见的
#     落点（脚本、GUI、`git config core.hooksPath ""`），所以它最该拦，不是最该放行。
#   * 空白、别的目录、不存在的路径、相对路径 —— 一律 FAIL，除非它确实解析到本仓库
#     的 .git/hooks。
# 详情行必须如实说**找到了什么**：值在就不能说 "unset"。
# -> stdout 详情（rc 0 给 OK 行、rc 1 给 FAIL 行）；0 / 1 / 2
fa_hooks_path_state() {
  local root=$1 hp hp_rc hp_norm default_norm
  [ $# -eq 1 ] || return 2
  hp=$(git -C "$root" config --get core.hooksPath 2>/dev/null); hp_rc=$?
  if [ "$hp_rc" -eq 1 ]; then
    printf 'core.hooksPath is unset — .git/hooks is in force'
    return 0
  fi
  if [ "$hp_rc" -ne 0 ]; then
    # 读配置本身失败（配置损坏、权限…）：不能假装它没设 —— 失败关闭。
    printf 'cannot read core.hooksPath (git config rc=%s) — refusing to assume it is unset' "$hp_rc"
    return 1
  fi
  if [ -z "$hp" ]; then
    printf 'core.hooksPath is set to an EMPTY value — git ignores .git/hooks entirely, so both installed hooks are INERT (unset it to restore them)'
    return 1
  fi
  # 两侧都归一化后再比：本机 MSYS 会把传给原生 git 的 POSIX 路径翻成 C:/...，配置里存
  # 的是哪一种写法取决于谁写的它，字符串直接比会假红（remote URL 同此）。归一化从仓库
  # 根起算 —— git 解析相对值的口径就是工作区根。
  hp_norm=$( cd "$root" 2>/dev/null && cd "$hp" 2>/dev/null && pwd -P 2>/dev/null )
  default_norm=$( cd "$root/.git/hooks" 2>/dev/null && pwd -P 2>/dev/null )
  if [ -n "$hp_norm" ] && [ "$hp_norm" = "$default_norm" ]; then
    printf "core.hooksPath='%s' resolves to this repo's .git/hooks — accepted" "$hp"
    return 0
  fi
  if [ -z "$hp_norm" ]; then
    printf "core.hooksPath='%s' does not resolve to a directory — the installed hooks are INERT" "$hp"
    return 1
  fi
  printf "core.hooksPath='%s' is not this repo's .git/hooks ('%s') — the installed hooks are INERT" "$hp" "$default_norm"
  return 1
}

# origin 的 push URL 状态。上游可推 = 整夜成果可能被推到公开上游，所以那是 FAIL。
# "origin 不存在 = 没有上游 = 没有可污染的东西"是 pass，但**详情必须说清**，否则读者
# 会以为这一项漏检了。没有 push URL 的 origin 同理：目标已经达成（prepare 对同一形态
# 也只 warn），只是没有原值可存档 —— 判 pass 并说明。
# -> stdout 详情（rc 0 给 OK 行、rc 1 给 FAIL 行）；0 / 1 / 2
fa_origin_push_state() {
  local root=$1 op op_rc
  [ $# -eq 1 ] || return 2
  # `--push` 而不是默认（fetch）URL：`url.<base>.pushInsteadOf` 会把 push 重定向到
  # 别处，而"能不能推上游"问的正是**实际生效**的那一个。
  op=$(git -C "$root" remote get-url --push origin 2>/dev/null); op_rc=$?
  if [ "$op_rc" -ne 0 ]; then
    printf 'no origin remote (nothing to pollute)'
    return 0
  fi
  if [ "$op" = "DISABLED" ]; then
    printf 'origin push URL is DISABLED'
    return 0
  fi
  if [ -z "$op" ]; then
    printf 'origin exists but has no push URL — nothing can be pushed upstream'
    return 0
  fi
  printf 'origin push URL is live: %s' "$op"
  return 1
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
