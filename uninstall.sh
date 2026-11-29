#!/usr/bin/env bash
set -euo pipefail

# 移除 ai-rules-kit 通过 install.sh 创建的软链与同仓历史备份软链，恢复 Antigravity / Codex / 本地命令默认行为。
# 仅删除指向当前仓库的软链（含同仓 .bak 软链及本仓安装的 Skill 软链），不触碰用户自有文件、真实用户备份或指向其他位置的软链。
# 支持 --dry-run 预览与 --restore-backup 恢复安装前的最新用户原文件备份。

usage() {
  cat <<EOF
用法: $0 [--dry-run] [--restore-backup]

选项:
  --dry-run         仅预览将要执行的操作，不修改文件系统
  --restore-backup  移除软链后（或目标不存在时），恢复 install.sh 生成的最新用户原文件 .bak 备份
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

KIT_DIR="$(resolve_script_dir "$0")"
CODEX_HOME_DIR="${CODEX_HOME:-$HOME/.codex}"

# shellcheck source=lib/install-manifest.sh
source "$KIT_DIR/lib/install-manifest.sh"

REMOVED_COUNT=0
RESTORED_COUNT=0
SKIPPED_COUNT=0
PRECLASSIFIED_KIT_LINKS=()
HANDLED_PATHS=()
FOUND_BACKUPS=()
REMAINING_SKILL_BACKUPS=()

is_preclassified_kit_link() {
  local target="$1"
  local item
  if [[ ${#PRECLASSIFIED_KIT_LINKS[@]} -gt 0 ]]; then
    for item in "${PRECLASSIFIED_KIT_LINKS[@]}"; do
      if [[ "$item" == "$target" ]]; then
        return 0
      fi
    done
  fi
  return 1
}

record_if_kit_repo_symlink() {
  local path="$1"
  if [[ -L "$path" ]] && ! is_preclassified_kit_link "$path" && ai_rules_kit_is_kit_repo_symlink "$path"; then
    PRECLASSIFIED_KIT_LINKS+=("$path")
  fi
}

preclassify_backups() {
  local dst="$1"
  local candidate
  local candidates=()
  local nullglob_was_set=0

  if shopt -q nullglob; then
    nullglob_was_set=1
  else
    shopt -s nullglob
  fi
  for candidate in "${dst}.bak."[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]_[0-9][0-9][0-9][0-9][0-9][0-9]; do
    candidates+=("$candidate")
  done
  if [[ "$nullglob_was_set" -eq 0 ]]; then
    shopt -u nullglob
  fi

  if [[ ${#candidates[@]} -gt 0 ]]; then
    for candidate in "${candidates[@]}"; do
      record_if_kit_repo_symlink "$candidate"
    done
  fi
}

preclassify_manifest_item() {
  local _src="$1"
  local dst="$2"
  record_if_kit_repo_symlink "$dst"
  preclassify_backups "$dst"
}

preclassify_extra_kit_skills() {
  local skills_dir="$1"
  local entry
  local entries=()
  local nullglob_was_set=0

  [[ -d "$skills_dir" ]] || return 0

  if shopt -q nullglob; then
    nullglob_was_set=1
  else
    shopt -s nullglob
  fi
  for entry in "$skills_dir/"*; do
    entries+=("$entry")
  done
  if [[ "$nullglob_was_set" -eq 0 ]]; then
    shopt -u nullglob
  fi

  if [[ ${#entries[@]} -gt 0 ]]; then
    for entry in "${entries[@]}"; do
      if [[ -L "$entry" ]] && ! is_preclassified_kit_link "$entry" && ai_rules_kit_is_kit_skill_symlink "$entry"; then
        PRECLASSIFIED_KIT_LINKS+=("$entry")
      fi
    done
  fi
}

mark_handled() {
  HANDLED_PATHS+=("$1")
}

is_handled() {
  local target="$1"
  local item
  if [[ ${#HANDLED_PATHS[@]} -gt 0 ]]; then
    for item in "${HANDLED_PATHS[@]}"; do
      if [[ "$item" == "$target" ]]; then
        return 0
      fi
    done
  fi
  return 1
}

remove_kit_symlink() {
  local path="$1"
  local label="$2"
  local current_target
  current_target="$(readlink "$path")"
  mark_handled "$path"

  if [[ "$DRY_RUN" -eq 1 ]]; then
    echo "[dry-run] 移除${label}: $path -> $current_target"
  else
    rm -- "$path"
    echo "已移除${label}: $path -> $current_target"
  fi
  REMOVED_COUNT=$((REMOVED_COUNT + 1))
}

cleanup_kit_backups() {
  local dst="$1"
  local candidate
  local candidates=()
  local nullglob_was_set=0

  if shopt -q nullglob; then
    nullglob_was_set=1
  else
    shopt -s nullglob
  fi
  for candidate in "${dst}.bak."[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]_[0-9][0-9][0-9][0-9][0-9][0-9]; do
    candidates+=("$candidate")
  done
  if [[ "$nullglob_was_set" -eq 0 ]]; then
    shopt -u nullglob
  fi

  if [[ ${#candidates[@]} -gt 0 ]]; then
    for candidate in "${candidates[@]}"; do
      if is_handled "$candidate"; then
        continue
      fi
      if [[ -L "$candidate" ]] && is_preclassified_kit_link "$candidate"; then
        remove_kit_symlink "$candidate" "同仓备份软链"
      fi
    done
  fi
}

find_latest_backup() {
  local dst="$1"
  local latest=""
  local candidate
  local nullglob_was_set=0

  if shopt -q nullglob; then
    nullglob_was_set=1
  else
    shopt -s nullglob
  fi

  for candidate in "${dst}.bak."[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]_[0-9][0-9][0-9][0-9][0-9][0-9]; do
    if is_handled "$candidate" || is_preclassified_kit_link "$candidate"; then
      continue
    fi
    if [[ -e "$candidate" || -L "$candidate" ]]; then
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
  local dst="$1"
  local excluded_backup="${2:-}"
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
    if is_handled "$candidate" || is_preclassified_kit_link "$candidate"; then
      continue
    fi
    if [[ -e "$candidate" || -L "$candidate" ]]; then
      if [[ "$RESTORE_BACKUP" -ne 1 ]]; then
        FOUND_BACKUPS+=("$candidate")
      fi
      if [[ "$dst" == "$HOME/.gemini/config/skills/"* ]]; then
        REMAINING_SKILL_BACKUPS+=("$candidate")
      fi
    fi
  done

  if [[ "$nullglob_was_set" -eq 0 ]]; then
    shopt -u nullglob
  fi
}

maybe_restore_backup() {
  local dst="$1"
  local latest_backup=""
  local restored_backup=""

  if [[ "$RESTORE_BACKUP" -eq 1 ]]; then
    latest_backup="$(find_latest_backup "$dst")"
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

  collect_backups_for_notice "$dst" "$restored_backup"
}

unlink_item() {
  local _src="$1"
  local dst="$2"

  if [[ ! -e "$dst" && ! -L "$dst" ]]; then
    echo "不存在，跳过: $dst"
    SKIPPED_COUNT=$((SKIPPED_COUNT + 1))
    cleanup_kit_backups "$dst"
    maybe_restore_backup "$dst"
    return 0
  fi

  if [[ -L "$dst" ]]; then
    local current_target
    current_target="$(readlink "$dst")"
    if is_preclassified_kit_link "$dst"; then
      remove_kit_symlink "$dst" "软链"
      cleanup_kit_backups "$dst"
      maybe_restore_backup "$dst"
      return 0
    fi

    if [[ ! -e "$dst" ]]; then
      echo "跳过（软链指向其他位置，悬空软链）: $dst -> $current_target"
    else
      echo "跳过（软链指向其他位置）: $dst -> $current_target"
    fi
    SKIPPED_COUNT=$((SKIPPED_COUNT + 1))
    cleanup_kit_backups "$dst"
    collect_backups_for_notice "$dst"
    return 0
  fi

  echo "跳过（非本套件软链，未删除）: $dst"
  SKIPPED_COUNT=$((SKIPPED_COUNT + 1))
  cleanup_kit_backups "$dst"
  collect_backups_for_notice "$dst"
}

cleanup_extra_kit_skills() {
  local skills_dir="$1"
  local entry
  local entries=()
  local nullglob_was_set=0

  [[ -d "$skills_dir" ]] || return 0

  if shopt -q nullglob; then
    nullglob_was_set=1
  else
    shopt -s nullglob
  fi
  for entry in "$skills_dir/"*; do
    entries+=("$entry")
  done
  if [[ "$nullglob_was_set" -eq 0 ]]; then
    shopt -u nullglob
  fi

  if [[ ${#entries[@]} -gt 0 ]]; then
    for entry in "${entries[@]}"; do
      if is_handled "$entry"; then
        continue
      fi
      if [[ -L "$entry" ]] && is_preclassified_kit_link "$entry"; then
        remove_kit_symlink "$entry" "本仓 Skill 软链"
      fi
    done
  fi
}

cleanup_optional_rule_link() {
  local dst="$1"

  if [[ -L "$dst" ]] && ! is_handled "$dst" && is_preclassified_kit_link "$dst"; then
    remove_kit_symlink "$dst" "软链"
  fi
  cleanup_kit_backups "$dst"
}

# 阶段一：在未修改文件系统前，统一判定全部归属当前仓库的软链（避免先删主软链导致链式软链失配或预览/执行不一致）
ai_rules_kit_for_each_link preclassify_manifest_item
preclassify_extra_kit_skills "$HOME/.gemini/config/skills"
preclassify_extra_kit_skills "${CODEX_HOME_DIR}/skills"
record_if_kit_repo_symlink "$HOME/.gemini/GEMINI.md"
preclassify_backups "$HOME/.gemini/GEMINI.md"
record_if_kit_repo_symlink "${CODEX_HOME_DIR}/CODEX.md"
preclassify_backups "${CODEX_HOME_DIR}/CODEX.md"

# 阶段二：按预判定清单执行移除与恢复
# 1. 移除安装清单中的全部同仓软链及同仓历史备份软链
ai_rules_kit_for_each_link unlink_item

# 2. 扫描全局 Skill 目录，清理其他由本仓库安装的 Skill 软链（含历史更名/删除、链式指向或非标准命名的同仓软链）
cleanup_extra_kit_skills "$HOME/.gemini/config/skills"
cleanup_extra_kit_skills "${CODEX_HOME_DIR}/skills"

# 3. 兼容清理可能手工链接在备用全局位置的同仓规则软链（不存在时静默跳过）
cleanup_optional_rule_link "$HOME/.gemini/GEMINI.md"
cleanup_optional_rule_link "${CODEX_HOME_DIR}/CODEX.md"

echo ""
if [[ "$DRY_RUN" -eq 1 ]]; then
  echo "[dry-run] 预览完成（计划移除 ${REMOVED_COUNT} 个软链，恢复 ${RESTORED_COUNT} 个备份，跳过 ${SKIPPED_COUNT} 项）。"
else
  echo "卸载完成（移除 ${REMOVED_COUNT} 个软链，恢复 ${RESTORED_COUNT} 个备份，跳过 ${SKIPPED_COUNT} 项）。"
fi

if [[ ${#FOUND_BACKUPS[@]} -gt 0 ]]; then
  echo ""
  echo "提示: 检测到 install.sh 留下的原文件历史备份（默认未自动恢复或删除）："
  for b in "${FOUND_BACKUPS[@]}"; do
    echo "  - $b"
  done
  echo "如需恢复安装前的最新原文件备份，可运行: $0 --restore-backup"
fi

if [[ ${#REMAINING_SKILL_BACKUPS[@]} -gt 0 ]]; then
  if [[ ${#FOUND_BACKUPS[@]} -eq 0 ]]; then
    echo ""
    echo "提示: 检测到残留的用户 Skill 历史备份："
    for b in "${REMAINING_SKILL_BACKUPS[@]}"; do
      echo "  - $b"
    done
  fi
  echo "注意: Antigravity 仍会扫描 ~/.gemini/config/skills/ 下的备份目录；如需彻底停用旧 Skill，请手动移除或移走对应 .bak 备份。"
fi

KEY_FILE="${OPENROUTER_API_KEY_FILE:-$HOME/.config/ai-rules-kit/openrouter.key}"
if [[ -e "$KEY_FILE" || -L "$KEY_FILE" ]]; then
  echo ""
  echo "提示: 已保留用户密钥文件（未删除）: $KEY_FILE"
fi
