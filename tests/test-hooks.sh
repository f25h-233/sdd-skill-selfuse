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
( cd "$repo" && printf 'two\n' > two.txt && git add -A && git commit -qm two ) >/dev/null 2>&1
out=$(git -C "$mirror" log --oneline 2>/dev/null | head -1)
assert_contains "$out" "two"

t_begin "post-commit: 未配置备份远端时不阻塞提交"
( cd "$repo" && git remote remove backup-t2 ) >/dev/null 2>&1
( cd "$repo" && printf 'three\n' > three.txt && git add -A && git commit -qm three ) >/dev/null 2>&1
assert_exit 0 "$?"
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

t_begin "pre-push: 删除分支（local_sha 全 0）放行"
out=$( cd "$repo" && git push --quiet backup-t2 :refs/heads/nonexistent >/dev/null 2>&1 ); rc=$?
assert_exit 0 "$rc"

t_summary
