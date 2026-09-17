#!/usr/bin/env bash
# Tests for scripts/sdd-fullauto-lib/wip.sh
set -uo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=tests/lib.sh
. "$here/lib.sh"
# shellcheck source=scripts/sdd-fullauto-lib/common.sh
. "$here/../scripts/sdd-fullauto-lib/common.sh"
# shellcheck source=scripts/sdd-fullauto-lib/wip.sh
. "$here/../scripts/sdd-fullauto-lib/wip.sh"
trap fa_cleanup EXIT

repo=$(make_tmp_repo)
dest=$(fa_tmp)

# ---------- 全干净 ----------
t_begin "fa_wip_capture: 干净工作区 count=0"
out=$( cd "$repo" && fa_wip_capture "$dest" "c1" ); rc=$?
assert_exit 0 "$rc"
assert_eq "$(printf '%s' "$out" | cut -f3)" "0"
assert_file "$dest/c1.wip.patch"
assert_file "$dest/c1.untracked.tar"

t_begin "fa_wip_capture: 干净工作区的 patch 为空文件"
if [ -s "$dest/c1.wip.patch" ]; then t_fail "patch should be empty"; else t_ok; fi

# ---------- 已跟踪改动 ----------
( cd "$repo" && printf 'changed\n' >> seed.txt ) >/dev/null 2>&1
( cd "$repo" && printf 'staged\n' > staged.txt && git add staged.txt ) >/dev/null 2>&1
( cd "$repo" && printf 'loose\n' > loose.txt ) >/dev/null 2>&1

t_begin "fa_wip_capture: 未 staged 的已跟踪改动进 patch"
out=$( cd "$repo" && fa_wip_capture "$dest" "c2" ); rc=$?
assert_exit 0 "$rc"
assert_contains "$(cat "$dest/c2.wip.patch")" "changed"

t_begin "fa_wip_capture: 已 staged 的新文件也进 patch"
assert_contains "$(cat "$dest/c2.wip.patch")" "staged"

t_begin "fa_wip_capture: 已 staged 的文件不算 untracked"
assert_eq "$(printf '%s' "$out" | cut -f3)" "1"

t_begin "fa_wip_capture: untracked 清单只含 loose.txt"
assert_eq "$(cat "$dest/c2.untracked.list")" "loose.txt"

t_begin "fa_wip_capture: tar 里确实包了 untracked 文件"
assert_contains "$(tar -tf "$dest/c2.untracked.tar" 2>/dev/null)" "loose.txt"

# ---------- 还原 ----------
t_begin "fa_wip_restore: 还原到干净 HEAD 后内容全部回来"
before=$(git -C "$repo" rev-parse HEAD)
( cd "$repo" && rm -f loose.txt && git checkout -- . && git reset -q --hard "$before" ) >/dev/null 2>&1
out=$( cd "$repo" && fa_wip_restore "$dest" "c2" "$repo" ); rc=$?
assert_exit 0 "$rc"
assert_contains "$(cat "$repo/seed.txt")" "changed"
assert_file "$repo/loose.txt"
assert_file "$repo/staged.txt"

t_begin "fa_wip_restore: 无可还原内容时仍是 0"
# 偏差记录（见 task-3-report.md）：brief 原文在此直接 capture，但上一个用例刚把
# seed.txt 改动 + loose.txt + staged.txt 还原回工作区 —— 树并不干净，c3 的 patch
# 非空，`git apply` 重放同一条 diff 实测恒 rc=1（apply2_rc=1），于是断言 0 必红。
# 用例名与断言要求的都是"无可还原内容"，故补上它缺的前置：先把树还原到 HEAD 并
# 清掉 untracked，让 c3 的 patch 与 tar 都是空的 —— 这正是 wip.sh 文件头注释点明
# 的"空清单也要产出合法 tar"那条路径。断言本身一字未动，仍是 assert_exit 0。
# （reset --hard 不会删掉"已 staged 的新文件"的工作区副本，实测 staged.txt 仍在，
#  故 clean 必须一起做。）
( cd "$repo" && git reset -q --hard HEAD && git clean -qfd ) >/dev/null 2>&1
clean_dest=$(fa_tmp)
( cd "$repo" && fa_wip_capture "$clean_dest" "c3" ) >/dev/null
out=$( cd "$repo" && fa_wip_restore "$clean_dest" "c3" "$repo" ); rc=$?
assert_exit 0 "$rc"

t_begin "fa_wip_restore: 目标目录不存在时 exit 1"
out=$( cd "$repo" && fa_wip_restore "$dest" "c2" "$dest/nope" 2>/dev/null ); rc=$?
assert_exit 1 "$rc"

t_begin "fa_wip_capture: 目标目录不可写时 exit 3"
# 可移植触发（controller 对 Dev-2 的裁决，见 report §Review fix）：把一个**普通文件**
# 当作 dest 的路径分量 —— `mkdir -p` 不能把文件当目录用，必然失败 → return 3。
# 旧 fixture（"$repo/../nope/x/y"）从未制造"不可写"：那条路径只是尚不存在，mkdir -p
# 连父目录一起建出来、[ -w ] 随即为真 → rc=0，且 Linux/macOS 上同样必红。
printf 'iamafile\n' > "$dest/regular_file"
out=$( cd "$repo" && fa_wip_capture "$dest/regular_file/sub" "cz" 2>/dev/null ); rc=$?
assert_exit 3 "$rc"

# ============================================================
# 复审第 2 轮（B-1 / B-2 / B-3 / B-4 / B-5）
# 每个用例自带前置（reset + clean），互不依赖、也不依赖上面用例留下的树状态。
# ============================================================

# ---------- B-1：一个改动的二进制不得毒化整份快照 ----------
t_begin "B-1: 二进制 + 文本改动同时还原（--binary 载荷，非占位符）"
( cd "$repo" && git reset -q --hard HEAD && git clean -qfd ) >/dev/null 2>&1
printf 'bin\000\001\002orig\n' > "$repo/bin.dat"
( cd "$repo" && git add bin.dat && git commit -qm bin ) >/dev/null 2>&1
printf 'bin\000\001\002CHANGED\n' > "$repo/bin.dat"
printf 'text-after-bin\n' >> "$repo/seed.txt"
bin_want=$(git -C "$repo" hash-object "$repo/bin.dat")
b1_dest=$(fa_tmp)
out=$( cd "$repo" && fa_wip_capture "$b1_dest" "cbin" ); rc=$?
assert_exit 0 "$rc"
# 载荷在、占位符不在 —— 这条断言就是 B-1 的机制本身
assert_contains "$(cat "$b1_dest/cbin.wip.patch")" "GIT binary patch"
assert_not_contains "$(cat "$b1_dest/cbin.wip.patch")" "Binary files"
( cd "$repo" && git checkout -- . ) >/dev/null 2>&1
out=$( cd "$repo" && fa_wip_restore "$b1_dest" "cbin" "$repo" 2>&1 ); rc=$?
assert_exit 0 "$rc"
# 二进制按**字节**比对（不能用 $(cat)：bash 变量存不下 NUL，会把两边都截断成一样）
assert_eq "$(git -C "$repo" hash-object "$repo/bin.dat")" "$bin_want"
# 关键：同一 patch 里的文本改动没被二进制连带拖死
assert_contains "$(cat "$repo/seed.txt")" "text-after-bin"

# ---------- B-4：label 白名单 ----------
t_begin "B-4: label ../victim 时 capture exit 2 且 $dest 外的哨兵原封不动"
printf 'sentinel\n' > "$dest/../victim.wip.patch"        # 穿越会打到 $dest 之外的这里
out=$( cd "$repo" && fa_wip_capture "$dest" "../victim" 2>/dev/null ); rc=$?
assert_exit 2 "$rc"
assert_eq "$(cat "$dest/../victim.wip.patch")" "sentinel"
assert_no_file "$dest/../victim.untracked.tar"
out=$( cd "$repo" && fa_wip_restore "$dest" "../victim" "$repo" 2>/dev/null ); rc=$?
assert_exit 2 "$rc"

t_begin "B-4: 空 / . / .. / 含斜杠 / 含反斜杠的 label 一律 exit 2"
for bad in '' '.' '..' 'a/b' 'a\b'; do
  out=$( cd "$repo" && fa_wip_capture "$dest" "$bad" 2>/dev/null ); rc=$?
  assert_exit 2 "$rc"
done
t_begin "B-4: 白名单内的正常 label 仍可用（正例）"
out=$( cd "$repo" && fa_wip_capture "$dest" "ok-1.2_3" 2>/dev/null ); rc=$?
assert_exit 0 "$rc"

# ---------- B-3：已有文件不被覆盖，且跳过被报告 ----------
t_begin "B-3: 目标已存在的 untracked 原样保留（并逐条报告），缺失的照常还原"
( cd "$repo" && git reset -q --hard HEAD && git clean -qfd ) >/dev/null 2>&1
( cd "$repo" && printf 'snapshot-copy\n' > keep_old.txt \
   && printf 'fresh-copy\n' > fresh_new.txt ) >/dev/null 2>&1
b3_dest=$(fa_tmp)
( cd "$repo" && fa_wip_capture "$b3_dest" "c3b" ) >/dev/null 2>&1
# 抹掉两个文件，再把 keep_old.txt 以"用户更新的内容"放回去
( cd "$repo" && rm -f keep_old.txt fresh_new.txt \
   && printf 'MY NEWER WORK\n' > keep_old.txt ) >/dev/null 2>&1
out=$( cd "$repo" && fa_wip_restore "$b3_dest" "c3b" "$repo" 2>&1 ); rc=$?
assert_exit 0 "$rc"
assert_eq "$(cat "$repo/keep_old.txt")" "MY NEWER WORK"          # 没被旧快照覆盖
assert_contains "$out" "left alone"                              # 且不是静默跳过
assert_contains "$out" "keep_old.txt"
assert_eq "$(cat "$repo/fresh_new.txt")" "fresh-copy"            # 缺失的那个照常回来
# 被跳过的内容没丢：仍在 tar 里
assert_contains "$(tar -tf "$b3_dest/c3b.untracked.tar" 2>/dev/null)" "keep_old.txt"

# ---------- B-5：patch 失败不得连带丢掉 untracked ----------
t_begin "B-5: patch 冲突时 untracked 仍被解出，并指明是哪一半失败"
( cd "$repo" && git reset -q --hard HEAD && git clean -qfd ) >/dev/null 2>&1
( cd "$repo" && printf 'v2\n' >> seed.txt && printf 'snap-only\n' > snap_only.txt ) >/dev/null 2>&1
b5_dest=$(fa_tmp)
( cd "$repo" && fa_wip_capture "$b5_dest" "c5" ) >/dev/null 2>&1
# 制造不可应用的冲突：seed.txt 被改成完全不同的内容；snap_only.txt 则不在工作区
( cd "$repo" && git checkout -- . && rm -f snap_only.txt \
   && printf 'CONFLICT\n' > seed.txt ) >/dev/null 2>&1
out=$( cd "$repo" && fa_wip_restore "$b5_dest" "c5" "$repo" 2>&1 ); rc=$?
assert_exit 1 "$rc"
assert_file "$repo/snap_only.txt"                                # 独立的另一半照救
assert_contains "$out" "patch did NOT apply"                     # 失败的是哪一半，说清楚
assert_eq "$(cat "$repo/seed.txt")" "CONFLICT"                   # 冲突内容没被硬覆盖

# ---------- B-2：非仓库根目标 ----------
t_begin "B-2: 目标不是仓库根时 exit 1 且给出诊断（不再静默半途而废）"
mkdir -p "$repo/subdir"
out=$( cd "$repo" && fa_wip_restore "$dest" "c2" "$repo/subdir" 2>&1 ); rc=$?
assert_exit 1 "$rc"
assert_contains "$out" "repo root"
assert_no_file "$repo/subdir/seed.txt"

t_summary
