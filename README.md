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
① 写计划(writing-plans) → ② 每任务闭环(派实现→审查→fix loop) → ③ 最终全分支审查(opus)
→ ④ 冒烟=出口证据 → ⑤ 收尾(finishing-a-development-branch) → ⑥ 记忆埋点
```

里程碑命名 **M1 → Mx**（x 按项目体量：中大型引擎这类项目 M1-M4；小项目 M1-M2 就收；大项目可到 M10+）。每里程碑 = 一轮完整六阶段，出口标准写进 spec。

## 核心机制

### 阶段① 写计划（质量决定一切）

- **含完整代码**：每个 Step 的代码块是可直接照抄的完整实现——implementer 变成转录工，判断任务全部留给审查层
- **TDD 红绿步骤**：每任务 = 写失败测试 → 跑确认失败 → 实现 → 跑通过 → 独立 commit
- **逃逸舱（Escape hatch）**：断言数字/测试顺序与实现不符时，implementer 按实际修正并报告，无需请示
- **Interfaces 块**：每任务声明 Consumes/Produces——子代理只见自己的任务，靠这块学相邻任务的接口
- **Global Constraints**：项目级硬约束逐行列出，reviewer 拿它当注意力透镜
- **自审三件套**：spec 覆盖对照表、占位符扫描（TBD/TODO/悬空 stub）、跨任务签名一致性

### 阶段② 每任务闭环

```
task-brief → 派 implementer → 收报告 → review-package → 派 reviewer → 裁决 findings → 闭环
```

- **ledger**：`.superpowers/sdd/<计划名>/progress.md`——恢复地图，会话压缩后靠它 + `git log` 续跑，绝不重派已完成任务
- **双裁决**：Spec ✅/❌ + Task quality Approved/Needs changes，findings 带 Severity（Critical/Important/Minor/⚠️）
- **有界 fix loop**：1-3 轮 resume 原 implementer；4-5 轮换更强模型 + fresh implementer；5 轮 breaker 停派，controller 逐条裁决
- **controller 永不亲手修**——上下文保持干净，修复必须过审查

### 模型分配（三轮验证过的）

| 角色 | 模型 | 理由 |
|---|---|---|
| implementer（转录型：计划含完整代码） | haiku | 计划=转录任务，haiku 一次成功或一轮修复 |
| implementer（集成/冒烟/判断型） | sonnet | 多文件协调、模式匹配 |
| task reviewer | sonnet | 独立审查的 judgment，按 diff 规模可降 haiku |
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
5. **不并行派多个 implementer**（共享文件冲突）
6. **Minor 永不进 loop**——入 ledger 延迟清单，最终 review triage
7. **reviewer 输入必须是文件**（brief/report/diff 三件套）
8. **workspace 脚本从仓库根调用**——在 scripts 目录里 cd 会导致 workspace 解析错位

## 依赖

- **Claude Code**（必需）——SDD 是 Claude Code 的 slash-only 技能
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
| `/SDD` | 启动 SDD 流程（三问定适用：spec？≥3 任务？跨会话？） |
| `/SDD 开始 Mx` | 推进里程碑：写计划 → 逐任务闭环 → 全分支审查 → 冒烟 → 收尾 |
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
