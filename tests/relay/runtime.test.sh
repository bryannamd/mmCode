#!/usr/bin/env bash
# 실제 모델을 호출하지 않고 CLI 인자를 비교한다.
set -eu
runtime="$(dirname "$0")/../../plugins/mmcode/skills/relay/scripts/runtime.sh"
fake=$(mktemp -d)
trap 'rm -f "$fake/codex"; rmdir "$fake"' EXIT
printf '%s\n' '#!/bin/sh' 'echo "$@"' > "$fake/codex"
chmod +x "$fake/codex"
export PATH="$fake:$PATH"
unset ROTATE_KIND CLAUDECODE CODEX_THREAD_ID CODEX_SANDBOX ANTIGRAVITY_AGENT
[ "$(bash "$runtime")" = claude ]
[ "$(CODEX_SANDBOX=seatbelt bash "$runtime")" = codex ]
[ "$(CLAUDECODE=1 CODEX_THREAD_ID=fixture bash "$runtime")" = claude ]
[ "$(ANTIGRAVITY_AGENT=1 bash "$runtime")" = agy ]
[ "$(CLAUDECODE=1 ANTIGRAVITY_AGENT=1 bash "$runtime")" = claude ]
check() {
  local model=$1 effort=$2
  shift 2
  [ "$(bash "$runtime" "$@")" = "--no-daemon -m $model -c model_reasoning_effort=$effort -c service_tier=default" ]
}
check gpt-6.2-sol low simple
check gpt-6.3-astra medium worker
for role in planner complex review; do check gpt-6.3-astra high "$role"; done
for role in risk integration; do check gpt-6.3-astra xhigh "$role"; done
check gpt-6.3-astra max risk max
if bash "$runtime" unknown 2>/dev/null || bash "$runtime" worker wrong 2>/dev/null; then exit 1; fi
echo "PASS 실행 주체와 역할별 Codex 인자"
