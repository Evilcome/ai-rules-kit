#!/usr/bin/env bash
set -euo pipefail

# 将 ai-rules-kit 软链到 Antigravity、Codex 和本地命令目录。
# 默认自动备份已存在的同名文件，支持 --dry-run 预览。

DRY_RUN=0
if [[ "${1:-}" == "--dry-run" ]]; then
  DRY_RUN=1
elif [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
  echo "用法: $0 [--dry-run]"
  exit 0
elif [[ -n "${1:-}" ]]; then
  echo "用法: $0 [--dry-run]" >&2
  exit 2
fi

resolve_script_dir() {
  local src="$1"
  while [[ -L "$src" ]]; do
    local dir target
    dir="$(CDPATH='' cd -P -- "$(dirname -- "$src")" && pwd -P)"
    target="$(readlink "$src")"
    if [[ "$target" == /* ]]; then
      src="$target"
    else
      src="${dir}/${target}"
    fi
  done
  CDPATH='' cd -P -- "$(dirname -- "$src")" && pwd -P
}

KIT_DIR="$(resolve_script_dir "$0")"
CODEX_HOME_DIR="${CODEX_HOME:-$HOME/.codex}"
TIMESTAMP="$(date +%Y%m%d_%H%M%S)"

# shellcheck source=lib/install-manifest.sh
source "$KIT_DIR/lib/install-manifest.sh"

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
    if ai_rules_kit_is_kit_symlink "$src" "$dst"; then
      rm -- "$dst"
      ln -s "$src" "$dst"
      echo "已更新同仓链接: $dst -> $src"
      return 0
    fi
    mv -- "$dst" "${dst}.bak.${TIMESTAMP}"
    echo "已备份旧链接: ${dst}.bak.${TIMESTAMP}"
  elif [[ -e "$dst" ]]; then
    mv -- "$dst" "${dst}.bak.${TIMESTAMP}"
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

ai_rules_kit_for_each_link link_item

if [[ "$DRY_RUN" -eq 0 ]]; then
  echo ""
  echo "安装完成。"
  if [[ ":$PATH:" != *":$HOME/.local/bin:"* ]]; then
    echo "提示: ~/.local/bin 尚未加入 PATH，请在 ~/.zshrc 中添加:"
    echo '  export PATH="$HOME/.local/bin:$PATH"'
  fi
fi
