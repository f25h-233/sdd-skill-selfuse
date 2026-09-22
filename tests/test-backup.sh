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
# 便携触发：让路径里某个组件是**普通文件**，mkdir -p 必然失败 → exit 3，本机与
# Linux/macOS 行为一致。原先用 chmod 500 的夹具在本机无效（NTFS ACL 与 POSIX mode
# 不是一回事，实测 500 目录仍可写）—— 那才是这条 case 当初只能 skip 的原因，与
# 被测代码无关。夹具换掉后断言可以真跑，不再 skip。
: > "$dest/blocked"
out=$( cd "$repo" && fa_backup_create "$dest/blocked/sub" "bx" 2>/dev/null ); rc=$?
assert_exit 3 "$rc"

# ---------- label 合法性（I1） ----------
# label 是 CLI 可控输入（prepare --label），却被拼进 out="$dest/$label.bundle" 并参与
# rm -f。拼接真相是 "$label" 后接**字面量** ".bundle"：
#   label=".."      -> $dest/...bundle    —— 合法文件名，落在 $dest 内
#   label="../evil" -> $dest/../evil.bundle —— 真正的越界：$dest 之外（实测修前 rc=0，
#                                              $dest 外的文件先被 rm -f 再被 bundle 覆写）
# 所以哨兵必须放在 ../evil 那条真实越界路径上；放在 $dest/../...bundle（".." 的形态）
# 是钉不住这个漏洞的。". / .." 仍要拒：它们会抹掉 $dest 内的同名文件，且没有合法用途。
t_begin "fa_backup_create: label 越界（../evil）时 exit 2 且 $dest 外的哨兵文件原封不动（I1）"
destparent=$(cd "$dest/.." && pwd -P)
sentinel="$destparent/evil.bundle"   # 修前 rm -f 删掉、随后 git bundle 覆写的正是这里
printf 'SENTINEL-DO-NOT-DELETE\n' > "$sentinel"
out=$( cd "$repo" && fa_backup_create "$dest" "../evil" 2>/dev/null ); rc=$?
assert_exit 2 "$rc"
assert_file "$sentinel"
assert_eq "$(cat "$sentinel")" "SENTINEL-DO-NOT-DELETE"

t_begin "fa_backup_create: label 为 .. 时 exit 2（I1）"
( cd "$repo" && fa_backup_create "$dest" ".." 2>/dev/null ); assert_exit 2 "$?"

t_begin "fa_backup_create: label 为 . 时 exit 2（I1）"
( cd "$repo" && fa_backup_create "$dest" "." 2>/dev/null ); assert_exit 2 "$?"

t_begin "fa_backup_create: label 为空串时 exit 2（I1）"
( cd "$repo" && fa_backup_create "$dest" "" 2>/dev/null ); assert_exit 2 "$?"

t_begin "fa_backup_create: label 含斜杠（a/b）时 exit 2（I1）"
( cd "$repo" && fa_backup_create "$dest" "a/b" 2>/dev/null ); assert_exit 2 "$?"

t_begin "fa_backup_create: label 含反斜杠时 exit 2（I1；Windows 上也是路径分隔符）"
( cd "$repo" && fa_backup_create "$dest" 'a\b' 2>/dev/null ); assert_exit 2 "$?"

# 正例：白名单不能过窄。时间戳形态（生产 label 最可能长成的样子）必须原样接受，
# 且 stdout 契约（打印 bundle 路径）不变。
t_begin "fa_backup_create: 白名单内的正常 label 仍可用（I1 正例）"
out=$( cd "$repo" && fa_backup_create "$dest" "2026-09-17T22.30_v1-x" ); rc=$?
assert_exit 0 "$rc"
assert_eq "$out" "$dest/2026-09-17T22.30_v1-x.bundle"
assert_file "$dest/2026-09-17T22.30_v1-x.bundle"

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

t_begin "fa_backup_drill: 成功之后不在演练目录里留下克隆（tier 里不再多一份完整拷贝）"
# 演练落点由调用方给，而三个调用方给的都是 tier 目录之内（prepare: <tier>/drill、
# preflight: <tier>/pf-drill）—— 留着它就是永久多一份拷贝。这里的 $d2 用变量接住
# （"$(fa_tmp)" 每次都是新目录，拿它没法断言）。
d2=$(fa_tmp)
out=$( cd "$repo" && fa_backup_drill "$dest/b1.bundle" "$d2" "$head_sha" ); rc=$?
assert_exit 0 "$rc"
assert_eq "$out" "$head_sha"          # 正面控制：它确实演练了（不是没跑就返回 0）
assert_no_file "$d2/drill"
assert_file "$dest/b1.bundle"        # 反面控制：删的是演练的克隆，不是备份本身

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

# 极性：新鲜度判据是 `[ "$age" -lt "$max_age" ]`，它对**负数恒真**。所以 mtime 在未来
# 时返回一个负数 = 把"应当在闸门上失败"的状态读成"新鲜"（实测旧行为：−103377768）。
# 伪造只需一行 `touch -t 203001010000`，正好是最该挡住的那一类。
t_begin "fa_backup_age: mtime 在未来 → exit 7，绝不返回负数（否则新鲜度闸门恒真）"
sleep 1
( cd "$repo" && fa_backup_age "$dest" ); rc=$?          # 正面控制：改 mtime 之前它是好的
assert_exit 0 "$rc"
touch -t 203001010000 "$dest/b2.bundle" 2>/dev/null
out=$( cd "$repo" && fa_backup_age "$dest" 2>/dev/null ); rc=$?
assert_exit 7 "$rc"
assert_eq "$out" ""
# 非空洞：被 touch 的那个文件仍是 `fa_backup_latest` 选中的那个（否则上面那条 7 可能
# 来自"没有 bundle"，与极性无关）。
assert_eq "$( cd "$repo" && fa_backup_latest "$dest" )" "$dest/b2.bundle"
# 收尾：把时间戳还给现在，免得后面的用例（如果有）读到一个来自未来的最新件
touch "$dest/b2.bundle" 2>/dev/null

t_summary
