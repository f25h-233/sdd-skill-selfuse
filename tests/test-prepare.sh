#!/usr/bin/env bash
# Tests for scripts/sdd-fullauto-prepare
#
# 隔离：两个 tier 都指向 fa_tmp 下的沙箱，真实的 /e/SDD-backups 与
# /d/SDD-backups-fallback **绝不会被本文件创建**（§2.2：测试绝不触碰真实备份目录）。
set -uo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=tests/lib.sh
. "$here/lib.sh"
trap fa_cleanup EXIT

PREPARE="$here/../scripts/sdd-fullauto-prepare"
sandbox=$(fa_tmp)
export SDD_FULLAUTO_TIER1="$sandbox/t1"
export SDD_FULLAUTO_TIER2="$sandbox/t2"

repo=$(make_tmp_repo)
name=$(basename "$repo")

# 夹具必须带 origin。make_tmp_repo 只 `git init`，没有 remote；而本文件有三条与
# origin 锁定相关的断言（DISABLED / origin-push-url.bak / 复原命令回环），没有
# origin 时它们全是空断言 —— 空断言比没有断言更糟。.invalid 是 RFC 2606 保留 TLD。
ORIGIN_URL="https://example.invalid/upstream/sdd-prepare-test.git"
( cd "$repo" && git remote add origin "$ORIGIN_URL" ) >/dev/null 2>&1

# ---------- 基本路径 ----------
t_begin "prepare: 无 --repo 时在 cwd 的仓库上工作，exit 0"
out=$( cd "$repo" && bash "$PREPARE" 2>/dev/null ); rc=$?
assert_exit 0 "$rc"

t_begin "prepare: 未挂载 tier1 时仍成功（双写降为单写，非错误）"
mkdir -p "$SDD_FULLAUTO_TIER1"
( cd "$repo" && bash "$PREPARE" >/dev/null 2>&1 )
rm -rf "$SDD_FULLAUTO_TIER1"                       # 拔盘
out=$( cd "$repo" && bash "$PREPARE" 2>/dev/null ); rc=$?
assert_exit 0 "$rc"
# 非空洞：prepare 不得把"盘不在"变成"替我造一个 E: 出来"，否则下一次判"盘插没插"
# 的 [ -d ] 恒真，离盘备份静默退化成同盘备份。
assert_no_file "$SDD_FULLAUTO_TIER1"
# 降为单写 ≠ 什么都没写：兜底 tier 上必须真有一份 bundle（否则"exit 0"只是空转）。
assert_contains "$(ls "$SDD_FULLAUTO_TIER2/$name"/*.bundle 2>/dev/null)" ".bundle"

t_begin "prepare: tier2 目录建立并带 .repo-root"
assert_file "$SDD_FULLAUTO_TIER2/$name/.repo-root"
assert_eq "$(cat "$SDD_FULLAUTO_TIER2/$name/.repo-root" 2>/dev/null)" "$repo"

t_begin "prepare: tier1 可用时两个 tier 都落 bundle"
mkdir -p "$SDD_FULLAUTO_TIER1"
( cd "$repo" && bash "$PREPARE" >/dev/null 2>&1 )
assert_contains "$(ls "$SDD_FULLAUTO_TIER1/$name"/*.bundle 2>/dev/null)" ".bundle"
assert_contains "$(ls "$SDD_FULLAUTO_TIER2/$name"/*.bundle 2>/dev/null)" ".bundle"

# ---------- 机器行 ----------
t_begin "prepare: 输出含机器行 LABEL / TIER2 / BUNDLE_T2"
out=$( cd "$repo" && bash "$PREPARE" 2>/dev/null )
assert_contains "$out" "LABEL="
assert_contains "$out" "TIER2="
assert_contains "$out" "BUNDLE_T2="

t_begin "prepare: 默认 label 形如 YYYYMMDD-HHMMSS（带冒号的日期格式会被 label 白名单拒绝）"
# 回归护栏：`date +%FT%T` 里的冒号过不了 backup.sh 的白名单（Windows 上也不是合法
# 文件名字符），会让**每一次** prepare 都失败。这条把格式钉死。
lbl=$(printf '%s\n' "$out" | sed -n 's/^LABEL=//p' | head -1)
case "$lbl" in
  [0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]-[0-9][0-9][0-9][0-9][0-9][0-9]) t_ok ;;
  *) t_fail "default label is not YYYYMMDD-HHMMSS: [$lbl]" ;;
esac

t_begin "prepare: 输出含 DRILL_HEAD 且等于仓库 HEAD"
head_sha=$(git -C "$repo" rev-parse HEAD)
assert_contains "$out" "DRILL_HEAD=$head_sha"

# ---------- 远端 / 镜像 ----------
t_begin "prepare: 建立了 backup-t2 remote"
assert_contains "$( git -C "$repo" remote 2>/dev/null )" "backup-t2"

t_begin "prepare: mirror 是 bare 仓库且已收到推送"
assert_file "$SDD_FULLAUTO_TIER2/$name/$name.git/HEAD"
# 非空洞：HEAD 文件只证明 `git init --bare` 跑过 —— 一次都没推成功的镜像同样有 HEAD。
# 比对 mirror 的 HEAD 与仓库 HEAD，才证明 push 真的落地了。
mirror_head=$(git -C "$SDD_FULLAUTO_TIER2/$name/$name.git" rev-parse HEAD 2>/dev/null)
assert_eq "$mirror_head" "$head_sha"

t_begin "prepare: 远端按 tier 身份命名 —— fallback-only 时叫 backup-t2 且指向 tier2 镜像"
# 拔盘状态（tier1 基目录不存在）下唯一那个镜像指向的是**兜底 tier**。按循环序号命名的
# 版本会把它叫成 backup-t1：名字撒谎，而 post-commit 会拿名字反查 tier 目录
# （backup-t1 -> fa_tier1_dir、backup-t2 -> fa_tier2_dir），名字错了，镜像失败的留痕
# 就落去错误的 tier（实测：tier1 缺席时退回 .git/）。用**全新**仓库：老仓库身上还挂着
# 上一次 prepare 留下的 remote，断言会被它污染。
rb=$(make_tmp_repo); nbn=$(basename "$rb")
rm -rf "$SDD_FULLAUTO_TIER1"                       # 拔盘
( cd "$rb" && bash "$PREPARE" >/dev/null 2>&1 )
assert_contains "$(git -C "$rb" remote 2>/dev/null)" "backup-t2"
assert_not_contains "$(git -C "$rb" remote 2>/dev/null)" "backup-t1"
# 名字还得指向它声称的那个 tier，否则只是把撒谎的方向换了一边。git 把 POSIX 路径
# 记成 Windows 形式（C:/…/t2/…），所以比**路径尾部**而不是整串。
case "$(git -C "$rb" remote get-url backup-t2 2>/dev/null)" in
  */t2/"$nbn"/"$nbn".git) t_ok ;;
  *) t_fail "backup-t2 does not point at the tier2 mirror: [$(git -C "$rb" remote get-url backup-t2 2>/dev/null)]" ;;
esac
mkdir -p "$SDD_FULLAUTO_TIER1"                     # 插回盘：后面的用例还要双写

t_begin "prepare: 两个 tier 都在时 backup-t1 -> tier1 镜像、backup-t2 -> tier2 镜像"
rt=$(make_tmp_repo); ntn=$(basename "$rt")
( cd "$rt" && bash "$PREPARE" >/dev/null 2>&1 )
case "$(git -C "$rt" remote get-url backup-t1 2>/dev/null)" in
  */t1/"$ntn"/"$ntn".git) t_ok ;;
  *) t_fail "backup-t1 does not point at the tier1 mirror: [$(git -C "$rt" remote get-url backup-t1 2>/dev/null)]" ;;
esac
case "$(git -C "$rt" remote get-url backup-t2 2>/dev/null)" in
  */t2/"$ntn"/"$ntn".git) t_ok ;;
  *) t_fail "backup-t2 does not point at the tier2 mirror: [$(git -C "$rt" remote get-url backup-t2 2>/dev/null)]" ;;
esac

# ---------- hooks ----------
t_begin "prepare: 安装了 post-commit 与 pre-push 两个 hook"
assert_file "$repo/.git/hooks/post-commit"
assert_file "$repo/.git/hooks/pre-push"

t_begin "prepare: 已安装的 hook 里没有残留占位符"
assert_not_contains "$(cat "$repo/.git/hooks/pre-push")" "__SDD_LIB_DIR__"
assert_not_contains "$(cat "$repo/.git/hooks/post-commit")" "__SDD_LIB_DIR__"
# 非空洞：占位符消失有两种可能 —— sed 替换成功，或者写了个空文件。库目录必须真在里面。
assert_contains "$(cat "$repo/.git/hooks/pre-push")" "sdd-fullauto-lib"
assert_contains "$(cat "$repo/.git/hooks/post-commit")" "sdd-fullauto-lib"

t_begin "prepare: 库路径含 & 时渲染不残留占位符（& 在 sed 替换串里 = 整个匹配文本）"
# 真实库路径不含 &，拿它测这条等于没测（本仓库的路径恰好两个危险字符都没有）。所以
# 复制一份 scripts/ 到**带 &** 的沙箱路径下，跑那份副本 —— 副本的 $here 即带 & 的路径。
# 用 sed 渲染的版本在这里会把占位符塞回渲染结果，rc 仍然是 0：装出来的 hook 指向一个
# 不存在的目录，pre-push 从此拒绝每一次推送，post-commit 静默停止镜像。
amp_root="$sandbox/amp&lib"
mkdir -p "$amp_root"
cp -r "$here/../scripts" "$amp_root/scripts" 2>/dev/null
amp_lib="$amp_root/scripts/sdd-fullauto-lib"
repo3=$(make_tmp_repo)
out=$( cd "$repo3" && bash "$amp_root/scripts/sdd-fullauto-prepare" 2>/dev/null ); rc=$?
assert_exit 0 "$rc"
hooktxt=$(cat "$repo3/.git/hooks/pre-push" 2>/dev/null)
assert_contains "$hooktxt" "&"                       # 夹具自证：路径里真的有 &
assert_not_contains "$hooktxt" "__SDD_LIB_DIR__"
assert_contains "$hooktxt" "$amp_lib"

# ---------- origin 锁定 ----------
t_begin "prepare: origin 的 push URL 被置为 DISABLED"
assert_eq "$(git -C "$repo" remote get-url --push origin 2>/dev/null)" "DISABLED"

t_begin "prepare: 原 push URL 已存档可复原"
assert_file "$SDD_FULLAUTO_TIER2/$name/origin-push-url.bak"
# 非空洞：文件存在 ≠ 存的是原值。存成 DISABLED 或者空串，锁定就变永久锁死。
assert_eq "$(cat "$SDD_FULLAUTO_TIER2/$name/origin-push-url.bak" 2>/dev/null)" "$ORIGIN_URL"

t_begin "prepare: fetch URL 不受影响（只锁 push，不锁 fetch）"
assert_eq "$(git -C "$repo" remote get-url origin 2>/dev/null)" "$ORIGIN_URL"

t_begin "prepare: origin 锁定写不进去时 exit 1、不印 OK、不留'锁过了'的假档案"
# 注入的是**真实故障**：git 写 config 之前要拿 .git/config.lock，先占住它。实测
# `git remote set-url --push origin DISABLED` → rc=128，push URL 原样不动。
# （另一条直觉路走不通：本机 NTFS 上把 .git/config 设成只读，set-url 仍然 rc=0。）
# 判据：上游推不动了才算数，所以"锁失败还印 OK"是绝不能有的失效形态。
repo_lock=$(make_tmp_repo); name_lock=$(basename "$repo_lock")
( cd "$repo_lock" && git remote add origin "$ORIGIN_URL" ) >/dev/null 2>&1
: > "$repo_lock/.git/config.lock"
out=$( cd "$repo_lock" && bash "$PREPARE" 2>&1 ); rc=$?
assert_exit 1 "$rc"                                # §2.1：1 = 通用失败 / 前置条件不满足
assert_not_contains "$out" "prepare OK"
assert_contains "$out" "step 7"                    # 消息必须点明失败的**是哪一步**
assert_file "$repo_lock/.git/hooks/pre-push"       # 而且确实走到了第 7 步，不是更早处失败的
# 非空洞的下半截：不许留下"锁过了"的假档案；origin 也必须真的没被锁上（否则上面那些
# 断言只证明了"它报了个错"，而仓库被它改坏了）。
assert_no_file "$SDD_FULLAUTO_TIER2/$name_lock/origin-push-url.bak"
assert_eq "$(git -C "$repo_lock" remote get-url --push origin 2>/dev/null)" "$ORIGIN_URL"
rm -f "$repo_lock/.git/config.lock"

t_begin "prepare: set-url 报成功但没生效时也中止（判据是结果，不是退出码）"
# PATH 上放一个 git 壳，只把 `remote set-url --push …` 吞掉（rc=0、什么也不做），其余
# 一律转给真 git —— 这正是"命令说成功、效果不存在"那种失效。只信退出码的写法在这里会
# 印 OK，而 origin 照旧可推。
repo_shim=$(make_tmp_repo); name_shim=$(basename "$repo_shim")
( cd "$repo_shim" && git remote add origin "$ORIGIN_URL" ) >/dev/null 2>&1
shim_dir="$sandbox/gitshim"
mkdir -p "$shim_dir"
real_git=$(command -v git)                         # 必须在改 PATH 之前取
printf '#!/usr/bin/env bash\ncase "$*" in *"set-url --push"*) exit 0 ;; esac\nexec %q "$@"\n' \
  "$real_git" > "$shim_dir/git"
chmod +x "$shim_dir/git"
out=$( cd "$repo_shim" && PATH="$shim_dir:$PATH" bash "$PREPARE" 2>&1 ); rc=$?
assert_exit 1 "$rc"
assert_not_contains "$out" "prepare OK"
assert_contains "$out" "reads back as"
assert_no_file "$SDD_FULLAUTO_TIER2/$name_shim/origin-push-url.bak"
assert_eq "$(git -C "$repo_shim" remote get-url --push origin 2>/dev/null)" "$ORIGIN_URL"

t_begin "prepare: 档案写不下去时中止，且原值留在 .tmp（锁上了却回不去更糟）"
# 发布路径被一个**目录**占住：`printf > 目录` 实测 rc=1。此时 origin 已经锁上，若只
# 警告并继续，用户既回不去上游、也没有可复原的原值。
repo_bak=$(make_tmp_repo); name_bak=$(basename "$repo_bak")
( cd "$repo_bak" && git remote add origin "$ORIGIN_URL" ) >/dev/null 2>&1
mkdir -p "$SDD_FULLAUTO_TIER2/$name_bak/origin-push-url.bak"
out=$( cd "$repo_bak" && bash "$PREPARE" 2>&1 ); rc=$?
assert_exit 1 "$rc"
assert_not_contains "$out" "prepare OK"
assert_eq "$(cat "$SDD_FULLAUTO_TIER2/$name_bak/origin-push-url.bak.tmp" 2>/dev/null)" "$ORIGIN_URL"

t_begin "prepare: 仓库没有 origin 远端时照常成功，且不写任何复原档案"
# 无可锁定不是错误 —— 这条与上面三条互为对照：拔掉 origin 就退出 0，锁不上就退出 1。
repo_noorigin=$(make_tmp_repo)
out=$( cd "$repo_noorigin" && bash "$PREPARE" 2>&1 ); rc=$?
assert_exit 0 "$rc"
assert_contains "$out" "prepare OK"
assert_no_file "$SDD_FULLAUTO_TIER2/$(basename "$repo_noorigin")/origin-push-url.bak"

t_begin "prepare: origin 已是 DISABLED 但没有复原档案时，不印一条 cat 不存在文件的假命令"
# 这种状态下锁定是成立的（exit 0 正确），只是原值无从得知。印出来的复原命令必须真能用
# —— 用户照着敲却拿到 "No such file or directory"，比不给命令更糟。
repo_locked=$(make_tmp_repo)
( cd "$repo_locked" && git remote add origin "$ORIGIN_URL" \
  && git remote set-url --push origin DISABLED ) >/dev/null 2>&1
out=$( cd "$repo_locked" && bash "$PREPARE" 2>&1 ); rc=$?
assert_exit 0 "$rc"
assert_contains "$out" "not recoverable"           # 明说，而不是假装一切正常
assert_not_contains "$out" '$(cat '

# ---------- wip ----------
t_begin "prepare: 未提交改动被捕获进 wip.patch"
( cd "$repo" && printf 'dirty\n' >> seed.txt ) >/dev/null 2>&1
out=$( cd "$repo" && bash "$PREPARE" 2>/dev/null )
assert_contains "$(ls "$SDD_FULLAUTO_TIER2/$name"/*.wip.patch 2>/dev/null)" ".wip.patch"
# 非空洞：`git diff` 在**没有**改动时也会产出一个 0 字节的 .wip.patch。文件存在这条
# 断言在"根本没捕获到改动"时同样会绿。真正的判据是改动内容在 patch 里。
wip=$(printf '%s\n' "$out" | sed -n 's/^WIP_PATCH=//p' | head -1)
assert_contains "$(cat "$wip" 2>/dev/null)" "dirty"

t_begin "prepare: 未跟踪文件进了 untracked tar（WIP_UNTRACKED 计数）"
( cd "$repo" && printf 'brand new\n' > untracked-b.txt ) >/dev/null 2>&1
out=$( cd "$repo" && bash "$PREPARE" 2>/dev/null )
assert_contains "$out" "WIP_UNTRACKED=1"
# 取**最新**那个 tar（`ls -t`）：`tar -tf a.tar b.tar` 会把 b.tar 当成 a.tar 的成员名，
# 而 glob 展开的第一个恰是最旧的快照 —— 那时 untracked-b.txt 还不存在。
newest_tar=$(ls -t "$SDD_FULLAUTO_TIER2/$name"/*.untracked.tar 2>/dev/null | head -1)
assert_contains "$(tar -tf "$newest_tar" 2>/dev/null)" "untracked-b.txt"

# ---------- label / 用法 / 退出码 ----------
t_begin "prepare: --label 覆盖默认 label"
( cd "$repo" && bash "$PREPARE" --label "custom-label" >/dev/null 2>&1 )
assert_file "$SDD_FULLAUTO_TIER2/$name/custom-label.bundle"

t_begin "prepare: 非 git 目录 exit 1"
nogit=$(fa_tmp)
( cd "$nogit" && bash "$PREPARE" >/dev/null 2>&1 ); rc=$?
assert_exit 1 "$rc"

t_begin "prepare: 未知参数 exit 2"
( cd "$repo" && bash "$PREPARE" --bogus >/dev/null 2>&1 ); rc=$?
assert_exit 2 "$rc"

t_begin "prepare: tier2 目标不可写时 exit 3（§2.4 / §2.1 冻结的退出码）"
# 便携触发（不是 chmod：NTFS 上 chmod 500 的目录照样可写，实测）：让路径里某个组件
# 是**普通文件**，mkdir -p 必然失败。指向"尚不存在的嵌套路径"是不行的 —— mkdir -p
# 会把它造出来，用例就静默变绿了。
: > "$sandbox/blocked"
( cd "$repo" && SDD_FULLAUTO_TIER2="$sandbox/blocked/t2" bash "$PREPARE" >/dev/null 2>&1 ); rc=$?
assert_exit 3 "$rc"

t_begin "prepare: 恢复演练失败时 exit 6，且在装 hook 之前就停下"
# 演练失败 = 这份备份不能信。此时**绝不能**继续做第 7 步（装 hook + 锁 origin）：
# 那等于告诉用户"准备好了"，而恢复路径是断的。
repo2=$(make_tmp_repo)
name2=$(basename "$repo2")
( cd "$repo2" && git remote add origin "$ORIGIN_URL" ) >/dev/null 2>&1
mkdir -p "$SDD_FULLAUTO_TIER2/$name2"
: > "$SDD_FULLAUTO_TIER2/$name2/drill"      # 用普通文件占住 drill 目录 → drill 内 mkdir -p 失败 → 6
# 这里**必须连 stderr 一起收**：清单走 fa_log（stderr），只收 stdout 的话
# `assert_not_contains "$out" "prepare OK"` 恒真 —— 那种空断言比没有断言更糟。
out=$( cd "$repo2" && bash "$PREPARE" 2>&1 ); rc=$?
assert_exit 6 "$rc"
assert_not_contains "$out" "prepare OK"
assert_no_file "$repo2/.git/hooks/post-commit"
assert_no_file "$repo2/.git/hooks/pre-push"

# ---------- 复原命令回环 ----------
# 锁 origin 是**对用户仓库配置的写操作**。判据不是"输出里有一行像复原命令的文字"，
# 而是把那行**原样执行一遍**，push URL 必须回到原值 —— 用户报障时唯一可用的路。
t_begin "prepare: 打印的复原命令可执行且真的把 push URL 复原"
errout=$( cd "$repo" && bash "$PREPARE" 2>&1 >/dev/null )
restore_cmd=$(printf '%s\n' "$errout" | grep -F 'git remote set-url --push origin' | head -1 \
  | sed 's/^\[sdd-fullauto\][[:space:]]*//')
if [ -z "$restore_cmd" ]; then
  t_fail "prepare did not print a restore command on stderr"
else
  ( cd "$repo" && eval "$restore_cmd" ) >/dev/null 2>&1; rc=$?
  assert_exit 0 "$rc"
  assert_eq "$(git -C "$repo" remote get-url --push origin 2>/dev/null)" "$ORIGIN_URL"
fi

t_summary
