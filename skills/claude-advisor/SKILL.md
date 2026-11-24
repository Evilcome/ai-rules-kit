---
name: claude-advisor
description: >-
  Use this skill when the user requests a major architecture design, complex
  refactoring plan, critical data-modeling methodology, or key UI copy/UX
  review where an independent second opinion from Antigravity's built-in Claude
  model via swarm improves decision quality. Do not use for small bug fixes,
  routine CRUD, or trivial wording tweaks.
---

# Claude 独立顾问协作规范（基于 AGY Swarm）

本 Skill 用于在 Antigravity 中以**零锚定偏差**的方式，调用内置 Claude 模型担任架构顾问或交互文案顾问，由主控 Gemini 核实事实后向用户呈报最终方案。

## 模型选型与配额纪律

- **架构设计 / 大方案盲评 / 复杂数据建模 / 疑难根因复核**：使用 `claude-opus-5-5-high`。
- **关键页面文案与交互评审 / 中等方案快速二审**：使用 `claude-sonnet-5-5-high`。
- 小事、普通功能开发、几字微调不触发本 Skill，直接由主控 Gemini 独立完成。
- **额度不足兜底（三层降级）**：
  - 派活前可先查看 `swarm(action="models")` 剩余额度；若内置 Claude 额度耗尽、触发限流或报错，**不反复重试**。
  - **高价值场景**（大方案/架构盲评、高风险重构、复杂数据建模、关键页面交互文案评审）且本机已配置带服务端预算硬顶（Credit Limit）的 OpenRouter 专用 Key 时，自动切换本机 `claude-advisor-openrouter` 包装脚本完成同等只读、零上下文盲评（脚本在调用前自动通过 OpenRouter `/api/v1/key` 核验服务端限额，未设硬顶将直接阻止）：
    - 模式一：`claude-advisor-openrouter --tier opus <工作目录> "<brief>"`（默认 `anthropic/claude-opus-5.5` + `high`）
    - 模式二：`claude-advisor-openrouter --tier sonnet <工作目录> "<brief>"`（默认 `anthropic/claude-sonnet-5.5` + `high`）
  - **常规/中小任务**或未配置专用 Key / OpenRouter 亦不可用时，不切换其他替补模型，直接跳过盲评由主控 Gemini 独立完成。
  - 无论走 OpenRouter 兜底还是主控独立完成，均在最终汇报里用一句话说明本次实际通道。

## 模式一：大方案并行盲评（架构 / 重构 / 数据研究方案）

1. **并行独立构思**：
   - 你自己开始起草方案的同时，立刻调用 `swarm` 拉起 Claude 顾问并行独立思考：
     - `action`: `"add"`
     - `name`: `"claude-advisor"`
     - `model`: `"claude-opus-5-5-high"`
     - `workspace`: `"inherit"`（只读当前代码库，不新建改动分支）
     - **严禁传 `fork`**（必须让 Claude 零上下文启动，看不到你的草稿和倾向）。
2. **编写 `brief` 的铁律**：
   - 只提供：**用户的原始需求**、**必要的业务/数据背景**、**相关代码或数据目录路径**、**明确约束条件**。
   - **禁止**放进你自己的初步思路、候选方案或偏好暗示。
   - 在 `brief` 中明确要求 Claude：
     1. 只读代码/数据，**不要修改任何文件**；
     2. 独立给出推荐方案、备选方案对比、潜在风险与边界条件；
     3. 每条关键判断必须标明是「代码/数据实证」还是「推测/假设」。
3. **事实核查与合并输出**：
   - 收到 Claude 回复后，先独立核实所有分歧点，以及它标注为「推测」的内容——**以代码、真实运行结果和线上/原始数据为准**。
   - 合并为一份简洁方案交给用户，清晰包含四部分：
     - **一致结论**：两份方案共同认可的核心设计；
     - **采纳 Claude 的点**：采纳了哪些建议及收益；
     - **未采纳 Claude 的点**：为什么不采纳（附核实后的事实依据）；
     - **需用户拍板的取舍**：两边都有道理、涉及业务权衡的点，列出选项、后果与你的推荐。
4. **收尾清理**：
   - 方案敲定且不再需要追问时，调用 `swarm(action="kill", name="claude-advisor")` 结束该顾问。

## 模式二：页面文案与交互顾问（Web 全栈）

1. 先由主控 Gemini 完成页面的第一版实现与文案，并在本地确认基础功能可用。
2. 当页面面向终端用户且涉及关键转化、配置或复杂状态反馈时，拉起 `claude-sonnet-5-5-high`（`workspace: "inherit"`，不传 `fork`）：
   - 在 `brief` 里写清：这一页给谁用、用户要完成什么目标、相关组件文件路径、当前的文案与交互流程。
   - 要求它以**不懂技术的真实用户视角**审阅：找出晦涩术语、多余提示、易误解状态和冗长流程，给出精简改写建议，**不要直接改文件**。
3. 收到建议后，对照真实代码逻辑核实每处改动不会曲解功能，择优采纳落地，然后 `swarm kill` 清理。

## `brief` 参考模板

```text
请以独立架构顾问身份，只读检查当前工作区并给出你的方案（不要修改任何文件）。

【用户原始需求】
<贴入用户原话>

【背景与范围】
- 相关目录/文件：<列出关键路径>
- 现有约束：<技术栈、性能/成本/时间边界>

【输出要求】
1. 给出你推荐的架构/实现方案，说明核心模块划分、数据流与关键取舍。
2. 指出你发现的隐蔽风险、边界条件或最容易踩坑的地方。
3. 凡未在代码或数据中直接证实的判断，请显式标注「推测」。
```
