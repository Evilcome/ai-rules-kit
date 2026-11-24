#!/usr/bin/env bash
set -euo pipefail

# 将 ai-rules-kit 软链到 Antigravity、Codex 和本地命令目录。
# 默认自动备份已存在的同名文件，支持 --dry-run 预览。

DRY_RUN=0
if [[ "${1:-}" == "--dry-run" ]]; then
  DRY_RUN=1
elif [[ -n "${1:-}" ]]; then
  echo "用法: $0 [--dry-run]" >&2
  exit 2
fi

KIT_DIR="$(CDPATH='' cd -P -- "$(dirname "$0")" && pwd -P)"
CODEX_HOME_DIR="${CODEX_HOME:-$HOME/.codex}"
TIMESTAMP="$(date +%Y%m%d_%H%M%S)"

link_item() {
  local src="$1"
  local dst="$2"
  local dst_dir
  dst_dir="$(dirname "$dst")"

  if [[ "$DRY_RUN" -eq 1 ]]; then
    echo "[dry-run] 链接: $dst -> $src"
    return 0
  fi

  mkdir -p "$dst_dir"

  if [[ -L "$dst" ]]; then
    local current_target
    current_target="$(readlink "$dst")"
    if [[ "$current_target" == "$src" ]]; then
      echo "已存在相同链接，跳过: $dst"
      return 0
    fi
    mv "$dst" "${dst}.bak.${TIMESTAMP}"
    echo "已备份旧链接: ${dst}.bak.${TIMESTAMP}"
  elif [[ -e "$dst" ]]; then
    mv "$dst" "${dst}.bak.${TIMESTAMP}"
    echo "已备份原文件: ${dst}.bak.${TIMESTAMP}"
  fi

  ln -s "$src" "$dst"
  echo "已链接: $dst -> $src"
}

if [[ "$DRY_RUN" -eq 0 ]]; then
  chmod +x \
    "$KIT_DIR/bin/codex-worker" \
    "$KIT_DIR/bin/codex-review" \
    "$KIT_DIR/bin/claude-advisor-openrouter"
fi

# 1. Antigravity 主控全局规则
link_item "$KIT_DIR/GEMINI.md" "$HOME/.gemini/config/GEMINI.md"

# 2. Antigravity 内置 Claude 架构顾问 Skill
link_item "$KIT_DIR/skills/claude-advisor" "$HOME/.gemini/config/skills/claude-advisor"

# 3. Codex 全局规则与 OpenRouter 兜底 Profile（尊重自定义 CODEX_HOME）
link_item "$KIT_DIR/CODEX.md" "${CODEX_HOME_DIR}/AGENTS.md"
link_item "$KIT_DIR/codex/openrouter.config.toml" "${CODEX_HOME_DIR}/openrouter.config.toml"

# 4. 安全包装命令（Codex 开发 / 推送前审查 / Claude OpenRouter 顾问兜底）
link_item "$KIT_DIR/bin/codex-worker" "$HOME/.local/bin/codex-worker"
link_item "$KIT_DIR/bin/codex-review" "$HOME/.local/bin/codex-review"
link_item "$KIT_DIR/bin/claude-advisor-openrouter" "$HOME/.local/bin/claude-advisor-openrouter"

if [[ "$DRY_RUN" -eq 0 ]]; then
  echo ""
  echo "安装完成。"
  if [[ ":$PATH:" != *":$HOME/.local/bin:"* ]]; then
    echo "提示: ~/.local/bin 尚未加入 PATH，请在 ~/.zshrc 中添加:"
    echo '  export PATH="$HOME/.local/bin:$PATH"'
  fi
fi
