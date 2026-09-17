#!/usr/bin/env bash
# Tests for scripts/hooks/{post-commit,pre-push}
set -uo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=tests/lib.sh
. "$here/lib.sh"
trap fa_cleanup EXIT

repo_src="$here/.."

# M3：本文件测的是钩子，不是库。钩子一律对着**HEAD 里那版库的副本**跑：
#  1) 并行任务随时在改 scripts/sdd-fullauto-lib/，直接读实况目录会让跑动中的库变成
#     半成品，报出与本任务无关的假 FAIL（实测发生过，当时那份 rules 文件里正躺着
#     一个未配平的 ERE，扫描器直接 rc=1）；
#  2) 只 cp 一份快照解决不了"快照本身就坏"，所以快照取自 HEAD 而不是工作区。
libsnap=$(fa_tmp)/lib
libdir=""
mkdir -p "$libsnap"
if git -C "$repo_src" -c core.autocrlf=false -c core.eol=lf \
     archive HEAD scripts/sdd-fullauto-lib 2>/dev/null |
     tar -x -C "$libsnap" 2>/dev/null &&
   [ -f "$libsnap/scripts/sdd-fullauto-lib/secretscan.sh" ]; then
  libdir=$( cd "$libsnap/scripts/sdd-fullauto-lib" && pwd -P )
else
  cp -r "$repo_src/scripts/sdd-fullauto-lib" "$libsnap/fallback" &&
    libdir=$( cd "$libsnap/fallback" && pwd -P )
fi
# 库快照没拿到就**大声失败**：libdir 空会让每个钩子都渲染成"库缺失"，
# 于是每条断言都在测另一件事，而输出看起来只是"全红"。
if [ -z "$libdir" ] || [ ! -f "$libdir/secretscan.sh" ]; then
  printf 'test-hooks: cannot obtain a lib snapshot (libdir=[%s]); refusing to run\n' "$libdir" >&2
  exit 1
fi

# 备份 tier 指到临时目录。镜像失败时 post-commit 会把日志写进对应 tier 目录，而默认值是
# /e/SDD-backups 与 /d/SDD-backups-fallback —— 用户真实的备份位置，测试绝不能往里写。
export SDD_FULLAUTO_TIER1="$(fa_tmp)/tier1"
export SDD_FULLAUTO_TIER2="$(fa_tmp)/tier2"
mkdir -p "$SDD_FULLAUTO_TIER1" "$SDD_FULLAUTO_TIER2"

# 渲染模板并安装到目标仓库（$2 覆盖库目录，故障注入用）
install_hooks() {
  local repo=$1 lib=${2:-$libdir} tpl out
  for tpl in post-commit pre-push; do
    out="$repo/.git/hooks/$tpl"
    sed "s|__SDD_LIB_DIR__|$lib|g" "$repo_src/scripts/hooks/$tpl" > "$out"
    chmod +x "$out"
  done
}

# 一次性仓库：已装钩子、已接 backup-t2 镜像
hooked_repo() {
  local r m
  r=$(make_tmp_repo)
  m=$(fa_tmp)/hooked.git
  git init -q --bare "$m"
  ( cd "$r" && git remote add backup-t2 "$m" ) >/dev/null 2>&1
  install_hooks "$r"
  printf '%s\n' "$r"
}

repo=$(make_tmp_repo)
mirror=$(fa_tmp)/mirror.git
git init -q --bare "$mirror"
( cd "$repo" && git remote add backup-t2 "$mirror" ) >/dev/null 2>&1
install_hooks "$repo"

FAKE_SK="sk-$(printf 'a%.0s' {1..24})"

# ---------- post-commit ----------
t_begin "post-commit: 提交后自动镜像到 backup-t2"
out=$( cd "$repo" && printf 'two\n' > two.txt && git add -A && git commit -qm two 2>&1 )
log=$(git -C "$mirror" log --oneline 2>/dev/null | head -1)
assert_contains "$log" "two"
assert_not_contains "$out" "no backup remote configured"

# 这一条断言的是 hook 的**stderr**，不是提交的退出码：实测 git 完全忽略 post-commit
# 的退出码（hook 里 exit 1 时 `git commit` 照样返回 0），所以原先的
# `assert_exit 0 "$?"` 恒真、抓不到任何回归 —— 比没有测试更坏，它谎报了覆盖。
# 与上一条的 assert_not_contains 合起来，才把"该喊的时候喊、不该喊的时候不喊"钉住。
t_begin "post-commit: 未配置备份远端时喊出警告而不是静默"
( cd "$repo" && git remote remove backup-t2 ) >/dev/null 2>&1
out=$( cd "$repo" && printf 'three\n' > three.txt && git add -A && git commit -qm three 2>&1 )
assert_contains "$out" "no backup remote configured"
( cd "$repo" && git remote add backup-t2 "$mirror" ) >/dev/null 2>&1

# I2：失败原因曾经被 `>/dev/null 2>&1` 整段丢掉，唯一记录是一行印在 git 成功摘要**上面**
# 的 WARN。实测最坏形态是 --mirror 被 pre-push 拦下（全有全无），远端一个提交都没有，
# 而用户在屏幕上找不到任何原因。这里钉两件事：警告必须点名日志路径，日志必须真的带着
# **git 自己那句话**（下面断言的是失败 URL，那句话只可能来自被捕获的 stderr）。
t_begin "post-commit: 镜像失败要把原因写进 tier 日志，并在警告里点名日志路径"
( cd "$repo" && git remote set-url backup-t2 "$(fa_tmp)/does-not-exist.git" ) >/dev/null 2>&1
out=$( cd "$repo" && printf 'four\n' > four.txt && git add -A && git commit -qm four 2>&1 ); rc=$?
assert_exit 0 "$rc"
assert_contains "$out" "NOT mirrored"
assert_contains "$out" "mirror-errors.log"
mlog="$SDD_FULLAUTO_TIER2/$(basename "$repo")/mirror-errors.log"
assert_file "$mlog"
if [ -f "$mlog" ]; then
  ml=$(cat "$mlog")
  assert_contains "$ml" "mirror push FAILED"
  assert_contains "$ml" "backup-t2"
  assert_contains "$ml" "does-not-exist.git"
fi
( cd "$repo" && git remote set-url backup-t2 "$mirror" ) >/dev/null 2>&1
out=$( cd "$repo" && printf 'five\n' > five.txt && git add -A && git commit -qm five 2>&1 )
assert_contains "$out" "mirrored -> backup-t2"
assert_not_contains "$out" "NOT mirrored"

# ---------- pre-push ----------
# 这一条必须是一次**真的更新**：post-commit 刚把提交镜像过一遍，直接推 HEAD 会被 git
# 判成 already up-to-date 而根本不喂 stdin 给钩子 —— 那样"放行了"什么都证明不了
# （钩子压根没跑）。所以先把远端摘掉、提交、再挂回来。
t_begin "pre-push: 干净提交放行（exit 0），且确实推了上去"
( cd "$repo" && git remote remove backup-t2 ) >/dev/null 2>&1
( cd "$repo" && printf 'six\n' > six.txt && git add -A && git commit -qm six ) >/dev/null 2>&1
( cd "$repo" && git remote add backup-t2 "$mirror" ) >/dev/null 2>&1
out=$( cd "$repo" && git push backup-t2 HEAD 2>&1 ); rc=$?
assert_exit 0 "$rc"
assert_not_contains "$out" "DENIED"
assert_not_contains "$out" "BLOCKED"
if [ "$(git -C "$mirror" rev-parse --verify --quiet HEAD)" = "$( cd "$repo" && git rev-parse HEAD )" ]; then
  t_ok
else
  t_fail "the clean push did not update the mirror (hook may never have run)"
fi

# I1 的核心：旧实现扫的是工作区，所以"凭据只活在要推的提交里"这一整类都是盲区。
# 分支那一条最狠 —— 工作区里根本没有 creds.env，扫描报"干净"，凭据直接进远端。
t_begin "pre-push: 凭据只存在分支提交里、工作区干净 —— 拦下且远端没收到"
( cd "$repo" && git checkout -q -b leaky && printf 'k = %s\n' "$FAKE_SK" > creds.env &&
  git add creds.env && git commit -qm "add creds" && git checkout -q master ) >/dev/null 2>&1
assert_no_file "$repo/creds.env"
out=$( cd "$repo" && git push backup-t2 leaky 2>&1 ); rc=$?
if [ "$rc" -eq 0 ]; then t_fail "leaky branch push was allowed"; else t_ok; fi
assert_contains "$out" "creds.env"
assert_contains "$out" "BLOCKED"
if git -C "$mirror" rev-parse --verify --quiet refs/heads/leaky >/dev/null 2>&1; then
  t_fail "blocked branch still reached the mirror"
else
  t_ok
fi
( cd "$repo" && git branch -qD leaky ) >/dev/null 2>&1

t_begin "pre-push: 干净分支照常放行，且确实推到了远端（不误报）"
( cd "$repo" && git checkout -q -b cleanbr && printf 'fine\n' > fine.txt &&
  git add fine.txt && git commit -qm fine && git checkout -q master ) >/dev/null 2>&1
out=$( cd "$repo" && git push backup-t2 cleanbr 2>&1 ); rc=$?
assert_exit 0 "$rc"
assert_not_contains "$out" "BLOCKED"
if git -C "$mirror" rev-parse --verify --quiet refs/heads/cleanbr >/dev/null 2>&1; then
  t_ok
else
  t_fail "clean branch never reached the mirror (assertion would be vacuous)"
fi
( cd "$repo" && git branch -qD cleanbr ) >/dev/null 2>&1

# 提交之后把文件从工作区删掉（不提交）：工作区干净，凭据在要推的 tip 树里。
t_begin "pre-push: 提交后从工作区 rm、未提交 —— 凭据仍在要推的树里，拦下"
( cd "$repo" && printf 'k = %s\n' "$FAKE_SK" > ghost.txt && git add ghost.txt &&
  git commit -qm ghost && rm -f ghost.txt ) >/dev/null 2>&1
assert_no_file "$repo/ghost.txt"
out=$( cd "$repo" && git push backup-t2 HEAD 2>&1 ); rc=$?
if [ "$rc" -eq 0 ]; then t_fail "push of a deleted-but-committed secret was allowed"; else t_ok; fi
assert_contains "$out" "ghost.txt"
assert_contains "$out" "BLOCKED"
# 收尾：把 tip 树清干净，后续用例才测的是自己的东西
( cd "$repo" && git rm -q --cached ghost.txt && git commit -qm "unghost" ) >/dev/null 2>&1

t_begin "pre-push: 含密钥的已跟踪文件拦下（exit 非 0）"
( cd "$repo" && printf 'k = %s\n' "$FAKE_SK" > leak.txt && git add leak.txt && git commit -qm leak ) >/dev/null 2>&1
( cd "$repo" && git push --quiet backup-t2 HEAD >/dev/null 2>&1 ); rc=$?
if [ "$rc" -eq 0 ]; then t_fail "push should have been blocked"; else t_ok; fi

t_begin "pre-push: 拦截信息里点名了文件"
out=$( cd "$repo" && git push backup-t2 HEAD 2>&1 )
assert_contains "$out" "leak.txt"

# 非 ASCII 路径：core.quotePath=false 会把引号/转义类 bug 藏起来（本机全局就是 false），
# 所以这条路必须走真字节：命中行里出现的得是原样路径，且必须来自 content 规则
# （只匹配文件名的话，路径解析错了也照样"通过"）。
t_begin "pre-push: 非 ASCII 路径下的凭据照样扫到，路径原样报出"
r=$(hooked_repo)
( cd "$r" && mkdir -p '目录/深' && printf 'k = %s\n' "$FAKE_SK" > '目录/深/密钥.txt' &&
  printf 'plain\n' > '说明.txt' && git add -A && git commit -qm cn ) >/dev/null 2>&1
out=$( cd "$r" && git push backup-t2 HEAD 2>&1 ); rc=$?
if [ "$rc" -eq 0 ]; then t_fail "non-ASCII path secret was not blocked"; else t_ok; fi
assert_contains "$out" '目录/深/密钥.txt'
assert_contains "$out" "content:"

# 空文件：blob 流里 size=0 的条目后面仍跟着一个换行，切分器漏掉它就会与下一个 header
# 错位，于是任何含空文件的仓库都推不出去（fail-closed，表现为"钩子坏了"）。
# 这一条钉住那个回归。
t_begin "pre-push: 树里有空文件时干净推送照常放行"
r=$(hooked_repo)
( cd "$r" && : > empty.txt && printf 'ok\n' > o.txt && git add -A && git commit -qm e ) >/dev/null 2>&1
out=$( cd "$r" && git push --quiet backup-t2 HEAD 2>&1 ); rc=$?
assert_exit 0 "$rc"
assert_not_contains "$out" "DENIED"

t_begin "pre-push: 库缺失时 fail-closed（拒绝而非放行）"
broken=$(make_tmp_repo)
mkdir -p "$broken/.git/hooks"
sed "s|__SDD_LIB_DIR__|/nonexistent/lib/dir|g" "$repo_src/scripts/hooks/pre-push" > "$broken/.git/hooks/pre-push"
chmod +x "$broken/.git/hooks/pre-push"
# 镜像路径只取一次 fa_tmp：取两次会拿到两个目录，remote 指向的那个根本不存在，
# 于是 push 在传输层就失败了、pre-push 从来没跑 —— 只看 rc 的断言照样"通过"。
m2=$(fa_tmp)/m2.git
git init -q --bare "$m2"
( cd "$broken" && git remote add backup-t2 "$m2" ) >/dev/null 2>&1
out=$( cd "$broken" && git push backup-t2 HEAD 2>&1 ); rc=$?
if [ "$rc" -eq 0 ]; then t_fail "fail-closed violated: push was allowed"; else t_ok; fi
assert_contains "$out" "DENIED (fail-closed)"
assert_contains "$out" "lib dir missing"
assert_not_contains "$out" "possible credential"

t_begin "pre-push: 扫描器故障（规则文件缺失）时 fail-closed 且点名是钩子故障"
# 第四条拒绝路径，也是真正会在现场触发的那条：规则文件读不到 => 扫描器 rc=1。
# 用库的**副本**、删掉其中的 secretscan.rules 制造故障 —— 绝不改动真库，
# 同一时刻还有别的 agent 在改 scripts/sdd-fullauto-lib/。
libcopy=$(fa_tmp)/brokenlib
cp -r "$libdir" "$libcopy"
rm -f "$libcopy/secretscan.rules"
broke_scan=$(make_tmp_repo)
mkdir -p "$broke_scan/.git/hooks"
sed "s|__SDD_LIB_DIR__|$libcopy|g" "$repo_src/scripts/hooks/pre-push" > "$broke_scan/.git/hooks/pre-push"
chmod +x "$broke_scan/.git/hooks/pre-push"
m3=$(fa_tmp)/m3.git
git init -q --bare "$m3"
( cd "$broke_scan" && git remote add backup-t2 "$m3" ) >/dev/null 2>&1
out=$( cd "$broke_scan" && git push backup-t2 HEAD 2>&1 ); rc=$?
if [ "$rc" -eq 0 ]; then t_fail "fail-closed violated: push was allowed"; else t_ok; fi
# 报错必须说"钩子自己坏了"，不能说成"疑似凭据"：后者会让用户去找一个并不存在的密钥。
assert_contains "$out" "DENIED (fail-closed)"
assert_contains "$out" "HOOK FAILURE"
assert_not_contains "$out" "possible credential"

t_begin "pre-push: 删除分支（local_sha 全 0）放行"
out=$( cd "$repo" && git push --quiet backup-t2 :refs/heads/nonexistent >/dev/null 2>&1 ); rc=$?
assert_exit 0 "$rc"

t_summary
