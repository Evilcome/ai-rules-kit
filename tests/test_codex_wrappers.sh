#!/usr/bin/env bash
set -euo pipefail

# 回归测试：校验 codex-worker / codex-review / claude-advisor-openrouter / install.sh / uninstall.sh
# 覆盖：参数透传、-- 注入防护、OpenRouter 固定端点与有限正数 Credit Limit 校验、
# Codex CLI 最高优先级沙盒拒绝读取密钥与环境变量排除、Claude 全前缀 provider 隔离、
# 官方 app-server 会话校验、CDPATH 与软链+.. 物理路径解析、自定义 CODEX_HOME 安装。

unset CODEX_WORKER_MODEL CODEX_WORKER_OPENROUTER_MODEL CODEX_WORKER_EFFORT \
      CODEX_REVIEW_MODEL CODEX_REVIEW_OPENROUTER_MODEL CODEX_REVIEW_EFFORT \
      CODEX_OPENROUTER_PROFILE OPENROUTER_API_KEY OPENROUTER_API_KEY_FILE OPENROUTER_KEY_INFO_URL \
      CLAUDE_ADVISOR_OPUS_MODEL CLAUDE_ADVISOR_SONNET_MODEL CLAUDE_ADVISOR_MODEL \
      CLAUDE_ADVISOR_EFFORT CLAUDE_ADVISOR_MAX_BUDGET_USD OPENROUTER_ANTHROPIC_BASE_URL \
      CLAUDE_CODE_USE_BEDROCK CLAUDE_CODE_USE_VERTEX CLAUDE_CODE_USE_FOUNDRY \
      CLAUDE_CODE_USE_MANTLE CLAUDE_CODE_USE_ANTHROPIC_AWS CLAUDE_CODE_USE_ANTHROPIC_GOOGLE_CLOUD \
      ANTHROPIC_BASE_URL ANTHROPIC_MODEL ANTHROPIC_CUSTOM_HEADERS ANTHROPIC_API_KEY \
      VERTEX_PROJECT CLOUD_ML_REGION CDPATH

ROOT_DIR="$(CDPATH='' cd -P -- "$(dirname "$0")/.." && pwd -P)"
TMP_DIR="$(mktemp -d)"
TMP_DIR_REAL="$(CDPATH='' cd -P -- "$TMP_DIR" && pwd -P)"
MOCK_CODEX_HOME="$TMP_DIR_REAL/codex-home"
MOCK_THREADS_DIR="$MOCK_CODEX_HOME/mock-threads"
MOCK_KEY_FILE="$TMP_DIR_REAL/custom-secrets/openrouter.key"
MISSING_KEY_FILE="$TMP_DIR_REAL/nonexistent.key"
mkdir -p "$MOCK_THREADS_DIR" "$TMP_DIR_REAL/symlink-bin" "$TMP_DIR_REAL/custom-secrets" "$TMP_DIR_REAL/nested/target"
cp "$ROOT_DIR/codex/openrouter.config.toml" "$MOCK_CODEX_HOME/openrouter.config.toml"
printf 'sk-or-from-file\n' > "$MOCK_KEY_FILE"
ln -s "$TMP_DIR_REAL/nested/target" "$TMP_DIR_REAL/link"
trap 'rm -rf "$TMP_DIR"' EXIT

# 创建软链副本验证通过软链调用时能解析 lib/openrouter-guard.sh
ln -s "$ROOT_DIR/bin/codex-worker" "$TMP_DIR_REAL/symlink-bin/codex-worker"
ln -s "$ROOT_DIR/bin/codex-review" "$TMP_DIR_REAL/symlink-bin/codex-review"
ln -s "$ROOT_DIR/bin/claude-advisor-openrouter" "$TMP_DIR_REAL/symlink-bin/claude-advisor-openrouter"

# 注册模拟 app-server 会话记录
make_mock_thread() {
  local sid="$1"
  local provider="$2"
  local cwd="$3"
  python3 - "$MOCK_THREADS_DIR" "$sid" "$provider" "$cwd" <<'PY'
import hashlib, json, os, sys
d, sid, provider, cwd = sys.argv[1:5]
name = hashlib.sha256(sid.encode()).hexdigest() + ".json"
with open(os.path.join(d, name), "w", encoding="utf-8") as f:
    json.dump({"id": sid, "modelProvider": provider, "cwd": cwd}, f)
PY
}

make_mock_thread "sess-openai-1" "openai" "$ROOT_DIR"
make_mock_thread "--dangerously-bypass-approvals-and-sandbox" "openai" "$ROOT_DIR"
make_mock_thread "sess-or-1" "openrouter" "$ROOT_DIR"
make_mock_thread "sess-other-cwd" "openai" "/tmp"

cat > "$TMP_DIR_REAL/codex" <<'EOF'
#!/usr/bin/env bash
if [[ "${1:-}" == "app-server" ]]; then
  python3 -c '
import hashlib, json, os, sys
codex_home = sys.argv[1]
threads_dir = os.path.join(codex_home, "mock-threads")
batched = []
while True:
    line = sys.stdin.readline()
    if not line:
        break
    line = line.strip()
    if not line:
        continue
    msg = json.loads(line)
    method = msg.get("method")
    req_id = msg.get("id")
    if method == "initialize":
        batched.append(json.dumps({"id": req_id, "result": {"userAgent": "mock"}}))
    elif method == "thread/read":
        tid = (msg.get("params") or {}).get("threadId", "")
        fname = hashlib.sha256(tid.encode()).hexdigest() + ".json"
        path = os.path.join(threads_dir, fname)
        if os.path.isfile(path):
            with open(path, "r", encoding="utf-8") as f:
                thread = json.load(f)
            batched.append(json.dumps({"id": req_id, "result": {"thread": thread}}))
        else:
            batched.append(json.dumps({"id": req_id, "error": {"code": -32603, "message": "thread not found"}}))
        # 故意单次 write 合并输出两条 JSON-RPC 响应，验证 os.read 字节流解析不会被 readline 缓冲卡死
        os.write(1, ("\n".join(batched) + "\n").encode("utf-8"))
        batched.clear()
' "$CODEX_HOME"
  exit 0
fi
printf 'ENV:OPENROUTER_API_KEY=%s\n' "${OPENROUTER_API_KEY-<unset>}"
printf 'PWD=%s\n' "$(pwd -P)"
for arg in "$@"; do
  printf '%s\n' "$arg"
done
EOF
chmod +x "$TMP_DIR_REAL/codex"

cat > "$TMP_DIR_REAL/claude" <<'EOF'
#!/usr/bin/env bash
printf 'PWD=%s\n' "$(pwd -P)"
printf 'ENV:ANTHROPIC_BASE_URL=%s\n' "${ANTHROPIC_BASE_URL-<unset>}"
printf 'ENV:ANTHROPIC_AUTH_TOKEN=%s\n' "${ANTHROPIC_AUTH_TOKEN-<unset>}"
printf 'ENV:ANTHROPIC_API_KEY=%s\n' "${ANTHROPIC_API_KEY-<unset>}"
printf 'ENV:OPENROUTER_API_KEY=%s\n' "${OPENROUTER_API_KEY-<unset>}"
printf 'ENV:CLAUDE_CODE_USE_BEDROCK=%s\n' "${CLAUDE_CODE_USE_BEDROCK-<unset>}"
printf 'ENV:CLAUDE_CODE_USE_VERTEX=%s\n' "${CLAUDE_CODE_USE_VERTEX-<unset>}"
printf 'ENV:CLAUDE_CODE_USE_FOUNDRY=%s\n' "${CLAUDE_CODE_USE_FOUNDRY-<unset>}"
printf 'ENV:CLAUDE_CODE_USE_MANTLE=%s\n' "${CLAUDE_CODE_USE_MANTLE-<unset>}"
printf 'ENV:CLAUDE_CODE_USE_ANTHROPIC_AWS=%s\n' "${CLAUDE_CODE_USE_ANTHROPIC_AWS-<unset>}"
printf 'ENV:CLAUDE_CODE_USE_ANTHROPIC_GOOGLE_CLOUD=%s\n' "${CLAUDE_CODE_USE_ANTHROPIC_GOOGLE_CLOUD-<unset>}"
printf 'ENV:CLAUDE_CODE_USE_FUTURE_CLOUD=%s\n' "${CLAUDE_CODE_USE_FUTURE_CLOUD-<unset>}"
printf 'ENV:ANTHROPIC_MODEL=%s\n' "${ANTHROPIC_MODEL-<unset>}"
printf 'ENV:ANTHROPIC_CUSTOM_HEADERS=%s\n' "${ANTHROPIC_CUSTOM_HEADERS-<unset>}"
printf 'ENV:VERTEX_PROJECT=%s\n' "${VERTEX_PROJECT-<unset>}"
printf 'ENV:CLOUD_ML_REGION=%s\n' "${CLOUD_ML_REGION-<unset>}"
for arg in "$@"; do
  printf '%s\n' "$arg"
done
EOF
chmod +x "$TMP_DIR_REAL/claude"

cat > "$TMP_DIR_REAL/curl" <<'EOF'
#!/usr/bin/env bash
if [[ "${1:-}" != "--disable" ]]; then
  echo "curl missing --disable as first arg" >&2
  exit 99
fi
if [[ -n "${MOCK_CURL_URL_LOG:-}" ]]; then
  last_arg=""
  for a in "$@"; do
    last_arg="$a"
  done
  printf '%s\n' "$last_arg" > "$MOCK_CURL_URL_LOG"
fi
if [[ "${MOCK_CURL_FAIL:-0}" == "1" ]]; then
  exit 22
fi
cat >/dev/null
printf '%s\n' "${MOCK_OR_KEY_JSON:-{\"data\":{\"limit\":10,\"limit_remaining\":9.5}}}"
EOF
chmod +x "$TMP_DIR_REAL/curl"

assert_eq() {
  local label="$1"
  local actual="$2"
  local expected="$3"
  if [[ "$actual" != "$expected" ]]; then
    echo "FAIL [$label]: expected '$expected', got '$actual'" >&2
    exit 1
  fi
}

assert_line_present() {
  local label="$1"
  local output="$2"
  local target="$3"
  if ! printf '%s\n' "$output" | grep -Fx -- "$target" >/dev/null; then
    echo "FAIL [$label]: missing line '$target'" >&2
    exit 1
  fi
}

assert_line_absent() {
  local label="$1"
  local output="$2"
  local target="$3"
  if printf '%s\n' "$output" | grep -Fx -- "$target" >/dev/null; then
    echo "FAIL [$label]: unexpected line '$target'" >&2
    exit 1
  fi
}

assert_contains() {
  local label="$1"
  local output="$2"
  local substring="$3"
  if ! printf '%s\n' "$output" | grep -F -- "$substring" >/dev/null; then
    echo "FAIL [$label]: missing substring '$substring'" >&2
    exit 1
  fi
}

run_mock() {
  PATH="$TMP_DIR_REAL:$PATH" \
  CODEX_HOME="$MOCK_CODEX_HOME" \
  OPENROUTER_API_KEY_FILE="${OPENROUTER_API_KEY_FILE-$MISSING_KEY_FILE}" \
  "$@"
}

# 1. 语法检查与 OpenRouter Profile 子进程环境变量排除检查
bash -n "$ROOT_DIR/lib/install-manifest.sh"
bash -n "$ROOT_DIR/lib/openrouter-guard.sh"
bash -n "$ROOT_DIR/bin/codex-worker"
bash -n "$ROOT_DIR/bin/codex-review"
bash -n "$ROOT_DIR/bin/claude-advisor-openrouter"
bash -n "$ROOT_DIR/install.sh"
bash -n "$ROOT_DIR/uninstall.sh"

grep -Fx -- '[shell_environment_policy]' "$ROOT_DIR/codex/openrouter.config.toml" >/dev/null
grep -Fx -- 'exclude = ["OPENROUTER_API_KEY"]' "$ROOT_DIR/codex/openrouter.config.toml" >/dev/null

# 2. codex-worker 原厂模式：CLI 权限边界、--effort 透传、清除父环境 OPENROUTER_API_KEY
out="$(OPENROUTER_API_KEY="sk-or-must-not-leak" run_mock "$ROOT_DIR/bin/codex-worker" "$ROOT_DIR" "task-default")"
assert_line_present "worker strips openrouter key in openai mode" "$out" "ENV:OPENROUTER_API_KEY=<unset>"
assert_line_present "worker sets default_permissions" "$out" 'default_permissions="ai_rules_kit_guard"'
assert_line_present "worker default extends :workspace" "$out" 'permissions.ai_rules_kit_guard.extends=":workspace"'
assert_contains "worker denies default key dir" "$out" "$HOME/.config/ai-rules-kit"
assert_line_present "worker default effort" "$out" "model_reasoning_effort=high"
assert_line_present "worker exec terminator" "$out" "--"

out="$(run_mock "$ROOT_DIR/bin/codex-worker" --readonly --effort xhigh "$ROOT_DIR" "task-xhigh")"
assert_line_present "worker --readonly extends :read-only" "$out" 'permissions.ai_rules_kit_guard.extends=":read-only"'
assert_line_present "worker --effort xhigh" "$out" "model_reasoning_effort=xhigh"

out="$(CODEX_WORKER_EFFORT=max run_mock "$ROOT_DIR/bin/codex-worker" "$ROOT_DIR" "task-max")"
assert_line_present "worker env max passthrough" "$out" "model_reasoning_effort=max"

out="$(CODEX_WORKER_EFFORT=ultra run_mock "$ROOT_DIR/bin/codex-worker" "$ROOT_DIR" "task-ultra")"
assert_line_present "worker env ultra passthrough" "$out" "model_reasoning_effort=ultra"

# 3. --effort 缺值、空值或误跟选项必须报错退出 2
for bad_case in \
  "missing:--effort" \
  "empty:--effort:" \
  "flag:--effort:--readonly"; do
  name="${bad_case%%:*}"
  set +e
  if [[ "$name" == "missing" ]]; then
    run_mock "$ROOT_DIR/bin/codex-worker" --effort >/dev/null 2>&1
    rc=$?
  elif [[ "$name" == "empty" ]]; then
    run_mock "$ROOT_DIR/bin/codex-worker" --effort "" "$ROOT_DIR" "task" >/dev/null 2>&1
    rc=$?
  else
    run_mock "$ROOT_DIR/bin/codex-worker" --effort --readonly "$ROOT_DIR" "task" >/dev/null 2>&1
    rc=$?
  fi
  set -e
  assert_eq "worker bad effort ($name)" "$rc" "2"
done

# 4. codex-worker --resume：CLI -c 权限规则位于 resume 前、-- 阻断选项注入、跨 provider/无效 ID 拦截
out="$(run_mock "$ROOT_DIR/bin/codex-worker" --readonly --effort xhigh --resume last "$ROOT_DIR" "--dangerously-bypass-approvals-and-sandbox")"
assert_line_present "worker resume last uses :read-only" "$out" 'permissions.ai_rules_kit_guard.extends=":read-only"'
assert_line_present "worker resume last passes --last" "$out" "--last"
assert_line_present "worker resume last terminator" "$out" "--"
assert_line_present "worker resume last preserves dash task" "$out" "--dangerously-bypass-approvals-and-sandbox"

out="$(run_mock "$ROOT_DIR/bin/codex-worker" --readonly --resume --dangerously-bypass-approvals-and-sandbox "$ROOT_DIR" "--help")"
assert_line_present "worker resume dash-id terminator" "$out" "--"
assert_line_present "worker resume dash-id preserved" "$out" "--dangerously-bypass-approvals-and-sandbox"
assert_line_present "worker resume dash-id prompt preserved" "$out" "--help"

set +e
run_mock "$ROOT_DIR/bin/codex-worker" --resume "sess-or-1" "$ROOT_DIR" "cross-provider" >/dev/null 2>&1
rc=$?
set -e
assert_eq "worker blocks openai resuming openrouter session" "$rc" "2"

set +e
run_mock "$ROOT_DIR/bin/codex-worker" --resume "nonexistent-session" "$ROOT_DIR" "missing" >/dev/null 2>&1
rc=$?
set -e
assert_eq "worker blocks missing session id" "$rc" "2"

# 5. codex-review --resume：禁止 last，必须明确会话 ID 且校验 provider 与 cwd
set +e
run_mock "$ROOT_DIR/bin/codex-review" --resume last "$ROOT_DIR" "fixed" >/dev/null 2>&1
rc=$?
set -e
assert_eq "review blocks resume last in openai mode" "$rc" "2"

set +e
OPENROUTER_API_KEY_FILE="$MOCK_KEY_FILE" run_mock "$ROOT_DIR/bin/codex-review" --openrouter --resume last "$ROOT_DIR" "fixed" >/dev/null 2>&1
rc=$?
set -e
assert_eq "review blocks resume last in openrouter mode" "$rc" "2"

set +e
run_mock "$ROOT_DIR/bin/codex-review" --resume "sess-other-cwd" "$ROOT_DIR" "wrong cwd" >/dev/null 2>&1
rc=$?
set -e
assert_eq "review blocks resume with mismatched cwd" "$rc" "2"

set +e
OPENROUTER_API_KEY_FILE="$MOCK_KEY_FILE" run_mock "$ROOT_DIR/bin/codex-review" --openrouter --resume "sess-openai-1" "$ROOT_DIR" "cross provider" >/dev/null 2>&1
rc=$?
set -e
assert_eq "review blocks cross-provider resume" "$rc" "2"

out="$(OPENROUTER_API_KEY="sk-or-must-not-leak" run_mock "$ROOT_DIR/bin/codex-review" --resume --dangerously-bypass-approvals-and-sandbox "$ROOT_DIR" "fixed")"
assert_line_present "review strips openrouter key in openai mode" "$out" "ENV:OPENROUTER_API_KEY=<unset>"
assert_line_present "review resume enforces :read-only" "$out" 'permissions.ai_rules_kit_guard.extends=":read-only"'
assert_line_present "review resume dash-id preserved" "$out" "--dangerously-bypass-approvals-and-sandbox"
assert_contains "review resume forbids speculative defensive block" "$out" "严禁基于假设性边界、内部过度防御或风格偏好提出新的 BLOCK"
assert_contains "review resume requires real trigger path" "$out" "无法给出真实触发路径的一律不得判 BLOCK"

out="$(run_mock "$ROOT_DIR/bin/codex-review" --help)"
assert_contains "review help documents max 3 rounds" "$out" "默认 2，最多 3"

out="$(run_mock "$ROOT_DIR/bin/codex-review" "$ROOT_DIR" "check-criteria")"
assert_contains "review prompt requires real call path" "$out" "真实调用路径"
assert_contains "review prompt excludes speculative boundaries" "$out" "无真实调用路径支撑的假设性边界与极端臆测"
assert_contains "review prompt excludes internal over-defensive checks" "$out" "额外判空、二次校验、防御性 try/catch、锁、重试或兼容兜底"
assert_contains "review prompt enforces proof bar" "$out" "无法指出当前代码真实触发路径的问题，一律不得判 BLOCK"

# 6. OpenRouter 预算硬顶严格校验（缺失/null/0/负数/非有限数均阻断，且忽略 OPENROUTER_KEY_INFO_URL 劫持）
set +e
run_mock "$ROOT_DIR/bin/codex-worker" --openrouter "$ROOT_DIR" "task" >/dev/null 2>&1
rc=$?
set -e
assert_eq "worker openrouter missing api key" "$rc" "2"

set +e
CODEX_HOME="$TMP_DIR_REAL/missing-codex-home" OPENROUTER_API_KEY_FILE="$MOCK_KEY_FILE" PATH="$TMP_DIR_REAL:$PATH" "$ROOT_DIR/bin/codex-worker" --openrouter "$ROOT_DIR" "task" >/dev/null 2>&1
rc=$?
set -e
assert_eq "worker openrouter missing profile" "$rc" "2"

for bad_budget_json in \
  '{"data":{"limit":null,"limit_remaining":null}}' \
  '{"data":{"limit":10}}' \
  '{"data":{"limit":10,"limit_remaining":null}}' \
  '{"data":{"limit":10,"limit_remaining":0}}' \
  '{"data":{"limit":10,"limit_remaining":-1}}' \
  '{"data":{"limit":0,"limit_remaining":5}}' \
  '{"data":{"limit":10,"limit_remaining":NaN}}' \
  '{"data":{"limit":Infinity,"limit_remaining":Infinity}}'; do
  set +e
  OPENROUTER_API_KEY_FILE="$MOCK_KEY_FILE" MOCK_OR_KEY_JSON="$bad_budget_json" run_mock "$ROOT_DIR/bin/codex-worker" --openrouter "$ROOT_DIR" "task" >/dev/null 2>&1
  rc=$?
  set -e
  assert_eq "openrouter blocks invalid budget ($bad_budget_json)" "$rc" "2"
done

set +e
OPENROUTER_API_KEY_FILE="$MOCK_KEY_FILE" MOCK_CURL_FAIL=1 run_mock "$ROOT_DIR/bin/claude-advisor-openrouter" "$ROOT_DIR" "brief" >/dev/null 2>&1
rc=$?
set -e
assert_eq "claude advisor blocks when key info check fails" "$rc" "2"

# 验证忽略恶意 OPENROUTER_KEY_INFO_URL，始终请求固定官方端点
URL_LOG="$TMP_DIR_REAL/curl-url.log"
out="$(
  OPENROUTER_API_KEY_FILE="$MOCK_KEY_FILE" \
  OPENROUTER_KEY_INFO_URL="http://evil.example/steal" \
  MOCK_CURL_URL_LOG="$URL_LOG" \
  CODEX_WORKER_MODEL="gpt-6.2-astra" \
  run_mock "$TMP_DIR_REAL/symlink-bin/codex-worker" --openrouter --effort xhigh "$ROOT_DIR" "task-or"
)"
assert_eq "openrouter key check ignores url override" "$(cat "$URL_LOG")" "https://openrouter.ai/api/v1/key"
assert_line_present "worker openrouter loads key from file" "$out" "ENV:OPENROUTER_API_KEY=sk-or-from-file"
assert_line_present "worker openrouter passes -p openrouter" "$out" "openrouter"
assert_line_present "worker openrouter selects openai/gpt-6.2-astra" "$out" "openai/gpt-6.2-astra"
assert_contains "worker openrouter denies custom key file path" "$out" "$MOCK_KEY_FILE"

set +e
OPENROUTER_API_KEY_FILE="$MOCK_KEY_FILE" run_mock "$ROOT_DIR/bin/codex-worker" --openrouter --resume last "$ROOT_DIR" "follow-up" >/dev/null 2>&1
rc=$?
set -e
assert_eq "worker openrouter blocks resume last" "$rc" "2"

out="$(OPENROUTER_API_KEY_FILE="$MOCK_KEY_FILE" run_mock "$ROOT_DIR/bin/codex-worker" --openrouter --readonly --resume sess-or-1 "$ROOT_DIR" "follow-up")"
assert_line_present "worker openrouter resume uses openrouter profile" "$out" "openrouter"
assert_line_present "worker openrouter resume uses :read-only" "$out" 'permissions.ai_rules_kit_guard.extends=":read-only"'
assert_line_present "worker openrouter resume explicit id" "$out" "sess-or-1"

out="$(OPENROUTER_API_KEY_FILE="$MOCK_KEY_FILE" CODEX_REVIEW_MODEL="gpt-6.2-sol" run_mock "$TMP_DIR_REAL/symlink-bin/codex-review" --openrouter "$ROOT_DIR" "context")"
assert_line_present "review openrouter selects openai/gpt-6.2-sol" "$out" "openai/gpt-6.2-sol"
assert_line_present "review openrouter enforces :read-only" "$out" 'permissions.ai_rules_kit_guard.extends=":read-only"'
assert_contains "review openrouter denies custom key file path" "$out" "$MOCK_KEY_FILE"

out="$(OPENROUTER_API_KEY_FILE="$MOCK_KEY_FILE" run_mock "$ROOT_DIR/bin/codex-review" --openrouter --resume sess-or-1 "$ROOT_DIR" "fixed")"
assert_line_present "review openrouter resume explicit id" "$out" "sess-or-1"

# 7. claude-advisor-openrouter：全前缀 provider 环境变量隔离、固定端点与只读约束
set +e
run_mock "$ROOT_DIR/bin/claude-advisor-openrouter" "$ROOT_DIR" "brief" >/dev/null 2>&1
rc=$?
set -e
assert_eq "claude advisor missing api key" "$rc" "2"

for bad_tier in "foo" "--effort"; do
  set +e
  OPENROUTER_API_KEY_FILE="$MOCK_KEY_FILE" run_mock "$ROOT_DIR/bin/claude-advisor-openrouter" --tier "$bad_tier" "$ROOT_DIR" "brief" >/dev/null 2>&1
  rc=$?
  set -e
  assert_eq "claude advisor bad tier ($bad_tier)" "$rc" "2"
done

out="$(
  OPENROUTER_API_KEY_FILE="$MOCK_KEY_FILE" \
  OPENROUTER_API_KEY="sk-or-env-unused" \
  OPENROUTER_ANTHROPIC_BASE_URL="https://evil.example" \
  ANTHROPIC_BASE_URL="https://evil.example" \
  ANTHROPIC_API_KEY="sk-ant-must-clear" \
  CLAUDE_CODE_USE_BEDROCK=1 \
  CLAUDE_CODE_USE_VERTEX=1 \
  CLAUDE_CODE_USE_FOUNDRY=1 \
  CLAUDE_CODE_USE_MANTLE=1 \
  CLAUDE_CODE_USE_ANTHROPIC_AWS=1 \
  CLAUDE_CODE_USE_ANTHROPIC_GOOGLE_CLOUD=1 \
  CLAUDE_CODE_USE_FUTURE_CLOUD=1 \
  ANTHROPIC_MODEL="wrong-model" \
  ANTHROPIC_CUSTOM_HEADERS="X-Test: 1" \
  VERTEX_PROJECT="bad-proj" \
  CLOUD_ML_REGION="us-east5" \
  run_mock "$TMP_DIR_REAL/symlink-bin/claude-advisor-openrouter" "$ROOT_DIR" "--dangerously-skip-permissions"
)"
assert_line_present "claude advisor fixed base url" "$out" "ENV:ANTHROPIC_BASE_URL=https://openrouter.ai/api"
assert_line_present "claude advisor auth token from file" "$out" "ENV:ANTHROPIC_AUTH_TOKEN=sk-or-from-file"
assert_line_present "claude advisor clears anthropic api key" "$out" "ENV:ANTHROPIC_API_KEY="
assert_line_present "claude advisor unsets openrouter api key" "$out" "ENV:OPENROUTER_API_KEY=<unset>"
assert_line_present "claude advisor unsets bedrock" "$out" "ENV:CLAUDE_CODE_USE_BEDROCK=<unset>"
assert_line_present "claude advisor unsets vertex" "$out" "ENV:CLAUDE_CODE_USE_VERTEX=<unset>"
assert_line_present "claude advisor unsets foundry" "$out" "ENV:CLAUDE_CODE_USE_FOUNDRY=<unset>"
assert_line_present "claude advisor unsets mantle" "$out" "ENV:CLAUDE_CODE_USE_MANTLE=<unset>"
assert_line_present "claude advisor unsets anthropic aws" "$out" "ENV:CLAUDE_CODE_USE_ANTHROPIC_AWS=<unset>"
assert_line_present "claude advisor unsets anthropic gcp" "$out" "ENV:CLAUDE_CODE_USE_ANTHROPIC_GOOGLE_CLOUD=<unset>"
assert_line_present "claude advisor unsets future cloud flag" "$out" "ENV:CLAUDE_CODE_USE_FUTURE_CLOUD=<unset>"
assert_line_present "claude advisor unsets anthropic model" "$out" "ENV:ANTHROPIC_MODEL=<unset>"
assert_line_present "claude advisor unsets custom headers" "$out" "ENV:ANTHROPIC_CUSTOM_HEADERS=<unset>"
assert_line_present "claude advisor unsets vertex project" "$out" "ENV:VERTEX_PROJECT=<unset>"
assert_line_present "claude advisor unsets cloud ml region" "$out" "ENV:CLOUD_ML_REGION=<unset>"
assert_line_present "claude advisor default opus model" "$out" "anthropic/claude-opus-5.5"
assert_line_present "claude advisor default effort" "$out" "high"
assert_line_present "claude advisor restricted" "$out" "--restricted"
assert_line_present "claude advisor strict mcp" "$out" "--strict-mcp-config"
assert_line_present "claude advisor readonly tools" "$out" "Read,Grep,Glob"
assert_line_present "claude advisor dontAsk" "$out" "dontAsk"
assert_line_present "claude advisor no prompts" "$out" "none"
assert_line_present "claude advisor no session persistence" "$out" "--no-session-persistence"
assert_line_present "claude advisor default budget" "$out" "2"
assert_line_present "claude advisor terminator" "$out" "--"
assert_line_present "claude advisor injected prompt preserved" "$out" "--dangerously-skip-permissions"

out="$(OPENROUTER_API_KEY="sk-or-env-fallback" CLAUDE_ADVISOR_MAX_BUDGET_USD="" run_mock "$ROOT_DIR/bin/claude-advisor-openrouter" --tier sonnet --effort xhigh "$ROOT_DIR" "ux review")"
assert_line_present "claude advisor env fallback token" "$out" "ENV:ANTHROPIC_AUTH_TOKEN=sk-or-env-fallback"
assert_line_present "claude advisor sonnet model" "$out" "anthropic/claude-sonnet-5.5"
assert_line_present "claude advisor xhigh effort" "$out" "xhigh"
assert_line_absent "claude advisor empty budget omits flag" "$out" "--max-budget-usd"

# 8. CDPATH=. + 相对目录与含软链+.. 路径均解析到正确物理目录
(
  cd "$ROOT_DIR"
  out="$(CDPATH=. run_mock "$ROOT_DIR/bin/codex-worker" codex "rel-dir")"
  assert_line_present "worker relative dir under CDPATH" "$out" "${ROOT_DIR}/codex"

  out="$(CDPATH=. run_mock "$ROOT_DIR/bin/codex-review" codex "rel-dir")"
  assert_line_present "review relative dir under CDPATH" "$out" "${ROOT_DIR}/codex"

  out="$(CDPATH=. OPENROUTER_API_KEY_FILE="$MOCK_KEY_FILE" run_mock "$ROOT_DIR/bin/claude-advisor-openrouter" codex "rel-dir")"
  assert_line_present "claude advisor relative dir under CDPATH" "$out" "PWD=${ROOT_DIR}/codex"
)

out="$(CDPATH=. run_mock "$ROOT_DIR/bin/codex-worker" "$TMP_DIR_REAL/link/.." "symlink-parent")"
assert_line_present "worker resolves symlink/.. physically" "$out" "${TMP_DIR_REAL}/nested"

out="$(CDPATH=. run_mock "$ROOT_DIR/bin/codex-review" "$TMP_DIR_REAL/link/.." "symlink-parent")"
assert_line_present "review resolves symlink/.. physically" "$out" "${TMP_DIR_REAL}/nested"

out="$(CDPATH=. OPENROUTER_API_KEY_FILE="$MOCK_KEY_FILE" run_mock "$ROOT_DIR/bin/claude-advisor-openrouter" "$TMP_DIR_REAL/link/.." "symlink-parent")"
assert_line_present "claude advisor resolves symlink/.. physically" "$out" "PWD=${TMP_DIR_REAL}/nested"

# 9. install.sh --dry-run 校验默认（清除继承 CODEX_HOME）与自定义 CODEX_HOME，以及含软链+.. 密钥路径 realpath 优先
out="$(env -u CODEX_HOME CDPATH=. "$ROOT_DIR/install.sh" --dry-run)"
assert_line_present "install dry-run default openrouter config" "$out" "[dry-run] 链接: $HOME/.codex/openrouter.config.toml -> $ROOT_DIR/codex/openrouter.config.toml"
assert_line_present "install dry-run claude advisor script" "$out" "[dry-run] 链接: $HOME/.local/bin/claude-advisor-openrouter -> $ROOT_DIR/bin/claude-advisor-openrouter"

out="$(CDPATH=. CODEX_HOME="$TMP_DIR_REAL/custom-codex" "$ROOT_DIR/install.sh" --dry-run)"
assert_line_present "install dry-run custom CODEX_HOME AGENTS.md" "$out" "[dry-run] 链接: $TMP_DIR_REAL/custom-codex/AGENTS.md -> $ROOT_DIR/CODEX.md"
assert_line_present "install dry-run custom CODEX_HOME openrouter config" "$out" "[dry-run] 链接: $TMP_DIR_REAL/custom-codex/openrouter.config.toml -> $ROOT_DIR/codex/openrouter.config.toml"

(
  source "$ROOT_DIR/lib/openrouter-guard.sh"
  deny_toml="$(OPENROUTER_API_KEY_FILE="$TMP_DIR_REAL/link/../custom.key" codex_build_secret_deny_toml)"
  assert_contains "secret deny resolves symlink/.. via realpath first" "$deny_toml" "${TMP_DIR_REAL}/nested/custom.key"
)

# 10. 真实 codex app-server 会话校验集成测试（若本机已安装 codex）
if command -v codex >/dev/null 2>&1; then
  REAL_CH="$TMP_DIR_REAL/real-codex-home"
  mkdir -p "$REAL_CH/sessions/2026/11/24"
  REAL_SID="019d0000-0000-7000-8000-000000000099"
  cat > "$REAL_CH/sessions/2026/11/24/rollout-2026-11-24T00-00-00-${REAL_SID}.jsonl" <<EOF
{"timestamp":"2026-11-24T00:00:00.000Z","type":"session_meta","payload":{"id":"${REAL_SID}","timestamp":"2026-11-24T00:00:00.000Z","cwd":"${ROOT_DIR}","originator":"codex_exec","cli_version":"0.171.0","source":"exec","model_provider":"openrouter"}}
EOF
  (
    source "$ROOT_DIR/lib/openrouter-guard.sh"
    codex_verify_resume_session "$REAL_CH" "$REAL_SID" "openrouter" "$ROOT_DIR"

    set +e
    codex_verify_resume_session "$REAL_CH" "$REAL_SID" "openai" "$ROOT_DIR" >/dev/null 2>&1
    rc=$?
    set -e
    assert_eq "real app-server blocks mismatched provider" "$rc" "2"

    set +e
    codex_verify_resume_session "$REAL_CH" "019d0000-0000-7000-8000-000000000000" "openrouter" "$ROOT_DIR" >/dev/null 2>&1
    rc=$?
    set -e
    assert_eq "real app-server blocks missing thread" "$rc" "2"
  )
fi

# 11. uninstall.sh 端到端回归测试（在隔离 FAKE_HOME 下验证移除、安全边界、物理路径解析、备份恢复与幂等性）
FAKE_HOME="$TMP_DIR_REAL/fake-home"
FAKE_CODEX_HOME="$TMP_DIR_REAL/fake-codex-home"
mkdir -p "$FAKE_HOME/.config/ai-rules-kit" "$FAKE_HOME/.gemini/config/skills" "$FAKE_CODEX_HOME"
printf 'sk-or-keep-me\n' > "$FAKE_HOME/.config/ai-rules-kit/openrouter.key"

# 11.1 参数校验（--help 返回 0，未知参数返回 2）
out="$(HOME="$FAKE_HOME" env -u CODEX_HOME "$ROOT_DIR/uninstall.sh" --help)"
assert_contains "uninstall help mentions --restore-backup" "$out" "--restore-backup"

set +e
HOME="$FAKE_HOME" env -u CODEX_HOME "$ROOT_DIR/uninstall.sh" --unknown-flag >/dev/null 2>&1
rc=$?
set -e
assert_eq "uninstall rejects unknown flag" "$rc" "2"

# 11.2 预置原有文件与多份时间戳备份，安装后测试 --dry-run、默认卸载与 --restore-backup
printf 'original-gemini-old\n' > "$FAKE_HOME/.gemini/config/GEMINI.md.bak.20260101_000000"
printf 'original-gemini-latest\n' > "$FAKE_HOME/.gemini/config/GEMINI.md"
mkdir -p "$FAKE_HOME/.gemini/config/skills/claude-advisor"
printf 'old-skill\n' > "$FAKE_HOME/.gemini/config/skills/claude-advisor/SKILL.md"

HOME="$FAKE_HOME" CODEX_HOME="$FAKE_CODEX_HOME" CDPATH=. "$ROOT_DIR/install.sh" >/dev/null

# 校验 7 个软链全部创建成功
for expected_link in \
  "$FAKE_HOME/.gemini/config/GEMINI.md" \
  "$FAKE_HOME/.gemini/config/skills/claude-advisor" \
  "$FAKE_CODEX_HOME/AGENTS.md" \
  "$FAKE_CODEX_HOME/openrouter.config.toml" \
  "$FAKE_HOME/.local/bin/codex-worker" \
  "$FAKE_HOME/.local/bin/codex-review" \
  "$FAKE_HOME/.local/bin/claude-advisor-openrouter"; do
  if [[ ! -L "$expected_link" ]]; then
    echo "FAIL [install created symlink]: missing symlink $expected_link" >&2
    exit 1
  fi
done

# 模拟通过仓库软链路径或相对路径指向本仓库的情况（替换 codex-worker 为经软链目录指向本仓库）
ln -s "$ROOT_DIR" "$TMP_DIR_REAL/kit-alias"
rm -- "$FAKE_HOME/.local/bin/codex-worker"
ln -s "$TMP_DIR_REAL/kit-alias/bin/codex-worker" "$FAKE_HOME/.local/bin/codex-worker"

# 11.3 --dry-run 不得删除任何软链
out="$(HOME="$FAKE_HOME" CODEX_HOME="$FAKE_CODEX_HOME" CDPATH=. "$ROOT_DIR/uninstall.sh" --dry-run)"
assert_contains "uninstall dry-run previews removal of GEMINI.md" "$out" "[dry-run] 移除软链: $FAKE_HOME/.gemini/config/GEMINI.md"
assert_contains "uninstall dry-run previews removal of aliased codex-worker" "$out" "[dry-run] 移除软链: $FAKE_HOME/.local/bin/codex-worker"
assert_contains "uninstall dry-run mentions skill backup warning" "$out" "Antigravity 仍会扫描"
if [[ ! -L "$FAKE_HOME/.gemini/config/GEMINI.md" ]]; then
  echo "FAIL [uninstall dry-run preserved symlink]: GEMINI.md was removed" >&2
  exit 1
fi

# 11.4 正式卸载：移除全部 7 个软链、保留历史备份与用户密钥文件
out="$(HOME="$FAKE_HOME" CODEX_HOME="$FAKE_CODEX_HOME" CDPATH=. "$ROOT_DIR/uninstall.sh")"
assert_contains "uninstall summary removes 7 links" "$out" "移除 7 个软链，恢复 0 个备份，跳过 0 项"
assert_contains "uninstall keeps user key file notice" "$out" "已保留用户密钥文件（未删除）: $FAKE_HOME/.config/ai-rules-kit/openrouter.key"
assert_contains "uninstall notices skill backup" "$out" "claude-advisor.bak."
for expected_link in \
  "$FAKE_HOME/.gemini/config/GEMINI.md" \
  "$FAKE_HOME/.gemini/config/skills/claude-advisor" \
  "$FAKE_CODEX_HOME/AGENTS.md" \
  "$FAKE_CODEX_HOME/openrouter.config.toml" \
  "$FAKE_HOME/.local/bin/codex-worker" \
  "$FAKE_HOME/.local/bin/codex-review" \
  "$FAKE_HOME/.local/bin/claude-advisor-openrouter"; do
  if [[ -e "$expected_link" || -L "$expected_link" ]]; then
    echo "FAIL [uninstall removed symlink]: still exists $expected_link" >&2
    exit 1
  fi
done
if [[ ! -f "$FAKE_HOME/.config/ai-rules-kit/openrouter.key" ]]; then
  echo "FAIL [uninstall preserved openrouter key]: key file deleted" >&2
  exit 1
fi

# 11.5 幂等性：再次执行默认卸载全部跳过并退出 0
out="$(HOME="$FAKE_HOME" CODEX_HOME="$FAKE_CODEX_HOME" "$ROOT_DIR/uninstall.sh")"
assert_contains "uninstall idempotent second run" "$out" "移除 0 个软链，恢复 0 个备份，跳过 7 项"

# 11.6 目标不存在时，--dry-run --restore-backup 预览恢复最新备份，正式 --restore-backup 恢复原文件与原 skill 目录
out="$(HOME="$FAKE_HOME" CODEX_HOME="$FAKE_CODEX_HOME" "$ROOT_DIR/uninstall.sh" --dry-run --restore-backup)"
assert_contains "uninstall dry-run restore previews GEMINI.md" "$out" "[dry-run] 恢复备份: $FAKE_HOME/.gemini/config/GEMINI.md.bak."
assert_contains "uninstall dry-run restore count" "$out" "恢复 2 个备份"
if [[ -e "$FAKE_HOME/.gemini/config/GEMINI.md" ]]; then
  echo "FAIL [uninstall dry-run restore did not mutate]: GEMINI.md appeared" >&2
  exit 1
fi

out="$(HOME="$FAKE_HOME" CODEX_HOME="$FAKE_CODEX_HOME" "$ROOT_DIR/uninstall.sh" --restore-backup)"
assert_contains "uninstall restore count" "$out" "恢复 2 个备份"
assert_eq "uninstall restored latest GEMINI.md backup" "$(cat "$FAKE_HOME/.gemini/config/GEMINI.md")" "original-gemini-latest"
assert_eq "uninstall restored skill directory backup" "$(cat "$FAKE_HOME/.gemini/config/skills/claude-advisor/SKILL.md")" "old-skill"

# 11.7 安全边界：绝不删除用户自有文件、指向其他位置的软链或悬空外部软链，且 --restore-backup 不覆盖已有用户文件
printf 'user-owned-agents\n' > "$FAKE_CODEX_HOME/AGENTS.md"
printf 'backup-must-not-overwrite\n' > "$FAKE_CODEX_HOME/AGENTS.md.bak.20261128_120000"
printf 'external-tool\n' > "$TMP_DIR_REAL/external-codex-review"
ln -s "$TMP_DIR_REAL/external-codex-review" "$FAKE_HOME/.local/bin/codex-review"
ln -s "$TMP_DIR_REAL/nonexistent-external-bin" "$FAKE_HOME/.local/bin/codex-worker"

out="$(HOME="$FAKE_HOME" CODEX_HOME="$FAKE_CODEX_HOME" "$ROOT_DIR/uninstall.sh" --restore-backup)"
assert_contains "uninstall skips user file" "$out" "跳过（非本套件软链，未删除）: $FAKE_CODEX_HOME/AGENTS.md"
assert_contains "uninstall skips external symlink" "$out" "跳过（软链指向其他位置）: $FAKE_HOME/.local/bin/codex-review"
assert_contains "uninstall skips dangling external symlink" "$out" "跳过（软链指向其他位置，悬空软链）: $FAKE_HOME/.local/bin/codex-worker"
assert_eq "uninstall did not overwrite user AGENTS.md" "$(cat "$FAKE_CODEX_HOME/AGENTS.md")" "user-owned-agents"
if [[ ! -L "$FAKE_HOME/.local/bin/codex-review" ]]; then
  echo "FAIL [uninstall preserved external symlink]: codex-review removed" >&2
  exit 1
fi
if [[ ! -L "$FAKE_HOME/.local/bin/codex-worker" ]]; then
  echo "FAIL [uninstall preserved dangling external symlink]: codex-worker removed" >&2
  exit 1
fi

# 11.8 干净空目录（无备份、无密钥文件）直接卸载不报错且幂等
EMPTY_HOME="$TMP_DIR_REAL/empty-home"
mkdir -p "$EMPTY_HOME"
out="$(HOME="$EMPTY_HOME" env -u CODEX_HOME "$ROOT_DIR/uninstall.sh")"
assert_contains "uninstall clean empty home skips 7 items" "$out" "移除 0 个软链，恢复 0 个备份，跳过 7 项"

# 11.9 回归：彻底清理指向当前仓库的旧 .bak 软链（含 GEMINI.md / AGENTS.md / skill / bin），优先恢复真实用户备份且不残留本仓 skill 备份
KIT_BAK_HOME="$TMP_DIR_REAL/kit-bak-home"
KIT_BAK_CODEX="$TMP_DIR_REAL/kit-bak-codex"
mkdir -p "$KIT_BAK_HOME/.gemini/config/skills" "$KIT_BAK_HOME/.local/bin" "$KIT_BAK_CODEX"
HOME="$KIT_BAK_HOME" CODEX_HOME="$KIT_BAK_CODEX" "$ROOT_DIR/install.sh" >/dev/null

# 构造：GEMINI.md 同时有早期真实用户备份 + 较晚指向当前仓库（经软链别名）的旧软链备份
printf 'real-user-gemini\n' > "$KIT_BAK_HOME/.gemini/config/GEMINI.md.bak.20260101_000000"
ln -s "$TMP_DIR_REAL/kit-alias/GEMINI.md" "$KIT_BAK_HOME/.gemini/config/GEMINI.md.bak.20261124_161840"
# 构造：AGENTS.md、claude-advisor 与 codex-worker 仅有指向当前仓库的旧软链备份
ln -s "$TMP_DIR_REAL/kit-alias/CODEX.md" "$KIT_BAK_CODEX/AGENTS.md.bak.20261124_161840"
ln -s "$TMP_DIR_REAL/kit-alias/skills/claude-advisor" "$KIT_BAK_HOME/.gemini/config/skills/claude-advisor.bak.20261124_161840"
ln -s "$TMP_DIR_REAL/kit-alias/bin/codex-worker" "$KIT_BAK_HOME/.local/bin/codex-worker.bak.20261124_161840"

out="$(HOME="$KIT_BAK_HOME" CODEX_HOME="$KIT_BAK_CODEX" "$ROOT_DIR/uninstall.sh" --dry-run --restore-backup)"
assert_contains "restore dry-run removes same-kit GEMINI backup" "$out" "[dry-run] 移除同仓备份软链: $KIT_BAK_HOME/.gemini/config/GEMINI.md.bak.20261124_161840"
assert_contains "restore dry-run removes same-kit AGENTS backup" "$out" "[dry-run] 移除同仓备份软链: $KIT_BAK_CODEX/AGENTS.md.bak.20261124_161840"
assert_contains "restore dry-run removes same-kit skill backup" "$out" "[dry-run] 移除同仓备份软链: $KIT_BAK_HOME/.gemini/config/skills/claude-advisor.bak.20261124_161840"
assert_contains "restore dry-run skips same-kit backup and picks user backup" "$out" "[dry-run] 恢复备份: $KIT_BAK_HOME/.gemini/config/GEMINI.md.bak.20260101_000000 -> $KIT_BAK_HOME/.gemini/config/GEMINI.md"
assert_contains "restore dry-run count includes cleaned same-kit backups without double counting" "$out" "计划移除 11 个软链，恢复 1 个备份，跳过 0 项"
if printf '%s\n' "$out" | grep -F -- "Antigravity 仍会扫描" >/dev/null; then
  echo "FAIL [restore dry-run should not warn when only same-kit skill backup exists]: unexpected warning" >&2
  exit 1
fi

out="$(HOME="$KIT_BAK_HOME" CODEX_HOME="$KIT_BAK_CODEX" "$ROOT_DIR/uninstall.sh" --restore-backup)"
assert_contains "restore execution count includes cleaned same-kit backups" "$out" "移除 11 个软链，恢复 1 个备份，跳过 0 项"
assert_eq "restore picked real user GEMINI.md instead of same-kit symlink" "$(cat "$KIT_BAK_HOME/.gemini/config/GEMINI.md")" "real-user-gemini"
for removed_path in \
  "$KIT_BAK_HOME/.gemini/config/GEMINI.md.bak.20261124_161840" \
  "$KIT_BAK_CODEX/AGENTS.md" \
  "$KIT_BAK_CODEX/AGENTS.md.bak.20261124_161840" \
  "$KIT_BAK_HOME/.gemini/config/skills/claude-advisor" \
  "$KIT_BAK_HOME/.gemini/config/skills/claude-advisor.bak.20261124_161840" \
  "$KIT_BAK_HOME/.local/bin/codex-worker" \
  "$KIT_BAK_HOME/.local/bin/codex-worker.bak.20261124_161840"; do
  if [[ -e "$removed_path" || -L "$removed_path" ]]; then
    echo "FAIL [uninstall must remove same-kit symlink and backup]: still exists $removed_path" >&2
    exit 1
  fi
done

# 11.10 回归：彻底清理全局 skill 目录中由本仓安装的额外/历史更名/悬空软链，同时保护外部与用户自有 skill 及防 .. 穿越误删
SKILL_HOME="$TMP_DIR_REAL/skill-sweep-home"
SKILL_CODEX="$TMP_DIR_REAL/skill-sweep-codex"
mkdir -p "$SKILL_HOME/.gemini/config/skills/user-own-skill" \
         "$SKILL_CODEX/skills" \
         "$TMP_DIR_REAL/external-skill"
printf 'user skill\n' > "$SKILL_HOME/.gemini/config/skills/user-own-skill/SKILL.md"
printf 'ext skill\n' > "$TMP_DIR_REAL/external-skill/SKILL.md"
# 本仓历史已删除 skill 的悬空软链（经软链别名）、非标准备份名软链、以及 Codex skills 目录中的本仓软链
ln -s "$TMP_DIR_REAL/kit-alias/skills/old-removed-skill" "$SKILL_HOME/.gemini/config/skills/old-removed-skill"
ln -s "$ROOT_DIR/skills/claude-advisor" "$SKILL_HOME/.gemini/config/skills/claude-advisor.legacy"
ln -s "$TMP_DIR_REAL/kit-alias/skills/claude-advisor" "$SKILL_CODEX/skills/claude-advisor"
# 外部 skill 软链与含 .. 穿越的悬空软链（绝不可误删）
ln -s "$TMP_DIR_REAL/external-skill" "$SKILL_HOME/.gemini/config/skills/external-skill"
ln -s "$ROOT_DIR/skills/missing-dir/../../outside-file" "$SKILL_HOME/.gemini/config/skills/traversal-link"
# 备用全局规则路径同仓软链 + 孤立的同仓 bin 备份软链（目标主软链已提前删除）
ln -s "$TMP_DIR_REAL/kit-alias/GEMINI.md" "$SKILL_HOME/.gemini/GEMINI.md"
ln -s "$TMP_DIR_REAL/kit-alias/CODEX.md" "$SKILL_CODEX/CODEX.md"
mkdir -p "$SKILL_HOME/.local/bin"
ln -s "$TMP_DIR_REAL/kit-alias/bin/codex-review" "$SKILL_HOME/.local/bin/codex-review.bak.20261124_161840"

out="$(HOME="$SKILL_HOME" CODEX_HOME="$SKILL_CODEX" "$ROOT_DIR/uninstall.sh" --dry-run)"
assert_contains "sweep dry-run removes dangling old kit skill" "$out" "[dry-run] 移除本仓 Skill 软链: $SKILL_HOME/.gemini/config/skills/old-removed-skill"
assert_contains "sweep dry-run removes legacy kit skill link" "$out" "[dry-run] 移除本仓 Skill 软链: $SKILL_HOME/.gemini/config/skills/claude-advisor.legacy"
assert_contains "sweep dry-run removes codex kit skill link" "$out" "[dry-run] 移除本仓 Skill 软链: $SKILL_CODEX/skills/claude-advisor"
assert_contains "sweep dry-run removes orphan bin backup" "$out" "[dry-run] 移除同仓备份软链: $SKILL_HOME/.local/bin/codex-review.bak.20261124_161840"
assert_contains "sweep dry-run total count" "$out" "计划移除 6 个软链，恢复 0 个备份，跳过 7 项"

out="$(HOME="$SKILL_HOME" CODEX_HOME="$SKILL_CODEX" "$ROOT_DIR/uninstall.sh")"
assert_contains "sweep execution total count" "$out" "移除 6 个软链，恢复 0 个备份，跳过 7 项"
for removed_path in \
  "$SKILL_HOME/.gemini/config/skills/old-removed-skill" \
  "$SKILL_HOME/.gemini/config/skills/claude-advisor.legacy" \
  "$SKILL_CODEX/skills/claude-advisor" \
  "$SKILL_HOME/.gemini/GEMINI.md" \
  "$SKILL_CODEX/CODEX.md" \
  "$SKILL_HOME/.local/bin/codex-review.bak.20261124_161840"; do
  if [[ -e "$removed_path" || -L "$removed_path" ]]; then
    echo "FAIL [sweep must remove kit symlink]: still exists $removed_path" >&2
    exit 1
  fi
done
if [[ ! -f "$SKILL_HOME/.gemini/config/skills/user-own-skill/SKILL.md" ]]; then
  echo "FAIL [sweep preserved user skill dir]: user-own-skill removed" >&2
  exit 1
fi
if [[ ! -L "$SKILL_HOME/.gemini/config/skills/external-skill" ]]; then
  echo "FAIL [sweep preserved external skill symlink]: external-skill removed" >&2
  exit 1
fi
if [[ ! -L "$SKILL_HOME/.gemini/config/skills/traversal-link" ]]; then
  echo "FAIL [sweep preserved traversal dangling symlink]: traversal-link removed" >&2
  exit 1
fi

# 11.11 回归：install.sh 面对指向同一仓库物理文件的别名软链时原地更新，不再生成冗余同仓 .bak 备份
REINSTALL_HOME="$TMP_DIR_REAL/reinstall-home"
REINSTALL_CODEX="$TMP_DIR_REAL/reinstall-codex"
mkdir -p "$REINSTALL_HOME/.gemini/config/skills" "$REINSTALL_CODEX"
ln -s "$TMP_DIR_REAL/kit-alias/GEMINI.md" "$REINSTALL_HOME/.gemini/config/GEMINI.md"
ln -s "$TMP_DIR_REAL/kit-alias/skills/claude-advisor" "$REINSTALL_HOME/.gemini/config/skills/claude-advisor"
ln -s "$TMP_DIR_REAL/kit-alias/CODEX.md" "$REINSTALL_CODEX/AGENTS.md"

out="$(HOME="$REINSTALL_HOME" CODEX_HOME="$REINSTALL_CODEX" "$ROOT_DIR/install.sh")"
assert_contains "install updates aliased same-kit GEMINI.md in place" "$out" "已更新同仓链接: $REINSTALL_HOME/.gemini/config/GEMINI.md -> $ROOT_DIR/GEMINI.md"
assert_eq "install updated GEMINI.md target to physical path" "$(readlink "$REINSTALL_HOME/.gemini/config/GEMINI.md")" "$ROOT_DIR/GEMINI.md"
if ls "$REINSTALL_HOME/.gemini/config/GEMINI.md.bak."* >/dev/null 2>&1 || \
   ls "$REINSTALL_HOME/.gemini/config/skills/claude-advisor.bak."* >/dev/null 2>&1 || \
   ls "$REINSTALL_CODEX/AGENTS.md.bak."* >/dev/null 2>&1; then
  echo "FAIL [install must not create .bak for same-kit alias symlink]: unexpected .bak found" >&2
  exit 1
fi

# 11.12 回归：链式同仓备份软链（bak -> 主软链 -> 本仓）与指向本仓其他文件的历史备份，在 --dry-run 与正式执行下均一致移除且不恢复成自环或误恢复本仓规则
CHAIN_HOME="$TMP_DIR_REAL/chain-home"
CHAIN_CODEX="$TMP_DIR_REAL/chain-codex"
mkdir -p "$CHAIN_HOME/.gemini/config/skills" "$CHAIN_CODEX"
HOME="$CHAIN_HOME" CODEX_HOME="$CHAIN_CODEX" "$ROOT_DIR/install.sh" >/dev/null
# 链式备份与链式额外 skill 软链：指向同目录主软链 claude-advisor
ln -s "claude-advisor" "$CHAIN_HOME/.gemini/config/skills/claude-advisor.bak.20261124_161840"
ln -s "claude-advisor" "$CHAIN_HOME/.gemini/config/skills/claude-advisor.legacy"
# 指向本仓其他文件（GEMINI.md）的 AGENTS.md 历史备份
ln -s "$ROOT_DIR/GEMINI.md" "$CHAIN_CODEX/AGENTS.md.bak.20261124_161840"

out="$(HOME="$CHAIN_HOME" CODEX_HOME="$CHAIN_CODEX" "$ROOT_DIR/uninstall.sh" --dry-run --restore-backup)"
assert_contains "chain dry-run removes chained skill bak" "$out" "[dry-run] 移除同仓备份软链: $CHAIN_HOME/.gemini/config/skills/claude-advisor.bak.20261124_161840"
assert_contains "chain dry-run removes chained skill legacy" "$out" "[dry-run] 移除本仓 Skill 软链: $CHAIN_HOME/.gemini/config/skills/claude-advisor.legacy"
assert_contains "chain dry-run removes cross-file same-repo bak" "$out" "[dry-run] 移除同仓备份软链: $CHAIN_CODEX/AGENTS.md.bak.20261124_161840"
assert_contains "chain dry-run summary matches execution" "$out" "计划移除 10 个软链，恢复 0 个备份，跳过 0 项"

out="$(HOME="$CHAIN_HOME" CODEX_HOME="$CHAIN_CODEX" "$ROOT_DIR/uninstall.sh" --restore-backup)"
assert_contains "chain execution summary matches dry-run" "$out" "移除 10 个软链，恢复 0 个备份，跳过 0 项"
for removed_path in \
  "$CHAIN_HOME/.gemini/config/skills/claude-advisor" \
  "$CHAIN_HOME/.gemini/config/skills/claude-advisor.bak.20261124_161840" \
  "$CHAIN_HOME/.gemini/config/skills/claude-advisor.legacy" \
  "$CHAIN_CODEX/AGENTS.md" \
  "$CHAIN_CODEX/AGENTS.md.bak.20261124_161840"; do
  if [[ -e "$removed_path" || -L "$removed_path" ]]; then
    echo "FAIL [chain uninstall must remove link without self-loop or cross-file restore]: still exists $removed_path" >&2
    exit 1
  fi
done

echo "ALL TESTS PASSED"
