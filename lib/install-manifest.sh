#!/usr/bin/env bash
# ai-rules-kit 安装项单一事实来源（被 install.sh 与 uninstall.sh 共用，兼容 macOS Bash 3.2）。
# 调用方需先定义 KIT_DIR（本仓库物理路径）与 CODEX_HOME_DIR。

ai_rules_kit_for_each_link() {
  local callback="$1"

  # 1. Antigravity 主控全局规则
  "$callback" "$KIT_DIR/GEMINI.md" "$HOME/.gemini/config/GEMINI.md"

  # 2. Antigravity 内置 Claude 架构顾问 Skill
  "$callback" "$KIT_DIR/skills/claude-advisor" "$HOME/.gemini/config/skills/claude-advisor"

  # 3. Codex 全局规则与 OpenRouter 兜底 Profile（尊重自定义 CODEX_HOME）
  "$callback" "$KIT_DIR/CODEX.md" "${CODEX_HOME_DIR}/AGENTS.md"
  "$callback" "$KIT_DIR/codex/openrouter.config.toml" "${CODEX_HOME_DIR}/openrouter.config.toml"

  # 4. 安全包装命令（Codex 开发 / 推送前审查 / Claude OpenRouter 顾问兜底）
  "$callback" "$KIT_DIR/bin/codex-worker" "$HOME/.local/bin/codex-worker"
  "$callback" "$KIT_DIR/bin/codex-review" "$HOME/.local/bin/codex-review"
  "$callback" "$KIT_DIR/bin/claude-advisor-openrouter" "$HOME/.local/bin/claude-advisor-openrouter"
}
