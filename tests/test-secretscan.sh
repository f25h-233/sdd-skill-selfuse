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

# ---------- 自排除只认扫描器自己的三个路径，不认裸文件名（I1）----------
cp "$work/sk.txt" "$repo/secretscan.sh"
mkdir -p "$repo/scripts/sdd-fullauto-lib" "$repo/tests"
cp "$work/sk.txt" "$repo/scripts/sdd-fullauto-lib/looks_like_common.sh"
cp "$work/sk.txt" "$repo/scripts/sdd-fullauto-lib/secretscan.sh"
cp "$work/sk.txt" "$repo/tests/test-secretscan.sh"
( cd "$repo" && git add secretscan.sh scripts/sdd-fullauto-lib/looks_like_common.sh \
    scripts/sdd-fullauto-lib/secretscan.sh tests/test-secretscan.sh ) >/dev/null 2>&1
t_begin "fa_secret_scan_tracked: 别处的同名 secretscan.sh 必须命中（自排除只认自己的路径）"
out=$( cd "$repo" && fa_secret_scan_tracked ); rc=$?
assert_exit 8 "$rc"
n=$(printf '%s\n' "$out" | grep -c '^secretscan\.sh:1:content:')
assert_eq "$n" "1"

t_begin "fa_secret_scan_tracked: 扫描器自己的三个路径仍被排除"
assert_not_contains "$out" "sdd-fullauto-lib/secretscan.sh"
assert_not_contains "$out" "tests/test-secretscan.sh"

t_begin "fa_secret_scan_tracked: 库目录里的真密钥仍被扫出（不豁免整个目录）"
assert_contains "$out" "looks_like_common.sh"

# ---------- 非 ASCII 文件名：git 默认 C-quote 会让它整个被跳过（I3）----------
# 本机全局 core.quotePath=false，恰好把 bug 盖住；所以两种取值都要测。
CJK='密钥文件.txt'
printf 'k = %s\n' "$FAKE_SK" > "$work/$CJK"
t_begin "fa_secret_scan_paths: 直接传非 ASCII 路径也扫得到"
( fa_secret_scan_paths "$work/$CJK" >/dev/null 2>&1 ); assert_exit 8 "$?"

mkdir -p "$repo/cjk"
printf 'k = %s\n' "$FAKE_SK" > "$repo/cjk/$CJK"
( cd "$repo" && git add "cjk/$CJK" ) >/dev/null 2>&1
for qp in true false; do
  ( cd "$repo" && git config core.quotePath "$qp" ) >/dev/null 2>&1
  t_begin "fa_secret_scan_tracked: 非 ASCII 文件名在 core.quotePath=$qp 下仍被扫到"
  out=$( cd "$repo" && fa_secret_scan_tracked ); rc=$?
  assert_exit 8 "$rc"
  assert_contains "$out" "$CJK"
done

# ---------- 非普通文件：不许静默当成干净 ----------
# gitlink 的 sha 必须是真 sha —— 全 0 会被 git 拒掉（cache entry has null sha1），
# 那样这条测试就变成空过了。
mkdir -p "$repo/submod"
sub_sha=$( cd "$repo" && git rev-parse HEAD 2>/dev/null )
( cd "$repo" && git update-index --add --cacheinfo 160000,"$sub_sha",submod ) >/dev/null 2>&1
t_begin "fa_secret_scan_tracked: submodule/gitlink 不静默跳过（stderr 说明）"
sub_mode=$( cd "$repo" && git ls-files -s submod 2>/dev/null | cut -d' ' -f1 )
assert_eq "$sub_mode" "160000"
err=$( cd "$repo" && fa_secret_scan_tracked 2>&1 >/dev/null )
assert_contains "$err" "not a regular file"

# ---------- 规则集自测：这份清单就是规则集的规格 ----------
# must-not 命中 = 误报，会把 hook 逼成 --no-verify；must 命中 = 漏报，等于没这条规则。
# 改规则前先读这里，改完必须全绿。
RULE_MUST_NOT_MATCH='
.env.example
.env.sample
.env.template
deploy.env.template
public.pem
ca-bundle.pem
public_key.pem
docs/secrets.md
docs/secrets/guide.txt
docs/credentials.md
api_credentials.md
cookies/README.md
cookies/notes.txt
'
RULE_MUST_MATCH='
.env
prod.env
config/.env
fiverr_cookie_small.txt
toolkit/cookies/fiverr_cookie_small.txt
credentials.json
credentials.yaml
secrets.yaml
secret_config.json
id_rsa
id_ed25519
keystore.p12
'
mkdir -p "$work/namerules"
while IFS= read -r rel; do
  [ -n "$rel" ] || continue
  mkdir -p "$work/namerules/$(dirname "$rel")"
  printf 'harmless=1\n' > "$work/namerules/$rel"
done <<EOF
$RULE_MUST_NOT_MATCH
$RULE_MUST_MATCH
EOF

while IFS= read -r rel; do
  [ -n "$rel" ] || continue
  t_begin "规则自测·不许误报: $rel"
  # 文件必须先真实存在：不存在时扫描器会跳过并返回 0，断言就会空过。
  assert_file "$work/namerules/$rel"
  ( fa_secret_scan_paths "$work/namerules/$rel" >/dev/null 2>&1 ); assert_exit 0 "$?"
done <<EOF
$RULE_MUST_NOT_MATCH
EOF

while IFS= read -r rel; do
  [ -n "$rel" ] || continue
  t_begin "规则自测·必须命中: $rel"
  assert_file "$work/namerules/$rel"
  ( fa_secret_scan_paths "$work/namerules/$rel" >/dev/null 2>&1 ); assert_exit 8 "$?"
done <<EOF
$RULE_MUST_MATCH
EOF

# ---------- 失败关闭：规则读不到 / 一条都用不上 ----------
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

printf '\n' > "$work/lib/secretscan.rules"
t_begin "fa_secret_scan_paths: 规则文件只有换行时失败关闭 rc=1"
( . "$work/lib/secretscan.sh" && fa_secret_scan_paths "$work/sk.txt" >/dev/null 2>&1 ); assert_exit 1 "$?"

printf '   \t \n' > "$work/lib/secretscan.rules"
t_begin "fa_secret_scan_paths: 规则文件只有空白时失败关闭 rc=1"
( . "$work/lib/secretscan.sh" && fa_secret_scan_paths "$work/sk.txt" >/dev/null 2>&1 ); assert_exit 1 "$?"

printf '# 只有注释\n#\n' > "$work/lib/secretscan.rules"
t_begin "fa_secret_scan_paths: 规则文件只有注释时失败关闭 rc=1"
( . "$work/lib/secretscan.sh" && fa_secret_scan_paths "$work/sk.txt" >/dev/null 2>&1 ); assert_exit 1 "$?"

# ---------- 规则校验：坏规则必须报错，不许静默失效 ----------
printf 'content:AKIA[0-9A-Z{16}\n' > "$work/lib/secretscan.rules"
t_begin "fa_secret_scan_paths: 坏 ERE 失败关闭 rc=1 且诊断指到行号"
out=$( . "$work/lib/secretscan.sh" && fa_secret_scan_paths "$work/sk.txt" 2>/dev/null ); rc=$?
assert_exit 1 "$rc"
err=$( . "$work/lib/secretscan.sh" && fa_secret_scan_paths "$work/sk.txt" 2>&1 >/dev/null )
assert_contains "$err" "line 1"

printf 'name:*.env\nkindX:whatever\n' > "$work/lib/secretscan.rules"
t_begin "fa_secret_scan_paths: 未知 kind 失败关闭 rc=1 且诊断指到行号"
out=$( . "$work/lib/secretscan.sh" && fa_secret_scan_paths "$work/sk.txt" 2>/dev/null ); rc=$?
assert_exit 1 "$rc"
err=$( . "$work/lib/secretscan.sh" && fa_secret_scan_paths "$work/sk.txt" 2>&1 >/dev/null )
assert_contains "$err" "line 2"

printf '    content:sk-[A-Za-z0-9]{20,}\n' > "$work/lib/secretscan.rules"
t_begin "fa_secret_scan_paths: 缩进的规则行失败关闭 rc=1（不许悄悄等于没写）"
( . "$work/lib/secretscan.sh" && fa_secret_scan_paths "$work/sk.txt" >/dev/null 2>&1 ); assert_exit 1 "$?"

# 区间量词少了右括号：grep 把它当字面量（退出 1，不是 2），编译检查看不见，
# 于是规则永远匹配不上而扫描报"干净"。这条是 C2 里唯一编译检查盖不住的写法。
printf 'content:sk-[A-Za-z0-9]{20,\n' > "$work/lib/secretscan.rules"
t_begin "fa_secret_scan_paths: 区间量词缺右括号失败关闭 rc=1 且诊断指到行号"
out=$( . "$work/lib/secretscan.sh" && fa_secret_scan_paths "$work/sk.txt" 2>/dev/null ); rc=$?
assert_exit 1 "$rc"
assert_eq "$out" ""
err=$( . "$work/lib/secretscan.sh" && fa_secret_scan_paths "$work/sk.txt" 2>&1 >/dev/null )
assert_contains "$err" "line 1"
assert_contains "$err" "never closed"

# 反向：合法的字面量 { 不许被这条校验误伤。校验过宽会把用户写对的规则判死，
# 那同样是把闸门变成 --no-verify 的理由（I2 的同一条道理）。
printf 'x = ok{brace\n' > "$work/brace.txt"
printf 'content:ok\\{brace\n' > "$work/lib/secretscan.rules"
t_begin "fa_secret_scan_paths: 转义的字面量 { 不被误判为坏规则（仍能命中）"
( . "$work/lib/secretscan.sh" && fa_secret_scan_paths "$work/brace.txt" >/dev/null 2>&1 ); assert_exit 8 "$?"

printf 'content:ok[{]brace\n' > "$work/lib/secretscan.rules"
t_begin "fa_secret_scan_paths: 括号表达式里的 { 不被误判为坏规则（仍能命中）"
( . "$work/lib/secretscan.sh" && fa_secret_scan_paths "$work/brace.txt" >/dev/null 2>&1 ); assert_exit 8 "$?"

t_summary
