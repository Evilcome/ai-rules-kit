# AI 多模型协作套件（Gemini 主控 + AGY Claude 顾问 + Codex 工人）

本目录是「三模型协同工程规范」的单一事实来源（建议直接用 Git 管理版本），面向 **Web 全栈、后端与数据分析研究** 场景设计。

## 目录结构

```text
ai-rules-kit/
├── GEMINI.md                          # 主控 Gemini 全局规则（-> ~/.gemini/config/GEMINI.md）
├── CODEX.md                           # Codex 全局规则，独立可用（-> ~/.codex/AGENTS.md）
├── skills/
│   └── claude-advisor/
│       └── SKILL.md                   # AGY Skill：基于 swarm 的 Claude 盲评架构/文案顾问
├── bin/
│   ├── codex-worker                   # Codex 后台开发脚本（自动注入工人边界，固定 gpt-6.2-astra，默认 high，支持 --effort xhigh）
│   └── codex-review                   # 推送 CI 前只读审查脚本（自动注入审查标准，固定 gpt-6.2-sol high）
├── tests/
│   └── test_codex_wrappers.sh         # 包装脚本回归测试（档位透传、沙盒顺序与参数终止符）
├── install.sh                         # 一键软链脚本（自动备份旧文件，支持 --dry-run）
└── README.md                          # 本说明
```

## 默认模型档位分工

| 环节 | 命令 / 机制 | 模型与推理档位 | 权限边界 |
| :--- | :--- | :--- | :--- |
| 主控总管 | AGY 主对话 | Gemini（如 Gemini 4 Neon） | 全流程统筹、前端、验收、提交推送 |
| 架构 / 文案顾问 | AGY `swarm`（`claude-advisor`） | `claude-opus-5-5-high` / `claude-sonnet-5-5-high` | 只读、零上下文独立盲评 |
| 后台模块开发 | `codex-worker` | `gpt-6.2-astra`（默认 `high`，高难任务 `--effort xhigh`） | `--sandbox workspace-write`，限定目录 |
| 推送 CI 前审查 | `codex-review` | `gpt-6.2-sol` (`high`) | `--sandbox read-only`，默认 2 轮、按改动规模最多 5 轮；`BLOCK` 修复后须复审 `PASS` 或人工核对才可推送 |

> **额度不足兜底**：无论是内置 Claude 顾问还是 Codex（开发或推送前审查），一旦额度不足或不可用，均不切换其他替补模型，直接回退由主控 Gemini 独立完成并在汇报时一句话说明。

## 快速启用步骤

### 1. 先审阅并根据个人习惯微调规则
打开 `GEMINI.md`，重点检查 **「先问清单」** 是否符合你的心理红线（例如是否允许自动 `git push` 或部署测试环境）。

### 2. 预览并执行软链安装
在终端运行：

```bash
cd /Users/wayne/Code/ai-rules-kit
./install.sh --dry-run   # 先预览将要创建的软链
./install.sh             # 正式安装（已有旧文件会自动备份为 .bak）
```

> 建议把本目录设为独立 Git 仓库（或移到你自己的 `~/dotfiles/ai-rules-kit` 后再运行 `./install.sh`），以后每次规则演进都有提交记录。

### 3. 安装并登录 Codex CLI（用于后台开发与推送前审查）
如果你要启用 Codex 后台工人和推送前审查：

```bash
npm i -g @openai/codex
codex login
```

开发默认使用 `gpt-6.2-astra`（默认 `high`，高难度任务可通过 `--effort xhigh` 升级），推送前审查默认固定为 `gpt-6.2-sol`（`high`）。若将来需调整模型名，可直接修改 [bin/codex-worker](bin/codex-worker) 和 [bin/codex-review](bin/codex-review) 顶部默认值，或通过环境变量 `CODEX_WORKER_MODEL` / `CODEX_WORKER_EFFORT` / `CODEX_REVIEW_MODEL` 覆盖。

### 4. 在 Antigravity 设置里让日常体验更顺滑
* **Claude 顾问**：无需额外配置。新开对话后，当你让 Gemini 做大方案或架构设计时，它会自动按 `claude-advisor` Skill 拉起 AGY 内置的 `claude-opus-5-5-high` / `claude-sonnet-5-5-high` 做零上下文盲评。
* **Codex 工人与审查**：因为 Codex 需要联网调用模型 API，首次在 AGY 中触发 `codex-worker` 或 `codex-review` 时会请求沙盒外执行权限；允许前缀放行后，后续派活与推送前审查会非常流畅。

## 验证是否生效（新开一个 AGY 对话测试）

1. **验证规则与 Claude 盲评**：
   > 「我想给项目设计一套实时指标统计与异步导出方案，请按规范给我出方案。」
   观察 Gemini 是否并行拉起 `claude-advisor`（`claude-opus-5-5-high`）独立出方案，并在核实代码后按「一致结论 / 采纳 / 未采纳 / 需拍板」四段汇报。
2. **验证 Codex 开发与推送 CI 前审查**：
   > 「把 `src/etl/aggregator.py` 的核心聚合算法重写以优化内存占用，接口保持不变，完成后准备推送 CI。」
   观察 Gemini 是否定好边界并用 `codex-worker`（`gpt-6.2-astra`，按难度选 `high` 或 `--effort xhigh`）后台实现、自己跑测试后，在推送前自动调用 `codex-review`（`gpt-6.2-sol high`）只读审查；无严重问题直接放行，出现 `BLOCK` 则修复后必须复审 `PASS` 或拆出交人工核对才可推送（默认最多 2 轮，大改动按规模放宽到最多 5 轮）。
