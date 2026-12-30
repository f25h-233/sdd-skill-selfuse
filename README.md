# SDD — Spec-Driven Development for Claude Code

将中大型开发任务拆解为「写含完整代码的计划 → 接口审核与盲写断言预埋 → subagent 逐任务实现 → 双层审查 → 冒烟验证 → 记忆埋点」的流水线编排技能。

核心思路是把实现者变成按计划转录的 worker，用独立盲写的预埋断言在开工前冻结验收球门，把判断和纠偏工作留给独立审查层，controller 只负责调度与裁决。

## 适用条件

满足以下三条时适合使用 SDD：

1. 已有 spec 或可以先写出 spec
2. 任务数量 ≥ 3
3. 需要跨会话持续推进

单文件小改或纯研究任务直接使用常规开发流程即可。

## 六阶段流程

```
① 写计划 (writing-plans) → ② 任务执行 (pipeline / wave / worktree) → ③ 最终全分支审查 (opus)
→ ④ 冒烟验证（出口证据） → ⑤ 收尾 (finishing-a-development-branch) → ⑥ 记忆埋点
```

里程碑按项目体量命名为 `M1` → `Mx`，每轮里程碑走完完整六阶段，出口标准写入 spec。

## 执行模式（阶段②）

| 模式 | 触发 | 并行单元 | 防冲突机制 | 适用场景 |
|---|---|---|---|---|
| **pipeline**（默认） | `/SDD` 或 `/SDD pipeline` | 实现线性，审查与下一任务实现流水重叠 | 单 implementer 写代码，无文件冲突 | 默认；任务耦合深或计划缺陷率高时 |
| **wave** | `/SDD wave` | 按依赖分波，同波任务并行 | 写者表（文件所有权不重叠）+ 逃逸舱收紧 + 聚合点检测 + 波级窄审查 | 任务边界清晰的中大型计划 |
| **worktree** | `/SDD worktree` | 每任务独立 git worktree 全并行 | 物理隔离；merge 冲突直接暴露契约冲突 | 高耦合或边界难以预判的任务 |

默认使用 `pipeline`。启用 `wave` 时先小规模试跑 2–3 个任务，根据实际冲突率决定放宽或回退。

## 核心机制与纪律

- **计划含完整代码**：每个 Step 给出可直接落地的实现，减少 implementer 的自由发挥空间；任务间通过 `Interfaces`（`Consumes` / `Produces`）与 `Dependencies` / `Touches` 声明边界。
- **计划审核**：进阶段②前，由轻量 reviewer 核对 `Consumes` 在仓库中的真实签名及任务间接口对齐。
- **盲写断言预埋（Oracle）**：Setup 记下 `MILESTONE_BASE` 后，用 `scripts/oracle-brief` 物理剥离计划中的实现代码，由独立 `sonnet` 子代理仅凭 spec、`Interfaces` 与 `Global Constraints` 预埋按任务分文件的验收/契约断言（`tests/acceptance/gate_task_<N>.*`、`gate_exit.*`）及编译型语言的 `SDD_STUB(task-N)` 空桩。implementer 窗内必跑绿且默认禁改；修订须走 controller `Assertion Ruling` 单次豁免并记入 `amended` 计数。
- **进度账本（ledger）**：状态保存在 `.superpowers/sdd/<计划名>/progress.md`，包含模式、`Findings` 与 `Assertions` 计数，会话压缩后结合 `git log` 断点续跑。
- **双裁决与有界修复**：每任务必须通过 Spec ✅/❌ 与 Task quality 审查；1–3 轮 resume 原 implementer，4–5 轮升级模型并换 fresh implementer，5 轮触发 breaker 由 controller 裁决。
- **冒烟先能红**：修 bug / 补能力类里程碑，先验证旧状态确实失败，再验证新状态通过，避免只拿到形状证据。
- **硬性纪律**：
  1. 不跳过任务审查，缺双裁决视为未完成。
  2. controller 不亲手修 findings，修复必须派 fix agent 并过 scoped re-review。
  3. 不静默丢弃 finding，每条裁决记入 ledger；Minor 记入延迟清单，在最终审查统一 triage。
  4. 最终全分支 review 使用 `opus` 一次通读 `MILESTONE_BASE..HEAD` diff（含预埋断言），findings 由单个 fix agent 集中修复后再做一次 scoped re-review。
  5. 预埋断言无 `Assertion Ruling` 禁改、交卷禁残留本任务 `SDD_STUB`（由 `scripts/review-package` 机械显影告警），验收输出只认 `passed >= 1` 且 `ignored/skipped == 0`。
  6. `scripts/` 下的 workspace 工具必须从仓库根目录调用。

## 依赖

- **Claude Code**（必需）：SDD 为 Claude Code 的 slash-only 技能。
- **superpowers 插件**（推荐）：阶段①参考 `writing-plans`，阶段⑤参考 `finishing-a-development-branch`。`scripts/` 下的工具可独立运行，不强依赖插件路径。

## 安装

复制到 Claude Code 用户技能目录（或运行 `./install.sh`）：

- **macOS / Linux**:
  ```bash
  mkdir -p ~/.claude/skills/SDD
  cp -r SKILL.md scripts ~/.claude/skills/SDD/
  ```
- **Windows (CMD)**:
  ```cmd
  mkdir %USERPROFILE%\.claude\skills\SDD
  copy SKILL.md %USERPROFILE%\.claude\skills\SDD\
  xcopy scripts %USERPROFILE%\.claude\skills\SDD\scripts\ /E
  ```

重启 Claude Code 后输入 `/SDD` 即可使用（例如 `/SDD 开始 M2`）。

## 常用指令

| 触发 | 作用 |
|---|---|
| `/SDD` 或 `/SDD pipeline` | 启动默认 pipeline 模式 |
| `/SDD wave` | 启动 wave 分波并行模式 |
| `/SDD worktree` | 启动 worktree 隔离并行模式 |
| `/SDD 开始 Mx` | 推进指定里程碑的完整六阶段 |
| `/SDD 做 X 模块` | 对单个模块执行一轮完整六阶段 |

## License

[MIT](LICENSE) © 2026 f25h-233
