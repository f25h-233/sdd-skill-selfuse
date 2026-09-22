#!/usr/bin/env bash
# tests/test-preflight.sh — 闸门（sdd-fullauto-preflight）的红/绿用例。
#
# 计划给的是节选（十项）。这里把十四项**逐项**覆盖：一条全绿基线 + 每一项各自的
# "坏掉"状态。每条 FAIL 断言都必须由**该项检查自己**点亮，所以每个用例组用一个
# 全新夹具：共用夹具会让上一条用例留下的镜子/密钥/脏文件把下一条的断言碰巧点亮
# （G13：闸门里的空断言比别处更致命 —— 别的检查都以它为准）。
#
# 断言用 `<id> ` 带尾空格的形式匹配：check-id 之间有前缀关系
# （bundle/bundle-fresh、mirror/mirror-synced），不带空格会互相冒充。
set -uo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=tests/lib.sh
. "$here/lib.sh"
# G12：临时目录一次收尾。计划给的测试节选里漏了这一行，其余四个测试文件都有。
trap fa_cleanup EXIT

PF="$here/../scripts/sdd-fullauto-preflight"
PREPARE="$here/../scripts/sdd-fullauto-prepare"
sandbox=$(fa_tmp)
export SDD_FULLAUTO_TIER1="$sandbox/t1"
export SDD_FULLAUTO_TIER2="$sandbox/t2"
mkdir -p "$SDD_FULLAUTO_TIER1"

# 夹具 = 全新仓库 + origin + 一次 prepare（已知良好状态 + prepare 的盘上产物）。
# prepare 失败（例如另一个 agent 正在改它）时要喊出来：否则整组断言会因为"夹具里
# 什么都没有"而集体变红，看起来像闸门坏了，而不是像夹具没搭起来。
prep_repo() {
  ( cd "$1" && git remote add origin "https://example.invalid/x.git" ) >/dev/null 2>&1
  if ! ( cd "$1" && bash "$PREPARE" >/dev/null 2>&1 ); then
    printf 'fixture: prepare FAILED in %s (fixture is not usable)\n' "$1" >&2
  fi
}
# tier2 目录的推导规则与 fa_tier2_dir 相同：<基目录>/<仓库目录名>。
tier2_of() { printf '%s/%s\n' "${SDD_FULLAUTO_TIER2%/}" "$(basename "$1")"; }
# 一次 preflight：stdout -> $out，rc -> $rc（与计划里 `out=$( ... ); rc=$?` 同形）。
run_pf() { out=$( cd "$1" && bash "$PF" 2>/dev/null ); rc=$?; }

repo=$(make_tmp_repo)
prep_repo "$repo"
tier2=$(tier2_of "$repo")

t_begin "preflight: prepare 之后全部通过，exit 0"
run_pf "$repo"
assert_exit 0 "$rc"
assert_not_contains "$out" "FAIL "

t_begin "preflight: 输出每行形如 <OK|FAIL> <check-id> <详情>"
assert_contains "$out" "OK repo "
assert_contains "$out" "OK drill "
bad=$(printf '%s\n' "$out" | grep -E '^(OK|FAIL)' | grep -vcE '^(OK|FAIL) [a-z][a-z0-9-]* .+')
assert_eq "$bad" 0

t_begin "preflight: 十四项检查各恰好一行"
missing=""
for id in repo clean-tree tier2 bundle bundle-fresh drill mirror mirror-synced \
          hook-post-commit hook-pre-push hook-integrity hooks-path secrets origin-locked; do
  n=$(printf '%s\n' "$out" | grep -cE "^(OK|FAIL) $id ")
  [ "$n" -eq 1 ] || missing="$missing $id($n)"
done
assert_eq "$missing" ""

t_begin "preflight: 工作区脏 -> clean-tree FAIL + exit 9"
( cd "$repo" && printf 'dirty\n' >> seed.txt ) >/dev/null 2>&1
run_pf "$repo"
assert_exit 9 "$rc"
assert_contains "$out" "FAIL clean-tree "
( cd "$repo" && git checkout -- . ) >/dev/null 2>&1

t_begin "preflight: bundle 过期 -> bundle-fresh FAIL + exit 9"
out=$( cd "$repo" && SDD_FULLAUTO_MAX_AGE=0 bash "$PF" 2>/dev/null ); rc=$?
assert_exit 9 "$rc"
assert_contains "$out" "FAIL bundle-fresh "
assert_contains "$out" "OK bundle "   # 只过期这一项；bundle 本身仍在

t_begin "preflight: hook 被篡改 -> hook-integrity FAIL + exit 9"
cp "$repo/.git/hooks/pre-push" "$sandbox/pre-push.orig"
printf '#!/bin/sh\nexit 0\n' > "$repo/.git/hooks/pre-push"
run_pf "$repo"
assert_exit 9 "$rc"
assert_contains "$out" "FAIL hook-integrity "
# 有 shebang => 本机仍判可执行（实测：Git Bash 的 x 位由内容决定），所以这一条
# 不该跟着报错 —— hook-pre-push 与 hook-integrity 是两件事。
assert_contains "$out" "OK hook-pre-push "
cp "$sandbox/pre-push.orig" "$repo/.git/hooks/pre-push"

t_begin "preflight: hook 无 shebang -> 不可执行 -> hook-pre-push FAIL"
printf 'exit 0\n' > "$repo/.git/hooks/pre-push"
run_pf "$repo"
assert_exit 9 "$rc"
assert_contains "$out" "FAIL hook-pre-push "
cp "$sandbox/pre-push.orig" "$repo/.git/hooks/pre-push"

t_begin "preflight: hook 被删 -> hook-pre-push FAIL + exit 9"
rm -f "$repo/.git/hooks/pre-push"
run_pf "$repo"
assert_exit 9 "$rc"
assert_contains "$out" "FAIL hook-pre-push "
cp "$sandbox/pre-push.orig" "$repo/.git/hooks/pre-push"

t_begin "preflight: post-commit 被删 -> hook-post-commit FAIL + exit 9"
cp "$repo/.git/hooks/post-commit" "$sandbox/post-commit.orig"
rm -f "$repo/.git/hooks/post-commit"
run_pf "$repo"
assert_exit 9 "$rc"
assert_contains "$out" "FAIL hook-post-commit "
cp "$sandbox/post-commit.orig" "$repo/.git/hooks/post-commit"

t_begin "preflight: hook 复原后回到全绿（证明上两条不是夹具坏了）"
run_pf "$repo"
assert_exit 0 "$rc"

t_begin "preflight: core.hooksPath 指向别处 -> hooks-path FAIL + exit 9"
# 这是"什么都装好了，但一个 hook 也不会跑"的形状：文件都在 .git/hooks 里、内容
# 与模板一致、可执行 —— 上面三条 hook-* 检查全绿，而 git 根本不会去看那个目录。
# 本机 core.hooksPath 未设，所以这个状态只能自己造。
mkdir -p "$sandbox/elsewhere-hooks"
( cd "$repo" && git config core.hooksPath "$sandbox/elsewhere-hooks" ) >/dev/null 2>&1
run_pf "$repo"
assert_exit 9 "$rc"
assert_contains "$out" "FAIL hooks-path "
assert_contains "$out" "OK hook-post-commit "
assert_contains "$out" "OK hook-pre-push "
assert_contains "$out" "OK hook-integrity "
assert_contains "$out" "OK secrets "   # hook 之外的一切照旧全绿

t_begin "preflight: core.hooksPath 指回本仓库 .git/hooks -> hooks-path OK（详情说明已接受）"
( cd "$repo" && git config core.hooksPath "$repo/.git/hooks" ) >/dev/null 2>&1
run_pf "$repo"
assert_exit 0 "$rc"
assert_contains "$out" "OK hooks-path "
assert_contains "$out" "accepted"
( cd "$repo" && git config --unset core.hooksPath ) >/dev/null 2>&1

t_begin "preflight: core.hooksPath 取消后回到全绿"
run_pf "$repo"
assert_exit 0 "$rc"
# assert_exit 失败时只印一个数字（"expected exit 0, got 9"），看不出**哪一项**红了 ——
# 这条控制断言把整个输出带进失败消息里，代价是 0 次额外 preflight 运行。
assert_not_contains "$out" "FAIL "

t_begin "preflight: core.hooksPath 设成**空串** -> hooks-path FAIL + exit 9（空 ≠ unset）"
# `git config core.hooksPath ''` 之后 git 认为这个键**设置了**，于是整个
# $GIT_DIR/hooks 被忽略：实测 probe post-commit 在空串下一次也没跑，同一份
# 仓库 --unset 之后立刻就跑。空串正是"重置"这个键时最常见的落点，而旧版本
# （`[ -z "$hp" ]` 当作 unset）会在这里全绿放行，还印一句"is unset"的假话。
( cd "$repo" && git config core.hooksPath '' ) >/dev/null 2>&1
run_pf "$repo"
assert_exit 9 "$rc"
assert_contains "$out" "FAIL hooks-path "
assert_contains "$out" "EMPTY"                          # 详情如实说找到了什么
assert_not_contains "$out" "core.hooksPath is unset"    # 值在，就不能说 unset
assert_contains "$out" "OK hook-post-commit "           # 三条 hook-* 照样全绿：文件没动过
assert_contains "$out" "OK hook-integrity "
( cd "$repo" && git config --unset core.hooksPath ) >/dev/null 2>&1

t_begin "preflight: core.hooksPath 指向不存在的路径 -> hooks-path FAIL + exit 9"
( cd "$repo" && git config core.hooksPath "$sandbox/no-such-hooks-dir" ) >/dev/null 2>&1
run_pf "$repo"
assert_exit 9 "$rc"
assert_contains "$out" "FAIL hooks-path "
assert_contains "$out" "does not resolve"
( cd "$repo" && git config --unset core.hooksPath ) >/dev/null 2>&1
run_pf "$repo"
assert_exit 0 "$rc"

t_begin "preflight: core.hooksPath 是空白串 -> hooks-path FAIL（不当作 unset）"
( cd "$repo" && git config core.hooksPath ' ' ) >/dev/null 2>&1
run_pf "$repo"
assert_exit 9 "$rc"
assert_contains "$out" "FAIL hooks-path "
( cd "$repo" && git config --unset core.hooksPath ) >/dev/null 2>&1

t_begin "preflight: core.hooksPath 用相对路径写回自家 .git/hooks -> OK（按仓库根解析）"
# git 把相对值按工作区根解析（实测 post-commit 照跑），归一化必须同口径，
# 否则 `.git/hooks` 这种写法会被字符串比较判成"别处"——假红。
( cd "$repo" && git config core.hooksPath '.git/hooks' ) >/dev/null 2>&1
run_pf "$repo"
assert_exit 0 "$rc"
assert_contains "$out" "OK hooks-path "
( cd "$repo" && git config --unset core.hooksPath ) >/dev/null 2>&1
run_pf "$repo"
assert_exit 0 "$rc"

t_begin "preflight: origin push URL 被解开 -> origin-locked FAIL + exit 9"
( cd "$repo" && git remote set-url --push origin "https://example.invalid/x.git" ) >/dev/null 2>&1
run_pf "$repo"
assert_exit 9 "$rc"
assert_contains "$out" "FAIL origin-locked "
( cd "$repo" && git remote set-url --push origin DISABLED ) >/dev/null 2>&1

t_begin "preflight: 没有 origin -> origin-locked 仍 pass，且详情说明原因"
( cd "$repo" && git remote remove origin ) >/dev/null 2>&1
run_pf "$repo"
assert_exit 0 "$rc"
assert_contains "$out" "OK origin-locked "
assert_contains "$out" "no origin"
( cd "$repo" && git remote add origin "https://example.invalid/x.git" \
  && git remote set-url --push origin DISABLED ) >/dev/null 2>&1

t_begin "preflight: 没有 backup-t[12] remote -> mirror + mirror-synced FAIL + exit 9"
u1=$( cd "$repo" && git remote get-url backup-t1 2>/dev/null )
u2=$( cd "$repo" && git remote get-url backup-t2 2>/dev/null )
( cd "$repo" && git remote remove backup-t1 && git remote remove backup-t2 ) >/dev/null 2>&1
run_pf "$repo"
assert_exit 9 "$rc"
assert_contains "$out" "FAIL mirror "
assert_contains "$out" "FAIL mirror-synced "
( cd "$repo" && git remote add backup-t1 "$u1" && git remote add backup-t2 "$u2" ) >/dev/null 2>&1

t_begin "preflight: tier2 属于别的仓库 -> tier2 FAIL + exit 9"
cp "$tier2/.repo-root" "$sandbox/repo-root.orig"
printf '/somewhere/else\n' > "$tier2/.repo-root"
run_pf "$repo"
assert_exit 9 "$rc"
assert_contains "$out" "FAIL tier2 "
cp "$sandbox/repo-root.orig" "$tier2/.repo-root"

t_begin "preflight: tier2 缺 .repo-root -> tier2 FAIL"
rm -f "$tier2/.repo-root"
run_pf "$repo"
assert_exit 9 "$rc"
assert_contains "$out" "FAIL tier2 "
cp "$sandbox/repo-root.orig" "$tier2/.repo-root"

# ---- 夹具 1b：mirror 落后 ----
# 两个提交 + prepare：bundle 与两份镜像都停在 c2，于是"回退一格"才构造得出来，
# 而且回退后 drill/bundle-fresh 仍然 OK —— FAIL 只能由 mirror-synced 发出。
repoL=$(make_tmp_repo)
( cd "$repoL" && printf 'second\n' > second.txt && git add -A && git commit -qm second ) >/dev/null 2>&1
prep_repo "$repoL"

t_begin "preflight: mirror 落后一格 -> mirror-synced FAIL + exit 9（且指名是哪一份）"
murl=$( cd "$repoL" && git remote get-url backup-t2 2>/dev/null )
mref=$( git -C "$murl" symbolic-ref HEAD 2>/dev/null )
git -C "$murl" update-ref "$mref" "$( cd "$repoL" && git rev-parse HEAD~1 2>/dev/null )" >/dev/null 2>&1
run_pf "$repoL"
assert_exit 9 "$rc"
assert_contains "$out" "FAIL mirror-synced "
assert_contains "$out" "backup-t2"   # 详情必须说清落后的是哪一份
assert_contains "$out" "OK mirror "  # remote 还在，只是落后
assert_contains "$out" "OK drill "   # 落后与"备份不可恢复"是两件事
git -C "$murl" update-ref "$mref" "$( cd "$repoL" && git rev-parse HEAD 2>/dev/null )" >/dev/null 2>&1

t_begin "preflight: 镜像补齐后回到全绿（证明上面那条 FAIL 是落后触发的）"
run_pf "$repoL"
assert_exit 0 "$rc"

# ---- tier1（离盘 tier）的"不在"不是缺陷 ----
# 移动盘没插是常态。prepare 在同一个状态下只 warn 并 exit 0；闸门若对**同一份
# 磁盘**给出相反判决，拔盘就等于每轮会话都开不起来。判据分三档：
# 基目录不在 -> backup-t1 缺失/落后都是预期；基目录在 -> 缺/落后都是真失败。
t_begin "preflight: 盘被拔掉（tier1 基目录消失，backup-t1 remote 还在）-> 仍全绿"
# 这正是审查里的 I1 场景：remote 留着、指向一个已经不存在的目录。
# 旧版本会印 `FAIL mirror-synced out of sync: backup-t1=missing` —— 把一个
# 不存在的目标说成"落后"。
offdrive="$sandbox/no-such-drive"
out=$( cd "$repoL" && SDD_FULLAUTO_TIER1="$offdrive" bash "$PF" 2>/dev/null ); rc=$?
assert_exit 0 "$rc"
assert_contains "$out" "OK mirror "          # remote 还在，不算"没有镜像"
assert_contains "$out" "tier1 base absent"   # 详情里要说出来：它被考虑过
assert_contains "$out" "OK mirror-synced "

t_begin "preflight: tier1 在位而 backup-t1 镜像落后 -> mirror-synced FAIL（指名 backup-t1）"
o1=$( cd "$repoL" && git remote get-url backup-t1 2>/dev/null )
r1=$( git -C "$o1" symbolic-ref HEAD 2>/dev/null )
git -C "$o1" update-ref "$r1" "$( cd "$repoL" && git rev-parse HEAD~1 2>/dev/null )" >/dev/null 2>&1
run_pf "$repoL"
assert_exit 9 "$rc"
assert_contains "$out" "FAIL mirror-synced "
assert_contains "$out" "backup-t1"      # 详情必须说清落后的是 tier1 那一份
assert_contains "$out" "OK mirror "     # remote 还在，只是落后
git -C "$o1" update-ref "$r1" "$( cd "$repoL" && git rev-parse HEAD 2>/dev/null )" >/dev/null 2>&1
run_pf "$repoL"
assert_exit 0 "$rc"                     # 补回去就绿：上面那条是落后触发的

t_begin "preflight: tier1 在位而 backup-t1 remote 缺失 -> mirror FAIL + exit 9"
uU1=$( cd "$repoL" && git remote get-url backup-t1 2>/dev/null )
( cd "$repoL" && git remote remove backup-t1 ) >/dev/null 2>&1
run_pf "$repoL"
assert_exit 9 "$rc"
assert_contains "$out" "FAIL mirror "
assert_contains "$out" "backup-t1"       # 缺的是哪一份要点名
assert_contains "$out" "OK mirror-synced "  # 剩下的那份没被漏掉：缺失 ≠ 落后
( cd "$repoL" && git remote add backup-t1 "$uU1" ) >/dev/null 2>&1
run_pf "$repoL"
assert_exit 0 "$rc"

t_begin "preflight: pushInsteadOf 把 push 重定向 -> mirror-synced 查的是 push 目的地"
# 镜像的用途是**接住 push**。`url.<base>.pushInsteadOf` 会把 push 送到别处，
# 这时读 fetch URL 就是在检一个根本收不到提交的目录 —— 与 hooks-path 同一类：
# 判据必须问"实际生效的是哪一个"。这里把 push 重定向到一个空的 bare 目录：
# 真镜像仍然同步、push 目的地没有 ref，只有读 push URL 才会红。
uU2=$( cd "$repoL" && git config --get remote.backup-t2.url 2>/dev/null )
git init --quiet --bare "$sandbox/decoy.git" >/dev/null 2>&1
( cd "$repoL" && git config "url.$sandbox/decoy.git.pushInsteadOf" "$uU2" ) >/dev/null 2>&1
# 夹具自检：重定向真的生效了才谈得上测它（否则这条用例会静默变成空断言）
assert_contains "$( cd "$repoL" && git remote get-url --push backup-t2 2>/dev/null )" "decoy.git"
run_pf "$repoL"
assert_exit 9 "$rc"
assert_contains "$out" "FAIL mirror-synced "
assert_contains "$out" "backup-t2"
# **这一条才是 --push 那一半的证据**：详情里出现的必须是 push 目的地（decoy），因为
# fetch URL 那边是一份**同步的**真镜像 —— 读 fetch URL 的版本在这里会印 OK，整条断言
# 就红了。（2026-09-22 起这条 FAIL 的成因同时还有"decoy 不是本 tier 的镜像"，
# 所以下面再补一条同成因的断言，免得将来有人以为这里测的只是路径校验。）
assert_contains "$out" "decoy.git"
assert_contains "$out" "do not point at a usable mirror"
( cd "$repoL" && git config --unset "url.$sandbox/decoy.git.pushInsteadOf" ) >/dev/null 2>&1
run_pf "$repoL"
assert_exit 0 "$rc"

# ---- 镜像判据的另外三问（F1 / Critical）----
# 旧判据只做两件事：读 remote URL、去那里比 sha。于是
#   `git remote set-url backup-t2 <本仓库自身>`
# 就满足了它：实测印 `OK mirror-synced … (backup-t2=current)`、exit 0，而磁盘上**根本
# 没有镜像**。下面每一条都对着四问里的一问，且都在同一个夹具上"指回去就转绿"——
# 证明红的是这一问，不是夹具坏了。
t_begin "preflight: backup-t2 指向本仓库自身 -> mirror-synced FAIL（旧判据在这里通过）"
u_b2=$( cd "$repoL" && git remote get-url backup-t2 2>/dev/null )
( cd "$repoL" && git remote set-url backup-t2 "$repoL" ) >/dev/null 2>&1
# 带外核实：那个"远端"确实含本地 HEAD 的 sha —— 只比 sha 的判据必过，红只可能来自新判据
assert_eq "$( git -C "$repoL" rev-parse --verify --quiet "$( git -C "$repoL" symbolic-ref --quiet HEAD )" )" \
          "$( git -C "$repoL" rev-parse HEAD )"
run_pf "$repoL"
assert_exit 9 "$rc"
assert_contains "$out" "FAIL mirror-synced "
assert_contains "$out" "INSIDE the working tree"
( cd "$repoL" && git remote set-url backup-t2 "$u_b2" ) >/dev/null 2>&1
run_pf "$repoL"; assert_exit 0 "$rc"

t_begin "preflight: 远端指向一个**别处**的 bare 目录 -> mirror-synced FAIL（路径不是本 tier 的）"
other="$sandbox/other-bare.git"; rm -rf "$other"
git init --quiet --bare "$other" >/dev/null 2>&1
( cd "$repoL" && git remote set-url backup-t2 "$other" ) >/dev/null 2>&1
run_pf "$repoL"
assert_exit 9 "$rc"
assert_contains "$out" "FAIL mirror-synced "
assert_contains "$out" "not at this tier"
( cd "$repoL" && git remote set-url backup-t2 "$u_b2" ) >/dev/null 2>&1
run_pf "$repoL"; assert_exit 0 "$rc"

t_begin "preflight: 镜像位置被换成**非 bare** 的仓库 -> mirror-synced FAIL（路径对、形态不对）"
# 路径完全正确（就是 <tier2>/<repo>/<repo>.git）、tier 标记也在，唯一的问题是它不是
# bare 仓库 —— 于是"它是不是镜像"只能靠 bare 那一问判。这也是真实形态：把镜像目录
# 换成一份普通 clone/工作区，`git push --mirror` 会往一个有人正在编辑的工作区里推。
# HEAD 放在**另一个分支**上（-b elsewhere）：否则 git 会拒绝对"当前已检出的分支"
# 推送（receive.denyCurrentBranch 的默认值），失败点就前移到第 3 步的 push 上，
# 这条用例就不再是它声称要测的东西了。
rm -rf "$u_b2"
mkdir -p "$u_b2"
( cd "$u_b2" && git init -q -b elsewhere && git config user.email a@b.c && git config user.name t \
  && printf 'x\n' > f.txt && git add -A && git commit -qm f ) >/dev/null 2>&1
run_pf "$repoL"
assert_exit 9 "$rc"
assert_contains "$out" "FAIL mirror-synced "
assert_contains "$out" "not a bare repository"
# 边界（如实钉住，不是期望）：prepare **不会**替你删掉那个目录 —— 准备步骤里没有
# "rm -rf 用户磁盘上的东西"这种破坏性原语。它会在第 3 步就拒绝（exit 3）：prepare 先把
# 镜像的 HEAD 指到被镜像的分支，而往一个"当前已检出该分支"的非 bare 仓库推送，git 会
# 直接拒绝（receive.denyCurrentBranch 的默认值）—— 那正是"这个目录不是镜像"的现场
# 证明。删掉之后重跑才恢复。
prep_out=$( cd "$repoL" && bash "$PREPARE" 2>&1 ); prep_rc=$?
if [ "$prep_rc" -eq 0 ]; then
  t_fail "prepare 竟然接受了非 bare 的镜像目录"
else
  t_ok
fi
assert_contains "$prep_out" "step 3"
# 判据是 git 自己那句话，不是我们替它编的诊断：它说的就是"拒绝对已检出的分支推送"
assert_contains "$prep_out" "refusing to update checked out branch"
assert_not_contains "$prep_out" "prepare OK"
rm -rf "$u_b2"
prep_repo "$repoL"
run_pf "$repoL"; assert_exit 0 "$rc"

t_begin "preflight: 镜像的 HEAD 指向不存在的 ref -> mirror-synced FAIL（clone 只得空树）"
r_b2=$( git -C "$u_b2" symbolic-ref --quiet HEAD 2>/dev/null )
git -C "$u_b2" symbolic-ref HEAD refs/heads/sdd-no-such-branch >/dev/null 2>&1
run_pf "$repoL"
assert_exit 9 "$rc"
assert_contains "$out" "FAIL mirror-synced "
assert_contains "$out" "does not exist"
git -C "$u_b2" symbolic-ref HEAD "$r_b2" >/dev/null 2>&1
run_pf "$repoL"; assert_exit 0 "$rc"

# ---- 夹具 1c：从没插过盘（prepare 时 tier1 基目录就不存在）----
repoT=$(make_tmp_repo)
( cd "$repoT" && SDD_FULLAUTO_TIER1="$offdrive" bash "$PREPARE" >/dev/null 2>&1 )
t_begin "preflight: 一直没有 tier1（只 prepare 出 backup-t2）-> 全绿且详情说明原因"
out=$( cd "$repoT" && SDD_FULLAUTO_TIER1="$offdrive" bash "$PF" 2>/dev/null ); rc=$?
assert_exit 0 "$rc"
assert_contains "$out" "OK mirror backup-t2 "
assert_contains "$out" "tier1 base absent"
assert_contains "$out" "OK mirror-synced backup-t2 "

# ---- 夹具 2：密钥 ----
repo2=$(make_tmp_repo)
prep_repo "$repo2"
t2b=$(tier2_of "$repo2")

t_begin "preflight: 密钥进入已跟踪文件 -> secrets FAIL + exit 9"
FAKE_SK="sk-$(printf 'a%.0s' {1..24})"
( cd "$repo2" && printf 'k = %s\n' "$FAKE_SK" > leak.txt && git add leak.txt && git commit -qm leak ) >/dev/null 2>&1
run_pf "$repo2"
assert_exit 9 "$rc"
assert_contains "$out" "FAIL secrets "
assert_contains "$out" "OK clean-tree "   # 已提交，不是脏工作区导致的

t_begin "preflight: tier2 里的 bundle 被清空 -> bundle/bundle-fresh/drill 全 FAIL + exit 9"
rm -f "$t2b"/*.bundle 2>/dev/null
run_pf "$repo2"
assert_exit 9 "$rc"
assert_contains "$out" "FAIL bundle "
assert_contains "$out" "FAIL bundle-fresh "
assert_contains "$out" "FAIL drill "

# ---- 夹具 3：drill（唯一真校验）----
repo3=$(make_tmp_repo)
prep_repo "$repo3"
t2c=$(tier2_of "$repo3")

t_begin "preflight: bundle 被截断 -> drill FAIL，而 bundle/bundle-fresh 仍 OK"
b3=$( ls "$t2c"/*.bundle 2>/dev/null | head -n 1 )
# 夹具里没有 bundle 时**不要**照样重定向（对空路径重定向会在当前目录造出一个
# 叫 .trunc 的野文件，污染的是仓库本身），如实报出来即可。
if [ -z "$b3" ]; then
  t_fail "fixture produced no bundle to truncate: $t2c"
else
  head -c 100 "$b3" > "$b3.trunc" && mv "$b3.trunc" "$b3"
fi
run_pf "$repo3"
assert_exit 9 "$rc"
assert_contains "$out" "FAIL drill "
assert_contains "$out" "OK bundle "        # 文件还在、还新鲜
assert_contains "$out" "OK bundle-fresh "
# `git bundle verify` 对截断包返回 0（实测 N-1），drill 是唯一能发现它的检查。

# ---- 夹具 3b：扫描器说"这个我没扫"（MUST-3）----
# 扫描器对"已跟踪、但不是普通文件"的路径（gitlink/submodule、或工作区里没有的路径）
# 会往 **stderr** 写一行 `... not scanned: <path>`，然后返回 0（总体干净）。旧版本用
# 2>/dev/null 把这行扔掉，同一行还印着 `OK secrets ...` —— 一句检查自己证不出来的假话。
# 夹具要把**空目录建出来**：否则 `git status -uall` 会报 ` D submod`，clean-tree 跟着红，
# 这条用例就证明不了"其它全绿而 secrets 有话说"。
repoS=$(make_tmp_repo)
prep_repo "$repoS"
shaS=$(git -C "$repoS" rev-parse HEAD)
( cd "$repoS" && git update-index --add --cacheinfo 160000,"$shaS",submod \
    && git commit -qm "add a gitlink" && mkdir -p submod ) >/dev/null 2>&1
prep_repo "$repoS"          # drill 比的是当前 HEAD，提交之后必须重跑一次
t_begin "preflight: 有路径没被扫（gitlink）-> OK secrets 必须写明，而不是净『干净』"
run_pf "$repoS"
assert_contains "$out" "OK secrets "
assert_contains "$out" "not scanned: submod"
assert_contains "$out" "OK clean-tree "        # 非空洞：工作区干净，这一行红只可能来自 secrets
assert_not_contains "$out" "FAIL "
assert_exit 0 "$rc"

t_begin "preflight: FA_SECRETSCAN_IGNORE 生效时输出里必须写出来（F3：削弱要可见）"
printf 'submod\n' > "$sandbox/ignore-pf.txt"
out=$( cd "$repoS" && FA_SECRETSCAN_IGNORE="$sandbox/ignore-pf.txt" bash "$PF" 2>/dev/null ); rc=$?
assert_contains "$out" "OK secrets "
assert_contains "$out" "FA_SECRETSCAN_IGNORE="
assert_contains "$out" "SKIPPED"
assert_exit 0 "$rc"

# ---- 夹具 4：库路径含 & ----
# prepare 的渲染只做前缀剥离 + 拼接，绝不用替换串；preflight 若改用 sed 或
# ${var//pat/repl}，`&` 会被解释成"整个匹配"（实测：路径变成 /x/has__SDD_LIB_DIR__dir），
# 于是 hook-integrity 在含 & 的路径上假 FAIL。这条用例把 `&` 真的放进库路径。
amp="$sandbox/amp&dir"
mkdir -p "$amp"
cp -r "$here/../scripts" "$amp/scripts"
repo4=$(make_tmp_repo)
( cd "$repo4" && git remote add origin "https://example.invalid/x.git" ) >/dev/null 2>&1
( cd "$repo4" && bash "$amp/scripts/sdd-fullauto-prepare" >/dev/null 2>&1 )

t_begin "preflight: 库路径含 & -> hook-integrity 仍 OK（渲染不走替换串）"
assert_contains "$(cat "$repo4/.git/hooks/pre-push")" "amp&dir"   # 夹具真的含 &
out=$( cd "$repo4" && bash "$amp/scripts/sdd-fullauto-preflight" 2>/dev/null ); rc=$?
assert_exit 0 "$rc"
assert_contains "$out" "OK hook-integrity "

# ---- 夹具 5：clean-tree 的三只"手" ----
# 这一项是"树脏不脏"的唯一判据，而它自己的失败形态恰是"读不懂就报干净"。
# 三只手里，退出码（G4）来自 git 本身，另两只都是用户可设的 ambient config：
#   * status.showUntrackedFiles=no —— 未跟踪文件对 --porcelain 隐形；
#   * submodule.<name>.ignore=all —— 脏的 submodule 完全不出现。
# 两个都用**显式命令行参数**按住（-uall / --ignore-submodules=none），
# 不再从用户配置里继承。
repoC=$(make_tmp_repo)
prep_repo "$repoC"

t_begin "preflight: status.showUntrackedFiles=no 藏不住未跟踪文件 -> clean-tree FAIL"
( cd "$repoC" && git config status.showUntrackedFiles no ) >/dev/null 2>&1
( cd "$repoC" && printf 'untracked\n' > NEW.txt ) >/dev/null 2>&1
run_pf "$repoC"
assert_exit 9 "$rc"
assert_contains "$out" "FAIL clean-tree "
# 控制：文件删掉、配置**留着** -> 回到全绿。证明上面那条 FAIL 是那个文件触发的，
# 不是"看见这个配置就红"。
( cd "$repoC" && rm -f NEW.txt ) >/dev/null 2>&1
run_pf "$repoC"
assert_exit 0 "$rc"
assert_contains "$out" "OK clean-tree "
( cd "$repoC" && git config --unset status.showUntrackedFiles ) >/dev/null 2>&1

t_begin "preflight: 损坏的 .git/index -> clean-tree FAIL 且露出 git 的诊断，不是 OK"
( cd "$repoC" && printf 'dirty\n' >> seed.txt ) >/dev/null 2>&1
( cd "$repoC" && printf 'garbage' > .git/index ) >/dev/null 2>&1
run_pf "$repoC"
assert_exit 9 "$rc"
assert_contains "$out" "FAIL clean-tree "
assert_contains "$out" "git status failed"   # 报的是"读不懂"，不是"干净"
assert_contains "$out" "index"               # 那句诊断来自 git 自己
assert_not_contains "$out" "OK clean-tree"

# 夹具 5b：脏 submodule + submodule.<name>.ignore=all
repoS=$(make_tmp_repo)
innerS=$(make_tmp_repo)
( cd "$repoS" && git -c protocol.file.allow=always submodule add -q "$innerS" sub \
  && git commit -qm addsub ) >/dev/null 2>&1
prep_repo "$repoS"
t_begin "preflight: submodule.<name>.ignore=all 藏不住脏 submodule -> clean-tree FAIL"
( cd "$repoS" && git config submodule.sub.ignore all ) >/dev/null 2>&1
run_pf "$repoS"
assert_exit 0 "$rc"                          # 控制：submodule 干净时全绿，配置本身无害
assert_contains "$out" "OK clean-tree "
( cd "$repoS" && printf 'dirty-in-sub\n' > sub/dirty.txt ) >/dev/null 2>&1
run_pf "$repoS"
assert_exit 9 "$rc"
assert_contains "$out" "FAIL clean-tree "

# ---- repo / CLI ----
t_begin "preflight: 非 git 目录 exit 9 且有 FAIL repo"
nogit=$(fa_tmp)
out=$( cd "$nogit" && bash "$PF" 2>/dev/null ); rc=$?
assert_exit 9 "$rc"
assert_contains "$out" "FAIL repo "

t_begin "preflight: --repo 指向不存在的目录 exit 9 且有 FAIL repo"
out=$( cd "$sandbox" && bash "$PF" --repo "$sandbox/does-not-exist" 2>/dev/null ); rc=$?
assert_exit 9 "$rc"
assert_contains "$out" "FAIL repo "

t_begin "preflight: 任意 cwd + --repo 指向仓库 -> exit 0"
out=$( cd "$sandbox" && bash "$PF" --repo "$repo" 2>/dev/null ); rc=$?
assert_exit 0 "$rc"

t_begin "preflight: 未知参数 -> exit 2（用法错）"
out=$( bash "$PF" --bogus 2>/dev/null ); rc=$?
assert_exit 2 "$rc"

t_begin "preflight: --help -> exit 0"
out=$( bash "$PF" --help 2>/dev/null ); rc=$?
assert_exit 0 "$rc"

t_summary
