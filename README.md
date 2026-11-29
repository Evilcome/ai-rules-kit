# AI 多模型协作套件（Gemini 主控 + AGY Claude 顾问 + Codex 工人）

本目录是「三模型协同工程规范」的单一事实来源（建议直接用 Git 管理版本），面向 **Web 全栈、后端与数据分析研究** 场景设计。

## 目录结构

```text
ai-rules-kit/
├── GEMINI.md                          # 主控 Gemini 全局规则（-> ~/.gemini/config/GEMINI.md）
├── CODEX.md                           # Codex 全局规则，独立可用（-> ~/.codex/AGENTS.md）
├── codex/
│   └── openrouter.config.toml         # Codex OpenRouter 兜底 Profile（-> ~/.codex/openrouter.config.toml，不含密钥并排除工具子进程环境变量）
├── lib/
│   ├── install-manifest.sh            # 安装与卸载共享的软链清单（单一事实来源）
│   └── openrouter-guard.sh            # 公共安全校验库（专用 Key 加载、服务端 Credit Limit 核验、Codex 会话 provider/cwd 校验）
├── skills/
│   └── claude-advisor/
│       └── SKILL.md                   # AGY Skill：基于 swarm 的 Claude 盲评顾问（含 OpenRouter 兜底规范）
├── bin/
│   ├── codex-worker                   # Codex 后台开发脚本（默认 gpt-6.2-astra，支持 --effort xhigh / --openrouter）
│   ├── codex-review                   # 推送 CI 前只读审查脚本（默认 gpt-6.2-sol high，支持 --openrouter）
│   └── claude-advisor-openrouter      # Claude 盲评 OpenRouter 兜底脚本（Claude Code CLI 只读模式，opus/sonnet 双档）
├── tests/
│   └── test_codex_wrappers.sh         # 包装脚本与安装/卸载回归测试（档位透传、OpenRouter 路由、只读约束、参数注入防护与软链安装/卸载）
├── install.sh                         # 一键软链脚本（自动备份旧文件，支持 --dry-run）
├── uninstall.sh                       # 一键卸载脚本（移除本套件创建的软链并恢复默认行为，支持 --dry-run / --restore-backup）
└── README.md                          # 本说明
```

## 默认模型档位分工

| 环节 | 默认命令 / 机制 | 原厂模型与档位 | OpenRouter 兜底（高价值场景） | 权限边界 |
| :--- | :--- | :--- | :--- | :--- |
| 主控总管 | AGY 主对话 | Gemini（如 Gemini 4 Neon） | — | 全流程统筹、前端、验收、提交推送 |
| 架构 / 文案顾问 | AGY `swarm`（`claude-advisor`） | `claude-opus-5-5-high` / `claude-sonnet-5-5-high` | `claude-advisor-openrouter`：`anthropic/claude-opus-5.5` / `anthropic/claude-sonnet-5.5` (`high`) | 只读、零上下文独立盲评 |
| 后台模块开发 | `codex-worker` | `gpt-6.2-astra`（默认 `high`，高难 `--effort xhigh`） | `codex-worker --openrouter`：`openai/gpt-6.2-astra` | `--sandbox workspace-write`，限定目录 |
| 推送 CI 前审查 | `codex-review` | `gpt-6.2-sol` (`high`) | `codex-review --openrouter`：`openai/gpt-6.2-sol` | `--sandbox read-only`，默认 2 轮、最多 3 轮；仅真实可触发缺陷判 `BLOCK`，修复后须复审 `PASS` 或人工核对才可推送 |

> **三层降级兜底**：常规/中小任务原额度不足时直接回退由主控 Gemini 独立完成（零额外费用）；高价值/高风险场景（大方案盲评、疑难复杂任务、核心/大改动推送前异构审查）在已配置带服务端预算硬顶（Credit Limit）的 OpenRouter 专用 Key 时，自动切换 OpenRouter 兜底并在汇报里一句话说明；若仍不可用则由主控独立完成。所有 OpenRouter 入口均会在调用前自动查询 `/api/v1/key` 核验服务端 Credit Limit 存在且余额 > 0，未设硬顶将直接拦截。复审禁止 `--resume last` 与跨 provider 续接，切换 provider 时必须重新发起完整审查。

## 快速启用步骤

### 1. 先审阅并根据个人习惯微调规则
打开 `GEMINI.md`，重点检查 **「先问清单」** 是否符合你的心理红线（例如是否允许自动 `git push` 或部署测试环境）。

### 2. 预览并执行软链安装
在终端运行：

```bash
git clone https://github.com/Evilcome/ai-rules-kit.git
cd ai-rules-kit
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

### 4. 配置 OpenRouter 兜底通道（可选）
最低环境要求：Codex CLI `>= 0.171.0`，Claude Code CLI `>= 2.1.259`（支持 `--permission-prompts`），以及用于预算核验和会话校验的 `curl`、`python3`。

如果你希望在原厂/内置额度耗尽时，对高价值任务自动切到 OpenRouter 兜底：

1. 在 OpenRouter 控制台单独生成一把只给本机工具使用的 Key，**务必设置服务端 Credit Limit（如日顶 `$5` 或月顶 `$20`）**。包装脚本在每次调用前都会自动查询固定官方端点 `https://openrouter.ai/api/v1/key` 核验 `limit` 与 `limit_remaining` 均为有限正数，未设硬顶或无法确认余额时将直接拒绝。
2. 将 Key 写入**专用密钥文件** `~/.config/ai-rules-kit/openrouter.key`（推荐，避免在全局 shell 导出暴露给无关进程；切勿写入本仓库）：
   ```bash
   mkdir -p ~/.config/ai-rules-kit
   printf '%s\n' 'sk-or-v1-...' > ~/.config/ai-rules-kit/openrouter.key
   chmod 600 ~/.config/ai-rules-kit/openrouter.key
   ```
   > 包装脚本通过 CLI `-c` 规则在沙盒层禁止 Codex 工具读取 `~/.config/ai-rules-kit`（及自定义 `OPENROUTER_API_KEY_FILE`），并通过 `codex/openrouter.config.toml` 排除工具子进程环境变量 `OPENROUTER_API_KEY`（原厂模式则直接清除该变量）。若未建该文件，脚本仍兼容回退读取环境变量 `OPENROUTER_API_KEY`。
3. 安装 Claude Code CLI（用于 `claude-advisor-openrouter` 只读盲评兜底，其 `--max-budget-usd` 为客户端估算停止阈值，最终硬顶以 OpenRouter 服务端 Credit Limit 为准）：
   ```bash
   npm i -g @anthropic-ai/claude-code
   ```
4. 运行 `./install.sh` 后，`codex/openrouter.config.toml` 会软链至 `${CODEX_HOME:-~/.codex}/openrouter.config.toml`，`claude-advisor-openrouter` 会软链至 `~/.local/bin/claude-advisor-openrouter`。默认 OpenRouter 模型分别为 `openai/gpt-6.2-astra`、`openai/gpt-6.2-sol`、`anthropic/claude-opus-5.5`、`anthropic/claude-sonnet-5.5`，均可通过环境变量覆盖。

### 5. 在 Antigravity 设置里让日常体验更顺滑
* **Claude 顾问**：无需额外配置。新开对话后，当你让 Gemini 做大方案或架构设计时，它会自动按 `claude-advisor` Skill 拉起 AGY 内置的 `claude-opus-5-5-high` / `claude-sonnet-5-5-high` 做零上下文盲评；若内置额度不足且已配置带服务端限额的专用 Key，高价值场景自动切换 `claude-advisor-openrouter`。
* **Codex 工人与审查**：因为 Codex 需要联网调用模型 API，首次在 AGY 中触发 `codex-worker`、`codex-review` 或 `claude-advisor-openrouter` 时会请求沙盒外执行权限；允许前缀放行后，后续派活与推送前审查会非常流畅。

## 验证是否生效（新开一个 AGY 对话测试）

1. **验证规则与 Claude 盲评**：
   > 「我想给项目设计一套实时指标统计与异步导出方案，请按规范给我出方案。」
   观察 Gemini 是否并行拉起 `claude-advisor`（`claude-opus-5-5-high`）独立出方案，并在核实代码后按「一致结论 / 采纳 / 未采纳 / 需拍板」四段汇报。
2. **验证 Codex 开发与推送 CI 前审查**：
   > 「把 `src/etl/aggregator.py` 的核心聚合算法重写以优化内存占用，接口保持不变，完成后准备推送 CI。」
   观察 Gemini 是否定好边界并用 `codex-worker`（`gpt-6.2-astra`，按难度选 `high` 或 `--effort xhigh`）后台实现、自己跑测试后，在推送前自动调用 `codex-review`（`gpt-6.2-sol high`）只读审查；无严重问题直接放行，出现 `BLOCK` 则修复后必须复审 `PASS` 或拆出交人工核对才可推送（默认最多 2 轮，较大改动或高风险逻辑最多 3 轮）。

## 卸载与恢复默认行为

如需移除 `install.sh` 创建的全部软链，让 Antigravity、Codex 和本地命令恢复默认行为：

```bash
./uninstall.sh --dry-run         # 先预览将要移除的软链
./uninstall.sh                   # 移除指向当前仓库的软链与同仓 .bak 软链（保留用户自有文件与原文件备份）
./uninstall.sh --restore-backup  # 移除软链并恢复 install.sh 生成的最新用户原文件 .bak 备份
```

说明：
* 脚本会移除全部指向当前 `ai-rules-kit` 仓库的软链——包括全局规则（`~/.gemini/config/GEMINI.md`、`${CODEX_HOME:-~/.codex}/AGENTS.md`）、本仓安装的全部 Skill 软链（含 `~/.gemini/config/skills/` 与 `${CODEX_HOME:-~/.codex}/skills/` 下指向本仓 `skills/` 的软链与悬空软链）、命令脚本以及指向本仓的 `.bak.*` 历史备份软链；绝不删除用户自有文件、安装前的真实用户备份或指向其他位置的软链，同样尊重 `CODEX_HOME` 环境变量。
* 不会删除用户手工创建的密钥文件（`~/.config/ai-rules-kit/openrouter.key`）与 `~/.zshrc` 中的 `PATH` 配置；若存在安装前保留的**用户自有** Skill 备份目录（非指向本仓的软链），脚本会保留并提示手动移除或移走，避免 Antigravity 继续扫描加载旧 Skill。
