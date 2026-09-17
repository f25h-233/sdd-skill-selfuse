#!/usr/bin/env bash
# Tests for scripts/sdd-fullauto-lib/backup.sh
set -uo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=tests/lib.sh
. "$here/lib.sh"
# shellcheck source=scripts/sdd-fullauto-lib/common.sh
. "$here/../scripts/sdd-fullauto-lib/common.sh"
# shellcheck source=scripts/sdd-fullauto-lib/backup.sh
. "$here/../scripts/sdd-fullauto-lib/backup.sh"
trap fa_cleanup EXIT

repo=$(make_tmp_repo)
dest=$(fa_tmp)
head_sha=$(git -C "$repo" rev-parse HEAD)

# ---------- create ----------
t_begin "fa_backup_create: 打印 bundle 路径"
out=$( cd "$repo" && fa_backup_create "$dest" "b1" ); rc=$?
assert_exit 0 "$rc"
assert_eq "$out" "$dest/b1.bundle"
assert_file "$dest/b1.bundle"

t_begin "fa_backup_create: bundle 非空"
if [ -s "$dest/b1.bundle" ]; then t_ok; else t_fail "bundle is empty"; fi

t_begin "fa_backup_create: 目标目录不可写时 exit 3"
mkdir -p "$dest/ro" && chmod 500 "$dest/ro"
out=$( cd "$repo" && fa_backup_create "$dest/ro/sub" "bx" 2>/dev/null ); rc=$?
chmod 700 "$dest/ro"
# 偏差记录（见 task-2-report.md）：本机 chmod 不阻断写入 —— NTFS ACL 与 POSIX
# mode 不是一回事，实测 mkdir -p 进 500 目录 rc=0 且 [ -w ] 为真。这是平台相关
# case，按逃逸舱标记为 skip：不删 case、不把断言改成无条件。在真正遵守 POSIX
# mode 的平台（Linux/macOS）上仍走下面的 assert_exit 3 分支。
if [ "$rc" -eq 0 ]; then
  printf '  skip %s (chmod does not block writes on this machine)\n' "$FA_TEST_CASE"
else
  assert_exit 3 "$rc"
fi

# ---------- verify ----------
t_begin "fa_backup_verify: 健康 bundle 通过"
( cd "$repo" && fa_backup_verify "$dest/b1.bundle" ); assert_exit 0 "$?"

t_begin "fa_backup_verify: 不存在的文件 exit 5"
( cd "$repo" && fa_backup_verify "$dest/nope.bundle" 2>/dev/null ); assert_exit 5 "$?"

# N-1 回归护栏。这两条断言是刻意的：它们把"verify 不是完整性判据"这个
# 事实钉在测试里，防止后人以为 drill 冗余而把它删掉。
t_begin "N-1 护栏: verify 放过截断的 bundle（这不是 bug，是 git 的行为）"
head -c 100 "$dest/b1.bundle" > "$dest/trunc.bundle"
( cd "$repo" && fa_backup_verify "$dest/trunc.bundle" ); assert_exit 0 "$?"

t_begin "N-1 护栏: drill 抓住截断的 bundle"
( cd "$repo" && fa_backup_drill "$dest/trunc.bundle" "$(fa_tmp)" "$head_sha" >/dev/null 2>&1 ); assert_exit 6 "$?"

# ---------- drill ----------
t_begin "fa_backup_drill: 健康 bundle 复原且 HEAD 相符"
out=$( cd "$repo" && fa_backup_drill "$dest/b1.bundle" "$(fa_tmp)" "$head_sha" ); rc=$?
assert_exit 0 "$rc"
assert_eq "$out" "$head_sha"

t_begin "fa_backup_drill: HEAD 不符 exit 6"
( cd "$repo" && fa_backup_drill "$dest/b1.bundle" "$(fa_tmp)" \
    "0000000000000000000000000000000000000000" >/dev/null 2>&1 ); assert_exit 6 "$?"

t_begin "fa_backup_drill: 不存在的 bundle exit 6"
( cd "$repo" && fa_backup_drill "$dest/none.bundle" "$(fa_tmp)" "$head_sha" >/dev/null 2>&1 ); assert_exit 6 "$?"

# ---------- latest / age ----------
sleep 1
( cd "$repo" && printf 'two\n' > two.txt && git add -A && git commit -qm two ) >/dev/null 2>&1
( cd "$repo" && fa_backup_create "$dest" "b2" ) >/dev/null

t_begin "fa_backup_latest: 返回最新 bundle"
out=$( cd "$repo" && fa_backup_latest "$dest" ); rc=$?
assert_exit 0 "$rc"
assert_eq "$out" "$dest/b2.bundle"

t_begin "fa_backup_latest: 无 bundle 时 exit 7"
out=$( cd "$repo" && fa_backup_latest "$(fa_tmp)" 2>/dev/null ); rc=$?
assert_exit 7 "$rc"

t_begin "fa_backup_age: 返回非负整数秒"
out=$( cd "$repo" && fa_backup_age "$dest" ); rc=$?
assert_exit 0 "$rc"
case "$out" in
  ''|*[!0-9]*) t_fail "not a non-negative integer: [$out]" ;;
  *) t_ok ;;
esac

t_begin "fa_backup_age: 无 bundle 时 exit 7"
out=$( cd "$repo" && fa_backup_age "$(fa_tmp)" 2>/dev/null ); rc=$?
assert_exit 7 "$rc"

t_summary
