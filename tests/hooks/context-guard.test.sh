#!/usr/bin/env bash
# 실제 대화 기록을 읽지 않고 두 도구의 UserPromptSubmit 응답을 검사한다.
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
python3 -B - "$root/plugins/mmcode/hooks/context-guard.py" <<'PY'
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile

with tempfile.TemporaryDirectory() as tmp:
    log = Path(tmp) / "events.jsonl"
    env = dict(os.environ, TMPDIR=tmp, MMCODE_CONTEXT_WINDOW="100", MMCODE_CONTEXT_THRESHOLD="70")

    def check(payload, rules=None):
        out = subprocess.check_output([sys.executable, sys.argv[1]], env=env,
                                      input=json.dumps(payload), text=True)
        if not rules:
            assert not out.strip(), out
            return
        result = json.loads(out)["hookSpecificOutput"]
        assert result["hookEventName"] == "UserPromptSubmit"
        text = result["additionalContext"]
        assert [r for r in ("CLAUDE.md", "AGENTS.md") if r in text] == [rules], text
        assert "묻지 말고" not in text and "HANDOFF_RULES.md" not in text, text

        assert "자동 압축" in text and "교체하지 않는다" in text, text

    payload = {"transcript_path": str(log)}
    check(payload)
    for tokens in (69, 70):
        info = {"model_context_window": 100, "last_token_usage": {"input_tokens": tokens}}
        log.write_text(json.dumps({"payload": {"type": "token_count", "info": info}}))
        check(payload, "AGENTS.md" if tokens == 70 else None)
        log.write_text(json.dumps({"type": "assistant", "message": {"usage": {"input_tokens": tokens}}}))
        check(payload, "CLAUDE.md" if tokens == 70 else None)

    env.pop("MMCODE_CONTEXT_WINDOW")
    log.write_text(json.dumps({"type": "assistant", "message": {"usage": {"input_tokens": 900000}}}))
    check(payload)

    tap = Path(tmp) / "mmcode-ctx" / "example.json"
    tap.parent.mkdir()
    tap.write_text(json.dumps({"used_percentage": 80}))
    check({"session_id": "example"}, "CLAUDE.md")
print("PASS context-guard: Codex·Claude 기록, 기준값, 미확인, Claude 상태줄")
PY
