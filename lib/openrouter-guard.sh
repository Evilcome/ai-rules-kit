#!/usr/bin/env bash
# 公共安全校验库：OpenRouter 密钥加载、服务端 Credit Limit 前置核验、Codex 沙盒路径拒绝规则构建与官方会话校验
# 注意：本文件被 bin/ 下的包装脚本 source，要求兼容 macOS Bash 3.2 与 set -euo pipefail。

openrouter_resolve_key() {
  local key_file="${OPENROUTER_API_KEY_FILE:-$HOME/.config/ai-rules-kit/openrouter.key}"
  local resolved=""

  if [[ -f "$key_file" ]]; then
    resolved="$(python3 - "$key_file" <<'PY'
import re, sys
path = sys.argv[1]
with open(path, "r", encoding="utf-8") as f:
    for raw in f:
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        m = re.match(r"^(?:export\s+)?OPENROUTER_API_KEY\s*=\s*(.+)$", line)
        val = m.group(1).strip() if m else line
        if len(val) >= 2 and val[0] == val[-1] and val[0] in ("'", '"'):
            val = val[1:-1]
        print(val, end="")
        break
PY
)"
  elif [[ -n "${OPENROUTER_API_KEY:-}" ]]; then
    resolved="$OPENROUTER_API_KEY"
  fi

  if [[ -z "$resolved" ]]; then
    echo "错误: 未找到 OpenRouter API Key。请将带服务端预算硬顶（Credit Limit）的专用 Key 写入 ${key_file}（推荐，避免全局 shell 导出）。" >&2
    return 2
  fi

  OPENROUTER_RESOLVED_KEY="$resolved"
}

openrouter_verify_credit_limit() {
  local api_key="$1"
  local key_url="https://openrouter.ai/api/v1/key"

  if [[ "$api_key" == *$'\n'* || "$api_key" == *$'\r'* || "$api_key" == *'"'* ]]; then
    echo "错误: OpenRouter API Key 格式无效。" >&2
    return 2
  fi

  if ! command -v curl >/dev/null 2>&1; then
    echo "错误: 未找到 curl 命令，无法核验 OpenRouter Key 预算硬顶。" >&2
    return 2
  fi
  if ! command -v python3 >/dev/null 2>&1; then
    echo "错误: 未找到 python3 命令，无法解析 OpenRouter Key 预算硬顶。" >&2
    return 2
  fi

  local response=""
  if ! response="$(printf 'header = "Authorization: Bearer %s"\n' "$api_key" | curl --disable -fsS --max-time 10 -K - "$key_url")"; then
    echo "错误: 无法访问 OpenRouter 官方 Key 元数据接口（${key_url}），已阻止未经预算核验的付费调用。" >&2
    return 2
  fi

  python3 - "$response" <<'PY'
import json, math, sys

try:
    payload = json.loads(sys.argv[1])
except Exception as exc:
    sys.stderr.write(f"错误: OpenRouter Key 元数据返回无效 JSON: {exc}\n")
    sys.exit(2)

data = payload.get("data") if isinstance(payload, dict) else None
if not isinstance(data, dict):
    sys.stderr.write("错误: OpenRouter Key 元数据缺少 data 字段，已阻止付费调用。\n")
    sys.exit(2)

def is_positive_finite(val):
    return isinstance(val, (int, float)) and not isinstance(val, bool) and math.isfinite(val) and val > 0

limit = data.get("limit")
if not is_positive_finite(limit):
    sys.stderr.write("错误: 当前 OpenRouter Key 未在服务端设置有效的预算硬顶（Credit Limit），已阻止自动付费调用。\n")
    sys.exit(2)

remaining = data.get("limit_remaining")
if not is_positive_finite(remaining):
    sys.stderr.write(f"错误: 当前 OpenRouter Key 无法确认剩余可用预算（limit_remaining={remaining!r}），已阻止付费调用。\n")
    sys.exit(2)
PY
}

# 生成 Codex 最高优先级权限表的 filesystem TOML inline table，强制 deny 密钥目录与自定义密钥文件
codex_build_secret_deny_toml() {
  local default_dir="$HOME/.config/ai-rules-kit"
  local custom_file="${OPENROUTER_API_KEY_FILE:-}"

  python3 - "$default_dir" "$custom_file" <<'PY'
import json, os, sys

paths = []
def add_path(p):
    if not p:
        return
    expanded = os.path.expanduser(p)
    real = os.path.realpath(expanded)
    abs_p = os.path.abspath(expanded)
    for item in (real, abs_p):
        if item and item not in paths:
            paths.append(item)

add_path(sys.argv[1])
if sys.argv[2]:
    add_path(sys.argv[2])

entries = [f"{json.dumps(p)}=\"deny\"" for p in paths]
print("{" + ",".join(entries) + "}", end="")
PY
}

# 通过 Codex 官方 app-server JSON-RPC（thread/read）校验续接会话的存在性、modelProvider 与 cwd
# 原生兼容未压缩 .jsonl、压缩 .jsonl.zst 与未来存储格式，不依赖猜测磁盘布局
codex_verify_resume_session() {
  local codex_home="$1"
  local session_id="$2"
  local expected_provider="$3"
  local expected_cwd="${4:-}"

  if ! command -v python3 >/dev/null 2>&1; then
    echo "错误: 未找到 python3 命令，无法校验 Codex 续接会话元数据。" >&2
    return 2
  fi

  CODEX_HOME="$codex_home" OPENROUTER_API_KEY="" python3 - "$session_id" "$expected_provider" "$expected_cwd" <<'PY'
import json, os, select, subprocess, sys, time

session_id, expected_provider, expected_cwd = sys.argv[1:4]

env = os.environ.copy()
env.pop("OPENROUTER_API_KEY", None)

try:
    proc = subprocess.Popen(
        ["codex", "app-server", "--stdio"],
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        env=env,
    )
except Exception as exc:
    sys.stderr.write(f"错误: 启动 codex app-server 校验会话失败: {exc}\n")
    sys.exit(2)

def cleanup():
    try:
        proc.terminate()
        proc.wait(timeout=2)
    except Exception:
        try:
            proc.kill()
            proc.wait(timeout=2)
        except Exception:
            pass

try:
    messages = [
        {"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"clientInfo": {"name": "ai-rules-kit-guard", "version": "1.0"}}},
        {"jsonrpc": "2.0", "method": "initialized", "params": {}},
        {"jsonrpc": "2.0", "id": 2, "method": "thread/read", "params": {"threadId": session_id}},
    ]
    for msg in messages:
        proc.stdin.write(json.dumps(msg) + "\n")
    proc.stdin.flush()

    deadline = time.monotonic() + 10.0
    response = None
    fd = proc.stdout.fileno()
    buf = b""
    eof = False
    while time.monotonic() < deadline and response is None:
        while b"\n" in buf:
            raw_line, buf = buf.split(b"\n", 1)
            line = raw_line.decode("utf-8", errors="replace").strip()
            if not line:
                continue
            try:
                obj = json.loads(line)
            except Exception:
                continue
            if isinstance(obj, dict) and obj.get("id") == 2:
                response = obj
                break
        if response is not None or eof:
            break
        remaining = max(0.05, deadline - time.monotonic())
        ready, _, _ = select.select([fd], [], [], remaining)
        if not ready:
            break
        chunk = os.read(fd, 4096)
        if not chunk:
            eof = True
        else:
            buf += chunk
    if response is None and buf.strip():
        try:
            obj = json.loads(buf.decode("utf-8", errors="replace").strip())
            if isinstance(obj, dict) and obj.get("id") == 2:
                response = obj
        except Exception:
            pass
finally:
    cleanup()

if response is None:
    sys.stderr.write(f"错误: 无法通过 codex app-server 读取会话 {session_id} 元数据，已阻止 --resume 操作。\n")
    sys.exit(2)

if "error" in response:
    err_msg = response["error"].get("message", "未知错误") if isinstance(response["error"], dict) else str(response["error"])
    sys.stderr.write(f"错误: 会话 {session_id} 不可续接（{err_msg}）；已阻止可能静默新建空会话的 --resume 操作，请核对会话 ID 或重新发起完整会话。\n")
    sys.exit(2)

thread = (response.get("result") or {}).get("thread")
if not isinstance(thread, dict):
    sys.stderr.write(f"错误: 会话 {session_id} 元数据缺失，已阻止 --resume 操作。\n")
    sys.exit(2)

actual_provider = thread.get("modelProvider") or ""
if actual_provider != expected_provider:
    sys.stderr.write(
        f"错误: 会话 {session_id} 的 provider 为 '{actual_provider}'，与当前模式要求的 '{expected_provider}' 不匹配（严禁跨 provider --resume，请重新发起完整会话）。\n"
    )
    sys.exit(2)

if expected_cwd:
    actual_cwd = thread.get("cwd") or ""
    if not actual_cwd or os.path.realpath(actual_cwd) != os.path.realpath(expected_cwd):
        sys.stderr.write(
            f"错误: 会话 {session_id} 的工作目录为 '{actual_cwd}'，与当前目录 '{expected_cwd}' 不一致，已阻止续接。\n"
        )
        sys.exit(2)
PY
}
