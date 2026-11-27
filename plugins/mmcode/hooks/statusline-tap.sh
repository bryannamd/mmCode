#!/bin/sh
# Claude Code 상태줄 입력(JSON)에서 컨텍스트 사용률을 꺼내 context-guard.py 가 읽을 파일로 남긴다.
# 훅 입력에는 사용률과 창 크기가 없고 상태줄 입력에만 있어서 둔다(Codex 는 대화 기록에 있어 필요 없다).
# 쓰는 법: 상태줄 스크립트에서 입력을 그대로 넘긴다.  printf '%s' "$input" | sh <이 파일> &
# 실패해도 상태줄을 방해하지 않는다.
command -v python3 >/dev/null 2>&1 || exit 0
python3 -c '
import json, os, sys, tempfile
try:
    d = json.load(sys.stdin)
    sid, pct = d.get("session_id"), (d.get("context_window") or {}).get("used_percentage")
    if not sid or pct is None:
        raise SystemExit
    folder = os.path.join(tempfile.gettempdir(), "mmcode-ctx")
    os.makedirs(folder, exist_ok=True)
    tmp = os.path.join(folder, sid + ".tmp")
    with open(tmp, "w") as f:
        json.dump({"used_percentage": pct}, f)
    os.replace(tmp, os.path.join(folder, sid + ".json"))
except Exception:
    pass
' 2>/dev/null
exit 0
