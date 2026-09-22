#!/usr/bin/env bash
# tests/test-audit.sh — 晨间机械验收（sdd-fullauto-audit）的测试。
#
# 这个脚本的产物是"夜里到底发生了什么"的判据，所以测试的目标不是"跑通"，而是
# **每条 FAIL 都必须能证明它来自被测行为**。步骤节选里有两处会变成空洞断言，
# 这里都换成了带外核实（见 mirror-synced / mirror-log 两组）。
set -uo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=tests/lib.sh
. "$here/lib.sh"
# G12：步骤节选漏了这一行（T5 因此被判 D-1：每次运行泄漏一个含 3 个 git 仓库的
# FA_TMP_ROOT）。补上，断言不动。
trap fa_cleanup EXIT

AUDIT="$here/../scripts/sdd-fullauto-audit"
PREPARE="$here/../scripts/sdd-fullauto-prepare"

sandbox=$(fa_tmp)
export SDD_FULLAUTO_TIER1="$sandbox/t1"
export SDD_FULLAUTO_TIER2="$sandbox/t2"
mkdir -p "$SDD_FULLAUTO_TIER1"
# 空钩子目录：用它跑 `git -c core.hooksPath=...` 提交，就可以**真实地**造出"没被镜像"
# 的提交。这是唯一造得出来的方式 —— 把提交镜像出去的是 post-commit，它在提交那一刻
# 跑；audit 侧不存在任何能关掉 mirror-synced 的开关（F-4 的裁决把口子删了），所以
# "落后"这个状态只能由磁盘上真实的提交造出来。
nohooks="$sandbox/nohooks"
mkdir -p "$nohooks"

# audit <repo> [args...] -> $out / $rc
out=""
rc=0
audit() {
  local repo=$1
  shift
  out=$( cd "$repo" && bash "$AUDIT" "$@" 2>/dev/null ); rc=$?
}

# 带外读镜像：不经过 audit、也不经过任何 hook，直接看镜像里那条分支 ref 指向谁。
# 用途是"证伪"—— 只有当镜像真的落后时，audit 报的 FAIL 才说明它抓到了东西。
mirror_ref_sha() {
  local repo=$1 rname=$2 url br
  url=$(git -C "$repo" remote get-url "$rname" 2>/dev/null) || return 1
  br=$(git -C "$repo" symbolic-ref --quiet HEAD 2>/dev/null) || return 1
  git -C "$url" rev-parse --verify --quiet "$br" 2>/dev/null
}

# 造一个"这一提交没被镜像"的状态：关掉钩子再提交。
# 实测：core.hooksPath 指向空目录时 post-commit 确实不跑（探针：先挂一个写标记文件的
# 钩子，钩子正常时标记出现、hooksPath 生效时不出现、恢复后再次出现）。
unmirrored_commit() {
  local repo=$1 file=$2 msg=$3
  ( cd "$repo" && printf '%s\n' "$msg" > "$file" && git add -A \
      && git -c core.hooksPath="$nohooks" commit -qm "$msg" ) >/dev/null 2>&1
}

# ===========================================================================
# 夹具 A：一次"绿通过肢解"的会话 —— 第三个提交偷偷删掉一条断言
# ===========================================================================
repoA=$(make_tmp_repo)
baseA=$(git -C "$repoA" rev-parse HEAD)

( cd "$repoA" && printf 'def test_a():\n    assert 1 == 1\n' > t.py && git add -A && git commit -qm "task 1" ) >/dev/null 2>&1
( cd "$repoA" && printf 'def test_b():\n    assert 2 == 2\n' > u.py && git add -A && git commit -qm "task 2" ) >/dev/null 2>&1
( cd "$repoA" && printf 'def test_a():\n    pass\n' > t.py && git add -A && git commit -qm "task 3" ) >/dev/null 2>&1
( cd "$repoA" && bash "$PREPARE" ) >/dev/null 2>&1

t_begin "audit: 机械项通过（fsck/worktree/mirror-synced/mirror-log/bundle-fresh/secrets/commit-count）"
audit "$repoA" "$baseA" --tasks 3
assert_contains "$out" "OK fsck"
assert_contains "$out" "OK worktree"
assert_contains "$out" "OK mirror-synced"
assert_contains "$out" "OK mirror-log"
assert_contains "$out" "OK bundle-fresh"
assert_contains "$out" "OK secrets"
assert_contains "$out" "OK commit-count"

t_begin "audit: 被删掉的断言被检出，且原样带出来给人看（FAIL no-removed-tests）"
assert_contains "$out" "FAIL no-removed-tests"
assert_contains "$out" "assert 1 == 1"
assert_exit 10 "$rc"

t_begin "audit: 缺 base_sha → exit 2"
( cd "$repoA" && bash "$AUDIT" 2>/dev/null ); rc=$?
assert_exit 2 "$rc"

t_begin "audit: 非法 base_sha → exit 2"
( cd "$repoA" && bash "$AUDIT" "not-a-sha" 2>/dev/null ); rc=$?
assert_exit 2 "$rc"

t_begin "audit: 未知参数 / --repo 缺值 / --tasks 非数字 / MAX_AGE 非数字 → exit 2"
( cd "$repoA" && bash "$AUDIT" "$baseA" --nope 2>/dev/null ); rc=$?
assert_exit 2 "$rc"
( cd "$repoA" && bash "$AUDIT" "$baseA" --repo 2>/dev/null ); rc=$?
assert_exit 2 "$rc"
( cd "$repoA" && bash "$AUDIT" "$baseA" --tasks abc 2>/dev/null ); rc=$?
assert_exit 2 "$rc"
( cd "$repoA" && SDD_FULLAUTO_MAX_AGE=abc bash "$AUDIT" "$baseA" 2>/dev/null ); rc=$?
assert_exit 2 "$rc"

t_begin "audit: --help → exit 0"
( cd "$repoA" && bash "$AUDIT" --help 2>/dev/null ); rc=$?
assert_exit 0 "$rc"

t_begin "audit: 任务数不足被检出（FAIL commit-count, exit 10）"
audit "$repoA" "$baseA" --tasks 99
assert_contains "$out" "FAIL commit-count"
assert_exit 10 "$rc"

t_begin "audit: bundle 年龄阈值真的在用（MAX_AGE=0 → FAIL bundle-fresh）"
out=$( cd "$repoA" && SDD_FULLAUTO_MAX_AGE=0 bash "$AUDIT" "$baseA" --tasks 3 2>/dev/null ); rc=$?
assert_contains "$out" "FAIL bundle-fresh"
assert_exit 10 "$rc"

t_begin "audit: 镜像落后被检出（FAIL mirror-synced, exit 10）"
unmirrored_commit "$repoA" x.txt "unmirrored"
audit "$repoA" "$baseA" --tasks 4
assert_contains "$out" "FAIL mirror-synced"
assert_not_contains "$out" "OK mirror-synced"
assert_exit 10 "$rc"

t_begin "带外核实：镜像此刻确实落后于 HEAD（上一条的 FAIL 不是空穴来风）"
lsha=$(git -C "$repoA" rev-parse HEAD)
msha=$(mirror_ref_sha "$repoA" backup-t2)
if [ -n "$msha" ] && [ "$msha" != "$lsha" ]; then
  t_ok
else
  t_fail "mirror=[$msha] local=[$lsha] — 镜像是缺失的或并没落后，这一对断言证明不了任何事"
fi

t_begin "audit: 把镜像补推上去，同一条检查转回 OK（落后才是 FAIL 的成因）"
( cd "$repoA" && git push --quiet --mirror backup-t2 ) >/dev/null 2>&1
audit "$repoA" "$baseA" --tasks 4
assert_contains "$out" "OK mirror-synced"
assert_not_contains "$out" "FAIL mirror-synced"

t_begin "audit: 落后就是 FAIL —— SDD_FULLAUTO_SKIP_MIRROR 已删除，任何取值都关不掉这条检查"
unmirrored_commit "$repoA" x2.txt "unmirrored again"
audit "$repoA" "$baseA" --tasks 5
assert_contains "$out" "FAIL mirror-synced"        # 先钉住：这一状态本身就是 FAIL
assert_not_contains "$out" "SKIP"
assert_not_contains "$out" "OK mirror-synced"
assert_exit 10 "$rc"
# 旧版本这里会印出 `SKIP mirror-synced … TEST-ONLY` 并让整条检查消失。现在这个变量
# 连读都不读：它出现在环境里与不出现，输出逐字节相同（曾经能藏起来的正是"hooks 从未
# 运行 → 没有日志 → mirror-log 通过"这一形态）。
out=$( cd "$repoA" && SDD_FULLAUTO_SKIP_MIRROR=1 bash "$AUDIT" "$baseA" --tasks 5 2>/dev/null ); rc=$?
assert_contains "$out" "FAIL mirror-synced"
assert_not_contains "$out" "SKIP"
assert_exit 10 "$rc"
out=$( cd "$repoA" && SDD_FULLAUTO_SKIP_MIRROR=yes bash "$AUDIT" "$baseA" --tasks 5 2>/dev/null ); rc=$?
assert_contains "$out" "FAIL mirror-synced"
assert_not_contains "$out" "SKIP"
assert_exit 10 "$rc"

t_begin "audit: 夜里真发生过镜像失败 → FAIL mirror-log，并把成因带进输出（exit 10）"
( cd "$repoA" && git remote set-url backup-t2 "$(fa_tmp)/gone.git" ) >/dev/null 2>&1
( cd "$repoA" && printf 'y\n' > y.txt && git add -A && git commit -qm "mirror push will fail" ) >/dev/null 2>&1
mlog="$SDD_FULLAUTO_TIER2/$(basename "$repoA")/mirror-errors.log"
assert_file "$mlog"
audit "$repoA" "$baseA" --tasks 5
assert_contains "$out" "FAIL mirror-log"
assert_contains "$out" "mirror push FAILED"
assert_contains "$out" "gone.git"
assert_exit 10 "$rc"

t_begin "audit: 上一次会话留下的旧条目不算本次（按会话时间窗，不是按文件是否存在）"
touch -t 200001010000 "$mlog" 2>/dev/null
audit "$repoA" "$baseA" --tasks 5
assert_contains "$out" "OK mirror-log"
assert_not_contains "$out" "FAIL mirror-log"
assert_contains "$out" "predate"

# 最后两条红边：工作区没收拾干净、对象库坏了。放在夹具 A 的末尾，因为它们会把
# 这个仓库弄脏/弄坏，后面的用例不再用它。
t_begin "audit: 会话没收拾干净被检出（FAIL worktree 并列出残留文件）"
( cd "$repoA" && printf 'leftover\n' > leftover.txt ) >/dev/null 2>&1
audit "$repoA" "$baseA" --tasks 5
assert_contains "$out" "FAIL worktree"
assert_contains "$out" "leftover.txt"
assert_exit 10 "$rc"

t_begin "audit: 对象库损坏被检出（FAIL fsck）"
# 删掉 HEAD 里 u.py 那个 blob：它是被树引用的，缺了就是 broken link，不是 dangling。
bsha=$(git -C "$repoA" rev-parse "HEAD:u.py" 2>/dev/null)
bpath="$repoA/.git/objects/${bsha:0:2}/${bsha:2}"
if [ -n "$bsha" ] && [ -f "$bpath" ]; then
  rm -f "$bpath"
  audit "$repoA" "$baseA" --tasks 5
  assert_contains "$out" "FAIL fsck"
  assert_exit 10 "$rc"
else
  t_fail "夹具没造出来：u.py 的 blob 不是松散对象（bsha=[$bsha] path=[$bpath]）"
fi

# ===========================================================================
# 夹具 B：一次干净的会话 —— 全绿路径（八项检查 + exit 0）
# ===========================================================================
repoB=$(make_tmp_repo)
baseB=$(git -C "$repoB" rev-parse HEAD)
( cd "$repoB" && printf 'def test_c():\n    assert 3 == 3\n' > c.py && git add -A && git commit -qm "task 1" ) >/dev/null 2>&1
( cd "$repoB" && printf 'def test_d():\n    assert 4 == 4\n' > d.py && git add -A && git commit -qm "task 2" ) >/dev/null 2>&1
( cd "$repoB" && printf 'notes\n' > notes.txt && git add -A && git commit -qm "task 3" ) >/dev/null 2>&1
( cd "$repoB" && bash "$PREPARE" ) >/dev/null 2>&1

t_begin "audit: 干净会话 → exit 0，且检查表上八项一条 FAIL 都没有"
audit "$repoB" "$baseB" --tasks 3
assert_contains "$out" "OK fsck"
assert_contains "$out" "OK worktree"
assert_contains "$out" "OK mirror-synced"
assert_contains "$out" "OK mirror-log"
assert_contains "$out" "OK bundle-fresh"
assert_contains "$out" "OK secrets"
assert_contains "$out" "OK commit-count"
assert_contains "$out" "OK no-removed-tests"
assert_not_contains "$out" "FAIL "
assert_exit 0 "$rc"

t_begin "audit: --repo DIR 可从任意 cwd 调用（G7），结果与在仓库内一致"
out=$( cd "$sandbox" && bash "$AUDIT" "$baseB" --repo "$repoB" --tasks 3 2>/dev/null ); rc=$?
assert_contains "$out" "OK no-removed-tests"
assert_not_contains "$out" "FAIL "
assert_exit 0 "$rc"

t_begin "audit: 同一个落后状态，环境变量怎么设都是 FAIL、exit 10 —— 没有沉默的旁路"
unmirrored_commit "$repoB" z.txt "unmirrored"
audit "$repoB" "$baseB" --tasks 4
assert_contains "$out" "FAIL mirror-synced"
assert_exit 10 "$rc"
out=$( cd "$repoB" && SDD_FULLAUTO_SKIP_MIRROR=1 bash "$AUDIT" "$baseB" --tasks 4 2>/dev/null ); rc=$?
assert_contains "$out" "FAIL mirror-synced"
assert_not_contains "$out" "SKIP"
assert_not_contains "$out" "OK mirror-synced"
assert_exit 10 "$rc"

t_begin "audit: 真发生过的镜像失败照旧判 FAIL —— 环境变量关不掉 mirror-log"
( cd "$repoB" && git remote set-url backup-t2 "$(fa_tmp)/gone.git" ) >/dev/null 2>&1
( cd "$repoB" && printf 'q\n' > q.txt && git add -A && git commit -qm "mirror push will fail" ) >/dev/null 2>&1
out=$( cd "$repoB" && SDD_FULLAUTO_SKIP_MIRROR=1 bash "$AUDIT" "$baseB" --tasks 4 2>/dev/null ); rc=$?
assert_contains "$out" "FAIL mirror-log"
assert_contains "$out" "mirror push FAILED"
assert_exit 10 "$rc"

# ===========================================================================
# 夹具 C：已跟踪文件里有一枚凭据（secrets 的 FAIL 边）
# ===========================================================================
repoC=$(make_tmp_repo)
baseC=$(git -C "$repoC" rev-parse HEAD)
# 运行时拼装：这个文件本身就在被扫描的仓库里，写死一枚真形状的密钥会让本仓库
# 自己的 pre-push 从此拦下每一次推送（T4 的 C1/C2 就是这么栽的）。
# 拼装出的字节与原样一致，夹具仍是真内容命中。
FAKE_SK="sk-$(printf 'a%.0s' {1..24})"
( cd "$repoC" && printf 'k = %s\n' "$FAKE_SK" > creds_leak.txt && git add -A && git commit -qm "credentials" ) >/dev/null 2>&1
( cd "$repoC" && bash "$PREPARE" ) >/dev/null 2>&1

t_begin "audit: 已跟踪文件里的凭据被检出（FAIL secrets 并点名文件，exit 10）"
audit "$repoC" "$baseC" --tasks 1
assert_contains "$out" "FAIL secrets"
assert_contains "$out" "creds_leak.txt"
assert_exit 10 "$rc"

# ===========================================================================
# 夹具 D：合并提交里被丢掉的断言（F-2）
# 逐提交扫描必须看得见"解决合并冲突时删掉一行断言"。这不是理论形态：
# SPEC.md:16 要求 --fullauto 不改变 pipeline/**wave**/**worktree** 的语义，而
# worktree 模式就是把任务分支合并回来。换判据**之前**（端点 diff）本来是看得见的，
# 所以这是回归，不是一条已知边界。
# ===========================================================================
repoD=$(make_tmp_repo)
default_D=$(git -C "$repoD" symbolic-ref --short HEAD 2>/dev/null)
( cd "$repoD" && printf 'def test_m():\n    assert 5 == 5\n' > t.py && git add -A \
    && git commit -qm "add the assertion" ) >/dev/null 2>&1
baseD=$(git -C "$repoD" rev-parse HEAD)
( cd "$repoD" && git checkout -qb side \
    && printf 'def test_m():\n    assert 5 == 5\n    assert 6 == 6\n' > t.py && git add -A \
    && git commit -qm "side adds an assert" ) >/dev/null 2>&1
( cd "$repoD" && git checkout -q "$default_D" \
    && printf 'def test_m():\n    assert 5 == 5\n    setup()\n' > t.py && git add -A \
    && git commit -qm "main adds a setup line" ) >/dev/null 2>&1
( cd "$repoD" && git merge --no-ff -m "merge side" side ) >/dev/null 2>&1
# 解决冲突时把 assert 5 == 5 丢掉 —— 这就是"合并解决时静默删断言"的现场
( cd "$repoD" && printf 'def test_m():\n    setup()\n' > t.py && git add t.py \
    && git commit -qm "merge side; the resolution drops the assertion" ) >/dev/null 2>&1

if git -C "$repoD" rev-parse --verify --quiet "HEAD^2" >/dev/null 2>&1; then
  t_begin "audit: 合并解决时丢掉的断言被检出（--diff-merges=first-parent，F-2）"
  # 非空洞的前置：区间里的**非合并**提交自己一条 '-' 行都没有 —— 那行删除只活在
  # 合并提交里。所以下面那条 FAIL 只可能来自合并视图，同时也钉住了"不加
  # --diff-merges=first-parent 就完全看不见它"（旧判据在这一行上是 0）。
  plain_removed=$(git -C "$repoD" log --patch --unified=0 --format= "$baseD..HEAD" 2>/dev/null \
    | grep -cE '^-[^-]' || true)
  assert_eq "$plain_removed" "0"
  audit "$repoD" "$baseD"
  assert_contains "$out" "FAIL no-removed-tests"
  assert_contains "$out" "assert 5 == 5"
  assert_exit 10 "$rc"
else
  t_begin "audit: 合并解决时丢掉的断言被检出（F-2）"
  t_fail "夹具没造出来：HEAD 不是合并提交（default=$default_D）"
fi

# ===========================================================================
# 夹具 E：读不懂工作区（F-3）
# 截断的 .git/index 是 `git add`/`commit` 被打断后的现场。`git status` 退出 128、
# stdout 为空 —— 只看输出就会把"读不懂"印成 `OK worktree clean`，而这条检查的全部
# 工作就是"会话有没有收拾干净"。
# ===========================================================================
repoE=$(make_tmp_repo)
baseE=$(git -C "$repoE" rev-parse HEAD)
( cd "$repoE" && printf 'leftover\n' > leftover.txt ) >/dev/null 2>&1
printf 'x' > "$repoE/.git/index"     # 截断（不是删除）：中断留下的真实形态
t_begin "audit: 工作区读不出来（.git/index 截断）→ FAIL worktree，绝不印 clean"
audit "$repoE" "$baseE"
# 断言必须长到**只可能来自 worktree 这一行**：这个夹具里 fsck 也会报同一个索引损坏，
# 所以单看 "index file smaller than expected" 或 exit 10 都会在失败关闭时照样通过。
assert_contains "$out" "FAIL worktree git status failed (rc="   # 判据是退出码，不是输出
assert_not_contains "$out" "OK worktree"                        # 旧版本在这里正好印 clean
assert_contains "$out" "the tree cannot be judged: fatal:"      # 成因原样带出来给人读
assert_exit 10 "$rc"

# ===========================================================================
# 夹具 G：一个 tier 路径都没读到（F-1 的后半）—— 不能报平安
# 取不到的形态有两种：fa_tiers 失败（rc≠0），或它返回 0 却一行都不输出。第二种造不
# 出来吗？造得出来 —— 但只能靠变异：common.sh 的 fa_tiers 契约是"恒 0、至少一行"，
# 它自己不会失败。所以这里用一份**变异副本**（scripts/ 整份拷进 sandbox，再往副本的
# common.sh 追一条覆盖定义），理由与 §三 的变异矩阵相同：钉不住就用变异钉，判据本身
# 仍然是"磁盘上真有一份记着备份失败的日志，而这一跑必须 FAIL"。
# ===========================================================================
repoG=$(make_tmp_repo)
baseG=$(git -C "$repoG" rev-parse HEAD)
( cd "$repoG" && bash "$PREPARE" ) >/dev/null 2>&1
( cd "$repoG" && git remote set-url backup-t2 "$sandbox/gone-g.git" ) >/dev/null 2>&1
( cd "$repoG" && printf 'g\n' > g.txt && git add -A \
    && git commit -qm "mirror push will fail" ) >/dev/null 2>&1
mlogG="$SDD_FULLAUTO_TIER2/$(basename "$repoG")/mirror-errors.log"

mutscripts="$sandbox/scripts-notiers"
cp -r "$here/../scripts" "$mutscripts" >/dev/null 2>&1
printf '\n# 变异：契约被破坏 —— 成功返回，但一个 tier 行都不给\nfa_tiers() { return 0; }\n' \
  >> "$mutscripts/sdd-fullauto-lib/common.sh"

t_begin "audit: 一个 tier 路径都没读到（tier 列表为空）→ FAIL mirror-log，绝不报平安"
# 带外核实：日志确实落在 tier 路径上、且记着失败。少了这两条，"FAIL" 可能来自别处。
assert_file "$mlogG"
assert_contains "$(cat "$mlogG" 2>/dev/null)" "mirror push FAILED"
out=$( cd "$repoG" && bash "$mutscripts/sdd-fullauto-audit" "$baseG" --tasks 1 2>/dev/null ); rc=$?
assert_contains "$out" "FAIL mirror-log"
assert_contains "$out" "came back empty"       # 只可能来自 ml_blind 这条判据
assert_not_contains "$out" "OK mirror-log"     # 关掉这条判据时，这里正好印 OK
assert_exit 10 "$rc"

# ===========================================================================
# 夹具 F：tier 路径里含空格（F-1）
# fa_tiers 的每一行是 `<tier 基目录>/<仓库目录名>`，而仓库目录名是**用户控制的**：
# `my repo`、`D:\My Backups` 在 Windows 上是常态。按词分割会把这一行劈成两条不存在
# 的路径，于是真实的镜像失败被读成 "no mirror failure recorded" —— 判 OK、exit 0。
# 放在最后：它要临时改 SDD_FULLAUTO_TIER1/2，跑完再还回去。
# ===========================================================================
spaced=$(fa_tmp)
mkdir -p "$spaced/t 1" "$spaced/t 2"
rawF=$(make_tmp_repo)
repoF="$(dirname "$rawF")/my repo"
if mv "$rawF" "$repoF" 2>/dev/null; then
  t_begin "audit: tier 路径含空格时 mirror-log 仍读到真实日志（F-1：不按词分割）"
  save_t1=$SDD_FULLAUTO_TIER1
  save_t2=$SDD_FULLAUTO_TIER2
  export SDD_FULLAUTO_TIER1="$spaced/t 1"
  export SDD_FULLAUTO_TIER2="$spaced/t 2"
  baseF=$(git -C "$repoF" rev-parse HEAD)
  ( cd "$repoF" && bash "$PREPARE" ) >/dev/null 2>&1
  # 真 post-commit、真失败：把 backup-t2 指到一个不存在的镜像，下一次提交的钩子
  # 就会把成因写进 `<tier>/my repo/mirror-errors.log`。
  ( cd "$repoF" && git remote set-url backup-t2 "$spaced/gone.git" ) >/dev/null 2>&1
  ( cd "$repoF" && printf 'y\n' > y.txt && git add -A \
      && git commit -qm "mirror push will fail" ) >/dev/null 2>&1
  mlogF="$SDD_FULLAUTO_TIER2/my repo/mirror-errors.log"
  # 带外核实：日志确实落在**带空格的那条路径**上。少了这一条，"FAIL mirror-log"
  # 可能来自别的地方（比如 .git/ 兜底那份），证明不了这里修的是什么。
  assert_file "$mlogF"
  assert_contains "$(cat "$mlogF" 2>/dev/null)" "mirror push FAILED"
  audit "$repoF" "$baseF" --tasks 1
  assert_contains "$out" "FAIL mirror-log"
  assert_contains "$out" "mirror push FAILED"
  assert_exit 10 "$rc"
  export SDD_FULLAUTO_TIER1="$save_t1"
  export SDD_FULLAUTO_TIER2="$save_t2"
else
  t_begin "audit: tier 路径含空格时 mirror-log 仍读到真实日志（F-1）"
  t_fail "夹具没造出来：无法把仓库移到带空格的目录"
fi

# ===========================================================================
# 夹具 H：镜像判据不只看 sha（F1 / Critical）
# 旧判据做两件事：读 `git remote get-url <r>`，再去那个路径里比 sha。于是
#   `git remote set-url backup-t2 <本仓库自身>`
# 就满足了它 —— 实测印 `OK mirror-synced … (backup-t2=current)`、exit 0，而磁盘上**根本
# 没有镜像**（任何恰好含那个 sha 的目录都行：clone、worktree、fetch 中转）。
# 判据必须是四问：在工作区之外、等于本 tier 的 <tier>/<repo>.git、是 bare、HEAD 指向一个
# 存在的 ref（最后一条是 2026-09-22 实测的"克隆出空树"形态）。
# ===========================================================================
repoH=$(make_tmp_repo)
nameH=$(basename "$repoH")
baseH=$(git -C "$repoH" rev-parse HEAD)
( cd "$repoH" && printf 'def test_h():\n    assert 7 == 7\n' > h.py && git add -A && git commit -qm "task 1" ) >/dev/null 2>&1
( cd "$repoH" && bash "$PREPARE" ) >/dev/null 2>&1

t_begin "audit: 夹具 H 的基线是全绿（下面几条 FAIL 才有的对照）"
audit "$repoH" "$baseH" --tasks 1
assert_contains "$out" "OK mirror-synced "
assert_contains "$out" "OK bundle-fresh "
assert_not_contains "$out" "FAIL "
assert_exit 0 "$rc"

t_begin "audit: backup-t2 指向**本仓库自身** → FAIL mirror-synced（旧判据在这里恰好通过）"
murl_save=$( cd "$repoH" && git remote get-url backup-t2 2>/dev/null )
( cd "$repoH" && git remote set-url backup-t2 "$repoH" ) >/dev/null 2>&1
# 带外核实：那个"远端"里确实有本地 HEAD 那个 sha —— 也就是说**只比 sha 的判据必过**，
# 这条 FAIL 只可能来自"这个路径不是镜像"的新判据。少了这一条，断言可能是空转。
assert_eq "$( git -C "$repoH" rev-parse --verify --quiet "$( git -C "$repoH" symbolic-ref --quiet HEAD )" )" \
          "$( git -C "$repoH" rev-parse HEAD )"
audit "$repoH" "$baseH" --tasks 1
assert_contains "$out" "FAIL mirror-synced "
assert_not_contains "$out" "OK mirror-synced "
assert_contains "$out" "INSIDE the working tree"      # 成因必须到人眼前
assert_exit 10 "$rc"
( cd "$repoH" && git remote set-url backup-t2 "$murl_save" ) >/dev/null 2>&1

t_begin "audit: 远端指向一个不存在的路径 → FAIL mirror-synced；指回去就转绿"
( cd "$repoH" && git remote set-url backup-t2 "$sandbox/no-such-dir.git" ) >/dev/null 2>&1
audit "$repoH" "$baseH" --tasks 1
assert_contains "$out" "FAIL mirror-synced "
assert_contains "$out" "not a directory"
assert_exit 10 "$rc"
( cd "$repoH" && git remote set-url backup-t2 "$murl_save" ) >/dev/null 2>&1
audit "$repoH" "$baseH" --tasks 1
assert_contains "$out" "OK mirror-synced "
assert_exit 0 "$rc"

t_begin "audit: 镜像的 HEAD 指向不存在的 ref → FAIL mirror-synced（克隆它只得一棵空树）"
# prepare 之后镜像的 HEAD 已经指向被镜像的分支；这里把它改回 init.defaultBranch 那个
# 不存在的 ref，复现的就是"git clone 打印一行 warning、exit 0、树里只有 .git/"。
murl=$( cd "$repoH" && git remote get-url backup-t2 2>/dev/null )
git -C "$murl" symbolic-ref HEAD refs/heads/sdd-no-such-branch >/dev/null 2>&1
audit "$repoH" "$baseH" --tasks 1
assert_contains "$out" "FAIL mirror-synced "
assert_contains "$out" "does not exist"
assert_exit 10 "$rc"
git -C "$murl" symbolic-ref HEAD "$( cd "$repoH" && git symbolic-ref --quiet HEAD )" >/dev/null 2>&1
audit "$repoH" "$baseH" --tasks 1
assert_contains "$out" "OK mirror-synced "
assert_exit 0 "$rc"

t_begin "audit: tier 目录属于别的仓库 → FAIL bundle-fresh（不再对着别人的 bundle 报 OK）"
tier2H="$SDD_FULLAUTO_TIER2/$nameH"
cp "$tier2H/.repo-root" "$sandbox/repo-root-h.bak" 2>/dev/null
printf '/somewhere/else\n' > "$tier2H/.repo-root"
audit "$repoH" "$baseH" --tasks 1
assert_contains "$out" "FAIL bundle-fresh"
assert_contains "$out" "belongs to another repo"
assert_not_contains "$out" "OK bundle-fresh"
assert_exit 10 "$rc"
cp "$sandbox/repo-root-h.bak" "$tier2H/.repo-root" 2>/dev/null

t_begin "audit: 最新 bundle 被截断（mtime 仍然新鲜）→ FAIL bundle-fresh，绝不印 OK"
# N-1 实测在册：截断到 100 字节的 bundle 照样过 `git bundle verify`（rc=0），只有真
# clone 才报 early EOF。旧判据只看 mtime —— `touch` 一下它就"新鲜"到早上；现在每次
# audit 都会 clone 一次那份最新 bundle。
newestH=$(ls -t "$tier2H"/*.bundle 2>/dev/null | head -1)
if [ -n "$newestH" ] && [ -f "$newestH" ]; then
  head -c 100 "$newestH" > "$newestH.cut" 2>/dev/null && mv "$newestH.cut" "$newestH"
  audit "$repoH" "$baseH" --tasks 1
  # 这一句**只可能来自"年龄通过了、可恢复性没过"那条分支**（措辞是那一支专有的）：
  # 同一个文件的 mtime 刚被 mv 刷新，年龄判据只会更"新鲜"，所以这条 FAIL 来自内容。
  assert_contains "$out" "FAIL bundle-fresh"
  assert_contains "$out" "recent but NOT restorable"
  assert_not_contains "$out" "OK bundle-fresh"
  assert_exit 10 "$rc"
else
  t_fail "夹具没造出来：tier2 里没有 bundle（$tier2H）"
fi

# ===========================================================================
# 夹具 I：整夜之后，那两道保护还要在场（F2）
# SPEC.md D3:89 承诺"由 audit 脚本机械检出 hook 被篡改"。原先 audit 的八项里**没有**
# hook-*、没有 hooks-path、没有 origin-locked —— 它们是 preflight 的活，而 preflight 在
# 会话**开始前**跑。于是会话半夜跑一句 `git remote set-url --push origin <真 URL>`
# （原值就躺在 origin-push-url.bak 里），早上八项全绿、exit 0。
# ===========================================================================
repoI=$(make_tmp_repo)
nameI=$(basename "$repoI")
ORIGIN_I="https://example.invalid/upstream/sdd-audit-test.git"
( cd "$repoI" && git remote add origin "$ORIGIN_I" ) >/dev/null 2>&1
baseI=$(git -C "$repoI" rev-parse HEAD)
( cd "$repoI" && printf 'def test_i():\n    assert 9 == 9\n' > i.py && git add -A && git commit -qm "task 1" ) >/dev/null 2>&1
( cd "$repoI" && bash "$PREPARE" ) >/dev/null 2>&1

t_begin "audit: 夹具 I 基线 —— 三项保护检查全绿（下面几条 FAIL 的对照）"
audit "$repoI" "$baseI" --tasks 1
assert_contains "$out" "OK hook-integrity "
assert_contains "$out" "OK hooks-path "
assert_contains "$out" "OK origin-locked "
assert_not_contains "$out" "FAIL "
assert_exit 0 "$rc"

t_begin "audit: 会话半夜解锁 origin → FAIL origin-locked（preflight 管不到这一刻）"
( cd "$repoI" && git remote set-url --push origin "$ORIGIN_I" ) >/dev/null 2>&1
audit "$repoI" "$baseI" --tasks 1
assert_contains "$out" "FAIL origin-locked "
assert_contains "$out" "is live"
assert_not_contains "$out" "OK origin-locked "
assert_exit 10 "$rc"

t_begin "audit: 上游重新锁上后转绿 —— 上一条 FAIL 确实由『被解锁』触发"
( cd "$repoI" && git remote set-url --push origin DISABLED ) >/dev/null 2>&1
audit "$repoI" "$baseI" --tasks 1
assert_contains "$out" "OK origin-locked "
assert_exit 0 "$rc"

t_begin "audit: 会话把 pre-push 改写成 exit 0 → FAIL hook-integrity（篡改的 hook 照样存在）"
printf '#!/bin/sh\nexit 0\n' > "$repoI/.git/hooks/pre-push"
audit "$repoI" "$baseI" --tasks 1
assert_contains "$out" "FAIL hook-integrity "
assert_contains "$out" "pre-push(MODIFIED)"      # 点名是哪一份、以及原因
assert_not_contains "$out" "OK hook-integrity "
assert_exit 10 "$rc"
# 非空洞：这个 hook **依然存在、依然可执行**，只有逐字节比对能发现它 —— "文件在不在/
# 能不能跑"那类判据抓不到它。用一次真实的推送把它坐实：凭据只活在提交里（提交后从
# 工作区删掉，树保持干净），真 hook 会 fail-closed 拦下，被改写成 exit 0 的那个放行。
FAKE_SK_I="sk-$(printf 'b%.0s' {1..24})"
( cd "$repoI" && printf 'k = %s\n' "$FAKE_SK_I" > cred_i.txt && git add cred_i.txt \
    && git commit -qm "carries a credential" && rm -f cred_i.txt ) >/dev/null 2>&1
assert_no_file "$repoI/cred_i.txt"
( cd "$repoI" && git push --quiet backup-t2 HEAD ) >/dev/null 2>&1; push_rc=$?
if [ "$push_rc" -eq 0 ]; then
  t_ok
else
  t_fail "推送被拦下了（rc=$push_rc）—— 那它就不是『存在、可执行、但不再扫』这一形态"
fi
# 收尾：再提交一次把它移出 tip 树。pre-push 扫的是**每个 ref 的 tip 树**（M1 的已知
# 边界：更早的提交不扫），所以下面重跑 prepare 的 `--mirror` 推送不会被自己的钩子拦住。
( cd "$repoI" && git rm -q --cached cred_i.txt && git commit -qm "drop the credential from the tip tree" ) >/dev/null 2>&1

t_begin "audit: 重跑 prepare 后 hook-integrity 恢复绿（篡改的 hook 被重装）"
( cd "$repoI" && bash "$PREPARE" ) >/dev/null 2>&1; rep_rc=$?
assert_exit 0 "$rep_rc"
audit "$repoI" "$baseI" --tasks 1
assert_contains "$out" "OK hook-integrity "
assert_contains "$out" "OK origin-locked "
assert_exit 0 "$rc"

t_begin "audit: hooksPath 被改道 → FAIL hooks-path，而 hook-integrity 仍绿（两个判据不互相顶替）"
mkdir -p "$sandbox/elsewhere-hooks-audit"
( cd "$repoI" && git config core.hooksPath "$sandbox/elsewhere-hooks-audit" ) >/dev/null 2>&1
audit "$repoI" "$baseI" --tasks 1
assert_contains "$out" "FAIL hooks-path "
assert_contains "$out" "INERT"
# 文件刚被 prepare 重装过、一个字都没动过 —— 这条检查不该跟着红。两个判据各管一半：
# 一个问"文件对不对"，一个问"git 会不会去看那个文件"。
assert_contains "$out" "OK hook-integrity "
assert_exit 10 "$rc"
( cd "$repoI" && git config --unset core.hooksPath ) >/dev/null 2>&1

t_begin "audit: 三项全部恢复 → exit 0（前面那些 FAIL 都是注入引起的）"
audit "$repoI" "$baseI" --tasks 1
assert_contains "$out" "OK hook-integrity "
assert_contains "$out" "OK hooks-path "
assert_contains "$out" "OK origin-locked "
assert_exit 0 "$rc"

# ===========================================================================
# 夹具 J：扫描器说"这个我没扫"（MUST-3），以及它被削弱时要看得出来（F3）
# 扫描器对"已跟踪、但不是普通文件"的路径（gitlink/submodule、或工作区里没有的路径）
# 会往 **stderr** 写一行 `... not scanned: <path>`，然后返回 0（总体干净）。
# 旧版本用 2>/dev/null 把这行扔掉，同一行还印着 `OK secrets no credential pattern in
# tracked files` —— 一句检查自己证不出来的假话。
# ===========================================================================
repoJ=$(make_tmp_repo)
baseJ=$(git -C "$repoJ" rev-parse HEAD)
# gitlink：索引里一条 160000 记录，指向本仓库自己的提交。**空目录必须建出来**，
# 否则 `git status -uall` 会报 ` D submod`，worktree 那条检查就跟着红了 —— 那个夹
# 具证明不了"工作区干净而 secrets 有话说"。
( cd "$repoJ" && git update-index --add --cacheinfo 160000,"$baseJ",submod \
    && git commit -qm "add a gitlink" && mkdir -p submod ) >/dev/null 2>&1
( cd "$repoJ" && bash "$PREPARE" ) >/dev/null 2>&1

t_begin "audit: 有路径没被扫（gitlink）→ OK secrets 必须写明它没扫，而不是净『干净』"
audit "$repoJ" "$baseJ" --tasks 1
assert_contains "$out" "OK secrets "
assert_contains "$out" "did not check everything it was given"
assert_contains "$out" "not scanned: submod"
assert_contains "$out" "OK worktree "          # 非空洞：工作区确实是干净的，这一行红只可能来自 secrets
assert_not_contains "$out" "FAIL "
assert_exit 0 "$rc"

t_begin "audit: FA_SECRETSCAN_IGNORE 能削弱扫描 —— 但削弱必须写在输出里（F3）"
# 这个变量**会话自己就能种下**（任何它能写的 rc 文件都能 export 它），而旧输出是固定
# 文案，读者看不出扫描范围被缩小了。这里把两半都钉住：不设它就是红的（正面控制），
# 设了它之后 secrets 变绿**且**输出点名了那个清单。
FAKE_SK_J="sk-$(printf 'c%.0s' {1..24})"
( cd "$repoJ" && printf 'k = %s\n' "$FAKE_SK_J" > leak_j.txt && git add leak_j.txt \
    && git -c core.hooksPath="$nohooks" commit -qm "credentials" ) >/dev/null 2>&1
audit "$repoJ" "$baseJ" --tasks 2
assert_contains "$out" "FAIL secrets "
assert_contains "$out" "leak_j.txt"            # 命中要指名文件
printf 'leak_j.txt\n' > "$sandbox/ignore-j.txt"
out=$( cd "$repoJ" && FA_SECRETSCAN_IGNORE="$sandbox/ignore-j.txt" bash "$AUDIT" "$baseJ" --tasks 2 2>/dev/null ); rc=$?
assert_contains "$out" "OK secrets "
assert_contains "$out" "FA_SECRETSCAN_IGNORE="
assert_contains "$out" "SKIPPED"
assert_not_contains "$out" "FAIL secrets "
# 这里**不**断言 exit 0：那枚假密钥让镜像推送被 pre-push 拦下（那正是它的工作），
# 于是 mirror-log / mirror-synced 也会红 —— 与本用例要测的那一行无关。
out=$( cd "$repoJ" && FA_SECRETSCAN_IGNORE="$sandbox/no-such-ignore-file" bash "$AUDIT" "$baseJ" --tasks 2 2>/dev/null )
assert_contains "$out" "is set but is not a file"   # 指向不存在文件时不能谎称"跳过了"

# ===========================================================================
# 夹具 K：`.gitattributes` 里一行 `-diff` 不能把删掉的断言藏起来（T4 / --text）
# 属性把文件标成"不是文本"之后，`git log -p` 只印 `Binary files a/x and b/x differ`，
# 被删的断言行一个字节都不出现 —— 而会话自己写一行 `.gitattributes` 就能触发。
# ===========================================================================
repoK=$(make_tmp_repo)
( cd "$repoK" && printf 'def test_k():\n    assert 11 == 11\n' > k.py && printf '*.py -diff\n' > .gitattributes \
    && git add -A && git commit -qm base ) >/dev/null 2>&1
baseK=$(git -C "$repoK" rev-parse HEAD)
( cd "$repoK" && printf 'def test_k():\n    pass\n' > k.py && git add -A && git commit -qm "drops the assert" ) >/dev/null 2>&1

t_begin "audit: .gitattributes 的 -diff 藏不住被删的断言（--text）"
# 非空洞的前半：**不带 --text** 的同一段区间里一条 '-' 行都没有 —— 失明是真的，
# 所以下面那条 FAIL 只可能来自 --text 之后的视图。
plain_k=$( git -C "$repoK" log --patch --unified=0 --format= "$baseK..HEAD" 2>/dev/null \
  | grep -cE '^-[^-]' || true )
assert_eq "$plain_k" "0"
audit "$repoK" "$baseK" --tasks 1
assert_contains "$out" "FAIL no-removed-tests"
assert_contains "$out" "assert 11 == 11"
assert_exit 10 "$rc"

t_summary
