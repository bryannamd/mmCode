#!/usr/bin/env python3
"""컨텍스트 사용률이 기준(기본 70%) 이상이면 도구별 인계 규칙을 안내하는 UserPromptSubmit 훅.

Claude Code와 Codex가 같은 hooks.json으로 부른다. 표준 라이브러리만 쓴다.
사용률을 구하는 곳(앞에서부터):
  1. 상태줄이 남긴 값: $TMPDIR/mmcode-ctx/<session_id>.json 의 used_percentage (Claude, statusline-tap.sh)
  2. Codex 대화 기록(transcript_path): 마지막 token_count 의 last_token_usage.input_tokens / model_context_window
  3. Claude 대화 기록(transcript_path): 마지막 assistant usage 의 입력 토큰 합 / 창 크기
     창 크기는 MMCODE_CONTEXT_WINDOW, 없으면 200k를 넘은 경우에만 1M으로 본다(200k 창인지 1M 창인지 훅은 알 수 없다).
사용률을 모르면 아무것도 넣지 않는다(추정으로 경고하지 않는다). 기준은 MMCODE_CONTEXT_THRESHOLD(%)로 바꾼다.
어떤 오류가 나도 프롬프트를 막지 않는다(항상 exit 0).
"""
import json
import os
import sys
import tempfile

THRESHOLD = float(os.environ.get("MMCODE_CONTEXT_THRESHOLD", "70"))
TAIL_BYTES = 4_000_000  # 긴 대화 기록은 끝부분만 읽는다


def tail_lines(path):
    with open(path, "rb") as f:
        f.seek(0, os.SEEK_END)
        f.seek(max(0, f.tell() - TAIL_BYTES))
        return f.read().decode("utf-8", "replace").splitlines()


def from_tap(session_id):
    path = os.path.join(tempfile.gettempdir(), "mmcode-ctx", f"{session_id}.json")
    with open(path, encoding="utf-8") as f:
        return float(json.load(f)["used_percentage"])


def from_transcript(path):
    codex = claude = None
    for line in tail_lines(path):
        try:
            o = json.loads(line)
        except ValueError:
            continue
        p = o.get("payload") or {}
        info = p.get("info") if p.get("type") == "token_count" else None
        if info and info.get("model_context_window"):
            codex = 100 * info["last_token_usage"]["input_tokens"] / info["model_context_window"]
        m = o.get("message")
        if o.get("type") == "assistant" and not o.get("isSidechain") and isinstance(m, dict) and m.get("usage"):
            u = m["usage"]
            claude = sum(u.get(k) or 0 for k in ("input_tokens", "cache_read_input_tokens", "cache_creation_input_tokens"))
    if codex is not None:
        return codex, "AGENTS.md"
    if claude:
        window = int(os.environ.get("MMCODE_CONTEXT_WINDOW", "0")) or (1_000_000 if claude > 200_000 else 0)
        return (100 * claude / window, "CLAUDE.md") if window else None
    return None


def usage(payload):
    sid = payload.get("session_id")
    if sid:
        try:
            return from_tap(sid), "CLAUDE.md"
        except (OSError, ValueError, KeyError, TypeError):
            pass
    path = payload.get("transcript_path")
    return from_transcript(path) if path and os.path.isfile(path) else None


def main():
    try:
        reading = usage(json.load(sys.stdin))
    except Exception:
        return
    if reading is None:
        return
    pct, rules = reading
    if pct < THRESHOLD:
        return
    text = (
        f"컨텍스트 사용률 {pct:.0f}% (기준 {THRESHOLD:.0f}%). "
        f"현재 작업 단위를 마친 뒤 적용 중인 {rules}의 세션 인계 규칙을 따른다. "
        "자동 인계 지시가 없으면 현재 세션을 유지한다. "
        "인계할 때는 목표, 바꾼 파일과 미커밋 상태, 검증 결과, 남은 일을 기록한다. "
        "커밋과 푸시는 기존 승인 규칙을 따른다."
    )
    print(json.dumps({"hookSpecificOutput": {"hookEventName": "UserPromptSubmit", "additionalContext": text}}, ensure_ascii=False))


if __name__ == "__main__":
    main()
