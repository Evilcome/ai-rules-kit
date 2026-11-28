#!/usr/bin/env bash
set -euo pipefail

# 移除 ai-rules-kit 通过 install.sh 创建的软链，恢复 Antigravity / Codex / 本地命令默认行为。
# 仅删除指向当前仓库的软链，不触碰用户自有文件或指向其他位置的软链。
# 支持 --dry-run 预览与 --restore-backup 恢复安装前的最新 .bak 备份。

usage() {
  cat <<EOF
用法: $0 [--dry-run] [--restore-backup]

选项:
  --dry-run         仅预览将要执行的操作，不修改文件系统
  --restore-backup  移除软链后（或目标不存在时），恢复 install.sh 生成的最新 .bak 备份
  -h, --help        显示本帮助信息
EOF
}

DRY_RUN=0
RESTORE_BACKUP=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --dry-run)
      DRY_RUN=1
      shift
      ;;
    --restore-backup)
      RESTORE_BACKUP=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "错误: 未知参数 '$1'" >&2
      usage >&2
      exit 2
      ;;
  esac
done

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

resolve_existing_path() {
  local p="$1"
  local depth=0
  local dir base target

  while [[ -L "$p" ]]; do
    depth=$((depth + 1))
    if [[ "$depth" -gt 40 ]]; then
      return 1
    fi
    dir="$(CDPATH='' cd -P -- "$(dirname -- "$p")" 2>/dev/null && pwd -P)" || return 1
    target="$(readlink "$p")" || return 1
    if [[ "$target" == /* ]]; then
      p="$target"
    else
      p="${dir}/${target}"
    fi
  done

  if [[ -d "$p" ]]; then
    CDPATH='' cd -P -- "$p" 2>/dev/null && pwd -P
  elif [[ -e "$p" ]]; then
    dir="$(CDPATH='' cd -P -- "$(dirname -- "$p")" 2>/dev/null && pwd -P)" || return 1
    base="$(basename -- "$p")"
    if [[ "$dir" == "/" ]]; then
      printf '/%s\n' "$base"
    else
      printf '%s/%s\n' "$dir" "$base"
    fi
  else
    return 1
  fi
}

is_kit_symlink() {
  local src="$1"
  local dst="$2"
  local current_target resolved_dst resolved_src

  [[ -L "$dst" ]] || return 1

  current_target="$(readlink "$dst")"
  if [[ "$current_target" == "$src" ]]; then
    return 0
  fi

  resolved_dst="$(resolve_existing_path "$dst")" || return 1
  resolved_src="$(resolve_existing_path "$src")" || resolved_src="$src"
  [[ "$resolved_dst" == "$resolved_src" ]]
}

find_latest_backup() {
  local src="$1"
  local dst="$2"
  local latest=""
  local candidate
  local nullglob_was_set=0

  if shopt -q nullglob; then
    nullglob_was_set=1
  else
    shopt -s nullglob
  fi

  for candidate in "${dst}.bak."[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]_[0-9][0-9][0-9][0-9][0-9][0-9]; do
    if [[ -e "$candidate" || -L "$candidate" ]]; then
      if is_kit_symlink "$src" "$candidate"; then
        continue
      fi
      latest="$candidate"
    fi
  done

  if [[ "$nullglob_was_set" -eq 0 ]]; then
    shopt -u nullglob
  fi

  if [[ -n "$latest" ]]; then
    printf '%s\n' "$latest"
  fi
}

collect_backups_for_notice() {
  local src="$1"
  local dst="$2"
  local excluded_backup="${3:-}"
  local candidate
  local nullglob_was_set=0

  if shopt -q nullglob; then
    nullglob_was_set=1
  else
    shopt -s nullglob
  fi

  for candidate in "${dst}.bak."[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]_[0-9][0-9][0-9][0-9][0-9][0-9]; do
    if [[ -n "$excluded_backup" && "$candidate" == "$excluded_backup" ]]; then
      continue
    fi
    if [[ -e "$candidate" || -L "$candidate" ]]; then
      if [[ "$RESTORE_BACKUP" -ne 1 ]]; then
        FOUND_BACKUPS+=("$candidate")
        if ! is_kit_symlink "$src" "$candidate"; then
          RESTORABLE_BACKUP_COUNT=$((RESTORABLE_BACKUP_COUNT + 1))
        fi
      fi
      if [[ "$dst" == "$HOME/.gemini/config/skills/claude-advisor" ]]; then
        REMAINING_SKILL_BACKUPS+=("$candidate")
      fi
    fi
  done

  if [[ "$nullglob_was_set" -eq 0 ]]; then
    shopt -u nullglob
  fi
}

KIT_DIR="$(resolve_script_dir "$0")"
CODEX_HOME_DIR="${CODEX_HOME:-$HOME/.codex}"

# shellcheck source=lib/install-manifest.sh
source "$KIT_DIR/lib/install-manifest.sh"

REMOVED_COUNT=0
RESTORED_COUNT=0
SKIPPED_COUNT=0
FOUND_BACKUPS=()
RESTORABLE_BACKUP_COUNT=0
REMAINING_SKILL_BACKUPS=()

maybe_restore_backup() {
  local src="$1"
  local dst="$2"
  local latest_backup=""
  local restored_backup=""

  if [[ "$RESTORE_BACKUP" -eq 1 ]]; then
    latest_backup="$(find_latest_backup "$src" "$dst")"
    if [[ -n "$latest_backup" ]]; then
      if [[ "$DRY_RUN" -eq 1 ]]; then
        echo "[dry-run] 恢复备份: $latest_backup -> $dst"
        RESTORED_COUNT=$((RESTORED_COUNT + 1))
        restored_backup="$latest_backup"
      elif [[ -e "$dst" || -L "$dst" ]]; then
        echo "跳过恢复（目标已存在）: $dst"
      else
        mv -- "$latest_backup" "$dst"
        echo "已恢复备份: $latest_backup -> $dst"
        RESTORED_COUNT=$((RESTORED_COUNT + 1))
        restored_backup="$latest_backup"
      fi
    fi
  fi

  collect_backups_for_notice "$src" "$dst" "$restored_backup"
}

unlink_item() {
  local src="$1"
  local dst="$2"

  if [[ ! -e "$dst" && ! -L "$dst" ]]; then
    echo "不存在，跳过: $dst"
    SKIPPED_COUNT=$((SKIPPED_COUNT + 1))
    maybe_restore_backup "$src" "$dst"
    return 0
  fi

  if [[ -L "$dst" ]]; then
    local current_target
    current_target="$(readlink "$dst")"
    if is_kit_symlink "$src" "$dst"; then
      if [[ "$DRY_RUN" -eq 1 ]]; then
        echo "[dry-run] 移除软链: $dst -> $current_target"
      else
        rm -- "$dst"
        echo "已移除软链: $dst -> $current_target"
      fi
      REMOVED_COUNT=$((REMOVED_COUNT + 1))
      maybe_restore_backup "$src" "$dst"
      return 0
    fi

    if [[ ! -e "$dst" ]]; then
      echo "跳过（软链指向其他位置，悬空软链）: $dst -> $current_target"
    else
      echo "跳过（软链指向其他位置）: $dst -> $current_target"
    fi
    SKIPPED_COUNT=$((SKIPPED_COUNT + 1))
    collect_backups_for_notice "$src" "$dst"
    return 0
  fi

  echo "跳过（非本套件软链，未删除）: $dst"
  SKIPPED_COUNT=$((SKIPPED_COUNT + 1))
  collect_backups_for_notice "$src" "$dst"
}

ai_rules_kit_for_each_link unlink_item

echo ""
if [[ "$DRY_RUN" -eq 1 ]]; then
  echo "[dry-run] 预览完成（计划移除 ${REMOVED_COUNT} 个软链，恢复 ${RESTORED_COUNT} 个备份，跳过 ${SKIPPED_COUNT} 项）。"
else
  echo "卸载完成（移除 ${REMOVED_COUNT} 个软链，恢复 ${RESTORED_COUNT} 个备份，跳过 ${SKIPPED_COUNT} 项）。"
fi

if [[ ${#FOUND_BACKUPS[@]} -gt 0 ]]; then
  echo ""
  echo "提示: 检测到 install.sh 留下的历史备份（默认未自动恢复或删除）："
  for b in "${FOUND_BACKUPS[@]}"; do
    echo "  - $b"
  done
  if [[ "$RESTORABLE_BACKUP_COUNT" -gt 0 ]]; then
    echo "如需恢复安装前的最新原文件备份，可运行: $0 --restore-backup"
  else
    echo "注: 以上历史备份均指向当前仓库，--restore-backup 会自动跳过；如需彻底清理请手动移除。"
  fi
fi

if [[ ${#REMAINING_SKILL_BACKUPS[@]} -gt 0 ]]; then
  if [[ ${#FOUND_BACKUPS[@]} -eq 0 ]]; then
    echo ""
    echo "提示: 检测到残留的 Claude Skill 历史备份："
    for b in "${REMAINING_SKILL_BACKUPS[@]}"; do
      echo "  - $b"
    done
  fi
  echo "注意: Antigravity 仍会扫描 ~/.gemini/config/skills/ 下的备份目录；如需彻底停用 claude-advisor Skill，请手动移除或移走对应 .bak 备份。"
fi

KEY_FILE="${OPENROUTER_API_KEY_FILE:-$HOME/.config/ai-rules-kit/openrouter.key}"
if [[ -e "$KEY_FILE" || -L "$KEY_FILE" ]]; then
  echo ""
  echo "提示: 已保留用户密钥文件（未删除）: $KEY_FILE"
fi
