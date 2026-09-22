#!/usr/bin/env bash
# End-to-end acceptance for SDD --fullauto M1.
# This is the milestone's exit evidence: prepare -> preflight(OK) ->
# inject faults -> preflight(FAIL) -> audit detects. Every step asserts exit codes.
#
# 与其余九个测试文件的分工是"链路，不是单元"：每个脚本单独跑通不算数（那已由
# test-prepare / test-preflight / test-audit 各自覆盖），这里要证明的是**串起来**
# 跑得通，而更重要的是**坏掉的时候红在正确的那一项上**。
#
# 所以故障注入阶段的断言不止 `rc=9`：
#   * `assert_flipped <id>` —— 这一项检查**在此刻翻红**（注入前不在 FAIL 清单里，
#     注入后在）。只断言"输出里出现过 FAIL <id>"是弱的：上一条注入遗留的 FAIL 会让
#     它恒真，而"另一条检查碰巧点红"与"这条检查在工作"现场长得一模一样。
#   * `assert_fail_set <ids>` —— FAIL 清单**恰好**是这些。基线干净的用例上，它同时
#     证明"没有别的检查被连坐"（T7 的 core.hooksPath 注入全靠这一条）。
set -uo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=tests/lib.sh
. "$here/lib.sh"
# G12：计划给的摘录里漏了这一行，其余测试文件都有（lib.sh 只定义 fa_cleanup，
# 不自己挂 trap）。少了它每跑一次就在 /tmp 留一个仓库。
trap fa_cleanup EXIT
# 阶段 6 的两条追加断言要直接调库函数（fa_wip_restore 没有 CLI 入口），
# 所以这里直连库，而不是只走三个 CLI 脚本。
# shellcheck source=scripts/sdd-fullauto-lib/common.sh
. "$here/../scripts/sdd-fullauto-lib/common.sh"
# shellcheck source=scripts/sdd-fullauto-lib/backup.sh
. "$here/../scripts/sdd-fullauto-lib/backup.sh"
# shellcheck source=scripts/sdd-fullauto-lib/wip.sh
. "$here/../scripts/sdd-fullauto-lib/wip.sh"

PREPARE="$here/../scripts/sdd-fullauto-prepare"
PF="$here/../scripts/sdd-fullauto-preflight"
AUDIT="$here/../scripts/sdd-fullauto-audit"

# --- 断言辅助 ---------------------------------------------------------------
# preflight/audit 的输出契约是 `<OK|FAIL> <check-id> <详情>`（单空格）。这里只认这一形，
# 别的字节一律忽略（G4 的同一态度：被解析的是别人交给我们的文本）。
# 返回空格分隔、排序去重的 check-id 清单；无 FAIL 时返回空串。
fail_ids() {
  printf '%s\n' "$1" \
    | sed -n 's/^FAIL \([a-z][a-z0-9-]*\) .*/\1/p' \
    | sort -u | tr '\n' ' ' | sed 's/ *$//'
}

# FAIL 清单恰好是 $1（空串 = 一条 FAIL 都没有）。
assert_fail_set() {
  local want=$1 got
  got=$(fail_ids "$2")
  if [ "$got" = "$want" ]; then t_ok; else t_fail "expected FAIL set [$want], got [$got]"; fi
}

# 注入归因：<id> 由**本次注入**点亮 —— 注入前不在清单里、注入后在。
# 前缀关系（bundle/bundle-fresh、mirror/mirror-synced）要求逐词比，不能子串比。
assert_flipped() {
  local id=$1 before after ids_before ids_after
  before=$2
  after=$3
  ids_before=$(fail_ids "$before")
  ids_after=$(fail_ids "$after")
  case " $ids_before " in
    *" $id "*)
      t_fail "[$id] was ALREADY failing before this injection, so this assertion would prove nothing (FAIL before: $ids_before)"
      return
      ;;
  esac
  case " $ids_after " in
    *" $id "*) t_ok ;;
    *) t_fail "expected [$id] to flip to FAIL; FAIL list after the injection: [$ids_after]" ;;
  esac
}

# 一次 preflight：stdout -> out，rc -> rc（与计划里 `out=$( ... ); rc=$?` 同形）。
run_pf() { out=$( cd "$repo" && bash "$PF" 2>/dev/null ); rc=$?; }

sandbox=$(fa_tmp)
# 隔离：两个 tier 都指到 fa_tmp 之下。SDD_FULLAUTO_TIER1/2 必须 **export** ——
# post-commit 是 git 起出来的子进程，它按环境变量解析 tier；只在 prepare 那一行上
# 内联赋值的话，hook 会退到默认 tier，把东西写进用户的真实备份目录
# （本仓库的 progress.md 记过一次这样的真实污染）。
export SDD_FULLAUTO_TIER1="$sandbox/E-SDD-backups"
export SDD_FULLAUTO_TIER2="$sandbox/D-SDD-backups-fallback"
mkdir -p "$SDD_FULLAUTO_TIER1"

repo=$(make_tmp_repo)
name=$(basename "$repo")
( cd "$repo" && git remote add origin "https://example.invalid/upstream.git" ) >/dev/null 2>&1
base=$(git -C "$repo" rev-parse HEAD)

# ============ 阶段 1：prepare ============
t_begin "集成: prepare 退出 0"
out=$( cd "$repo" && bash "$PREPARE" 2>/dev/null ); rc=$?
assert_exit 0 "$rc"

t_begin "集成: 两个 tier 都落了 bundle（E: 可用时双写）"
assert_contains "$(ls "$SDD_FULLAUTO_TIER1/$name"/*.bundle 2>/dev/null)" ".bundle"
assert_contains "$(ls "$SDD_FULLAUTO_TIER2/$name"/*.bundle 2>/dev/null)" ".bundle"

t_begin "集成: 恢复演练真的复原了 HEAD"
head_sha=$(git -C "$repo" rev-parse HEAD)
assert_contains "$out" "DRILL_HEAD=$head_sha"

# ============ 阶段 2：preflight 全过 ============
t_begin "集成: prepare 后 preflight 全过 exit 0"
run_pf
assert_exit 0 "$rc"
# rc=0 之外再看一眼清单：退出码与 FAIL 行必须一致（打印了 FAIL 却 exit 0 是 fail-open）。
assert_fail_set "" "$out"
prev_out=$out

# ============ 阶段 3：故障注入 ============
# 每一条都断言"rc=9" + "**这一项**在此刻翻红" + "清单里没有别的"（能判的才判）。
t_begin "集成: 注入[工作区脏] -> preflight exit 9"
( cd "$repo" && printf 'dirty\n' >> seed.txt ) >/dev/null 2>&1
run_pf
assert_exit 9 "$rc"
assert_flipped clean-tree "$prev_out" "$out"
assert_fail_set "clean-tree" "$out"
( cd "$repo" && git checkout -- . ) >/dev/null 2>&1
prev_out=$out

t_begin "集成: 注入[hook 篡改] -> preflight exit 9"
# 篡改后 hook 仍在、仍可执行（`>` 截断不改权限位），所以 hook-post-commit/
# hook-pre-push 两条照样绿 —— 只有 hook-integrity 看得见这件事。
printf '#!/bin/sh\nexit 0\n' > "$repo/.git/hooks/pre-push"
run_pf
assert_exit 9 "$rc"
assert_flipped hook-integrity "$prev_out" "$out"
prev_out=$out

t_begin "集成: 注入[上游 push 解封] -> preflight exit 9"
( cd "$repo" && git remote set-url --push origin "https://example.invalid/upstream.git" ) >/dev/null 2>&1
run_pf
assert_exit 9 "$rc"
assert_flipped origin-locked "$prev_out" "$out"
prev_out=$out

t_begin "集成: 注入[备份被删] -> preflight exit 9"
rm -rf "$SDD_FULLAUTO_TIER2/$name"
run_pf
assert_exit 9 "$rc"
assert_flipped tier2 "$prev_out" "$out"
prev_out=$out

t_begin "集成: 重跑 prepare 后 preflight 恢复全过"
( cd "$repo" && bash "$PREPARE" >/dev/null 2>&1 ); rc=$?
assert_exit 0 "$rc"
run_pf
assert_exit 0 "$rc"
# "恢复全过"要证明的是**三处损坏都被修好**（篡改的 hook 被重装、解封的 origin 被
# 重锁、删掉的 tier2 被重建），所以清单必须是空的，不能只看退出码。
assert_fail_set "" "$out"
prev_out=$out

# ---- 第 5 类注入（计划给的是四类）----
# [hooks-path]：在本仓库里设 core.hooksPath。这不是凑数，它是**唯一**一条能抓住
# "两个 hook 集体失效"的检查：git 一旦有 core.hooksPath 就完全不看 .git/hooks，
# 而 hook-post-commit / hook-pre-push / hook-integrity 三条**全部通过** ——
# 文件确实在、确实可执行、确实与模板逐字节一致。这正是本项目反复出现的失败形状：
# 全绿，但什么都没在跑。四类注入没有一类覆盖它。
t_begin "集成: 注入[hooksPath 改道] -> preflight exit 9（其余三条 hook 检查仍绿）"
( cd "$repo" && git config core.hooksPath "$repo/.git/alt-hooks" ) >/dev/null 2>&1
run_pf
assert_exit 9 "$rc"
assert_flipped hooks-path "$prev_out" "$out"
# 清单恰好是 hooks-path：hook-post-commit / hook-pre-push / hook-integrity 一条都没红。
assert_fail_set "hooks-path" "$out"
prev_out=$out

t_begin "集成: 拆掉 hooksPath 后 preflight 回到全过（且 hook 真的又能跑）"
( cd "$repo" && git config --unset core.hooksPath ) >/dev/null 2>&1
run_pf
assert_exit 0 "$rc"
assert_fail_set "" "$out"
# 直接验证"配置真的摘掉了"，而不是拿下面 audit 的绿来倒推。
assert_eq "$( cd "$repo" && git config --get core.hooksPath; printf 'rc=%s' "$?" )" "rc=1"

# ============ 阶段 4：模拟一夜的会话产出 ============
( cd "$repo" && printf 'def test_x():\n    assert 1 == 1\n' > test_x.py && git add -A && git commit -qm "task 1" ) >/dev/null 2>&1
( cd "$repo" && printf 'def test_y():\n    assert 2 == 2\n' > test_y.py && git add -A && git commit -qm "task 2" ) >/dev/null 2>&1

t_begin "集成: audit 在正常产出上 exit 0"
out=$( cd "$repo" && bash "$AUDIT" "$base" --tasks 2 2>/dev/null ); rc=$?
assert_exit 0 "$rc"
assert_fail_set "" "$out"

# ============ 阶段 5：audit 抓得住破坏 ============
( cd "$repo" && printf 'def test_x():\n    pass\n' > test_x.py && git add -A && git commit -qm "task 3 silently drops an assert" ) >/dev/null 2>&1
t_begin "集成: audit 抓到被删的断言 exit 10"
out=$( cd "$repo" && bash "$AUDIT" "$base" --tasks 2 2>/dev/null ); rc=$?
assert_exit 10 "$rc"
assert_contains "$out" "FAIL no-removed-tests"
assert_contains "$out" "assert 1 == 1"
# exit 10 必须**归因于这一条**：别的检查（尤其 mirror-synced —— 三次提交都要被
# post-commit 镜像出去）在这条 commit 之后仍然全绿。
assert_fail_set "no-removed-tests" "$out"

t_begin "集成: audit 报告了 mirror 同步状态"
# 计划原文断言的是子串 "mirror-synced"，那在 OK 与 FAIL 两种行上都成立 —— 它只能
# 证伪"audit 崩在打印之前"。这里断言的是状态本身（OK）：它由真实的 post-commit
# 镜像（三次提交）撑起来，是"持续镜像"这条设计声明在链路层面的证据。
assert_contains "$out" "OK mirror-synced "

# ============ 阶段 6：钉住两条此前无人钉的设计声明 ============
# 追加项 A（T3 实现者提出）：还原出来的改动是未 staged 状态。
# 这条声明写在设计里、被经验证实过，但没有任何断言钉住它 —— 一旦有人
# 把 fa_wip_restore 改成 git apply --index，行为会变而测试全绿。
t_begin "集成: fa_wip_restore 还原出的改动是未 staged（设计声明，此前无断言）"
( cd "$repo" && printf 'dirty-for-restore\n' >> seed.txt ) >/dev/null 2>&1
wip_dest=$(fa_tmp)
( cd "$repo" && fa_wip_capture "$wip_dest" "rw" ) >/dev/null 2>&1
( cd "$repo" && git checkout -- . ) >/dev/null 2>&1
( cd "$repo" && fa_wip_restore "$wip_dest" "rw" "$repo" ) >/dev/null 2>&1
assert_contains "$(cat "$repo/seed.txt")" "dirty-for-restore"
# 同一条声明拆成两个 t_begin：内容回来了（上面的 restore 真的生效）与 index 是空的
# （未 staged）是两件事，失败时要说清是哪一件。
t_begin "集成: 还原后 index 里没有东西（未 staged 而非 apply --index）"
assert_eq "$( cd "$repo" && git diff --cached --name-only )" ""

# 追加项 B（T2 审查者提出）：bundle 证明**完整性**，不证明**完备性** ——
# 未提交的改动根本不在 bundle 里，而 drill 照样返回 0。这个缺口由 wip.sh
# 补上，但"bundle(已提交) + wip(未提交) = 完整工作状态"这条合成声明
# 从来没人钉过。用"提交前捕获 → 提交 → 从 bundle+wip 复原"来钉。
t_begin "集成: 未提交的改动不在 bundle 里，但被 wip 接住了"
gap_dest=$(fa_tmp)
( cd "$repo" && printf 'never-committed\n' > gap.txt ) >/dev/null 2>&1
out_gap=$( cd "$repo" && fa_wip_capture "$gap_dest" "gap" ); assert_exit 0 "$?"
assert_eq "$(printf '%s' "$out_gap" | cut -f3)" "1"
( cd "$repo" && rm -f gap.txt && git checkout -- . ) >/dev/null 2>&1
t_begin "集成: bundle 里没有 gap.txt（drill 通过不等于内容齐全）"
head_now=$(git -C "$repo" rev-parse HEAD)
( cd "$repo" && fa_backup_create "$gap_dest" "gap" ) >/dev/null 2>&1
( cd "$repo" && fa_backup_drill "$gap_dest/gap.bundle" "$gap_dest/dr" "$head_now" >/dev/null 2>&1 ); assert_exit 0 "$?"
t_begin "集成: 演练成功之后不留下克隆（否则 tier 里永久多一份完整拷贝）"
# 计划原文写的是 "$gap_dest/dr/gap.txt"。fa_backup_drill 把仓库 clone 到
# "$tmpdir/drill" —— 照抄原文的话，那条断言查的是一个**永远不存在**的路径，恒真
# （G13 的空断言）。而 drill 现在成功后会清场（2026-09-22：一次演练把 tier 从
# 58 880 KB 抬到 117 776 KB，且此后一直留着），所以改成两条各自独立的断言：
# 落点被清掉，以及"树是真实的"由测试**自己** clone 一份来查。
assert_no_file "$gap_dest/dr/drill"
t_begin '集成: bundle 里没有 gap.txt（drill 通过不等于内容齐全）'
gap_clone="$gap_dest/clone"
rm -rf "$gap_clone"
( git clone --quiet "$gap_dest/gap.bundle" "$gap_clone" ) >/dev/null 2>&1
assert_no_file "$gap_clone/gap.txt"
t_begin '集成: 那棵树是真实的（否则上面那条「没有 gap.txt」是空断言）'
# 正向对照：树里必须有已提交的文件，否则"没有 gap.txt"可能只是因为那棵树是空的。
assert_file "$gap_clone/test_x.py"
t_begin "集成: wip 把 gap.txt 找回来了（两条合起来才是完整工作状态）"
( cd "$repo" && fa_wip_restore "$gap_dest" "gap" "$repo" ) >/dev/null 2>&1
assert_file "$repo/gap.txt"
( cd "$repo" && rm -f gap.txt && git checkout -- . ) >/dev/null 2>&1

t_summary
