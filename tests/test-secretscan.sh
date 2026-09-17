#!/usr/bin/env bash
# Tests for scripts/sdd-fullauto-lib/secretscan.sh
set -uo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=tests/lib.sh
. "$here/lib.sh"
# shellcheck source=scripts/sdd-fullauto-lib/common.sh
. "$here/../scripts/sdd-fullauto-lib/common.sh"
# shellcheck source=scripts/sdd-fullauto-lib/secretscan.sh
. "$here/../scripts/sdd-fullauto-lib/secretscan.sh"
trap fa_cleanup EXIT

repo=$(make_tmp_repo)
work=$(fa_tmp)

# 夹具字面量必须运行时拼装：把真密钥模式写进测试文件会让测试文件自己被扫中。
FAKE_SK="sk-$(printf 'a%.0s' {1..24})"
FAKE_GHP="ghp_$(printf 'b%.0s' {1..24})"
FAKE_AWS="AKIA$(printf 'C%.0s' {1..16})"
FAKE_KEY="$(printf -- '-----%s RSA PRIVATE KEY-----' BEGIN)"

# ---------- fa_secret_rules_file ----------
t_begin "fa_secret_rules_file: 指向存在的规则文件"
out=$(fa_secret_rules_file); rc=$?
assert_exit 0 "$rc"
assert_file "$out"

# ---------- 干净文件 ----------
printf 'hello world\nnothing to see\n' > "$work/clean.txt"
t_begin "fa_secret_scan_paths: 干净文件 exit 0 且无输出"
out=$(fa_secret_scan_paths "$work/clean.txt"); rc=$?
assert_exit 0 "$rc"
assert_eq "$out" ""

# ---------- 内容规则 ----------
printf 'key = %s\n' "$FAKE_SK" > "$work/sk.txt"
t_begin "fa_secret_scan_paths: 命中 OpenAI 风格密钥 exit 8"
out=$(fa_secret_scan_paths "$work/sk.txt"); rc=$?
assert_exit 8 "$rc"
assert_contains "$out" "content:"

t_begin "fa_secret_scan_paths: 命中行带行号"
assert_contains "$out" ":1:content:"

printf 'x = %s\n' "$FAKE_AWS" > "$work/aws.txt"
t_begin "fa_secret_scan_paths: 命中 AWS access key id"
( fa_secret_scan_paths "$work/aws.txt" >/dev/null 2>&1 ); assert_exit 8 "$?"

printf '# %s\n' "$FAKE_GHP" > "$work/ghp.txt"
t_begin "fa_secret_scan_paths: 命中 GitHub PAT"
( fa_secret_scan_paths "$work/ghp.txt" >/dev/null 2>&1 ); assert_exit 8 "$?"

printf '%s\nMIIEow\n' "$FAKE_KEY" > "$work/pem.txt"
t_begin "fa_secret_scan_paths: 命中私钥头"
( fa_secret_scan_paths "$work/pem.txt" >/dev/null 2>&1 ); assert_exit 8 "$?"

# ---------- 文件名规则 ----------
printf 'harmless=1\n' > "$work/prod.env"
t_begin "fa_secret_scan_paths: 内容无害但文件名命中 .env"
out=$(fa_secret_scan_paths "$work/prod.env"); rc=$?
assert_exit 8 "$rc"
assert_contains "$out" "name:"

printf 'harmless=1\n' > "$work/fiverr_cookie_small.txt"
t_begin "fa_secret_scan_paths: 命中 cookie 文件名（本机真实场景）"
( fa_secret_scan_paths "$work/fiverr_cookie_small.txt" >/dev/null 2>&1 ); assert_exit 8 "$?"

# ---------- 自排除 ----------
t_begin "fa_secret_scan_paths: 规则文件自身不被命中（否则每次推送都死锁）"
rules=$(fa_secret_rules_file)
out=$(fa_secret_scan_paths "$rules"); rc=$?
assert_exit 0 "$rc"
assert_eq "$out" ""

# ---------- 多文件聚合 ----------
t_begin "fa_secret_scan_paths: 多文件命中聚合到一次调用"
out=$(fa_secret_scan_paths "$work/clean.txt" "$work/sk.txt" "$work/aws.txt"); rc=$?
assert_exit 8 "$rc"
assert_contains "$out" "sk.txt"
assert_contains "$out" "aws.txt"

# ---------- 忽略清单 ----------
printf '%s\n' "$work/sk.txt" > "$work/ignore.txt"
t_begin "fa_secret_scan_paths: FA_SECRETSCAN_IGNORE 可豁免"
out=$( cd "$repo" && FA_SECRETSCAN_IGNORE="$work/ignore.txt" fa_secret_scan_paths "$work/sk.txt" ); rc=$?
assert_exit 0 "$rc"

# ---------- scan_tracked ----------
cp "$work/clean.txt" "$repo/ok.txt"
( cd "$repo" && git add ok.txt && git commit -qm "add ok" ) >/dev/null 2>&1
t_begin "fa_secret_scan_tracked: 干净仓库 exit 0"
out=$( cd "$repo" && fa_secret_scan_tracked ); rc=$?
assert_exit 0 "$rc"

cp "$work/sk.txt" "$repo/bad.txt"
( cd "$repo" && git add bad.txt ) >/dev/null 2>&1
t_begin "fa_secret_scan_tracked: 已跟踪文件含密钥 exit 8"
out=$( cd "$repo" && fa_secret_scan_tracked ); rc=$?
assert_exit 8 "$rc"
assert_contains "$out" "bad.txt"

t_begin "fa_secret_scan_tracked: 未跟踪文件不在扫描范围（已知局限，SPEC §2.3）"
( cd "$repo" && printf 'k = %s\n' "$FAKE_SK" > untracked_secret.txt ) >/dev/null 2>&1
out=$( cd "$repo" && fa_secret_scan_tracked ); rc=$?
assert_exit 8 "$rc"
assert_not_contains "$out" "untracked_secret.txt"

# ---------- 输出噪声：只出命中行 ----------
# 哨兵 END 是必需的：命令替换会吃掉尾随换行，没有它，噪声全在尾部时这条断言
# 会"通过" —— 而那正是旧实现的样子（命中行在前、每文件一个空行在后）。
t_begin "fa_secret_scan_tracked: 只输出命中行，不夹带空行噪声"
out=$( cd "$repo" && { fa_secret_scan_tracked; printf 'END\n'; } )
blanks=$(printf '%s\n' "$out" | grep -c '^$')
assert_eq "$blanks" "0"

# ---------- 自排除按 basename（接受假阴性），但库目录本身不豁免 ----------
cp "$work/sk.txt" "$repo/secretscan.sh"
mkdir -p "$repo/scripts/sdd-fullauto-lib"
cp "$work/sk.txt" "$repo/scripts/sdd-fullauto-lib/looks_like_common.sh"
( cd "$repo" && git add secretscan.sh scripts/sdd-fullauto-lib/looks_like_common.sh ) >/dev/null 2>&1
t_begin "fa_secret_scan_tracked: 扫描器自己的文件名被自排除（已知假阴性）"
out=$( cd "$repo" && fa_secret_scan_tracked ); rc=$?
assert_not_contains "$out" "secretscan.sh"

t_begin "fa_secret_scan_tracked: 库目录里的真密钥仍被扫出（排除按 basename，不按目录）"
assert_exit 8 "$rc"
assert_contains "$out" "looks_like_common.sh"

# ---------- 失败关闭：规则文件读不到就不许报 clean ----------
mkdir -p "$work/lib"
cp "$here/../scripts/sdd-fullauto-lib/secretscan.sh" "$work/lib/secretscan.sh"
t_begin "fa_secret_scan_paths: 规则文件缺失时失败关闭 rc=1（不是 0）"
out=$( . "$work/lib/secretscan.sh" && fa_secret_scan_paths "$work/sk.txt" 2>/dev/null ); rc=$?
assert_exit 1 "$rc"
assert_eq "$out" ""

: > "$work/lib/secretscan.rules"
t_begin "fa_secret_scan_paths: 规则文件为空时失败关闭 rc=1"
out=$( . "$work/lib/secretscan.sh" && fa_secret_scan_paths "$work/sk.txt" 2>/dev/null ); rc=$?
assert_exit 1 "$rc"
assert_eq "$out" ""

t_summary
