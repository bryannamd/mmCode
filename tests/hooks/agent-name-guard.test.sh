#!/usr/bin/env bash
# 이름 붙인 Agent 호출을 거절하는 훅(scripts/hooks/agent-name-guard.py)의 자체 검사를 돌린다.
set -uo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
/usr/bin/python3 "$root/scripts/hooks/agent-name-guard_test.py"
