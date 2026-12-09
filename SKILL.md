---
name: sdd
description: Spec-Driven Development（SDD）——经 M1–Mx 多轮实战验证的开发流程编排器。slash-only：仅在用户显式输入 /SDD 时运行。三种执行模式：「/SDD」（或 /SDD pipeline）= 默认线性+审查流水化；「/SDD wave」= 依赖分波并行；「/SDD worktree」= git 隔离式并行。当用户要启动一个多任务、有设计规范（spec）的中大型实现计划时触发：写含完整代码的计划 → subagent 逐任务实现 → 双层审查（每任务 review + 最终全分支 opus review）→ 冒烟出口 → 记忆埋点。用户说「开始 Mx」「写计划」「按 SDD 流程来」「这轮做完审计一下」等涉及里程碑推进/计划执行/审查闭环的请求时也应提示可用本技能。单文件小改、纯研究任务不需要本技能。
---

# SDD — Spec-Driven Development

**三问定适用：** ① 有 spec 或可写 spec？② 任务数 ≥3？③ 要跨会话续做？——全中是本技能场景；否则普通开发流程即可。

**为什么有效（M1–Mx 三轮验证的战绩，这是本 skill 的存在理由）：**
- 计划文本的缺陷不可怕——审查层会抓；可怕的是没有审查层。单 implementer 直跑会在冒烟当场崩。
- 实战数字：M1 抓计划缺陷 14 处+边界裂缝 5 处；M2 抓 6+4+1 处；M3 抓 implementer 自抓 10+ 处、reviewer 抓 Critical 1+Important 2、冒烟抓 1。每轮 50→86→139 passed，全部当天闭环。
- ⚠️ 但"抓 N 处"是**审查层的产出量，不是计划层的质量证明**——反过来读才对：下游要抓的越多，说明计划层留下的缺口越大。审查层替计划层补漏，代价是往返；所以阶段①要多一道对外的接口核对（见「计划审核」），而不是给同一个对象再加一层审查。
- 核心机制 = **计划含完整代码（implementer 变转录工）+ 每任务双层审查 + 有界 fix loop + 冒烟出口 + ledger 恢复地图**。

## 全流程总览（六阶段）

```
① 写计划(writing-plans) → ② 任务执行(三种模式，见下) → ③ 最终全分支审查(opus)
→ ④ 冒烟=出口证据 → ⑤ 收尾(finishing-a-development-branch) → ⑥ 记忆埋点
```

里程碑命名 **M1 → Mx**（x 按项目体量：中大型引擎这类项目 M1-M4；小项目 M1-M2 就收；大项目可到 M10+）。每里程碑 = 一轮完整六阶段，出口标准写进 spec。**模式是每次 /SDD 调用时的选择，记录进 ledger 首部**（`Mode: pipeline|wave|worktree`），续跑保持同模式。

---

## 模式选择（阶段② 的三种执行模式）

| 模式 | 触发 | 并行单元 | 防冲突机制 | 适用 |
|---|---|---|---|---|
| **pipeline**（默认） | `/SDD` 或 `/SDD pipeline` | 无（实现线性）——审查与下一任务实现流水重叠 | 单 implementer 写代码，天然零冲突 | 默认。任务耦合深、计划缺陷率高、不确信并行收益时 |
| **wave** | `/SDD wave` | 依赖分波，同波任务并行 | 写者表（文件所有权不重叠）+ 逃逸舱收紧 + 聚合点机械检测 + 波级窄审查 | 任务边界干净（不同模块/文件）的中大型计划 |
| **worktree** | `/SDD worktree` | 每任务独立 git worktree，全并行 | 物理隔离——越界污染不了主工作区；merge 冲突=契约冲突信号 | 高耦合任务、边界算不准、pipeline 太慢而 wave 不敢上时 |
| **fullauto**（修饰符，非第四模式） | `/SDD pipeline --fullauto` / `/SDD wave --fullauto` | 同 pipeline/wave | **外加**：三闸（prepare → preflight → audit） | 无人值守整夜开发。**先跑 `sdd-fullauto-prepare`，再跑 `sdd-fullauto-preflight`，不通过不许开工** |

**选择判据：**
- 默认 **pipeline**——不知道选哪个就选它。
- **wave** 的前提：计划阶段能划出"文件所有权互不重叠"的任务波（写者表检查通过）。第一波小试 2-3 任务，实测打架率再放宽（见下）。
- **worktree** 是对"不敢并行但想并行"的答案：物理隔离兜底一切，代价是 merge 开销。
- 判据写死：任务粒度太小（单任务半小时以内）、任务共享核心模块（Config/Context/Utils 多方会碰）、计划缺陷率高——这三类**禁用 wave**，走 pipeline 或 worktree。

---

## 阶段① 写计划（质量决定一切，省下的往返最多）

先调 `superpowers:writing-plans`，产出的计划必须满足：

1. **含完整代码**：每个 Step 的代码块是可直接照抄的完整实现（不是"类似 Task N"、不是"加适当错误处理"）——implementer 变成转录工，判断任务全部留给审查层
2. **TDD 红绿步骤**：每个任务 = 写失败测试 → 跑确认失败 → 实现 → 跑通过 → commit（独立 commit，消息明确）
3. **逃逸舱**：计划里显式写"若断言数字/测试顺序与实现不符，按实际修正并报告"——implementer 无需请示，但必须报告偏差（报告文件是审查输入）。英文 "Escape hatch" 措辞等价（语义：与实现不符时按实现修正并报告，无需请示）。**wave 模式下逃逸舱收紧**（见阶段②）

   ⚠️ **逃逸舱必须覆盖第二种形状：需求自相矛盾。** 措辞里固定加一句——**「若需求自相矛盾或无法同时满足 → 停下报告，不许挑一半照做。」**
   **为什么**（M3 实测，R27）：controller 给的 B-1 测试配方要求断言「该批记进 `stats.errors`」，**而它自己指定的修法第一步恰恰是让那个输入不再报错**——两条不可能同时为真。按字面写下去，**亲手指定的"验收核心"会是一个空守卫**（变异下不会变红）。修复者拆成两条各守一半 + 摆出实测证据 = **正解**。
   **判据**：矛盾**不在代码里**、在需求自身，所以「与代码不符」那条覆盖不到它。**把"驳回 + 出证据"记为高质量行为，不记为偏差**——它是在替你挡一个你自己看不见的洞。
4. **Interfaces 块**：每任务声明 Consumes/Produces（精确的函数签名、字段名、返回值类型）——子代理只见自己的任务，靠这块学相邻任务的接口
5. **Global Constraints**：项目级硬约束（禁 import、编码、命名、版本下限）逐行列出，reviewer 拿它当注意力透镜
6. **写完后自审三件套**：spec 覆盖对照表（每节 spec → 哪个任务）、占位符扫描（TBD/TODO/悬空 stub）、跨任务类型/签名一致性
7. **Dependencies / Touches 声明**（wave/worktree 必填，pipeline 建议填）：每任务两行——`Dependencies: [Task N, Task M]`（前置任务）+ `Touches: [文件集]`（本任务将写的全部文件）。这是并行模式的边界契约：pre-flight 写者表靠它建，聚合点机械检测靠它判

**计划写不好的代价**：implementer 在实现中反复发现计划缺陷（M3 实测每任务 1-3 处），虽然审查层兜得住，但每处都是往返。逃逸舱 + 完整代码显著减少往返。**wave 模式下计划缺陷的代价翻倍**——缺陷会同时漂移、互相矛盾（见 wave 节），所以 wave 对计划质量要求更高。

### 计划审核（计划 vs 仓库，只审接口）

计划自审之后、进阶段②之前，派一个便宜 reviewer **只做两件事**：

1. 每条 `Consumes` 在仓库里是否真实存在，签名/字段名/返回类型是否与计划写的一致
2. 任务之间的 `Produces → Consumes` 是否对得上（含 spec 的 Interfaces 声明）

**不审**正文措辞、代码质量、任务拆解是否合理，也不看任何 diff。输出 ≤10 行：不一致清单 + 每条带 `文件:行` 证据；全一致就回一行 `Plan-audit: OK`。结论入 ledger。

**与 pre-flight 的分工**：pre-flight 查计划**内部**（任务对之间、共享文件）的一致性；这道审核查计划**外部**（对仓库现状）的一致性。两者不重叠，谁都不替代谁。

**为什么只审这一块**：计划其余部分写错了，实现时会被测试和任务审查当场撞出来——测试跑不过，reviewer 拿 brief 对照能看见。**唯独从现有代码反推出来的接口契约，整条链没有人会去质疑它**：implementer 照抄、reviewer 拿同一份 brief 对照、冒烟验的是计划自己定的出口标准。这是唯一一个能"全链一致地错"的入口。

**反推来的接口先标 `[待核]`**：计划里凡是从现有代码反读的签名、字段、行为，先按假设写并标 `[待核]`，审核拿到证据后改成确定值。审完仍是 `[待核]` 的，就是计划的已知未知——写进 ledger，别让它冒充事实。

**成本**：一次 dispatch，不读 diff，不派下游，比一个任务的审查便宜一个量级；换来的是把"接口读错"从冒烟阶段提前到开工前。默认 haiku，接口块超过 10 条或跨模块时用 sonnet。

---

## 阶段② 任务执行（三种模式）

### 前置（一次性的 Setup，三种模式共用）

- **workspace**：`bash <SDD>/scripts/sdd-workspace <计划路径>` → 打印本计划的目录（`.superpowers/sdd/<计划名>/`，git-ignored），存放 ledger/brief/报告/review-package。每计划独立目录，互不串读。
- **ledger**：`<workspace>/progress.md`，首行 `# SDD ledger — plan: <计划路径>`，第二行 `Mode: pipeline|wave|worktree`，第三行 `Findings: Critical n / Important n / Minor n`（每轮裁决后累加）。ledger 是恢复地图——会话压缩后靠它 + `git log` 续跑，绝不重派已完成任务。
- **pre-flight 扫描**（wave/worktree 必做，pipeline 做共享文件/接口一致性版）：
  - 读计划一次，扫描任务对（共享文件/接口）的一致性，写成表格入 ledger；发现问题当场裁决（Ruling）再开工
  - **写者表**（wave/worktree）：文件 → 写它的任务列表，从各任务 Touches 汇总。发现同一文件被多个任务写 → 拆波或标共享文件走顺序
  - **分波**（wave）：按 Dependencies 建任务 DAG，拓扑分波——wave 0 = 无依赖任务，wave k = 只依赖前 k-1 波的任务。同波内**文件所有权互不重叠**是硬门槛。波数 ≤3-4（GSD 原话：并行给 "a handful of non-overlapping plans"，不是 dozens）
- 记下 BASE（`git rev-parse HEAD`）——review-package 用。

### 模式 A：pipeline（默认）——线性实现 + 审查流水化

```
task-brief → 派 implementer(N) → 【立即派 implementer(N+1)，同时】→ 收报告 → review-package → 派 reviewer → 裁决 → 闭环
```

1. **task-brief**：`bash <SDD>/scripts/task-brief <计划路径> N` → 提取任务 N 全文到 `task-N-brief.md`。brief 是需求的唯一来源——dispatch 只给：任务定位一句话 + brief 路径（"先读它，逐字使用"）+ 先前任务的接口/裁决 + 报告文件路径与契约。
2. **派 implementer**（内置 Agent，模型按分配表）：implementer 写完整报告到 `task-N-report.md`（文件是持久记忆），回话只留 ≤15 行契约（status/commit/测试摘要/concerns）。**implementer 禁止再派 subagent**（包括自己雇 reviewer——审查由 controller 统一派）。
3. **审查流水化**：任务 N 的 implementer 一收报告，**立即同时**做两件事——派任务 N+1 的 implementer + 构建任务 N 的 review-package。实现与审查两条流水线重叠，吃掉"实现等审查"的空转。**若任务 N 的 Ruling 影响下游接口**：SendMessage 通知正在跑的下游 implementer（上下文热），或入 ledger 待下游任务收尾时核对。
4. **review-package**：`bash <SDD>/scripts/review-package <计划路径> <BASE> <HEAD>` → 生成 diff 文件（reviewer 一次 Read 读完，diff 不进 controller 上下文）。BASE 用派发前记的 commit，**绝不**用 HEAD~1（会吞掉多 commit 任务）。
5. **派 reviewer**（模型按分配表）：给 brief + report + diff 三路径 + Global Constraints 原文。要求双裁决：**Spec ✅/❌ + Task quality Approved/Needs changes**，findings 带 Severity（Critical/Important/Minor/⚠️）。
6. **裁决**：
   - Minor → 不进 loop，入 ledger 延迟清单（`Task N: minor (deferred): 一行`），最终 review triage
   - Critical/Important → 进 fix loop
   - ⚠️（无法从 diff 验证的项）→ controller 亲自核实（controller 持有计划与跨任务上下文），确认是缺口则按 failed spec 处理
   - finding 与计划文本冲突 → **controller 裁决**，先分类型再裁：
     - **需求意图冲突**（要做什么／验收什么／边界在哪）→ **spec 为准**，计划是论证
     - **事实性陈述冲突**（现有接口、当前行为、依赖版本、文件路径、测试现状）→ **证据为准**——按仓库现状／测试输出／运行结果修正计划文本。**"spec 是权威"覆盖的是意图，不是它顺带写下的那些事实**
     - 两种情况都要 Ruling 入 ledger，且**必须带依据**（`文件:行` 或命令输出）。只写结论不写依据的 Ruling 不算数

### 模式 B：wave —— 依赖分波并行

**波内并行纪律（这是"不打架"的全部前提，违反任何一条立即拆波/回退 pipeline）：**
1. 同波任务文件所有权互不重叠（写者表在 pre-flight 已建，派发前逐波复核）
2. **逃逸舱收紧**：波内 implementer 只允许修自己 `Touches:` 声明内的文件；发现需要摸出边界 → **停下报告 controller，等裁决**（pipeline 的逃逸舱是"按实际修正+报告"，wave 收紧为"报告+等裁决"；controller 裁决是移出本波转顺序，或改走 worktree）
3. 每波收齐 = **同步点**，三件事按序做：
   - **全量测试**（不是单任务测试）——共享接口的语义断裂在这里暴露，这是最便宜的契约检测器
   - **机械越界检查**：`git diff --name-only`（波起始 BASE..HEAD）对照写者表，波外文件 = 违规，标红入 ledger，进波级 fix loop
   - **波级窄审查**：一个 reviewer（sonnet）只裁一件事——波内各任务 report 的 Produces vs 下游 Consumes vs spec 的 Interfaces 块一致性（不需要全 diff，轻量）
4. **打架率自适应**：p = 波级 finding 数 ÷ 波内任务数。第一波小试 2-3 任务；p=0 放宽波宽；p>0.3 下一波缩窄，连续两波 p>0.3 → **回退 pipeline 或转 worktree**（打架率高说明计划划分失败，该修的是计划不是硬扛并行）

**review 分层（波级负担不乘性）：**
- 任务级 review **保留**——每任务独立 reviewer 审自己的 brief+report+diff（职责与 pipeline 完全相同）
- 波级只加两个免费/轻量层：全量测试（机械）+ 波级窄审查（一个 sonnet 只核接口一致性）
- 最终全分支 opus review 不变——永远顺序跑，覆盖并行产生的集成问题

**fix loop（wave 版）：**
- 任务级 finding → 回该任务 implementer 修（scoped，不阻塞同波其他任务；同步点等它）
- 波级 finding（接口矛盾/越界）→ controller 裁决归属 → 对应 implementer 修 → **重聚合**（重跑同步点三件事）
- 5 轮 breaker 规则同 pipeline

### 模式 C：worktree —— git 物理隔离并行

1. 每个任务一个独立 worktree：`git worktree add <path> -b sdd-task-N`（或 EnterWorktree / `superpowers:using-git-worktrees`）
2. implementer 在自己的 worktree 里走完整任务闭环（TDD 红绿 + 独立 commit）——**它改什么都碰不到主工作区**，这是物理白名单，不依赖任何提示词
3. 收齐后 controller 在主工作区**顺序 merge**（`git merge --no-ff` 或 cherry-pick）各任务分支
4. **merge 冲突 = 契约冲突信号，不是事故**（OpenSpec 哲学）：两个任务对同一接口的认知不一致，正是 spec 需要修正的证据。controller 逐条裁决，Ruling 入 ledger
5. 每 merge 一个任务：全量测试 → 任务级 review（同 pipeline）→ 再 merge 下一个
6. 越界检测：merge 时以 Touches 对照各任务分支实际改动，越界 commit 标红入 ledger（物理隔离已防污染，检测只为追溯与修计划）

### fix loop（pipeline 共有机制）

- **1-3 轮 resume 原 implementer**（SendMessage，上下文热）；**4-5 轮换更强模型 + fresh implementer**（"前一个实现者试了 N 次，现在归你——先读报告文件看试过什么"）
- 每轮 = 一次 fix dispatch + 一次 **scoped re-review**（review-package FIX_BASE..HEAD，re-reviewer 只裁决 ADDRESSED/NOT ADDRESSED + fix diff 内新破坏）
- **5 轮 breaker**：停派，controller 逐条裁决（reviewer 错/可留/必须修），全部 Ruling 入 ledger。只在"每条路都是猜"时才停下问人。
- **controller 永不亲手修**——上下文保持干净，修复必须过审查

### 模型分配（三轮验证过的 + wave 窄审查）

| 角色 | 模型 | 理由 |
|---|---|---|
| implementer（转录型：计划含完整代码） | haiku | 计划=转录任务，haiku 一次成功或一轮修复 |
| implementer（集成/冒烟/判断型） | sonnet | 多文件协调、模式匹配 |
| task reviewer | sonnet | 独立审查的 judgment，按 diff 规模可降 haiku |
| **wave 窄审查（接口一致性）** | sonnet | 只裁 Produces/Consumes 一致性，轻量 |
| scoped re-reviewer | haiku/sonnet | 小 fix diff 用 haiku |
| **最终全分支 review** | **opus（最贵模型当最后一道门）** | 一次读完全分支 diff + triage 延迟清单 |
| fix loop 4-5 轮 | 比卡住的 implementer 至少高一档 | fresh eyes + 能力提升一步到位 |

### 审查预算按计数调档

ledger 第三行的 `Critical / Important / Minor` 累计值，是审查层唯一的性价比度量——**发现数是产出量，不是价值量**：抓 20 条 Minor 不比抓 1 条 Critical 有效，前者只说明审查便宜。

- **连续两轮 0 Critical 且 Minor 占 80% 以上** → 该层降档：task reviewer 换 haiku、波级窄审查并入任务级
- **出现 Critical** → 先查这一层的**上游输入**（计划的接口块？brief 裁剪过头？Global Constraints 没列全？），再修代码。Critical 是输入质量的信号，不是"审查很努力"的证据
- **里程碑收尾时回看一次**：全程 0 Critical 且计划审核 0 不一致 = 计划层稳了，下轮可以更薄；Critical 集中出现在同一类任务上 = 计划模板的缺陷，不是那几个任务运气差

---

## --fullauto：无人值守模式

`--fullauto` 不是"更放手的开关"，而是**加一整套外部约束**——放手越多，约束必须越硬。它是**修饰符不是第四模式**：并行单元、写者表、打架率这些机制全部沿用 pipeline/wave，它只改三件事——**开工前的闸、执行期的纪律、收工后的验收**。

### 三闸（prepare → preflight → audit）

| 闸 | 谁跑 | 何时 | 不过的后果 |
|---|---|---|---|
| **prepare** | 人 | 会话前 | 非 0 = 灾备没建成（bundle 失败 / 恢复演练失败 / origin 锁不上），不许开工 |
| **preflight** | AI | 会话前，紧接 prepare | 任一 FAIL → **拒绝进入 fullauto**（exit 9）。修完重跑，不许"先跑起来看看" |
| **audit** | 人 | 会话后，**读晨报之前** | 有 FAIL = 机械证据与晨报矛盾 → **信脚本**（exit 10） |

```bash
# 人跑：备份 + 双 tier 镜像 + hook 安装 + 恢复演练 + 锁 origin（默认作用于当前仓库）
bash <SDD>/scripts/sdd-fullauto-prepare [--repo DIR] [--label LABEL]

# AI 跑：14 项机械闸，任一 FAIL 即 exit 9
bash <SDD>/scripts/sdd-fullauto-preflight [--repo DIR]

# 人跑：11 项机械验收，有 FAIL 即 exit 10（base_sha = 会话开始前的 HEAD）
bash <SDD>/scripts/sdd-fullauto-audit <base_sha> [--repo DIR] [--tasks N]
```

audit 的 11 项 = 会话产出的机械证据（fsck / worktree / mirror-synced / mirror-log / bundle-fresh / secrets / commit-count / no-removed-tests）+ **两道保护在整夜之后是否仍在场**（hook-integrity / hooks-path / origin-locked）。后三项与 preflight 重合是刻意的：preflight 证明它们在会话开始前在位，而会话自己可以在夜里把 origin 解开（`origin-push-url.bak` 里就存着原值）或把 `pre-push` 改写成 `exit 0`。

两条纪律，都来自实测：**prepare 与 preflight 之间不要提交**——bundle 必须覆盖你正要交给会话的那个 HEAD，树一动 drill 就红（实测：prepare 之后又提交，preflight 立刻报 `FAIL drill restore drill FAILED`）；**preflight 不读 prepare 的清单**，它每一项都重新从磁盘推导——信被它闸的东西的闸门不是闸门。

**`gawk` 是硬要求，不是"可选优化"**：`prepare` 装的两个 git hook 里，`pre-push` 用一个 gawk 进程按 `RS = "\0"` 逐字节切分 `git cat-file --batch` 的 blob 流——POSIX awk 不保证这一点，而 macOS 自带的恰是 BSD awk，**没有降级方案**（拒绝推送好过对着错位的字节流报"干净"）。缺了它，每一次 push 与每一次镜像推送都被拒绝（fail-closed），备份整夜静默停更。开工前自检：`gawk 'BEGIN { RS = "\0" } END { exit 0 }' </dev/null`（rc=0 即可用）。拒绝信息会标注这是 **hook 自身故障，不是凭据命中**——别当成密钥误报去排查。

### 双重保险的真实定位：都是灾备，不是隔离

| 层 | 形态 | 买到什么 |
|---|---|---|
| 本地双 tier | 全 refs 的 `<label>.bundle` + 未提交改动快照（`--binary` patch + untracked tar + 被 gitignore 的 SDD 工作目录 tar），**T1 在位时双写**：T1 `E:\SDD-backups\<repo>\`（离盘；基目录需先存在，不在位只警告不报错）＋ T2 `D:\SDD-backups-fallback\<repo>\`（恒写兜底） | 工作区被 `reset --hard` / `rm -rf` 毁掉后，历史与未提交改动都捞得回来——**每一份都演练过**：两份 bundle 与两份镜像各自 clone + fsck + HEAD 比对（盘不在位时跳过 tier1 那两份）；怎么捞回见 README 的复原清单 |
| GitHub fork | 镜像只推到隔离 fork，PAT 只给该 fork 的 `contents:write`（**M2**：prepare 不建 fork 也不建 PAT——GitHub 没有建 fine-grained PAT 的 API） | 上游仓库不被污染 |

**必须看清二者的定位差异：它们都是灾备，不是隔离。** 备份防的是"东西没了"，fork 防的是"推错了地方"；两者都不阻止会话**读**任何东西、**删**任何东西。真正的隔离——让会话物理上够不着——在 M2（独立账户 / 快照 / 离机副本）。

### 执行纪律改造（覆盖既有机制）

| 既有机制 | 全自动下改为 | 理由 |
|---|---|---|
| 逃逸舱"按实际修正并报告" | **关闭** → park-and-continue | 它的前提是有人马上看到 |
| 需求矛盾"停下报告" | park 掉继续（无人可报） | fail-soft：一个任务卡死不停摆整夜，但更不许硬编 |
| 5 轮 breaker"停下问人" | park + 汇总进晨报待决清单 | 同上 |

parked 队列 = `<workspace>/parked.md`，**append-only**。这既是 fail-soft 的落点，也是 HaaS 的正确接口——**人不是被同步阻塞调用的服务，是消息队列的消费者**。

### 不可委派裁决清单（遇到即 park，绝不自行裁断）

删除/重命名公开 API、依赖 major 升级、CI/构建配置改动、DB schema 与数据迁移、安全与凭据相关文件、任何不可逆操作。

> `--fullauto` 不是"火力全开"，是"火力全开但有几类目标打不了"。

### 运行形态

```bash
claude -p --permission-mode dontAsk --max-budget-usd <N> --max-turns <M>
```

- `-p`（headless）+ `--permission-mode dontAsk` = 永不提示；未命中 allow 的一律**拒绝**（确定性 fail-closed）
- `--max-budget-usd` 是唯一的内置硬预算闸，且**仅 print 模式可用**
- **禁用 `--dangerously-skip-permissions`**——它把权限层整个摘掉，本节所有闸当场作废
- **禁用 `--restricted`**——它会**忽略 user/project/local settings**（2.1.278 `claude --help` 原文：ignores user, project and local settings files）。但要说清它关掉的是**哪个** hook：是 **settings 文件里的 hook**（PreToolUse 那一类，M2 的 killswitch），**不是** `prepare` 装的那两个 **git hook**（`.git/hooks/` 由 git 进程执行，`--restricted` 对它没有任何作用）。别把这条读成"某个开关能关掉这几道闸"
- **未实测**：本机只验到这四个 flag 被 CLI 参数解析接受，没有真跑过一次无人值守会话。把它当配方骨架，不要当已验证的配方。

### 诚实边界清单（不许省，不许软化）

一份夸大的保险清单比没有清单更危险——它会替你做你本该自己做的判断。

**已覆盖的边界：**

- `git push --no-verify` 能绕过 pre-push hook。hook 是绊线，不是墙。
- secret scan 的范围（实测）：preflight/audit 的 `secrets` 项扫**工作区已跟踪文件**——密钥提交后再从工作区删掉，它立刻报 OK，而密钥还在历史里；pre-push hook 扫的是**被推 ref 的树**（"工作区删了但没提交"的那种它看得见，工作区扫描看不见）。两者都不扫 git 历史——"提交过、又用一个提交把它删掉"的密钥照样推得出去（M2 补）。
- Claude Code 的 PreToolUse hook 在异常时会 **fail open**（M2 的 killswitch 必须自行处理）。
- Windows 上权限 deny 规则可能整体失效（issue #55674，M2 实测）。
- 会话进程能读到自己环境里的 token——scoped PAT 的价值是"读到了也只能推那一个 fork"。
- **mirror 在仓库外 ≠ 改不动。** `git remote -v` 直接打印 mirror 的绝对路径，会话删它和删别的目录一样容易。audit 的 `mirror-synced` 买到的是**检测**，不是**阻止**。

**结构性边界（这一组更重要，因为它不可能被后续里程碑修掉）：**

- **作用域边界**：全套保险只覆盖 `$repo_root`。工作区之外——整块磁盘、其他项目、`~/.ssh`、浏览器 profile——**没有任何一层在管**。本机 C:/D: 均已 96%+ 占满，一次"顺手清理磁盘"就落在全部防护之外。
- **会话的临时文件不在管辖内**：上面那条边界的一个具体表现——本设计对"会话把临时文件写到哪"**没有任何规定**。这不是假想：本里程碑自身的开发过程就是一次预演（多个无人值守 agent 长时间自主工作），结果把测试夹具写进了 `D:\tmp`，而那是**与另一个会话共用的目录**。根因是 Write 工具的 `/tmp` 与 Git Bash 的 `/tmp` 是两个不同的地方，一个写、一个读，就会静默错位。实测无覆盖、无删除、无同名碰撞——**但那是因为没人在攻击它，不是因为有什么在看**。
  - 失效形态：写错地方**不会报错**。文件创建成功、脚本继续跑、输出正常，你只会在某天发现别处多了一堆不认识的东西。**在大项目上，临时文件里装的可能是真实数据，而不是测试夹具。**
  - M2 处置：权限硬化里加"拒绝工作区外写入"。
- **提示注入**：每一层都假设 *AI 在努力做对的事，只是可能失误*。没有任何一层假设"AI 被第三方指示"。而 `--fullauto` 的字面意思就是无人值守地读外部内容（依赖 README、报错信息、issue、网页）。人在场时注入表现为"AI 突然要做怪事"，你一眼喊停；无人值守时没有那一眼。
- **备份防丢，不防外泄**：全套备份可以完好无损，而代码已经通过网络走了前门。网络出口是本设计里唯一**没有真正设防**的维度。
- **机械门验流程，不验对错**：preflight 14 项 + audit 11 项查的全是"过程走对了吗"。**没有一项能查**"测试全绿但测的是错的东西"、"10 个任务做的是同一个错误的 10 种变体"、"需求实现了但实现的是 AI 理解的那个需求"。而且机械门只能检测**删除**（diff 里的 `-` 行：删文件、删断言——实测：删掉一行 `assert_eq` 会让 audit 报 FAIL），检测不了**从未真正存在**——AI 新写的空洞测试（`assert_eq 1 1`）没有任何机械检查能发现；**通过新增**把测试掏空（`@pytest.mark.skip`、`if False:`、让套件过滤器不再匹配某个文件）一条 `-` 行都不产生。
- **被 gitignore 的路径在每一层都是隐形的**：bundle 只装已提交历史、wip 的 untracked 清单带 `--exclude-standard`、两个闸门用 `git status -uall` —— `.gitignore` 之下的东西不在任何备份里，丢了也不会让任何检查变红。M1 用 `<label>.statedir.tar` 显式快照 `.superpowers/`（计划、ledger、`parked.md`），其它被忽略的路径仍然在视野之外。
- **`secrets` 有一个能被会话种下的缩小杠杆**：`FA_SECRETSCAN_IGNORE` 按精确路径跳过扫描，而它只是一个环境变量。现在 preflight/audit 会把它**写进那一行输出**（看得见），但它仍然是个杠杆——别把 `OK secrets` 读成"整个仓库都被扫过了"。
- **`bundle-fresh` 的年龄判据是 mtime**：`touch -t 203001010000` 能把过期 bundle 变"新鲜"（未来时间戳判 FAIL，但同一块盘上文件系统时间没有不可伪造的替代品）。audit 每次 clone 一遍最新那份 bundle，"被 touch 过的**坏**包"会被抓住，"被 touch 过的**旧**包"抓不住。
- **虚假信心**：audit 打印一屏 OK（8 行），人会扫一眼就 merge，而不再看 diff。**用一次真实的检查，换了一次机械的、覆盖更窄的检查。** 这种失败的伤害发生在早上，由人自己完成。

> 一句话：这套保险保证"你不会失去已有的东西"，不保证"你会得到想要的东西"。别让前者的绿色，替后者的判断签字。

---

## 阶段③ 最终全分支 review

- `review-package <计划> <MERGE_BASE> <HEAD>`（MERGE_BASE = 分支起点）→ 派 **opus** code-reviewer，带 ledger 的 deferred-minor/parked 清单做 triage（必须修/留下一里程碑/弃三档）
- findings → **一个** fix agent 修全部（绝不 per-finding 派——成本爆炸）→ 一次 scoped re-review → 残余按 breaker 规则裁决
- 没有第二个 fix wave——残余 load-bearing finding 在 finishing 时呈给用户

## 阶段④ 冒烟 = 里程碑出口证据

- 用**真实进程 + 真实数据**跑 spec 的出口标准（引擎类项目：真实显示端进程 + 真实数据源；其他项目类推）
- 隔离：临时数据根（mktemp -d）+ 端口确认（占用则先请用户停，**杀进程前确认它是目标进程**——查 CommandLine）
- Windows 坑：curl 命令行传中文 JSON body 会编码损坏 → 用 `--data @file`；GBK 控制台乱码是显示假象（文件 UTF-8 干净）
- 冒烟输出附最终报告；冒烟抓到的 bug **立即走 scoped fix**（真实数据破坏优先，不等最终 review）

## 阶段⑤ 收尾

调 `superpowers:finishing-a-development-branch`：全量回归 → 环境检测 → 呈现选项（merge/push/keep）→ **推送 GitHub 前向用户确认**。

## 阶段⑥ 记忆埋点

更新项目记忆文件，写**下次会话钩子**（先读哪个文件、接续位置、执行方式、里程碑状态、**模式**）——样板：`<项目>-progress.md`（首行 `**钩子：新会话先读此文件……**`）。新里程碑 = 更新 MEMORY.md 索引行。**无项目记忆目录（claude-mem 未启用）时，兜底写 repo 内 `docs/superpowers/progress/<项目>-progress.md`**——同一路径下次会话仍能找到（eval 验证过的做法）。

---

## 纪律红线（每轮都有人违反过，写死）

1. **不跳过任务审查**——report 缺双裁决视为未完成
2. **controller 不亲手修 findings**——派 fix agent
3. **不静默丢弃 finding**——每个裁决都是 ledger 条目；"显然错的 finding"也要在 breaker 时记录
4. **fix 必过 re-review**——"修复小，跳过"是回归的温床
5. **默认不并行派 implementer**——只允许 wave/worktree 模式的并行条件满足时并行：wave 必须写者表检查通过 + 逃逸舱收紧 + 同步点三件事全做；worktree 必须物理隔离 + merge 点测试。违反即回退 pipeline
6. **Minor 永不进 loop**——入 ledger 延迟清单，最终 review triage
7. **reviewer 输入必须是文件**（brief/report/diff 三件套）——diff 永不进 controller 上下文
8. **workspace 脚本从仓库根调用**——在 scripts 目录里 cd 会导致 workspace 解析错位
9. **wave 逃逸舱不放宽**——"越界改一个文件而已"是波内打架的头号入口，报告 + 等裁决，不走逃逸舱
10. **打架率必须实测并记 ledger**——"这波肯定不打架"是预测不是事实；p 值决定下波放宽还是回退
11. **`--fullauto` 必须先过 preflight**——任何一条 FAIL 都不许开工，不许"先跑起来看看"
12. **`--fullauto` 下遇到不可委派裁决清单上的事项**——park 掉继续，绝不自行裁断

## 与相邻技能的关系

- `superpowers:writing-plans` = 阶段①的规范（SDD 在此之上加了完整代码+逃逸舱+Interfaces+Dependencies/Touches 四硬性）
- `superpowers:subagent-driven-development` = 阶段②③的骨架（SDD = 实战定制版：模型分配表、ledger 格式、报告契约、冒烟出口、记忆埋点全是实测沉淀）
- `superpowers:dispatching-parallel-agents` = wave 模式的并行纪律来源（独立性 + 无共享状态两道门槛）
- `superpowers:using-git-worktrees` = worktree 模式的操作规范
- `superpowers:finishing-a-development-branch` = 阶段⑤
- 本 skill 的 `scripts/` 自含 workspace/task-brief/review-package 三工具（复制自 superpowers，避免插件路径漂移）

## 常见反模式速查

| 念头 | 现实 |
|---|---|
| "计划差不多行了" | 计划=implementer 的作业指导书，缺陷每处都是往返；wave 模式下翻倍 |
| "这轮我自己修，派代理是开销" | controller 修复污染上下文且跳过审查 |
| "再派一轮就收敛了" | 过了 5 轮是结构性失败——换模型 + fresh eyes |
| "reviewer 肯定又要挑刺" | scoped re-review 只验证修复，不能漫游 |
| "这个 finding 显然错，扔掉" | 只在 breaker 时裁决，每个裁决入 ledger |
| "修复小，re-review 跳过" | 未审查的修复就是回归的入口 |
| "这波肯定不打架" | 写者表检查不过就是会打架——先拆波再开工 |
| "并行反正快，先跑了再说" | 打架率 p 高时并行倒亏（fix loop 串行化吃掉收益）——第一波小试，实测 p 再放宽 |
| "越界改一个文件而已"（波内） | wave 逃逸舱收紧：停下报告等裁决，或移出本波 |
| "wave 不行就上 worktree"（无脑） | worktree 是"不敢并行但想并行"的答案，但 merge 有开销——先修计划再谈并行 |
| "需求自相矛盾，我挑能做的做"（implementer） | **停下报告，不许挑一半照做**——空守卫的最大来源（M3 实测：照做会得到一个变异下不变红的"验收核心"） |
| "任务审查过了，最后一修就省了吧" | 分块审查**结构上看不见**"没有单一所有者"的缺陷——M3 终审 4 条 Important 全是这一类 |
| "计划里写的接口还能有错？" | 从代码反推的接口是唯一没人会质疑的一环——implementer 照抄、reviewer 对照同一份 brief、冒烟验计划自己定的标准。不审它，就是全链一致地错 |
| "这条 Minor 也抓到了，说明审查有效" | 计数看结构不看总数：连续全 Minor = 该降档了；出现 Critical = 该查上游输入了 |
