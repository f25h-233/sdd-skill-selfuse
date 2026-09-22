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

t_begin "fa_tier_ensure: 判决为 3 时不得在工作区里留下目录（旧实现先 mkdir 后判）"
# 旧实现先把 $(dirname) `mkdir -p` 出来再判，于是 <root>/deep2/sub 判得对（3），
# 却在仓库里留下一个空的 deep2/ —— 空目录、`git status` 干净，看不见。
( cd "$repo" && fa_tier_ensure "$repo/deep2/sub" 2>/dev/null ); rc=$?
assert_exit 3 "$rc"
assert_no_file "$repo/deep2"

t_begin "fa_tier_ensure: 基目录整条不存在时照旧创建（"不建东西"只针对被拒的那些）"
tgt2="$plain/newbase/deep/tier"
( cd "$repo" && fa_tier_ensure "$tgt2" ); rc=$?
assert_exit 0 "$rc"
assert_file "$tgt2/.repo-root"
assert_eq "$(cat "$tgt2/.repo-root")" "$repo"

# ---------- fa_mirror_check ----------
# 一个 backup-tN 远端指向的东西是不是真镜像。下面每条用**全新**夹具（上一条留下的状态
# 会把下一条的断言碰巧点亮，G13）。
mk_judge_sb() {   # -> 打印沙箱；仓库 = <sb>/work/myrepo，镜像 = <sb>/tier2/myrepo/myrepo.git
  local sb r
  sb=$(fa_tmp)
  mkdir -p "$sb/work" "$sb/tier1/myrepo" "$sb/tier2/myrepo"
  r=$(make_tmp_repo)
  mv "$r" "$sb/work/myrepo"
  printf '%s\n' "$sb/work/myrepo" > "$sb/tier1/myrepo/.repo-root"
  printf '%s\n' "$sb/work/myrepo" > "$sb/tier2/myrepo/.repo-root"
  git clone --quiet --bare "$sb/work/myrepo" "$sb/tier2/myrepo/myrepo.git" >/dev/null 2>&1
  ( cd "$sb/work/myrepo" && git remote add backup-t2 "$sb/tier2/myrepo/myrepo.git" ) >/dev/null 2>&1
  printf '%s\n' "$sb"
}
# 判据调用：cwd 在仓库根（fa_repo_name 依赖它），两个 tier 重定向进沙箱。
judge() { judge_cwd "$1/work/myrepo" "$@"; }
judge_cwd() {   # judge_cwd <cwd> <sb> <remote> <url>
  local cwd=$1 sb=$2 r=$3 u=$4
  ( cd "$cwd" && SDD_FULLAUTO_TIER1="$sb/tier1" SDD_FULLAUTO_TIER2="$sb/tier2" \
      fa_mirror_check "$sb/work/myrepo" "$r" "$u" )
}
# 真实 NTFS junction。本机 Git Bash 的 `ln -s` **是深拷贝**（readlink 空、写入不穿透），
# `mklink /D` 权限不足；junction 也是用户"把 tier 挪到别的盘"的真实形态。
# 用"写一个文件穿透到目标"验证它真的是链接，而不是又一份拷贝。
mk_junction() {   # mk_junction <link> <target>
  local link=$1 tgt=$2
  MSYS_NO_PATHCONV=1 cmd /c mklink /J "$(cygpath -w "$link")" "$(cygpath -w "$tgt")" >/dev/null 2>&1 || return 1
  [ -d "$link" ] || return 1
  printf 'probe\n' > "$tgt/__link_probe" 2>/dev/null || return 1
  [ -f "$link/__link_probe" ] || return 1
  rm -f "$tgt/__link_probe"
  return 0
}

sb=$(mk_judge_sb); m="$sb/tier2/myrepo/myrepo.git"
br=$(git -C "$m" symbolic-ref --quiet HEAD 2>/dev/null)

t_begin "fa_mirror_check: 健康镜像通过（以下各条的基线）"
out=$(judge "$sb" backup-t2 "$m"); rc=$?
assert_exit 0 "$rc"
assert_eq "$out" ""

t_begin "fa_mirror_check: objects 被清空而 refs 完好 -> 不通过（旧判据在这里通过）"
rm -rf "$m/objects"/*
out=$(judge "$sb" backup-t2 "$m"); rc=$?
assert_exit 1 "$rc"
assert_contains "$out" "names an object that is missing or is not a commit"
# 非空洞性：这**正是**那条旧判据放行的形态 —— `rev-parse --verify HEAD` 返回 0，
# 所以上面那条 FAIL 只可能由新判据（cat-file -e <ref>^{commit}）点亮。
( cd "$m" && git rev-parse --verify --quiet HEAD >/dev/null 2>&1 ); assert_exit 0 "$?"

t_begin "fa_mirror_check: ref 指向一棵 tree（对象在、类型不对）-> 不通过"
sb=$(mk_judge_sb); m="$sb/tier2/myrepo/myrepo.git"
br=$(git -C "$m" symbolic-ref --quiet HEAD 2>/dev/null)
printf '%s\n' "$(git -C "$sb/work/myrepo" rev-parse 'HEAD^{tree}')" > "$m/$br"
out=$(judge "$sb" backup-t2 "$m"); rc=$?
assert_exit 1 "$rc"
assert_contains "$out" "names an object that is missing or is not a commit"

t_begin "fa_mirror_check: ref 指向 odb 里没有的 sha -> 不通过"
sb=$(mk_judge_sb); m="$sb/tier2/myrepo/myrepo.git"
br=$(git -C "$m" symbolic-ref --quiet HEAD 2>/dev/null)
printf '1111111111111111111111111111111111111111\n' > "$m/$br"
out=$(judge "$sb" backup-t2 "$m"); rc=$?
assert_exit 1 "$rc"
assert_contains "$out" "names an object that is missing or is not a commit"

t_begin "fa_mirror_check: HEAD 的 ref 文件被截成 0 字节 -> 不通过，且不许说成 detached HEAD"
sb=$(mk_judge_sb); m="$sb/tier2/myrepo/myrepo.git"
br=$(git -C "$m" symbolic-ref --quiet HEAD 2>/dev/null)
: > "$m/$br"
out=$(judge "$sb" backup-t2 "$m"); rc=$?
assert_exit 1 "$rc"
assert_contains "$out" "does not resolve at all"
assert_not_contains "$out" "detached HEAD"

t_begin "fa_mirror_check: 真的分离头指针仍然报 detached HEAD（上一条的对照）"
sb=$(mk_judge_sb); m="$sb/tier2/myrepo/myrepo.git"
printf '%s\n' "$(git -C "$sb/work/myrepo" rev-parse HEAD)" > "$m/HEAD"
out=$(judge "$sb" backup-t2 "$m"); rc=$?
assert_exit 1 "$rc"
assert_contains "$out" "detached HEAD"

t_begin "fa_mirror_check: HEAD 指向不存在的 ref -> 仍是 does not exist 那套措辞"
# preflight 与 audit 两个测试都按这句话断言（它们测的是同一条判据），改动措辞要一起改。
sb=$(mk_judge_sb); m="$sb/tier2/myrepo/myrepo.git"
git -C "$m" symbolic-ref HEAD refs/heads/sdd-no-such-branch >/dev/null 2>&1
out=$(judge "$sb" backup-t2 "$m"); rc=$?
assert_exit 1 "$rc"
assert_contains "$out" "does not exist"
assert_not_contains "$out" "names an object that is missing"

t_begin "fa_mirror_check: 大小写不同的拼写 = 同一块盘上的同一个目录 -> 通过（旧判据假红）"
sb=$(mk_judge_sb); m="$sb/tier2/myrepo/myrepo.git"
up=$(printf '%s' "$m" | tr '[:lower:]' '[:upper:]')
if [ "$up" = "$m" ]; then
  t_fail "fixture: 大写化没有改变字符串，这条断言与基线是同一个输入"
else
  out=$(judge "$sb" backup-t2 "$up"); rc=$?
  assert_exit 0 "$rc"
fi

t_begin "fa_mirror_check: 折叠大小写不等于不比较 —— 另一个 tier 的镜像仍不通过"
# 反空洞控制：如果折叠把路径比较做成了恒真，这一条会绿（它比的是**另一个目录**）。
sb=$(mk_judge_sb)
git clone --quiet --bare "$sb/work/myrepo" "$sb/tier1/myrepo/myrepo.git" >/dev/null 2>&1
up1=$(printf '%s' "$sb/tier1/myrepo/myrepo.git" | tr '[:lower:]' '[:upper:]')
out=$(judge "$sb" backup-t2 "$up1"); rc=$?
assert_exit 1 "$rc"
assert_contains "$out" "not at this tier's mirror"

t_begin "fa_mirror_check: 相对 URL 的答案不随 cwd 变（旧行为：子目录里判 not a directory）"
sb=$(mk_judge_sb); m="$sb/tier2/myrepo/myrepo.git"
rel="../../tier2/myrepo/myrepo.git"     # 相对**仓库根**；从子目录看是四个 ..
mkdir -p "$sb/work/myrepo/sub"
( cd "$sb/work/myrepo" && [ -d "$rel" ] ); assert_exit 0 "$?"   # 基准真的是仓库根
out=$(judge_cwd "$sb/work/myrepo/sub" "$sb" backup-t2 "$rel"); rc=$?
assert_exit 0 "$rc"
out=$(judge_cwd "$sb/work/myrepo" "$sb" backup-t2 "$rel"); rc=$?
assert_exit 0 "$rc"

t_begin "fa_mirror_check: 镜像被换成指向另一个 tier 镜像的 junction -> 不通过（双写塌成一份）"
sb=$(mk_judge_sb); m="$sb/tier2/myrepo/myrepo.git"
git clone --quiet --bare "$sb/work/myrepo" "$sb/tier1/myrepo/myrepo.git" >/dev/null 2>&1
rm -rf "$m"
if mk_junction "$m" "$sb/tier1/myrepo/myrepo.git"; then
  out=$(judge "$sb" backup-t2 "$m"); rc=$?
  assert_exit 1 "$rc"
  assert_contains "$out" "NOT inside this tier"
else
  printf '  skip fa_mirror_check: junction 探针（本机建不出 junction）\n'
fi

t_begin "fa_mirror_check: 合法 junction（整个 <tier>/<repo> 挪到别的盘）仍然通过"
sb=$(mk_judge_sb)
mkdir -p "$sb/other"
mv "$sb/tier2/myrepo" "$sb/other/myrepo"
if mk_junction "$sb/tier2/myrepo" "$sb/other/myrepo"; then
  out=$(judge "$sb" backup-t2 "$sb/tier2/myrepo/myrepo.git"); rc=$?
  assert_exit 0 "$rc"
else
  printf '  skip fa_mirror_check: 合法 junction 对照（本机建不出 junction）\n'
fi

t_begin "fa_mirror_check: 两个 tier 是同一个物理目录 -> 两条远端都不通过"
sb=$(mk_judge_sb)
git clone --quiet --bare "$sb/work/myrepo" "$sb/tier1/myrepo/myrepo.git" >/dev/null 2>&1
rm -rf "$sb/tier2"
if mk_junction "$sb/tier2" "$sb/tier1"; then
  out=$(judge "$sb" backup-t1 "$sb/tier1/myrepo/myrepo.git"); rc1=$?
  out2=$(judge "$sb" backup-t2 "$sb/tier2/myrepo/myrepo.git"); rc2=$?
  assert_exit 1 "$rc1"
  assert_exit 1 "$rc2"
  assert_contains "$out2" "same physical directory"
else
  printf '  skip fa_mirror_check: tier 同一性探针（本机建不出 junction）\n'
fi

t_summary
