#!/usr/bin/env python3
"""이름을 붙인 Agent 호출을 거절해, 끝난 일꾼이 작업 목록에 쌓이지 않게 하는 훅. PreToolUse(Agent)에 등록한다.

왜: agent teams 가 켜진 세션(CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS=1)에서는 `name` 을 붙인 Agent 호출이
서브에이전트가 아니라 teammate 로 뜬다. teammate 는 일을 마쳐도 끝나지 않고 idle 로 남아 메시지를 기다린다.
자동으로 닫는 설정은 없다. 그래서 긴 세션에서 수십 개가 쌓이고 `/restart` 가 막힌다
(2026-12-03 saju: idle teammate 41개, 가장 오래된 것은 6일 전).
이름 없이 띄운 서브에이전트는 결과를 돌려주고 끝난다. 이어서 지시할 때는 agentId 로 SendMessage 를 보내면 된다.

거절 조건(전부 만족):
- 도구가 Agent(옛 이름 Task)이고 `name` 이 비어 있지 않다.
- agent teams 가 켜져 있다(훅 환경변수, 없으면 ~/.claude/settings.json 의 env).
- fork 가 아니고 isolation 을 쓰지 않는다(이 둘은 teammate 로 뜨지 않는다).
- description 이 `[team]` 으로 시작하지 않는다(일부러 남겨 두는 팀원이라는 표시).

판단이 애매하면 항상 "출력 없음"으로 간다. 그러면 평소대로 실행된다.
"""
import json
import os
import sys

REASON = (
    "name 을 붙인 Agent 는 이 세션에서 teammate 로 떠서, 일을 마쳐도 idle 로 남아 작업 목록에 쌓이고 /restart 를 막는다. "
    "name 인자를 빼고 같은 내용으로 다시 불러라. 같은 일꾼에게 이어서 지시할 때는 결과에 나온 agentId 로 SendMessage 를 보낸다. "
    "일이 끝난 뒤에도 남아 있어야 하는 팀원이 꼭 필요하면 description 을 [team] 으로 시작하고, 보고를 승인한 뒤 TaskStop 으로 닫아라."
)
ON = {"1", "true", "on", "yes"}


def teams_on(env=os.environ, settings_path=os.path.expanduser("~/.claude/settings.json")):
    """agent teams 가 켜져 있는가. 환경변수를 먼저 보고, 없으면 전역 설정의 env 를 본다. 읽지 못하면 꺼진 것으로 본다."""
    v = env.get("CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS")
    if v is None:
        try:
            with open(settings_path, encoding="utf-8") as f:
                v = (json.load(f).get("env") or {}).get("CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS")
        except (OSError, ValueError, AttributeError):
            return False
    return str(v).strip().lower() in ON


def decide(data, on):
    """거절 사유를 돌려준다. 거절하지 않으면 None."""
    if not isinstance(data, dict) or data.get("tool_name") not in ("Agent", "Task"):
        return None
    ti = data.get("tool_input")
    if not isinstance(ti, dict):
        return None
    name = ti.get("name")
    if not isinstance(name, str) or not name.strip():
        return None
    if not on or ti.get("subagent_type") == "fork" or ti.get("isolation"):
        return None
    desc = ti.get("description")
    if isinstance(desc, str) and desc.lstrip().lower().startswith("[team]"):
        return None
    return REASON


def main():
    try:
        data = json.load(sys.stdin)
    except ValueError:
        return
    reason = decide(data, teams_on())
    if reason:
        json.dump(
            {"hookSpecificOutput": {"hookEventName": "PreToolUse", "permissionDecision": "deny", "permissionDecisionReason": reason}},
            sys.stdout,
            ensure_ascii=False,
        )


if __name__ == "__main__":
    main()
