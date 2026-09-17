#!/usr/bin/env bash
# Tests for scripts/hooks/{post-commit,pre-push}
set -uo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=tests/lib.sh
. "$here/lib.sh"
trap fa_cleanup EXIT

repo_src="$here/.."
libdir=$( cd "$repo_src/scripts/sdd-fullauto-lib" && pwd -P )

# 渲染模板并安装到目标仓库
install_hooks() {
  local repo=$1 tpl out
  for tpl in post-commit pre-push; do
    out="$repo/.git/hooks/$tpl"
    sed "s|__SDD_LIB_DIR__|$libdir|g" "$repo_src/scripts/hooks/$tpl" > "$out"
    chmod +x "$out"
  done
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

# ---------- pre-push ----------
t_begin "pre-push: 干净仓库放行（exit 0）"
( cd "$repo" && git push --quiet backup-t2 HEAD >/dev/null 2>&1 ); assert_exit 0 "$?"

t_begin "pre-push: 含密钥的已跟踪文件拦下（exit 非 0）"
( cd "$repo" && printf 'k = %s\n' "$FAKE_SK" > leak.txt && git add leak.txt && git commit -qm leak ) >/dev/null 2>&1
( cd "$repo" && git push --quiet backup-t2 HEAD >/dev/null 2>&1 ); rc=$?
if [ "$rc" -eq 0 ]; then t_fail "push should have been blocked"; else t_ok; fi

t_begin "pre-push: 拦截信息里点名了文件"
out=$( cd "$repo" && git push backup-t2 HEAD 2>&1 )
assert_contains "$out" "leak.txt"

t_begin "pre-push: 库缺失时 fail-closed（拒绝而非放行）"
broken=$(make_tmp_repo)
mkdir -p "$broken/.git/hooks"
sed "s|__SDD_LIB_DIR__|/nonexistent/lib/dir|g" "$repo_src/scripts/hooks/pre-push" > "$broken/.git/hooks/pre-push"
chmod +x "$broken/.git/hooks/pre-push"
git init -q --bare "$(fa_tmp)/m2.git"
( cd "$broken" && git remote add backup-t2 "$(fa_tmp)/m2.git" ) >/dev/null 2>&1
( cd "$broken" && git push --quiet backup-t2 HEAD >/dev/null 2>&1 ); rc=$?
if [ "$rc" -eq 0 ]; then t_fail "fail-closed violated: push was allowed"; else t_ok; fi

t_begin "pre-push: 扫描器故障（规则文件缺失）时 fail-closed 且点名扫描器故障"
# 第三条拒绝路径，也是真正会在现场触发的那条：规则文件读不到 => 扫描器 rc=1。
# 用库的**副本**、删掉其中的 secretscan.rules 制造故障 —— 绝不改动真库，
# 同一时刻还有别的 agent 在改 scripts/sdd-fullauto-lib/。
libcopy=$(fa_tmp)/lib
cp -r "$repo_src/scripts/sdd-fullauto-lib" "$libcopy"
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
# 报错必须说"扫描器故障"，不能说成"疑似凭据"：后者会让用户去找一个并不存在的密钥。
assert_contains "$out" "scanner failed"
assert_not_contains "$out" "possible credential"

t_begin "pre-push: 删除分支（local_sha 全 0）放行"
out=$( cd "$repo" && git push --quiet backup-t2 :refs/heads/nonexistent >/dev/null 2>&1 ); rc=$?
assert_exit 0 "$rc"

t_summary
