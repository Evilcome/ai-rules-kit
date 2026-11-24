#!/usr/bin/env bash
set -euo pipefail

# 回归测试：校验 codex-worker / codex-review 参数透传、沙盒顺序与 -- 参数终止符

unset CODEX_WORKER_MODEL CODEX_WORKER_EFFORT CODEX_REVIEW_MODEL CODEX_REVIEW_EFFORT

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

cat > "$TMP_DIR/codex" <<'EOF'
#!/usr/bin/env bash
for arg in "$@"; do
  printf '%s\n' "$arg"
done
EOF
chmod +x "$TMP_DIR/codex"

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

run_mock() {
  PATH="$TMP_DIR:$PATH" "$@"
}

# 1. 语法检查
bash -n "$ROOT_DIR/bin/codex-worker"
bash -n "$ROOT_DIR/bin/codex-review"

# 2. codex-worker 默认 high、--effort xhigh 及透传 max/ultra
out="$(run_mock "$ROOT_DIR/bin/codex-worker" "$ROOT_DIR" "task-default")"
assert_line_present "worker default effort" "$out" "model_reasoning_effort=high"
assert_line_present "worker exec terminator" "$out" "--"

out="$(run_mock "$ROOT_DIR/bin/codex-worker" --effort xhigh "$ROOT_DIR" "task-xhigh")"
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
  rest="${bad_case#*:}"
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

# 4. codex-worker --resume：--sandbox 必须在 resume 前，且 -- 阻断选项注入
out="$(run_mock "$ROOT_DIR/bin/codex-worker" --readonly --effort xhigh --resume last "$ROOT_DIR" "--dangerously-bypass-approvals-and-sandbox")"
expected_prefix=$'exec\n--sandbox\nread-only\nresume\n-m\ngpt-6.2-astra\n-c\nmodel_reasoning_effort=xhigh\n--last\n--\n--dangerously-bypass-approvals-and-sandbox'
assert_eq "worker resume last args" "$out" "$expected_prefix"

out="$(run_mock "$ROOT_DIR/bin/codex-worker" --readonly --resume --dangerously-bypass-approvals-and-sandbox "$ROOT_DIR" "--help")"
expected_id=$'exec\n--sandbox\nread-only\nresume\n-m\ngpt-6.2-astra\n-c\nmodel_reasoning_effort=high\n--\n--dangerously-bypass-approvals-and-sandbox\n--help'
assert_eq "worker resume explicit dash-id args" "$out" "$expected_id"

# 5. codex-review --resume：--sandbox read-only 必须在 resume 前，且带 --
out="$(run_mock "$ROOT_DIR/bin/codex-review" --resume last "$ROOT_DIR" "fixed")"
head_lines="$(printf '%s\n' "$out" | head -n 10)"
expected_review_last=$'exec\n--sandbox\nread-only\nresume\n-m\ngpt-6.2-sol\n-c\nmodel_reasoning_effort=high\n--last\n--'
assert_eq "review resume last header" "$head_lines" "$expected_review_last"

out="$(run_mock "$ROOT_DIR/bin/codex-review" --resume --dangerously-bypass-approvals-and-sandbox "$ROOT_DIR" "fixed")"
head_lines="$(printf '%s\n' "$out" | head -n 10)"
expected_review_id=$'exec\n--sandbox\nread-only\nresume\n-m\ngpt-6.2-sol\n-c\nmodel_reasoning_effort=high\n--\n--dangerously-bypass-approvals-and-sandbox'
assert_eq "review resume explicit dash-id header" "$head_lines" "$expected_review_id"

echo "ALL TESTS PASSED"
