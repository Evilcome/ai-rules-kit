#!/usr/bin/env bash
# ai-rules-kit 安装项单一事实来源（被 install.sh 与 uninstall.sh 共用，兼容 macOS Bash 3.2）。
# 调用方需先定义 KIT_DIR（本仓库物理路径）与 CODEX_HOME_DIR。

ai_rules_kit_strip_trailing_slashes() {
  local p="$1"
  while [[ "$p" != "/" && "$p" == */ ]]; do
    p="${p%/}"
  done
  printf '%s\n' "$p"
}

# 解析路径的物理位置，允许末段或多段目标不存在（用于识别指向本仓库的悬空软链）。
# 若遇到软链环或未解析末段包含 '.' / '..' / 非目录中间节点，则安全失败返回 1。
ai_rules_kit_resolve_path() {
  local p
  p="$(ai_rules_kit_strip_trailing_slashes "$1")"
  local depth=0
  local dir target

  while [[ -L "$p" ]]; do
    depth=$((depth + 1))
    if [[ "$depth" -gt 40 ]]; then
      return 1
    fi
    dir="$(CDPATH='' cd -P -- "$(dirname -- "$p")" 2>/dev/null && pwd -P)" || return 1
    target="$(readlink "$p")" || return 1
    if [[ -z "$target" ]]; then
      return 1
    fi
    if [[ "$target" == /* ]]; then
      p="$target"
    else
      p="${dir}/${target}"
    fi
    p="$(ai_rules_kit_strip_trailing_slashes "$p")"
  done

  if [[ -d "$p" ]]; then
    CDPATH='' cd -P -- "$p" 2>/dev/null && pwd -P
    return $?
  fi

  local cur="$p"
  local suffix=""
  local base parent

  while [[ ! -d "$cur" ]]; do
    # 存在但不是目录（如普通文件或未解出的节点）却作为父路径继续向上时，只在首次剥离末段（即 $cur == $p）合法
    if [[ "$cur" != "$p" && ( -e "$cur" || -L "$cur" ) ]]; then
      return 1
    fi
    base="$(basename -- "$cur")"
    if [[ -z "$base" || "$base" == "." || "$base" == ".." || "$base" == "/" ]]; then
      return 1
    fi
    if [[ -n "$suffix" ]]; then
      suffix="${base}/${suffix}"
    else
      suffix="$base"
    fi
    parent="$(dirname -- "$cur")"
    if [[ "$parent" == "$cur" ]]; then
      return 1
    fi
    cur="$parent"
  done

  local resolved_dir
  resolved_dir="$(CDPATH='' cd -P -- "$cur" 2>/dev/null && pwd -P)" || return 1
  if [[ -z "$suffix" ]]; then
    printf '%s\n' "$resolved_dir"
  elif [[ "$resolved_dir" == "/" ]]; then
    printf '/%s\n' "$suffix"
  else
    printf '%s/%s\n' "$resolved_dir" "$suffix"
  fi
}

ai_rules_kit_is_kit_symlink() {
  local src="$1"
  local dst="$2"
  local current_target normalized_src resolved_dst resolved_src

  [[ -L "$dst" ]] || return 1

  current_target="$(readlink "$dst")" || return 1
  current_target="$(ai_rules_kit_strip_trailing_slashes "$current_target")"
  normalized_src="$(ai_rules_kit_strip_trailing_slashes "$src")"
  if [[ "$current_target" == "$normalized_src" ]]; then
    return 0
  fi

  resolved_dst="$(ai_rules_kit_resolve_path "$dst")" || return 1
  resolved_src="$(ai_rules_kit_resolve_path "$src")" || resolved_src="$normalized_src"
  [[ "$resolved_dst" == "$resolved_src" ]]
}

ai_rules_kit_is_kit_repo_symlink() {
  local dst="$1"
  local resolved_dst kit_root

  [[ -L "$dst" ]] || return 1

  resolved_dst="$(ai_rules_kit_resolve_path "$dst")" || return 1
  kit_root="$(ai_rules_kit_resolve_path "$KIT_DIR")" || kit_root="$(ai_rules_kit_strip_trailing_slashes "$KIT_DIR")"
  [[ "$resolved_dst" == "$kit_root" || "$resolved_dst" == "${kit_root}/"* ]]
}

ai_rules_kit_is_kit_skill_symlink() {
  local dst="$1"
  local resolved_dst skills_root

  [[ -L "$dst" ]] || return 1

  resolved_dst="$(ai_rules_kit_resolve_path "$dst")" || return 1
  skills_root="$(ai_rules_kit_resolve_path "$KIT_DIR/skills")" || skills_root="$KIT_DIR/skills"
  [[ "$resolved_dst" == "${skills_root}/"* ]]
}

ai_rules_kit_for_each_link() {
  local callback="$1"
  local skill_dir skill_name
  local skill_dirs=()
  local nullglob_was_set=0

  # 1. Antigravity 主控全局规则
  "$callback" "$KIT_DIR/GEMINI.md" "$HOME/.gemini/config/GEMINI.md"

  # 2. Antigravity Skill（自动遍历本仓库 skills/ 下所有含 SKILL.md 的目录）
  if shopt -q nullglob; then
    nullglob_was_set=1
  else
    shopt -s nullglob
  fi
  for skill_dir in "$KIT_DIR/skills/"*; do
    if [[ -d "$skill_dir" && -f "$skill_dir/SKILL.md" ]]; then
      skill_dirs+=("$skill_dir")
    fi
  done
  if [[ "$nullglob_was_set" -eq 0 ]]; then
    shopt -u nullglob
  fi

  if [[ ${#skill_dirs[@]} -gt 0 ]]; then
    for skill_dir in "${skill_dirs[@]}"; do
      skill_name="$(basename -- "$skill_dir")"
      "$callback" "$skill_dir" "$HOME/.gemini/config/skills/$skill_name"
    done
  fi

  # 3. Codex 全局规则与 OpenRouter 兜底 Profile（尊重自定义 CODEX_HOME）
  "$callback" "$KIT_DIR/CODEX.md" "${CODEX_HOME_DIR}/AGENTS.md"
  "$callback" "$KIT_DIR/codex/openrouter.config.toml" "${CODEX_HOME_DIR}/openrouter.config.toml"

  # 4. 安全包装命令（Codex 开发 / 推送前审查 / Claude OpenRouter 顾问兜底）
  "$callback" "$KIT_DIR/bin/codex-worker" "$HOME/.local/bin/codex-worker"
  "$callback" "$KIT_DIR/bin/codex-review" "$HOME/.local/bin/codex-review"
  "$callback" "$KIT_DIR/bin/claude-advisor-openrouter" "$HOME/.local/bin/claude-advisor-openrouter"
}
