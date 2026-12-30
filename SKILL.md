---
name: sdd
description: Spec-Driven Development（SDD）——经 M1–Mx 多轮实战验证的开发流程编排器。slash-only：仅在用户显式输入 /SDD 时运行。三种执行模式：「/SDD」（或 /SDD pipeline）= 默认线性+审查流水化；「/SDD wave」= 依赖分波并行；「/SDD worktree」= git 隔离式并行。当用户要启动一个多任务、有设计规范（spec）的中大型实现计划时触发：写含完整代码的计划 → 接口审核与盲写断言预埋 → subagent 逐任务实现 → 双层审查（每任务 review + 最终全分支 opus review）→ 冒烟出口 → 记忆埋点。用户说「开始 Mx」「写计划」「按 SDD 流程来」「这轮做完审计一下」等涉及里程碑推进/计划执行/审查闭环的请求时也应提示可用本技能。单文件小改、纯研究任务不需要本技能。
---

# SDD — Spec-Driven Development

**三问定适用：** ① 有 spec 或可写 spec？② 任务数 ≥3？③ 要跨会话续做？——全中是本技能场景；否则普通开发流程即可。

**为什么有效（M1–Mx 三轮验证的战绩，这是本 skill 的存在理由）：**
- 计划文本的缺陷不可怕——审查层会抓；可怕的是没有审查层。单 implementer 直跑会在冒烟当场崩。
- 实战数字：M1 抓计划缺陷 14 处+边界裂缝 5 处；M2 抓 6+4+1 处；M3 抓 implementer 自抓 10+ 处、reviewer 抓 Critical 1+Important 2、冒烟抓 1。每轮 50→86→139 passed，全部当天闭环。
- ⚠️ 但"抓 N 处"是**审查层的产出量，不是计划层的质量证明**——反过来读才对：下游要抓的越多，说明计划层留下的缺口越大。审查层替计划层补漏，代价是往返；所以阶段①要多一道对外的接口核对（见「计划审核」），而不是给同一个对象再加一层审查。
- 核心机制 = **计划含完整代码（implementer 变转录工）+ 盲写断言预埋（Oracle 冻结验收球门）+ 每任务双层审查 + 有界 fix loop + 冒烟出口 + ledger 恢复地图**。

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
8. **任务元信息置顶（`Step 1` 切点契约）**：每任务的 `Files` / `Dependencies` / `Touches` / `Interfaces` 必须放在任务标题之下、第一个实现步骤（`Step 1` 或 `步骤 1`）之上——`scripts/oracle-brief` 以 `Step 1` 为硬切点物理剥离实现代码，缺此边界会直接报错拒切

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
- **ledger**：`<workspace>/progress.md`，首行 `# SDD ledger — plan: <计划路径>`，第二行 `Mode: pipeline|wave|worktree`，第三行 `Findings: Critical n / Important n / Minor n`（每轮裁决后累加），第四行 `Assertions: total n / amended n`（跳过记 `Assertions: skipped`）。ledger 是恢复地图——会话压缩后靠它 + `git log` 续跑，绝不重派已完成任务。
- **pre-flight 扫描**（wave/worktree 必做，pipeline 做共享文件/接口一致性版）：
  - 读计划一次，扫描任务对（共享文件/接口）的一致性，写成表格入 ledger；发现问题当场裁决（Ruling）再开工
  - **写者表**（wave/worktree）：文件 → 写它的任务列表，从各任务 Touches 汇总。发现同一文件被多个任务写 → 拆波或标共享文件走顺序
  - **分波**（wave）：按 Dependencies 建任务 DAG，拓扑分波——wave 0 = 无依赖任务，wave k = 只依赖前 k-1 波的任务。同波内**文件所有权互不重叠**是硬门槛。波数 ≤3-4（GSD 原话：并行给 "a handful of non-overlapping plans"，不是 dozens）
- **记下 `MILESTONE_BASE`**（`git rev-parse HEAD`）入 ledger——阶段③全分支终审起点。预埋断言与空桩在此**之后**提交（确保 `opus` 终审能通读它们），而单任务/单波的 `TASK_N_BASE` / `WAVE_BASE` 在预埋 commit **之后**记（确保常规任务 diff 不含预埋文件，一旦误触立即显影告警）。

### 断言预埋（Oracle 盲写冻结球门，Setup 收尾步）

计划审核通过（不一致项已 Ruling 修妥）、记下 `MILESTONE_BASE` 后，派独立 **Oracle subagent（`sonnet`）** 在代码存在前冻结验收判据。无可执行出口标准（纯文档/调研）或单任务小计划直接跳过，记 `Assertions: skipped`。

1. **物理盲写输入（`oracle-brief` 闸门）**：运行 `bash <SDD>/scripts/oracle-brief <计划路径>` 生成 `oracle-brief.md`（仅含计划头 `Global Constraints` + 各任务 `Step 1` 前的元信息与 `Interfaces`；任一任务缺 `Step 1` 边界则 `exit 4` 拒切，防泄漏代码）。派发 Oracle 时**只给 `spec` + `oracle-brief.md` + 仓库测试约定，严禁传原计划路径**——代码一旦进上下文就无法假装没看见，读过计划代码写出的断言只是计划的回声。
2. **只守两处（不抢任务内 TDD 地盘）**：
   - **出口黑盒验收**：每条可执行 spec 出口标准 ≥1 条可观察断言（进程输出/字段/文件状态）→ `tests/acceptance/gate_exit.*`
   - **跨任务契约与红线**：`Global Constraints` 机械守卫（禁 import/分层/编码等）+ 每个跨任务 `Produces→Consumes` 缝的**边界/异常传播/状态守恒不变量**（不重复测计划 TDD 已覆盖的 Happy Path）→ 按「被测符号最早齐备的任务号」落入 `tests/acceptance/gate_task_<N>.*`（**文件名即映射**，不建外部映射表；总体量控制在十几到三十条）
   - **不可验收条目掀桌**：某条 spec 写不出可观察断言或自相矛盾 → 列入 `untestable/contested` 回报 controller，**进任务执行前先裁决补 spec/计划**（最便宜的可证伪性审计）
3. **默认隔离 + 编译型语言 `SDD_STUB` 空桩**：
   - **裸跑默认单测跳过**：靠文件命名（如 Python `gate_task_N.py` 避开 `test_*.py` 默认收集）或框架原生开关（如 Rust `#[ignore]`、Go build tag、JS 环境变量），确保未开工任务的验收文件不污染日常全量单测。
   - **第 0 分钟编译通过**：编译型语言（Rust/TS/Go/C++ 等）由 Oracle 按 `Interfaces` 在对应目标文件同步落空桩，统一带字面量标记 `SDD_STUB(task-N)`（如 `todo!("SDD_STUB(task-3)")`）——开工前全工作区直接编译通过，用编译器提前验完跨任务类型对齐，同时解除 `wave/worktree` 跨文件新符号的编译等待。
4. **首行 `# Gate-Cmd` 与预埋实跑验红（防 `exit 0` 假绿）**：每个 `gate_*` 首行注释写死激活命令 `# Gate-Cmd: <精确命令>`。Oracle 提交前**必须逐个实跑自验**：
   - `Global Constraints` 在旧仓库须当场跑**绿**；已有入口的修 bug / 改旧行为断言须在旧仓库跑出**行为红**（旧态直接绿 = 空守卫，当场重写）；
   - 新符号断言在编译型语言须跑出 `SDD_STUB` panic，动态语言须过 `--collect-only` 收集检查；
   - **严禁出现 `0 passed / all ignored / 0 collected` 的 `exit 0` 假象**（漏传 `-- --ignored` 等激活参数时主流测试框架均返回 `0`，自验抓出当场修好才准 commit）。
5. **冻结入账**：争议条目裁决完毕后 commit 空桩与 `tests/acceptance/`；`tests/acceptance/*` 入写者表标为冻结区（**任何任务 `Touches` 默认不得包含**），ledger 记 `Assertions: total N / amended 0`，随后记 `TASK_1_BASE`（或首波 `WAVE_BASE`）开工。

### 模式 A：pipeline（默认）——线性实现 + 审查流水化

```
task-brief → 派 implementer(N) → 【立即派 implementer(N+1)，同时】→ 收报告 → review-package → 派 reviewer → 裁决 → 闭环
```

1. **task-brief**：`bash <SDD>/scripts/task-brief <计划路径> N` → 提取任务 N 全文到 `task-N-brief.md`。brief 是需求的唯一来源——dispatch 只给：任务定位一句话 + brief 路径（"先读它，逐字使用"）+（若有）`tests/acceptance/gate_task_<N>.*` 路径与首行 `# Gate-Cmd`（**"可读、窗内必跑绿、默认禁改"**——不拆双层隐藏，让 implementer 窗内直接撞红实现真 Fail-Fast）+ 先前任务的接口/裁决 + 报告文件路径与契约。
2. **派 implementer**（内置 Agent，模型按分配表）：implementer 写完整报告到 `task-N-report.md`（文件是持久记忆；若有 `gate_task_<N>`，报告必须贴 `# Gate-Cmd` 原始汇总行且字面满足 **`passed >= 1`、`ignored/skipped == 0`**），回话只留 ≤15 行契约（status/commit/测试摘要/concerns）。**implementer 禁止再派 subagent**（包括自己雇 reviewer——审查由 controller 统一派）。
3. **审查流水化**：任务 N 的 implementer 一收报告，**立即同时**做两件事——派任务 N+1 的 implementer + 构建任务 N 的 review-package。实现与审查两条流水线重叠，吃掉"实现等审查"的空转。**若任务 N 的 Ruling 影响下游接口**：SendMessage 通知正在跑的下游 implementer（上下文热），或入 ledger 待下游任务收尾时核对。
4. **review-package**：`bash <SDD>/scripts/review-package <计划路径> <TASK_N_BASE> <HEAD>` → 生成 diff 文件（reviewer 一次 Read 读完，diff 不进 controller 上下文）。`TASK_N_BASE` 用派发前记的 commit，**绝不**用 HEAD~1（会吞掉多 commit 任务）。脚本自动在包头与 stdout 显影两道机械闸门：① **`tests/acceptance/` 触碰告警**（当前任务无 `Assertion Ruling` 却触发时，controller 0 成本当场打回，不派 reviewer）；② **`HEAD` 内残留 `SDD_STUB(...)` 清单**（仍含 `SDD_STUB(task-N)` 视为漏实现直接打回，补上了未改动空桩在 `git diff` 中 0 行隐身的物理盲区）。
5. **派 reviewer**（模型按分配表）：给 `brief + report + diff` +（若有）`gate_task_<N>` 静态文件路径 + Global Constraints 原文。`gate_task_<N>` 供 reviewer **静态只读**（去锚定 + 抽检断言是否空心），**reviewer 严禁在工作区跑测试**（`implementer(N+1)` 已在并发修改同一工作区）。要求双裁决：**Spec ✅/❌ + Task quality Approved/Needs changes**，findings 带 Severity（Critical/Important/Minor/⚠️）。
6. **裁决**：
   - Minor → 不进 loop，入 ledger 延迟清单（`Task N: minor (deferred): 一行`），最终 review triage
   - Critical/Important → 进 fix loop
   - ⚠️（无法从 diff 验证的项）→ controller 亲自核实（controller 持有计划与跨任务上下文），确认是缺口则按 failed spec 处理
   - **预埋断言冲突与修订闭环（零新角色）**：implementer 跑 `gate_task_<N>` 见红、自查确认实现符合 `brief/spec` 而怀疑 **Oracle 笔误 / 过度断言了未规定细节 / 运行期约束确需微调签名** 时，**严禁私改 `tests/acceptance/`**（第一类逃逸舱不覆盖预埋断言），必须按第二类逃逸舱停机交 report（附报错与 `文件:行` 证据）。controller 核实后写 `Assertion Ruling`（带依据）入 ledger：判实现错则普通 resume 修代码；判断言需改则 `amended +1`，直接在 `resume implementer`（或 fix dispatch）指令里下发**单次精确豁免（指明准改的 `gate_task_<N>` 文件与行号）**——改动自然落进 `TASK_N_BASE..HEAD` 的 `review-package`，由 task reviewer 对照 Ruling 核销是否越界或阉割断言
   - finding 与计划文本冲突 → **controller 裁决**，先分类型再裁：
     - **需求意图冲突**（要做什么／验收什么／边界在哪）→ **spec 为准**，计划是论证
     - **事实性陈述冲突**（现有接口、当前行为、依赖版本、文件路径、测试现状）→ **证据为准**——按仓库现状／测试输出／运行结果修正计划文本。**"spec 是权威"覆盖的是意图，不是它顺带写下的那些事实**
     - 两种情况都要 Ruling 入 ledger，且**必须带依据**（`文件:行` 或命令输出）。只写结论不写依据的 Ruling 不算数

### 模式 B：wave —— 依赖分波并行

**波内并行纪律（这是"不打架"的全部前提，违反任何一条立即拆波/回退 pipeline）：**
1. 同波任务文件所有权互不重叠（写者表在 pre-flight 已建，派发前逐波复核）
2. **逃逸舱收紧**：波内 implementer 只允许修自己 `Touches:` 声明内的文件；发现需要摸出边界 → **停下报告 controller，等裁决**（pipeline 的逃逸舱是"按实际修正+报告"，wave 收紧为"报告+等裁决"；controller 裁决是移出本波转顺序，或改走 worktree）
3. 每波收齐 = **同步点**，三件事按序做：
   - **全量测试 + 本波预埋门禁**（不是单任务测试）——跑默认全量测试及本波各任务的 `gate_task_*`（核验 `passed >= 1, ignored == 0`），共享接口的语义断裂在这里暴露，这是最便宜的契约检测器
   - **机械越界检查**：`git diff --name-only`（波起始 BASE..HEAD）对照写者表（含冻结区 `tests/acceptance/*`；因 `gate_task_N` 按任务分文件，获单次 `Assertion Ruling` 豁免的任务改自己的 `gate_task_N` 与同波其他任务亦零冲突），波外文件 = 违规，标红入 ledger，进波级 fix loop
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
5. 每 merge 一个任务：全量测试 + 该任务 `gate_task_<N>` → 任务级 review（同 pipeline）→ 再 merge 下一个
6. 越界检测：merge 时以 Touches 对照各任务分支实际改动，越界 commit 标红入 ledger（物理隔离已防污染，检测只为追溯与修计划）

### fix loop（pipeline 共有机制）

- **1-3 轮 resume 原 implementer**（SendMessage，上下文热）；**4-5 轮换更强模型 + fresh implementer**（"前一个实现者试了 N 次，现在归你——先读报告文件看试过什么"）
- 每轮 = 一次 fix dispatch + 一次 **scoped re-review**（review-package FIX_BASE..HEAD，re-reviewer 只裁决 ADDRESSED/NOT ADDRESSED + fix diff 内新破坏）
- **5 轮 breaker**：停派，controller 逐条裁决（reviewer 错/可留/必须修），全部 Ruling 入 ledger。只在"每条路都是猜"时才停下问人。
- **controller 永不亲手修**——上下文保持干净，修复必须过审查

### 模型分配（三轮验证过的 + wave 窄审查）

| 角色 | 模型 | 理由 |
|---|---|---|
| plan-audit（计划接口审核） | haiku（>10 条或跨模块用 sonnet） | 只核对 Consumes/Produces 签名对齐，不读 diff |
| **oracle（盲写断言预埋 + 空桩）** | **sonnet** | 不读计划代码，从 spec + Interfaces 独立推导验收/契约断言 |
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
- **里程碑收尾时回看一次**：全程 0 Critical 且计划审核 0 不一致 = 计划层稳了，下轮可以更薄；Critical 集中出现在同一类任务上 = 计划模板的缺陷，不是那几个任务运气差；`Assertions` 的 `amended` 占比 >30% = 要么计划 `Interfaces` 写得太粗，要么 Oracle 越界断言了任务内部实现细节

---

## 阶段③ 最终全分支 review

- `review-package <计划> <MILESTONE_BASE> <HEAD>`（`MILESTONE_BASE` = Setup 在断言预埋前记下的起点，确保 `tests/acceptance/*` 一并进入终审视野；包头机械闸门须确认 **`0 SDD_STUB(...)` 残留**）→ 派 **opus** code-reviewer，带 ledger 的 deferred-minor/parked 清单与 `Assertion Ruling` 记录做 triage（必须修/留下一里程碑/弃三档）
- findings → **一个** fix agent 修全部（绝不 per-finding 派——成本爆炸）→ 一次 scoped re-review → 残余按 breaker 规则裁决
- 没有第二个 fix wave——残余 load-bearing finding 在 finishing 时呈给用户

## 阶段④ 冒烟 = 里程碑出口证据

- 用**真实进程 + 真实数据**跑 spec 的出口标准（有预埋断言时直接跑 `tests/acceptance/gate_exit.*` 及全套 `gate_task_*`，核验 `passed >= 1, ignored == 0`；引擎类项目：真实显示端进程 + 真实数据源；其他项目类推）
- **冒烟先能红**：修 bug / 补能力类里程碑，先跑旧状态确认它确实失败（已在预埋阶段旧仓库拿过「行为红」的断言天然具备前置红灯证据），再验新状态通过。只跑改后通过是形状证据——编译过、断言绿只证明代码长成了接口的样子，不证明行为接上；验收断言同理，变异下不变红的断言不算验收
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
7. **reviewer 输入必须是静态文件**（`brief/report/diff` + 可选 `gate_task_N`）——diff 永不进 controller 上下文，reviewer 不在工作区跑测试（保护 `pipeline` 并发工作区）
8. **workspace 脚本从仓库根调用**——在 scripts 目录里 cd 会导致 workspace 解析错位
9. **wave 逃逸舱不放宽**——"越界改一个文件而已"是波内打架的头号入口，报告 + 等裁决，不走逃逸舱
10. **打架率必须实测并记 ledger**——"这波肯定不打架"是预测不是事实；p 值决定下波放宽还是回退
11. **预埋断言无 Ruling 禁改、空桩禁残留、Gate-Cmd 不认裸 `exit 0`**——无 `Assertion Ruling` 触碰 `tests/acceptance/` 或任务交卷残留自身 `SDD_STUB(task-N)` 一律当场打回；验收输出只认 `passed >= 1` 且 `ignored/skipped == 0`

## 与相邻技能的关系

- `superpowers:writing-plans` = 阶段①的规范（SDD 在此之上加了完整代码+逃逸舱+Interfaces+Dependencies/Touches+`Step 1` 切点五硬性）
- `superpowers:subagent-driven-development` = 阶段②③的骨架（SDD = 实战定制版：盲写断言预埋、模型分配表、ledger 格式、报告契约、冒烟出口、记忆埋点全是实测沉淀）
- `superpowers:dispatching-parallel-agents` = wave 模式的并行纪律来源（独立性 + 无共享状态两道门槛）
- `superpowers:using-git-worktrees` = worktree 模式的操作规范
- `superpowers:finishing-a-development-branch` = 阶段⑤
- 本 skill 的 `scripts/` 自含 `sdd-workspace` / `task-brief` / `oracle-brief` / `review-package` 四工具（避免插件路径漂移）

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
| "把整份计划传给 Oracle，叮嘱它别看代码" | 进了上下文窗口就无法假装没看见——必须走 `oracle-brief` 物理剥离实现代码，否则写出的只是计划代码的回声 |
| "预埋断言红了，走逃逸舱顺手改掉" | 第一类逃逸舱不覆盖 `tests/acceptance/`；撞红要么修业务代码，要么按矛盾停机上报等 controller 下 `Assertion Ruling` 单次豁免 |
| "Gate-Cmd 返回 0 了，验收肯定过了" | 漏传 `-- --ignored` / 筛空用例时主流测试框架全返回 `exit 0`——只认字面 `passed >= 1` 且 `ignored/skipped == 0` |
| "这条 Minor 也抓到了，说明审查有效" | 计数看结构不看总数：连续全 Minor = 该降档了；出现 Critical = 该查上游输入了 |
