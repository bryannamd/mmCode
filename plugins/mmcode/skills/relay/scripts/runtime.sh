#!/usr/bin/env bash
# relay 실행 주체를 출력한다. 역할을 주면 해당 Codex 세션을 시작한다.
relay_kind() {
  local kind=${ROTATE_KIND:-}
  if [ -z "$kind" ]; then
    kind=claude
    if [ -n "${CLAUDECODE:-}" ]; then :
    elif [ -n "${CODEX_THREAD_ID:-}${CODEX_SANDBOX:-}" ]; then kind=codex
    elif [ -n "${ANTIGRAVITY_AGENT:-}" ]; then kind=agy; fi
  fi
  case "$kind" in
    claude|codex|agy) echo "$kind" ;;
    *) echo "ROTATE_KIND 값이 잘못됐다: $kind" >&2; return 2 ;;
  esac
}

codex_command() {
  local model=gpt-6.3-astra level
  case "$1" in
    simple) model=gpt-6.2-sol; level=low ;;
    worker) level=medium ;;
    planner|complex|review) level=high ;;
    risk|integration) level=xhigh ;;
    *) echo "알 수 없는 Codex 역할: $1" >&2; return 2 ;;
  esac
  level=${2:-$level}
  case "$level" in low|medium|high|xhigh|max) ;; *) echo "잘못된 effort: $level" >&2; return 2 ;; esac
  agent_cmd=(codex --no-daemon -m "$model" -c "model_reasoning_effort=$level" -c service_tier=default)
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  set -euo pipefail
  if [ "$#" -eq 0 ]; then relay_kind; exit; fi
  [ "$#" -le 2 ] || { echo "사용: runtime.sh [역할 [effort]]" >&2; exit 2; }
  codex_command "$@"
  exec "${agent_cmd[@]}"
fi
