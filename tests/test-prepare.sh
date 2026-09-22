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

# PATH 上放一个 git 壳：命中 $2 的调用按 $3 退出，其余原样转给真 git。
# 用来注入"某一次 git 写操作失败/静默无效"这类**真实故障**，而不是等它们自然发生。
# `command -v git` 必须在改 PATH 之前取 —— 取到壳自己就成了死循环。
make_git_shim() {
  local dir=$1 pat=$2 code=$3 real_git
  real_git=$(command -v git)
  mkdir -p "$dir"
  printf '#!/usr/bin/env bash\ncase "$*" in %s) exit %s ;; esac\nexec %q "$@"\n' \
    "$pat" "$code" "$real_git" > "$dir/git"
  chmod +x "$dir/git"
}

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
# 注入的是**真实故障**：git 写 config 之前要拿 .git/config.lock，占住它 set-url 就是
# rc=128、push URL 原样不动。（另一条直觉路走不通：本机 NTFS 上把 .git/config 设成
# 只读，set-url 仍然 rc=0。）
# 但锁**不能**在跑之前就摆好：`git remote add` 同样要写 config，第 3 步会先撞上它 ——
# 失败点就从第 7 步前移到第 3 步，这条用例就不再是它声称要测的东西了。所以让锁在第 3
# 步之后才出现：第 3 步的 `git push --mirror` 会调用 pre-push hook，hook 落锁、返回 0
# （stdin 必须读掉，否则 git 写 ref 列表时吃到 EPIPE，注入就变成"第 3 步失败"）。
# 落锁还得卡在**最后一次** push 上：第 3 步按 tier1 -> tier2 顺序推，tier1 那次就落锁
# 的话，紧接着的 tier2 `remote add` 会先撞上它（实测：输出变成 "step 3 (mirror)
# FAILED: cannot add remote backup-t2"）。backup-t2 是最后一次。
repo_lock=$(make_tmp_repo); name_lock=$(basename "$repo_lock")
( cd "$repo_lock" && git remote add origin "$ORIGIN_URL" ) >/dev/null 2>&1
printf '#!/usr/bin/env bash\ncat >/dev/null 2>&1 || true\ncase "$1" in backup-t2) : > %q ;; esac\n' \
  "$repo_lock/.git/config.lock" > "$repo_lock/.git/hooks/pre-push"
chmod +x "$repo_lock/.git/hooks/pre-push"
out=$( cd "$repo_lock" && bash "$PREPARE" 2>&1 ); rc=$?
assert_exit 1 "$rc"                                # §2.1：1 = 通用失败 / 前置条件不满足
assert_not_contains "$out" "prepare OK"
assert_contains "$out" "step 7"                    # 消息必须点明失败的**是哪一步**
# 失败的必须**只有**第 7 步。注入跑偏到第 3 步时这条会红（实测：把锁在跑之前就摆好，
# 输出是 "step 3 (mirror) FAILED: cannot add remote …"）。
assert_not_contains "$out" "step 3"
# 夹具自证：锁真的被 hook 落下了 —— 否则"第 7 步失败"可能是别的原因造成的。
assert_file "$repo_lock/.git/config.lock"
# 走到过第 7 步的凭证：prepare 在锁 origin **之前**装好了 hook，把注入的那个 pre-push
# 覆盖掉了。这里必须用**内容**判，不能用存在性判 —— 存在性现在恒真（文件是本用例写的）。
assert_not_contains "$(cat "$repo_lock/.git/hooks/pre-push" 2>/dev/null)" "config.lock"
assert_contains "$(cat "$repo_lock/.git/hooks/pre-push" 2>/dev/null)" "sdd-fullauto-lib"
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
make_git_shim "$shim_dir" '*"set-url --push"*' 0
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

# ---------- G6：tier 路径不是词分割的输入 ----------
# tier 路径是用户配置的，可以含空格 / 单引号 / 反斜杠。`for t in $(fa_tiers)` 会把它劈成
# 两个词，第二段是**相对**路径，照样被喂进 fa_tier_ensure，而那里的 `mkdir -p "$(dirname
# …)"` 会**在工作区里造出空目录**。空目录不被 git 跟踪：`git status` 干干净净，证据肉眼
# 不可见 —— 而"备份目录必须在工作区之外"这条判据已经被绕过去了。所以这三条用例的判据
# 一律是 `ls -A` 的**全量比对**，不是 `git status`。

t_begin "prepare: tier 路径含空格 —— 产物落在配置的目录里，工作区一个条目都不多"
sp1="$sandbox/tier 1"; sp2="$sandbox/tier 2"
mkdir -p "$sp1"
repo_sp=$(make_tmp_repo); name_sp=$(basename "$repo_sp")
before_sp=$(ls -A "$repo_sp")
out=$( cd "$repo_sp" && SDD_FULLAUTO_TIER1="$sp1" SDD_FULLAUTO_TIER2="$sp2" \
       bash "$PREPARE" 2>/dev/null ); rc=$?
assert_exit 0 "$rc"
assert_contains "$out" "TIER1=$sp1/$name_sp"
assert_contains "$out" "TIER2=$sp2/$name_sp"
# 正面：两个 tier 都被**真的**写了东西（"exit 0 但什么都没写"不是成功）
assert_contains "$(ls "$sp1/$name_sp"/*.bundle 2>/dev/null)" ".bundle"
assert_contains "$(ls "$sp2/$name_sp"/*.bundle 2>/dev/null)" ".bundle"
# 反面 1：被截断的兄弟目录。旧代码拿第一段（$sandbox/tier）当 tier 建出来并写 .repo-root。
assert_no_file "$sandbox/tier"
# 反面 2：第二段 `1`/`2` 是相对路径，会作为空目录落在**工作区**里。
assert_no_file "$repo_sp/1"
assert_eq "$(ls -A "$repo_sp")" "$before_sp"

t_begin "prepare: tier 路径含反斜杠不丢字符（read 少了 -r 就在这里红）"
bs1="$sandbox/b\\1"; bs2="$sandbox/b\\2"
mkdir -p "$bs1" "$bs2"
repo_bs=$(make_tmp_repo); name_bs=$(basename "$repo_bs")
before_bs=$(ls -A "$repo_bs")
out=$( cd "$repo_bs" && SDD_FULLAUTO_TIER1="$bs1" SDD_FULLAUTO_TIER2="$bs2" \
       bash "$PREPARE" 2>/dev/null ); rc=$?
assert_exit 0 "$rc"
# 逐行读若用了不带 -r 的 read，`b\1` 会被吃成 `b1`，这两个断言就红了（实测）。
assert_contains "$out" "TIER1=$bs1/$name_bs"
assert_contains "$out" "TIER2=$bs2/$name_bs"
assert_contains "$(ls "$bs2/$name_bs"/*.bundle 2>/dev/null)" ".bundle"
assert_eq "$(ls -A "$repo_bs")" "$before_bs"

t_begin "prepare: tier 路径含单引号且含空格 —— 只许成功或干净失败，绝不许截断"
q1="$sandbox/ti'er 1"; q2="$sandbox/ti'er 2"
mkdir -p "$q1"
repo_q=$(make_tmp_repo); name_q=$(basename "$repo_q")
before_q=$(ls -A "$repo_q")
out=$( cd "$repo_q" && SDD_FULLAUTO_TIER1="$q1" SDD_FULLAUTO_TIER2="$q2" \
       bash "$PREPARE" 2>&1 ); rc=$?
# 本机 git（MSYS）写不进含单引号的目录：同一路径上裸跑 `git bundle create` 实测 rc=128
# 或 rc=0 但文件不落地（fa_backup_create 的 [ -s ] 会把它判成失败）。所以两条路都合法：
#   成功 -> 产物必须在**配置的**那个目录里；
#   失败 -> 消息必须点名**完整**的配置路径（路径一旦被截断，完整串就不可能出现）。
case "$rc" in
  0) assert_contains "$(ls "$q2/$name_q"/*.bundle 2>/dev/null)" ".bundle" ;;
  *) assert_contains "$out" "$q1" ;;
esac
# 反面：截断出来的兄弟目录 `$sandbox/ti'er` 绝不能被建出来（旧代码会把它 ensure 成 tier1）。
assert_no_file "$sandbox/ti'er"
assert_eq "$(ls -A "$repo_q")" "$before_q"

# ---------- 第 3 步的三条结果 ----------
# `git remote add/set-url` 丢弃退出码、mirror push 只 warn、`mirror ready:` 无条件打印：
# 实测修复前 add 全失败时 rc=0、两行 mirror ready 照印、REMOTES= 为空；push 全失败时
# rc=0、`prepare OK`，而镜像里 **0 个 ref**。与第 7 步（origin 锁定）同一类失效形态 ——
# 工具报告它做成了一件没做成的事。三条路径各一条用例：add / set-url 是两条不同分支。

t_begin "prepare: 第 3 步 remote add 失败 → exit 3、点名 step 3、不印 mirror ready 与 OK"
mkdir -p "$sandbox/t1"
repo_add=$(make_tmp_repo)
make_git_shim "$sandbox/shim-add" '*"remote add"*' 1
out=$( cd "$repo_add" && SDD_FULLAUTO_TIER1="$sandbox/t1" SDD_FULLAUTO_TIER2="$sandbox/t2" \
       PATH="$sandbox/shim-add:$PATH" bash "$PREPARE" 2>&1 ); rc=$?
assert_exit 3 "$rc"
assert_contains "$out" "step 3"
assert_not_contains "$out" "mirror ready"
assert_not_contains "$out" "prepare OK"

t_begin "prepare: 第 3 步 mirror push 失败 → exit 3、点名 step 3、不印 mirror ready 与 OK"
mkdir -p "$sandbox/t1"
repo_push=$(make_tmp_repo); name_push=$(basename "$repo_push")
make_git_shim "$sandbox/shim-push" '*"push --quiet --mirror"*' 1
out=$( cd "$repo_push" && SDD_FULLAUTO_TIER1="$sandbox/t1" SDD_FULLAUTO_TIER2="$sandbox/t2" \
       PATH="$sandbox/shim-push:$PATH" bash "$PREPARE" 2>&1 ); rc=$?
assert_exit 3 "$rc"
assert_contains "$out" "step 3"
assert_not_contains "$out" "mirror ready"
assert_not_contains "$out" "prepare OK"
# 非空洞：镜像目录**是存在的**（`git init --bare` 跑过），只是里面一个 ref 都没有 ——
# 这正是"存在但不含数据"的失效形态，只判目录存在抓不住它。断言落在 tier1 上：第 3 步
# 按 tier1 -> tier2 走，tier1 那次推失败就当场中止，tier2 的镜像根本还没建。
assert_file "$sandbox/t1/$name_push/$name_push.git/HEAD"
assert_not_contains "$(git -C "$sandbox/t1/$name_push/$name_push.git" show-ref 2>/dev/null)" \
  "$(git -C "$repo_push" rev-parse HEAD)"

t_begin "prepare: 第 3 步 remote set-url 失败（远端已存在）→ exit 3、点名 step 3"
# 复用 $repo：它身上挂着前面几轮 prepare 留下的 backup-t1/backup-t2，于是第 3 步走的是
# "更新既有远端"分支 —— 与 add 分支是两条不同的代码路径，各要一条用例。
mkdir -p "$sandbox/t1"
make_git_shim "$sandbox/shim-seturl" '*"remote set-url backup"*' 1
out=$( cd "$repo" && PATH="$sandbox/shim-seturl:$PATH" bash "$PREPARE" 2>&1 ); rc=$?
assert_exit 3 "$rc"
assert_contains "$out" "step 3"
assert_not_contains "$out" "mirror ready"
assert_not_contains "$out" "prepare OK"

# ---------- 镜像的 HEAD 与"能不能从镜像恢复" ----------
# 2026-09-22 实测的失效形态：`git init --bare` 的 HEAD 取自 init.defaultBranch
# （本机全局 = master），而仓库分支是 main。`git push --mirror` 只创建 refs/heads/main，
# 镜像 HEAD 仍指向不存在的 refs/heads/master，于是
#   $ git clone <mirror> out
#   warning: remote HEAD refers to nonexistent ref, unable to checkout
#   $ echo $?     -> 0        （而 out/ 里只有 .git/）
# clone 返回 0 却只产出一棵空树 —— 工具报告它做成了一件没做成的事，而且只在真正需要
# 恢复的那天才翻开（镜像里装着整夜的提交）。所以 HEAD 必须显式指向被镜像的分支，
# 并且有一条**演练**会在它没指对时红。
t_begin "prepare: 镜像的 HEAD 指向被镜像的分支（仓库用 main 而非 init.defaultBranch）"
repo_m=$(make_tmp_repo); name_m=$(basename "$repo_m")
# 用 branch -m **改名**而不是 checkout -b：后者会留下 refs/heads/master，
# 而 `git push --mirror` 会把 master 一并推过去 —— 于是镜像那个"指向 master 的 HEAD"
# 恰好指得到一个存在的 ref，失效形态复现不出来（实测：checkout -b 版本这一条全绿）。
( cd "$repo_m" && git branch -m main ) >/dev/null 2>&1
( cd "$repo_m" && bash "$PREPARE" >/dev/null 2>&1 ); rc=$?
assert_exit 0 "$rc"
mirror_m="$SDD_FULLAUTO_TIER2/$name_m/$name_m.git"
# 夹具自证：本机全局 init.defaultBranch 就是 master，所以"HEAD 是 main"这条断言
# 只可能来自 prepare 的显式设定，不可能来自 git 的默认值。
assert_eq "$(git -C "$repo_m" symbolic-ref --quiet HEAD)" "refs/heads/main"
assert_eq "$(git -C "$mirror_m" symbolic-ref --quiet HEAD)" "refs/heads/main"
# 真正的判据不是 HEAD 文件的内容，而是"克隆它能不能得到一棵真的树" —— 这正是一次
# 恢复。只比 HEAD 符号名的话，一个 push 没落地的镜像照样通过。
clone_out="$sandbox/mirror-clone"
rm -rf "$clone_out"
( git clone --quiet "$mirror_m" "$clone_out" ) >/dev/null 2>&1; clone_rc=$?
assert_exit 0 "$clone_rc"
assert_file "$clone_out/seed.txt"          # 正面控制：树里有东西，不是只有 .git/
assert_eq "$(git -C "$clone_out" rev-parse HEAD 2>/dev/null)" "$(git -C "$repo_m" rev-parse HEAD)"

t_begin "prepare: 镜像不可克隆（HEAD 指错）→ exit 6、点名 step 6 与镜像路径"
# 注入的是**真实故障**：仓库在 main 上，而镜像的 HEAD 被留在 init.defaultBranch
# （master，本机全局值）。拦掉 symbolic-ref 就复现了修复前的那一步 —— 于是这次的
# "镜像 HEAD = refs/heads/master"不是我们摆出来的布景，而是旧代码真会留下的状态。
# 非空洞：同一次运行里两个 bundle 的演练都通过了，红的只可能是镜像那一条。
repo_mh=$(make_tmp_repo); name_mh=$(basename "$repo_mh")
( cd "$repo_mh" && git branch -m main ) >/dev/null 2>&1
make_git_shim "$sandbox/shim-symref" '*"symbolic-ref HEAD"*' 1
out=$( cd "$repo_mh" && PATH="$sandbox/shim-symref:$PATH" bash "$PREPARE" 2>&1 ); rc=$?
assert_exit 6 "$rc"
assert_contains "$out" "step 6 (mirror drill)"
# 第 3 步按 tier1 -> tier2 走，tier1 在位时先撞上它 —— 所以点名的是 tier1 那份镜像。
# 断言用镜像的**名字**而不是某一个 tier 的完整路径，好让两条 tier 都能满足它。
assert_contains "$out" "/$name_mh.git"
assert_contains "$out" "resolvable HEAD"       # 成因必须随消息一起到人眼前
assert_not_contains "$out" "prepare OK"
assert_no_file "$repo_mh/.git/hooks/post-commit"   # 演练失败必须停在装 hook 之前
# 镜子里的 HEAD 确实是错的（不是我们编出来的）：这一条把注入坐实成旧行为。
assert_eq "$(git -C "$SDD_FULLAUTO_TIER1/$name_mh/$name_mh.git" symbolic-ref --quiet HEAD)" "refs/heads/master"

# ---------- 第 6 步的 tier1 那一半 ----------
t_begin "prepare: tier1（离盘）的 bundle 也演练 —— 它是唯一扛得住整盘挂掉的那份"
# 只坏 tier1 的那一份：drill 的临时目录被一个**普通文件**占住（NTFS 上 chmod 挡不住
# 写入，普通文件挡得住 mkdir —— 与上面 tier2 那条同一个便携触发）。
repo_d1=$(make_tmp_repo); name_d1=$(basename "$repo_d1")
mkdir -p "$SDD_FULLAUTO_TIER1/$name_d1"
: > "$SDD_FULLAUTO_TIER1/$name_d1/drill"
out=$( cd "$repo_d1" && bash "$PREPARE" 2>&1 ); rc=$?
assert_exit 6 "$rc"
assert_contains "$out" "off-drive bundle"      # 点名的必须是 tier1 那一份
assert_not_contains "$out" "prepare OK"
# 非空洞（正面控制）：把占位的文件挪开，同一条路立刻转绿 —— 证明上面那条红来自 tier1
# 的演练，而不是这一轮里别的什么东西坏了。
rm -f "$SDD_FULLAUTO_TIER1/$name_d1/drill"
out=$( cd "$repo_d1" && bash "$PREPARE" 2>&1 ); rc=$?
assert_exit 0 "$rc"
assert_contains "$out" "prepare OK"

# ---------- 被 gitignore 的 SDD 工作目录 ----------
# bundle 只装已提交历史；wip 的 untracked 清单带 --exclude-standard（忽略项不算未跟踪）；
# preflight/audit 的 worktree 用 `git status -uall`（忽略项不报）。于是 gitignore 之下的
# 路径在**每一层**都隐形 —— 而本项目的 SDD 工作目录按约定就在那里（本仓库是
# `.superpowers/sdd/.gitignore` 里一行 `*`），`parked.md` 又是这整套机制把人接回来的
# 唯一通道。判据必须包含"两个闸门确实看不见它"这一条否定断言，以及一个反面控制
# （它在快照里），否则"已保护"与"根本没这回事"分不出来。
t_begin "prepare: 被 gitignore 的 SDD 工作目录进快照（同一次里两个闸门都看不见它）"
repo_s=$(make_tmp_repo); name_s=$(basename "$repo_s")
mkdir -p "$repo_s/.superpowers/sdd"
printf '*\n' > "$repo_s/.superpowers/sdd/.gitignore"
printf -- '- 预算超了,等人拍板\n' > "$repo_s/.superpowers/sdd/parked.md"
out=$( cd "$repo_s" && bash "$PREPARE" 2>/dev/null ); rc=$?
assert_exit 0 "$rc"
# 否定断言的空洞风险：`assert_eq ""` 在工作区其实很脏时也会绿。所以先证明**同一个
# 目录里有一个真实文件**（下面 tar 的成员断言），再证明两个闸门对它是盲的。
assert_eq "$( cd "$repo_s" && git status --porcelain -uall )" ""
state_tar=$(printf '%s\n' "$out" | sed -n 's/^WIP_STATE=//p' | head -1)
assert_file "$state_tar"
assert_contains "$out" "WIP_STATE=$SDD_FULLAUTO_TIER2/$name_s/"
if [ -f "$state_tar" ]; then
  members=$(tar -tf "$state_tar" 2>/dev/null)
  assert_contains "$members" ".superpowers/sdd/parked.md"
  assert_contains "$members" ".superpowers/sdd/.gitignore"
  # 还原：成员是仓库相对路径，所以落位是确定的（不必猜解包到哪）
  unpack="$sandbox/state-unpack"
  rm -rf "$unpack"; mkdir -p "$unpack"
  tar -xf "$state_tar" -C "$unpack" 2>/dev/null; unpack_rc=$?
  assert_exit 0 "$unpack_rc"
  assert_contains "$(cat "$unpack/.superpowers/sdd/parked.md" 2>/dev/null)" "预算超了"
fi
# 反面控制：同一时刻 bundle 里**没有**它（bundle 装的是已提交历史，parked.md 从未提交）
if [ -f "$state_tar" ]; then
  b_s=$(ls -t "$SDD_FULLAUTO_TIER2/$name_s"/*.bundle 2>/dev/null | head -1)
  bin_dump="$sandbox/bundle-clone"
  rm -rf "$bin_dump"
  ( git clone --quiet "$b_s" "$bin_dump" ) >/dev/null 2>&1
  assert_no_file "$bin_dump/.superpowers/sdd/parked.md"
  assert_file "$bin_dump/seed.txt"                # 正面控制：那棵树不是空的
fi
# 指向仓库外的 state dir 不猜、不静默：明确拒绝并说明没快照
t_begin "prepare: SDD_FULLAUTO_STATE_DIR 必须是仓库相对路径（绝对路径被拒绝且说出来）"
out=$( cd "$repo_s" && SDD_FULLAUTO_STATE_DIR="/etc" bash "$PREPARE" 2>&1 ); rc=$?
assert_exit 0 "$rc"
assert_contains "$out" "must be a repo-relative path"
# 空值：没有快照，也不假装有（比"WIP_STATE= 这行存在"强 —— 后者在真做了快照时同样成立）
assert_eq "$(printf '%s\n' "$out" | sed -n 's/^WIP_STATE=//p' | head -1)" ""
assert_contains "$out" "prepare OK"

# `./` 拼写上是"仓库相对路径"，所以躲过了上面那条白名单，而它解析出来就是仓库根：
# 实测旧版本把**整个仓库**（含 .git）打进 statedir.tar —— 47 个 .git/… 成员，无告警。
t_begin "prepare: SDD_FULLAUTO_STATE_DIR=./ 不许把整个仓库打进 statedir.tar"
out=$( cd "$repo_s" && SDD_FULLAUTO_STATE_DIR="./" bash "$PREPARE" 2>&1 ); rc=$?
assert_exit 0 "$rc"
assert_contains "$out" "resolves to the repository root"
assert_eq "$(printf '%s\n' "$out" | sed -n 's/^WIP_STATE=//p' | head -1)" ""

# 反面控制：同一个仓库、同一个 label，只把取值换回默认值 —— 快照照做，而且成员里
# **没有** .git/。没有这一条，"上面那个 tar 不存在"可能只是因为这台机器上根本打不出
# statedir.tar（那样上一条就是空断言）。
t_begin "prepare: 同仓库同 label 的默认值仍然快照，且成员里没有 .git/"
out2=$( cd "$repo_s" && bash "$PREPARE" 2>&1 ); rc=$?
assert_exit 0 "$rc"
state_tar2=$(printf '%s\n' "$out2" | sed -n 's/^WIP_STATE=//p' | head -1)
assert_file "$state_tar2"
if [ -f "$state_tar2" ]; then
  members2=$(tar -tf "$state_tar2" 2>/dev/null)
  assert_contains "$members2" ".superpowers/sdd/parked.md"
  assert_not_contains "$members2" ".git/"
fi

# 设了但不存在：旧行为是**静默 no-op**（没有快照，也没有一句话）—— 与"这一类东西
# 本来就没有"长得一模一样，而代价是整份 SDD 工作目录不在备份里。
t_begin "prepare: SDD_FULLAUTO_STATE_DIR 设了但目录不存在 -> 出声说没快照"
out=$( cd "$repo_s" && SDD_FULLAUTO_STATE_DIR="no-such-state-dir" bash "$PREPARE" 2>&1 ); rc=$?
assert_exit 0 "$rc"
assert_contains "$out" "does not exist"
assert_eq "$(printf '%s\n' "$out" | sed -n 's/^WIP_STATE=//p' | head -1)" ""
assert_contains "$out" "prepare OK"

t_summary
