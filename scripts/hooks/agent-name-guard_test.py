#!/usr/bin/env python3
"""agent-name-guard.py 자체 검사. 실행: python3 ~/.claude/hooks/agent-name-guard_test.py"""
import importlib.util
import json
import os
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
HOOK = os.path.join(HERE, "agent-name-guard.py")
spec = importlib.util.spec_from_file_location("guard", HOOK)
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)


def call(ti, tool="Agent"):
    return {"tool_name": tool, "tool_input": ti}


DENY = [
    call({"name": "e1", "description": "엔진 구현", "prompt": "…"}),
    call({"name": "worker", "description": "구현", "prompt": "…", "model": "opus"}),
    call({"name": "t1", "description": " team 작업", "prompt": "…"}),  # [team] 표시가 아니다
    call({"name": "old", "description": "구현", "prompt": "…"}, tool="Task"),
]
ALLOW = [
    call({"description": "엔진 구현", "prompt": "…"}),  # 이름 없음
    call({"name": "", "description": "구현", "prompt": "…"}),
    call({"name": "   ", "description": "구현", "prompt": "…"}),
    call({"name": "f", "subagent_type": "fork", "description": "갈래", "prompt": "…"}),
    call({"name": "w", "isolation": "worktree", "description": "구현", "prompt": "…"}),
    call({"name": "mate", "description": "[team] 오래 두는 검수자", "prompt": "…"}),
    call({"name": "mate", "description": "  [TEAM] 검수자", "prompt": "…"}),
    {"tool_name": "Bash", "tool_input": {"name": "x", "command": "ls"}},  # 다른 도구
    {"tool_name": "Agent"},  # 입력 없음
    {"tool_name": "Agent", "tool_input": "x"},
    "x",
]

fail = 0
for d in DENY:
    if m.decide(d, True) is None:
        fail += 1
        print("거절해야 하는데 통과:", json.dumps(d, ensure_ascii=False))
for d in ALLOW:
    if m.decide(d, True) is not None:
        fail += 1
        print("통과해야 하는데 거절:", json.dumps(d, ensure_ascii=False))
# agent teams 가 꺼져 있으면 이름이 있어도 거절하지 않는다(그때는 일반 서브에이전트로 뜬다).
for d in DENY:
    if m.decide(d, False) is not None:
        fail += 1
        print("teams 꺼짐인데 거절:", json.dumps(d, ensure_ascii=False))

# 켜짐 판정: 환경변수가 먼저, 없으면 설정 파일의 env, 읽지 못하면 꺼짐.
with tempfile.TemporaryDirectory() as td:
    on = os.path.join(td, "on.json")
    off = os.path.join(td, "off.json")
    bad = os.path.join(td, "bad.json")
    with open(on, "w") as f:
        json.dump({"env": {"CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS": "1"}}, f)
    with open(off, "w") as f:
        json.dump({"env": {}}, f)
    with open(bad, "w") as f:
        f.write("{")
    checks = [
        (m.teams_on({"CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS": "1"}, off), True),
        (m.teams_on({"CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS": "0"}, on), False),
        (m.teams_on({}, on), True),
        (m.teams_on({}, off), False),
        (m.teams_on({}, bad), False),
        (m.teams_on({}, os.path.join(td, "none.json")), False),
    ]
    for i, (got, want) in enumerate(checks):
        if got != want:
            fail += 1
            print(f"켜짐 판정 {i}: {got} != {want}")


# 실제 실행: 표준 입력으로 받아 거절 JSON 을 내거나 아무것도 내지 않는다.
def run(d, env_val):
    env = dict(os.environ)
    env["CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS"] = env_val
    r = subprocess.run([sys.executable, HOOK], input=json.dumps(d), capture_output=True, text=True, env=env)
    return r.returncode, r.stdout


code, out = run(DENY[0], "1")
o = json.loads(out) if out else {}
if code != 0 or o.get("hookSpecificOutput", {}).get("permissionDecision") != "deny" or "name" not in o["hookSpecificOutput"].get("permissionDecisionReason", ""):
    fail += 1
    print("실행(거절) 결과가 다름:", code, out[:200])
for d, v in [(ALLOW[0], "1"), (DENY[0], "0")]:
    code, out = run(d, v)
    if code != 0 or out:
        fail += 1
        print("실행(통과) 결과가 다름:", code, out[:200])
r = subprocess.run([sys.executable, HOOK], input="not json", capture_output=True, text=True)
if r.returncode != 0 or r.stdout:
    fail += 1
    print("깨진 입력에서 조용히 끝나지 않음:", r.returncode, r.stdout[:100])

print("실패", fail, "건" if fail else "건 · 전부 통과")
sys.exit(1 if fail else 0)
