#!/usr/bin/env bash
# 임시 경로 rm 허용 훅(scripts/hooks/rm-temp-allow.py)의 자체 검사를 돌린다.
set -uo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
/usr/bin/python3 "$root/scripts/hooks/rm-temp-allow_test.py"
