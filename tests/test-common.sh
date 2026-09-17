#!/usr/bin/env bash
# Tests for scripts/sdd-fullauto-lib/common.sh
set -uo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=tests/lib.sh
. "$here/lib.sh"
# shellcheck source=scripts/sdd-fullauto-lib/common.sh
. "$here/../scripts/sdd-fullauto-lib/common.sh"
trap fa_cleanup EXIT

repo=$(make_tmp_repo)
plain=$(fa_tmp)

# ---------- fa_repo_root ----------
t_begin "fa_repo_root: 仓库根返回归一化路径"
out=$( cd "$repo" && fa_repo_root ); rc=$?
assert_exit 0 "$rc"
assert_eq "$out" "$repo"

t_begin "fa_repo_root: 子目录仍返回仓库根"
mkdir -p "$repo/sub/deep"
out=$( cd "$repo/sub/deep" && fa_repo_root ); rc=$?
assert_exit 0 "$rc"
assert_eq "$out" "$repo"

t_begin "fa_repo_root: 非 git 目录 exit 1"
out=$( cd "$plain" && fa_repo_root 2>/dev/null ); rc=$?
assert_exit 1 "$rc"

t_begin "fa_repo_root: 返回值不得含冒号（G5/N-4 回归护栏）"
out=$( cd "$repo" && fa_repo_root )
assert_not_contains "$out" ":"

# ---------- fa_repo_name ----------
t_begin "fa_repo_name: 返回仓库目录名"
out=$( cd "$repo" && fa_repo_name ); rc=$?
assert_exit 0 "$rc"
assert_eq "$out" "$(basename "$repo")"

# ---------- tier 解析 ----------
t_begin "fa_tier1_dir: 基目录不存在时 exit 1"
out=$( cd "$repo" && SDD_FULLAUTO_TIER1="$plain/nope" fa_tier1_dir 2>/dev/null ); rc=$?
assert_exit 1 "$rc"

t_begin "fa_tier1_dir: 基目录存在时返回 <base>/<repo>"
mkdir -p "$plain/offdrive"
out=$( cd "$repo" && SDD_FULLAUTO_TIER1="$plain/offdrive" fa_tier1_dir ); rc=$?
assert_exit 0 "$rc"
assert_eq "$out" "$plain/offdrive/$(basename "$repo")"

t_begin "fa_tier2_dir: 恒返回路径（叶目录可尚不存在）"
out=$( cd "$repo" && SDD_FULLAUTO_TIER2="$plain/fallback" fa_tier2_dir ); rc=$?
assert_exit 0 "$rc"
assert_eq "$out" "$plain/fallback/$(basename "$repo")"

t_begin "fa_tiers: 仅 tier2 可用时输出一行"
out=$( cd "$repo" && SDD_FULLAUTO_TIER1="$plain/nope" SDD_FULLAUTO_TIER2="$plain/fb" fa_tiers )
assert_eq "$out" "$plain/fb/$(basename "$repo")"

t_begin "fa_tiers: 两 tier 可用时 tier1 在前"
mkdir -p "$plain/od"
out=$( cd "$repo" && SDD_FULLAUTO_TIER1="$plain/od" SDD_FULLAUTO_TIER2="$plain/fb" fa_tiers | tr '\n' ' ' )
assert_eq "$out" "$plain/od/$(basename "$repo") $plain/fb/$(basename "$repo") "

# ---------- fa_tier_ensure ----------
t_begin "fa_tier_ensure: 新建目录并写 .repo-root"
tgt="$plain/ensure1"
( cd "$repo" && fa_tier_ensure "$tgt" ); rc=$?
assert_exit 0 "$rc"
assert_file "$tgt/.repo-root"
assert_eq "$(cat "$tgt/.repo-root")" "$repo"

t_begin "fa_tier_ensure: 同仓库重复调用幂等"
( cd "$repo" && fa_tier_ensure "$tgt" ); rc=$?
assert_exit 0 "$rc"

t_begin "fa_tier_ensure: 目录已属于别的仓库时 exit 3"
other=$(make_tmp_repo)
printf '%s\n' "$other" > "$tgt/.repo-root"
( cd "$repo" && fa_tier_ensure "$tgt" 2>/dev/null ); rc=$?
assert_exit 3 "$rc"

t_begin "fa_tier_ensure: 拒绝工作区内的备份目录（自造泄露护栏，SPEC §3 D1）"
( cd "$repo" && fa_tier_ensure "$repo/inside" 2>/dev/null ); rc=$?
assert_exit 3 "$rc"
assert_no_file "$repo/inside/.repo-root"

t_begin "fa_tier_ensure: 拒绝工作区子目录（同护栏，嵌套路径）"
mkdir -p "$repo/deep"
( cd "$repo" && fa_tier_ensure "$repo/deep/backups" 2>/dev/null ); rc=$?
assert_exit 3 "$rc"

t_summary
