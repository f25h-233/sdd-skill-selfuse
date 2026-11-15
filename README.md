# 📐 SDD — Spec-Driven Development for Claude Code

> 开发流程编排器：写含完整代码的计划 → subagent 逐任务实现 → 双层审查（每任务 review + 最终全分支 review）→ 冒烟出口 → 记忆埋点。经 M1–Mx 多轮实战验证。

SDD 把「大计划 + 多任务 + 跨会话」的中大型开发变成流水线：**implementer 变转录工、审查层把关、controller 只做裁决**。计划文本的缺陷不可怕——审查层会抓；可怕的是没有审查层。

## 为什么有效（三轮实战验证的战绩）

- 实战数字：M1 抓计划缺陷 14 处+边界裂缝 5 处；M2 抓 6+4+1 处；M3 抓 implementer 自抓 10+ 处、reviewer 抓 Critical 1+Important 2、冒烟抓 1。每轮测试 50 → 86 → 139 passed，全部当天闭环。
- 核心机制 = **计划含完整代码（implementer 变转录工）+ 每任务双层审查 + 有界 fix loop + 冒烟出口 + ledger 恢复地图**。

## 三问定适用

① 有 spec 或可写 spec？② 任务数 ≥3？③ 要跨会话续做？

——全中是本技能场景；否则普通开发流程即可。

## 全流程（六阶段）

```
① 写计划(writing-plans) → ② 任务执行(三模式) → ③ 最终全分支审查(opus)
→ ④ 冒烟=出口证据 → ⑤ 收尾(finishing-a-development-branch) → ⑥ 记忆埋点
```

里程碑命名 **M1 → Mx**（x 按项目体量：中大型引擎这类项目 M1-M4；小项目 M1-M2 就收；大项目可到 M10+）。每里程碑 = 一轮完整六阶段，出口标准写进 spec。

## 执行模式（阶段②，每次 /SDD 调用时选择，入 ledger）

| 模式 | 触发 | 并行单元 | 防冲突机制 | 适用 |
|---|---|---|---|---|
| **pipeline**（默认） | `/SDD` 或 `/SDD pipeline` | 无（实现线性）——审查与下一任务实现流水重叠 | 单 implementer 写代码，天然零冲突 | 默认；任务耦合深/计划缺陷率高时 |
| **wave** | `/SDD wave` | 依赖分波，同波任务并行 | 写者表（文件所有权不重叠）+ 逃逸舱收紧 + 聚合点机械检测 + 波级窄审查 | 任务边界干净的中大型计划 |
| **worktree** | `/SDD worktree` | 每任务独立 git worktree，全并行 | 物理隔离——越界污染不了主工作区；merge 冲突=契约冲突信号 | 高耦合任务、边界算不准时 |

wave/worktree 的并行纪律与打架率自适应详见 SKILL.md——**默认 pipeline，wave 第一波小试 2-3 任务，实测打架率 p 再放宽，p 高回退**。

## Unattended mode（`--fullauto`）

`/SDD pipeline --fullauto` / `/SDD wave --fullauto` = 无人值守整夜开发。它不是"更放手的开关"，而是**加一整套外部约束**：并行单元与防冲突机制沿用 pipeline/wave，只加三道闸。

```
prepare（会话前，人跑）→ preflight（会话前，AI 跑）→ [无人值守会话] → audit（会话后，人跑）
```

| 闸 | 命令 | 退出码 |
|---|---|---|
| prepare | `bash scripts/sdd-fullauto-prepare [--repo DIR] [--label LABEL]` | 0 通过；非 0 = 灾备没建成（bundle/演练/锁 origin 任一失败），不许开工 |
| preflight | `bash scripts/sdd-fullauto-preflight [--repo DIR]` | 0 全过；9 任一 FAIL → **拒绝开工**；2 用法 |
| audit | `bash scripts/sdd-fullauto-audit <base_sha> [--repo DIR] [--tasks N]` | 0 全绿（`base_sha` = 会话开始前的 HEAD）；10 有 FAIL；2 用法 |

preflight 与 audit 逐项打印 `<OK|FAIL> <check-id> <详情>` 单行清单（preflight 14 项、audit 11 项——数它打印的行数即可自证，行数只以脚本为准）；prepare 收尾打印 `LABEL/TIER1/TIER2/BUNDLE_T2/WIP_PATCH/WIP_UNTRACKED/WIP_STATE/REMOTES` 清单，供人对照——**preflight 不读它**，每一项都重新从磁盘推导。**audit 在读晨报之前跑**——晨报是 AI 的自述，脚本才是证据；两者矛盾时信脚本。

audit 的 11 项里，有三项（`hook-integrity`/`hooks-path`/`origin-locked`）与 preflight 重合，这不是冗余：preflight 证明这两道保护在会话**开始前**在位，audit 证明它们**整夜之后**还在——会话自己可以把 origin 解开（原值就在 `origin-push-url.bak` 里）或把 `pre-push` 改写成 `exit 0`。

**依赖**：三道闸本身只要 bash + git（grep/tar/stat 等 POSIX 工具），**不需要 Python，也不需要 jq**。但 `prepare` 装上的两个 git hook 不在此列：**`pre-push` 硬依赖 `gawk`（GNU awk）**——缺了它每一次 push 与镜像推送都会被拒绝，原因与自检见下文「依赖」节。

**产物路径（双 tier：T1 在位时双写，不在位只剩 T2）**：

| 内容 | 路径 |
|---|---|
| T1 离盘 tier（基目录需先存在；移动盘不在位只警告，不报错） | `E:\SDD-backups\<repo>\` |
| T2 兜底 tier（恒写） | `D:\SDD-backups-fallback\<repo>\` |
| 全 refs 备份 | `<tier>\<label>.bundle`（label 形如 `20260918-003822`） |
| 未提交改动快照（仅 T2） | `<tier2>\<label>.wip.patch`、`<label>.untracked.tar`、`<label>.untracked.list` |
| SDD 工作目录快照（仅 T2，**被 gitignore 的那部分只有它装着**） | `<tier2>\<label>.statedir.tar`（默认 `.superpowers/`，成员是仓库相对路径） |
| 持续镜像（每次 commit 后自动推，remote 名 `backup-t1` / `backup-t2`） | `<tier>\<repo>.git`（bare，HEAD 指向被镜像的那个分支） |
| origin push URL 原值档案 | `<tier2>\origin-push-url.bak` |
| 镜像失败留痕（tier 不可用时退到 `<git-dir>\sdd-fullauto-mirror-errors.log`） | `<tier>\mirror-errors.log` |

**为什么 SDD 工作目录要单独快照**：bundle 只装已提交历史，wip 的 untracked 清单带 `--exclude-standard`（忽略项不算未跟踪），preflight/audit 的 worktree 用 `git status -uall`（忽略项不报）——**被 gitignore 的路径在每一层都是隐形的**，而本项目的计划、ledger、报告与 `parked.md`（设计里那条"把决定交回给人"的通道）按约定就住在 `.superpowers/` 下。它丢了，两个闸门都不会红。

`prepare` 会把 origin 的 push URL 锁成 `DISABLED`。这条保护的准确说法是：**它挡住的是"手滑"**——会话按正常方式 `git push` 推不上去；**它挡不住"会话改配置"**（原值就摆在 `origin-push-url.bak` 里，复原命令还是 `prepare` 自己印的）。后一半由 audit 的 `origin-locked` 负责：第二天早上它会把"上游被解锁了"报成 FAIL。复原：

```bash
git remote set-url --push origin "$(cat '/d/SDD-backups-fallback/<repo>/origin-push-url.bak')"
```

**从备份里捞回来（每条都对应一次实测的演练）**：

```bash
# bundle（<tier> 下那份 .bundle）：clone 出来就是一棵完整的历史树
git clone '/d/SDD-backups-fallback/<repo>/<label>.bundle' /tmp/recovered
# 镜像（含整夜所有提交）：同样是一条 clone —— prepare 的演练做的正是这件事，
# 它同时证明镜像的 HEAD 指向一个真实存在的分支（否则 clone 只得到一棵空树）
git clone '/d/SDD-backups-fallback/<repo>/<repo>.git' /tmp/recovered
# 未提交改动 + 被 gitignore 的 SDD 工作目录（都在 <tier2> 下，同一 label）
git -C <repo> apply --binary '<tier2>/<label>.wip.patch'
# untracked：**不要**直接 `tar -xf '<tier2>/<label>.untracked.tar' -C <repo>`。
# 那条命令会**静默覆盖**你更新的同名文件（实测 rc=0，且你那份新的没了）—— 备份工具不该
# 用旧快照盖掉更新的工作。库里的 fa_wip_restore 是安全的那一半：已存在的目标一律让位、
# 逐条告警，被跳过的成员原件仍留在 tar 里随时可取。它**没有 CLI 入口**（登记为待补），
# 所以直接调库（先看一眼成员也可以用 `tar -tf '<tier2>/<label>.untracked.tar'`）：
bash -c '. "<repo>/scripts/sdd-fullauto-lib/common.sh"; . "<repo>/scripts/sdd-fullauto-lib/wip.sh"; fa_wip_restore "<tier2>" "<label>" "<repo>"'
# SDD 工作目录快照：成员是仓库相对路径，所以刻意解到**仓库之外**再自己挑要哪几个 ——
# 同一条 tar 直接解进 <repo> 同样会覆盖新文件，别那么做。
mkdir -p /tmp/sdd-recover && tar -xf '<tier2>/<label>.statedir.tar' -C /tmp/sdd-recover
```

路径与新鲜度阈值可用环境变量覆盖：`SDD_FULLAUTO_TIER1`、`SDD_FULLAUTO_TIER2`、`SDD_FULLAUTO_MAX_AGE`（preflight 默认 3600 秒、audit 默认 86400 秒）、`SDD_FULLAUTO_STATE_DIR`（SDD 工作目录，仓库相对路径，默认 `.superpowers`）。

**运行形态（未实测）**：

```bash
claude -p --permission-mode dontAsk --max-budget-usd <N> --max-turns <M>
```

只验证到这四个 flag 被 Claude Code 2.1.278 的参数解析接受（`--max-turns` 是隐藏选项，`claude --help` 不列它但传值可用），**没有真跑过一次无人值守会话**——当配方骨架用。**禁用** `--dangerously-skip-permissions`（摘掉权限层）。`--restricted`（忽略 user/project/local settings）同样禁用，但要说清它关掉的是**哪个** hook：它关的是 **settings 文件里的 hook**（PreToolUse 那一类，即 M2 的 killswitch）；`prepare` 装的这两个是 **git hook**（`.git/hooks/`），由 git 进程执行，`--restricted` 对它**没有任何作用**——既不会关掉它，也不是"能关掉危险 hook"的开关。M1 的保护不随这个 flag 生效或失效。

GitHub fork 隔离层在 M2（`prepare` 不建 fork 也不建 PAT——GitHub 没有建 fine-grained PAT 的 API）；M1 交付的是本地双 tier 灾备 + 两道 hook。

**诚实边界（一份夸大的保险清单比没有清单更危险）**

已覆盖的边界：`git push --no-verify` 能绕过 pre-push hook（绊线，不是墙）；preflight/audit 的 `secrets` 项只扫**工作区已跟踪文件**——密钥提交后再从工作区删掉，它立刻报 OK，而密钥还在历史里；pre-push 扫的是**被推 ref 的树**（"工作区删了但没提交"的那种它看得见），**每个 ref 只扫 tip 树**——同一枚凭据若也活在更早的提交里，删掉 tip 上的文件并不能把它从要推的历史里去掉（拦截信息会这么说，M2 补全历史扫描）；PreToolUse hook 异常时会 fail open（M2 的 killswitch 需自行处理）；Windows 上权限 deny 规则可能整体失效（issue #55674，M2 实测）；会话进程读得到自己环境里的 token（scoped PAT 的价值是"读到了也只能推那一个 fork"）；**mirror 在仓库外 ≠ 改不动**——`git remote -v` 打印 mirror 绝对路径，删它和删别的目录一样容易，`mirror-synced` 买到的是**检测**不是**阻止**；`FA_SECRETSCAN_IGNORE` 能按精确路径缩小扫描范围（**会话自己就能种下它**），所以 preflight/audit 现在会在 `secrets` 那一行如实写出它生效了——**看得见，但仍然是一个能被削弱的杠杆**；`bundle-fresh` 的年龄判据是 **mtime**，`touch -t 203001010000` 就能把过期 bundle 变"新鲜"（未来时间戳会被判 FAIL，但同一块盘上的文件系统时间没有不可伪造的替代品；`audit` 每次会 clone 一遍最新那份 bundle，所以"被 touch 过的坏包"会被可恢复性探测抓住，"被 touch 过的旧包"抓不住）。

**整夜之后仍然在场的两道保护**（audit 现在会复核，此前只有会话前的 preflight 看过）：`origin` 的 push URL 是否还锁着、两个 git hook 是否还与模板逐字节一致、`core.hooksPath` 有没有被改道。它们买到的同样是**检测**：会话完全可以在 03:00 解开 origin、推到公开上游、再把锁上回去——`audit` 只保证"如果早上还解锁着，你会看到"。要**阻止**，需要的是 M2 的独立账户/网络出口管控。

结构性边界（后续里程碑也修不掉）：

- **作用域边界**：全套保险只覆盖 `$repo_root`。工作区之外——整块磁盘、其他项目、`~/.ssh`、浏览器 profile——**没有任何一层在管**。本机 C:/D: 均已 96%+ 占满，一次"顺手清理磁盘"就落在全部防护之外。
- **会话的临时文件不在管辖内**：本设计对"会话把临时文件写到哪"**没有任何规定**。这不是假想——本里程碑自身的开发就是一次预演，agent 把测试夹具写进了 `D:\tmp`，而那是**与另一个会话共用的目录**（根因：Write 工具的 `/tmp` 与 Git Bash 的 `/tmp` 是两个不同的地方，一个写一个读就静默错位）。实测无覆盖、无删除、无同名碰撞——**但那是因为没人在攻击它，不是因为有什么在看**。写错地方**不会报错**：文件创建成功、脚本继续跑、输出正常。在大项目上，临时文件里装的可能是**真实数据**而不是测试夹具。M2 处置：权限硬化加"拒绝工作区外写入"。
- **提示注入**：每一层都假设 *AI 在努力做对的事，只是可能失误*；没有一层假设"AI 被第三方指示"。而 `--fullauto` 的字面意思就是无人值守地读外部内容（依赖 README、报错信息、issue、网页）。人在场时注入表现为"AI 突然要做怪事"，你一眼喊停；无人值守时没有那一眼。
- **备份防丢，不防外泄**：备份可以完好无损，而代码已经通过网络走了前门。网络出口是本设计里唯一**没有真正设防**的维度。
- **机械门验流程，不验对错**：preflight 14 项 + audit 11 项查的全是"过程走对了吗"。**没有一项能查**"测试全绿但测的是错的东西"、"10 个任务做的是同一个错误的 10 种变体"、"需求实现了但实现的是 AI 理解的那个需求"。机械门只能检测**删除**（diff 里的 `-` 行：删文件、删断言），检测不了**从未真正存在**——AI 新写的空洞测试（`assert_eq 1 1`）没有任何机械检查能发现；同样，**通过新增**把测试掏空（`@pytest.mark.skip`、`if False:`、让套件的过滤器不再匹配某个文件）一条 `-` 行都不产生，`no-removed-tests` 全绿。它是一道启发式绊线，不是覆盖率证明。
- **被 gitignore 的路径在每一层都是隐形的**：bundle 只装已提交历史，wip 的 untracked 清单带 `--exclude-standard`，两个闸门用 `git status -uall` —— `.gitignore` 之下的东西既不在任何备份里，也不会让任何检查变红。M1 用 `<label>.statedir.tar` 显式快照了 SDD 工作目录（`.superpowers/`）补上最要紧的那一块，但**任何其它被忽略的路径仍然在视野之外**（用户自己的 build 产物、本地配置、数据目录）。要覆盖它们，得逐个写进 `SDD_FULLAUTO_STATE_DIR` 之类的显式清单里——不存在"自动全都算上"的选项。
- **虚假信心**：audit 打印一屏 OK，人会扫一眼就 merge，而不再看 diff。**用一次真实的检查，换了一次机械的、覆盖更窄的检查。**

> 这套保险保证"你不会失去已有的东西"，不保证"你会得到想要的东西"。别让前者的绿色，替后者的判断签字。

## 核心机制

### 阶段① 写计划（质量决定一切）

- **含完整代码**：每个 Step 的代码块是可直接照抄的完整实现——implementer 变成转录工，判断任务全部留给审查层
- **TDD 红绿步骤**：每任务 = 写失败测试 → 跑确认失败 → 实现 → 跑通过 → 独立 commit
- **逃逸舱（Escape hatch）**：断言数字/测试顺序与实现不符时，implementer 按实际修正并报告，无需请示（wave 模式收紧为"报告+等裁决"）
- **Interfaces 块**：每任务声明 Consumes/Produces——子代理只见自己的任务，靠这块学相邻任务的接口
- **Dependencies / Touches 声明**（wave/worktree 必填）：前置任务 + 本任务将写的全部文件——并行模式的边界契约，写者表与聚合点机械检测靠它
- **Global Constraints**：项目级硬约束逐行列出，reviewer 拿它当注意力透镜
- **自审三件套**：spec 覆盖对照表、占位符扫描（TBD/TODO/悬空 stub）、跨任务签名一致性
- **计划审核（只审接口）**：计划写完、进阶段②之前，派一个便宜 reviewer 核两件事——每条 `Consumes` 在仓库里是否真实存在且签名一致、任务间 `Produces → Consumes` 是否对齐。不审措辞、不审代码、不看 diff；输出不一致清单 + `文件:行` 证据。pre-flight 查计划**内部**，这道审核查计划**对仓库现状**，两者不重叠

### 阶段② 任务执行（pipeline 闭环；wave/worktree 见 SKILL.md）

```
task-brief → 派 implementer(N) → 【立即派 implementer(N+1)，同时】→ 收报告 → review-package → 派 reviewer → 裁决 findings → 闭环
```

- **ledger**：`.superpowers/sdd/<计划名>/progress.md`——恢复地图（含 Mode 行 + `Findings: Critical/Important/Minor` 计数行），会话压缩后靠它 + `git log` 续跑，绝不重派已完成任务。计数用来调审查预算：连续全 Minor 就降档，出现 Critical 就回头查计划层的输入
- **双裁决**：Spec ✅/❌ + Task quality Approved/Needs changes，findings 带 Severity（Critical/Important/Minor/⚠️）
- **有界 fix loop**：1-3 轮 resume 原 implementer；4-5 轮换更强模型 + fresh implementer；5 轮 breaker 停派，controller 逐条裁决
- **controller 永不亲手修**——上下文保持干净，修复必须过审查
- **wave/worktree 模式**：分波规则、逃逸舱收紧、聚合点机械检测、波级窄审查、打架率自适应、worktree merge 纪律——完整规范见 SKILL.md「阶段② 任务执行（三种模式）」

### 模型分配（三轮验证过的）

| 角色 | 模型 | 理由 |
|---|---|---|
| implementer（转录型：计划含完整代码） | haiku | 计划=转录任务，haiku 一次成功或一轮修复 |
| implementer（集成/冒烟/判断型） | sonnet | 多文件协调、模式匹配 |
| task reviewer | sonnet | 独立审查的 judgment，按 diff 规模可降 haiku |
| wave 窄审查（接口一致性） | sonnet | 只裁 Produces/Consumes 一致性，轻量 |
| scoped re-reviewer | haiku/sonnet | 小 fix diff 用 haiku |
| **最终全分支 review** | **opus（最贵模型当最后一道门）** | 一次读完全分支 diff + triage 延迟清单 |
| fix loop 4-5 轮 | 比卡住的 implementer 至少高一档 | fresh eyes + 能力提升一步到位 |

### 阶段③ 最终全分支 review

- 派 **opus** code-reviewer，带 ledger 的 deferred-minor/parked 清单做 triage（必须修/留下一里程碑/弃三档）
- findings → **一个** fix agent 修全部（绝不 per-finding 派——成本爆炸）→ 一次 scoped re-review

### 阶段④ 冒烟 = 里程碑出口证据

- 用**真实进程 + 真实数据**跑 spec 的出口标准
- 隔离：临时数据根 + 端口确认（杀进程前确认它是目标进程）
- Windows 坑：curl 命令行传中文 JSON body 会编码损坏 → 用 `--data @file`

## 纪律红线（每轮都有人违反过，写死）

1. **不跳过任务审查**——report 缺双裁决视为未完成
2. **controller 不亲手修 findings**——派 fix agent
3. **不静默丢弃 finding**——每个裁决都是 ledger 条目
4. **fix 必过 re-review**——"修复小，跳过"是回归的温床
5. **默认不并行派 implementer**——只允许 wave/worktree 模式的并行条件满足时并行（wave 必须写者表检查通过 + 逃逸舱收紧 + 同步点三件事全做；worktree 必须物理隔离 + merge 点测试）；违反即回退 pipeline
6. **Minor 永不进 loop**——入 ledger 延迟清单，最终 review triage
7. **reviewer 输入必须是文件**（brief/report/diff 三件套）
8. **workspace 脚本从仓库根调用**——在 scripts 目录里 cd 会导致 workspace 解析错位

## 依赖

- **Claude Code**（必需）——SDD 是 Claude Code 的 slash-only 技能
- **`gawk`（GNU awk）——`--fullauto` 的硬要求**：`prepare` 装上的 `pre-push` hook 用一个 gawk 进程按 `RS = "\0"` 逐字节切分 `git cat-file --batch` 的 blob 流（切分靠 NUL 分隔、保真靠逐字节读写）。POSIX awk 这两点都不保证，macOS 自带的是 BSD awk，**没有降级方案**——宁可按 fail-closed 拒绝推送，也不降级到会把错位字节流报成"干净"的 awk。缺了它的后果不是"少扫一个文件"：**每一次 push、以及每一次镜像推送（`post-commit` 的 `git push --mirror` 会再次进入 `pre-push`）都被拒绝**，整夜备份静默停更（早上 `audit` 的 `mirror-log` / `mirror-synced` 报 FAIL 是唯一提示）。跑 `--fullauto` 前自检一次：`gawk 'BEGIN { RS = "\0" } END { exit 0 }' </dev/null`（rc=0 即可用）。拒绝信息会标注这是 **hook 自身故障，不是凭据命中**——别去找一个并不存在的密钥
- **superpowers 插件**（推荐）——阶段①用 `writing-plans`、阶段⑤用 `finishing-a-development-branch`；SDD 在其上定制了模型分配表、ledger 格式、报告契约、冒烟出口、记忆埋点。`scripts/` 三工具自含，不依赖插件路径

## 安装

### Claude Code

1. 复制到用户技能目录（或运行 `./install.sh`）：
   - **macOS / Linux**:
     ```bash
     mkdir -p ~/.claude/skills/SDD
     cp -r SKILL.md scripts ~/.claude/skills/SDD/
     ```
   - **Windows**:
     ```powershell
     mkdir %USERPROFILE%\.claude\skills\SDD
     copy SKILL.md %USERPROFILE%\.claude\skills\SDD\
     xcopy scripts %USERPROFILE%\.claude\skills\SDD\scripts\ /E
     ```
2. 重启 Claude Code（或新开会话）。
3. 输入 `/SDD` 并给出计划或里程碑（如「/SDD 开始 M2」）。

## Usage

| 触发 | 作用 |
|---|---|
| `/SDD` 或 `/SDD pipeline` | 启动 SDD 流程，pipeline 模式（默认：线性实现 + 审查流水化；三问定适用：spec？≥3 任务？跨会话？） |
| `/SDD wave` | wave 模式：依赖分波并行（写者表检查通过的任务群；第一波小试 + 打架率自适应） |
| `/SDD worktree` | worktree 模式：每任务独立 git worktree 全并行，物理隔离 + 顺序 merge |
| `/SDD 开始 Mx` | 推进里程碑：写计划 → 任务执行（模式自选）→ 全分支审查 → 冒烟 → 收尾 |
| `/SDD 做 X 模块` | 对单个模块执行一轮完整六阶段 |
| 提示时机 | 「开始 Mx」「写计划」「按 SDD 流程来」「这轮做完审计一下」 |

单文件小改、纯研究任务**不需要**本技能。

## FAQ

**为什么计划要含完整代码？**
因为 implementer 变成转录工后，判断任务全部留给审查层——计划缺陷在实现前就被审查层抓住，而不是在冒烟当场崩掉。M3 实测 implementer 每任务仍会发现 1-3 处计划缺陷，但逃逸舱 + 完整代码显著减少往返。

**为什么 controller 不亲手修 findings？**
亲手修复污染 controller 上下文且跳过审查。修复必须派 fix agent 并过 scoped re-review——"修复小，跳过"是回归的入口。

**为什么最终 review 用最贵的模型？**
最贵模型当最后一道门：一次读完全分支 diff + triage 延迟清单。前面每层都可以省，这一层不省。

**没有 superpowers 插件能用吗？**
能。SDD 的 `scripts/` 自含 workspace/task-brief/review-package 三工具，不依赖插件路径。只是阶段①写计划时建议参考 `writing-plans` 的规范。

## Related work（同理念项目，star 数截至 2026-08）

「主 agent 只调度、implementer/reviewer 干活，上下文不膨胀」不是孤例——Spec-Driven Development 已是一条被验证的赛道：

### SDD 赛道（同名同理念）

| 项目 | ⭐ | 说明 |
|---|---|---|
| [github/spec-kit](https://github.com/github/spec-kit) | 132k | **GitHub 官方**的 SDD 工具包 |
| [Fission-AI/OpenSpec](https://github.com/Fission-AI/OpenSpec) | 66k | Spec-driven development (SDD) for AI coding assistants |
| [gsd-build/get-shit-done](https://github.com/gsd-build/get-shit-done) | 65k | Meta-prompting、context engineering + spec-driven |
| [gotalab/cc-sdd](https://github.com/gotalab/cc-sdd) | 3.6k | 与本 skill 逐机制趋同的独立实现（见下） |

**gotalab/cc-sdd**（2025-07 创建，独立开发，与本文档互不知情）与本 skill 的机制对照——「好用的设计总是趋同」的实证：

| cc-sdd | 本 skill |
|---|---|
| 每任务 fresh implementer 跑 TDD（RED→GREEN） | 每任务 TDD 红绿步骤 + 独立 implementer |
| independent reviewer + 拒绝两次自动 debug | 双层审查 + 有界 fix loop（1-3 轮 resume，4-5 轮换强模型） |
| Learnings 经 `## Implementation Notes` 前向传播 | implementer 报告文件（task-N-report.md）持久化 |
| 1 task per iteration，可中断续跑 | ledger 恢复地图（`.superpowers/sdd/<计划>/progress.md`） |

### 并行执行机制对照（2026-08-29 调研，本 skill 三种模式的出处）

| 方案 | 并行单元 | 防"代码打架"机制 | 本 skill 的对应 |
|---|---|---|---|
| spec-kit | `[P]` 标记任务 → sub-agent（每 agent 只拿"一个任务+计划摘录"） | spec/plan/tasks.md 契约 + 主 agent 靠 tasks.md 状态续跑 | wave 模式的上下文分片思路 |
| cc-sdd | **spec 层面**并行（`/kiro-spec-batch`），实现保持顺序 | 跨 spec 审查抓矛盾/职责重叠/接口错配 | pipeline 默认模式 + 波级窄审查（接口一致性） |
| OpenSpec | change = 文件夹 + branch + PR | git 分支物理隔离；冲突只在共享 `specs/` 需求库出现，官方定性"这是特性：git 告诉你两个变更对系统行为的认知不一致" | worktree 模式 |
| GSD Core | 依赖 wave："executors in the same wave touch non-overlapping concerns" | 计划阶段排 wave + plan-checker 开工前抓重叠 + 每 wave 收齐后 orchestrator merge state | wave 模式（写者表 + 分波 + 同步点） |
| superpowers | 独立问题域 | 独立性 + 无共享状态两道门槛 | wave 模式的并行纪律来源 |

设计取舍：**默认 pipeline（实现单线程零冲突）**，wave 只在写者表检查通过时启用且第一波小试 + 打架率实测自适应，worktree 用物理隔离兜底"不敢并行但想并行"的场景——并行省下的时间如果被串行化的 fix loop 吃回去，就是负收益，所以打架率 p 是实测参数而不是赌注。

### Claude Code 生态的调度式架构

| 项目 | ⭐ | 说明 |
|---|---|---|
| [wshobson/agents](https://github.com/wshobson/agents) | 39k | 生态最火的 agentic 插件市场，orchestrator + 专业 subagents |
| [UfoMiao/zcf](https://github.com/UfoMiao/zcf) | 6k | Zero-Config Code Flow for Claude Code & Codex |
| [Doriandarko/maestro](https://github.com/Doriandarko/maestro) | 4.4k | 专为 Claude Opus 编排 subagents 设计 |
| [obra/superpowers](https://github.com/obra/superpowers) | — | 本 skill 阶段①⑤的规范来源（writing-plans / finishing-a-development-branch） |

### 框架级多 agent（理念同源，更重）

OpenHands（85k）、MetaGPT（70k，角色化软件公司流水线）、AutoGen（61k）、CrewAI（58k）、LangGraph（41k）、smolagents（29k）。

### 本 skill 的差异化

同类项目都验证了「上下文隔离 + 调度式 = 等效无限上下文」的核心主张，但有一个机制目前未见于其他项目：

> **「计划含完整代码，implementer 变转录工，判断全部留给审查层」**——cc-sdd 是 spec as contract（边界契约），OpenSpec/spec-kit 管规范不管实现转录。审查层因此能抓计划缺陷（三轮实测 14/6/10 处），这是 SDD 独有的杠杆。

## License

[MIT](LICENSE) © 2026 f25h-233

---

计划是作业指导书，审查层是安全网，冒烟是出口证据。📐
