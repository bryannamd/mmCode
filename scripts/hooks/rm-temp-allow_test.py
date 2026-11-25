#!/usr/bin/env python3
"""rm-temp-allow.py 자체 검사. 실행: python3 ~/.claude/hooks/rm-temp-allow_test.py"""
import importlib.util
import json
import os
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
HOOK = os.path.join(HERE, "rm-temp-allow.py")
spec = importlib.util.spec_from_file_location("rmhook", HOOK)
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)

SID = "11111111-2222-3333-4444-555555555555"
PAD = "/private/tmp/claude-501/-proj/" + SID + "/scratchpad"

ALLOW = [
    "rm -rf /tmp/foo",
    "rm -rf /private/tmp/foo/bar",
    "rm -f /tmp/foo/a.txt /tmp/foo/b.txt",
    "rm -rf /tmp/foo/*",
    "rm -rf /tmp/foo/*.log 2>/dev/null",
    "rm -rf " + PAD + "/hero/x",
    "rm -rf " + PAD + "/hero/*.png",
    "rtk rm -rf /tmp/foo",
    "/bin/rm -rf /tmp/foo",
    "rm -rf /tmp/foo && mkdir -p /tmp/foo && echo done",
    "cd /Users/bryan/proj && rm -rf /tmp/foo; true",
    "rm -rf -- /tmp/foo",
    "rm --recursive --force /tmp/foo",
    "rm -rf /tmp/foo || true",
    "rm -rf /var/folders/ab/cdef/T/tmp.123/x",
]
ASK = [
    "ls /tmp",  # rm 이 없다
    "rm -rf /tmp",
    "rm -rf /tmp/",
    "rm -rf /tmp/*",
    "rm -rf /private/tmp/*",
    "rm -rf /tmp/../Users/bryan",
    "rm -rf /tmp/foo/../../Users/bryan",
    "rm -rf /Users/bryan/proj/node_modules",
    "rm -rf node_modules",
    "rm -rf ./build",
    "rm -rf ~",
    "rm -rf ~/x",
    "rm -rf $TMPDIR/x",
    "rm -rf /tmp/$X",
    "rm -rf `echo /tmp/x`",
    "rm -rf $(echo /tmp/x)",
    "rm -rf /tmp/foo /Users/bryan/x",
    'rm -rf /tmp/a ";" echo /Users/bryan/x',
    "rm -rf /tmp/a ';' echo /Users/bryan/x",
    "echo a'b 'c ; rm -rf /Users/z 'd'",
    "rm -rf /tmp/a | echo /Users/bryan/x",
    "rm -rf /tmp/foo && git push",
    "rm -rf /tmp/foo && curl http://x",
    "rm -rf /tmp/foo & rm -rf /Users/bryan",
    "rm -rf /tmp/foo > /Users/bryan/out",
    "rm -rf /tmp/foo\nrm -rf /Users/bryan",
    "sudo rm -rf /tmp/foo",
    "FOO=1 rm -rf /tmp/foo",
    "command rm -rf /tmp/foo",
    "rm -rf --no-preserve-root /tmp/foo",
    "rm -rf /tmp/{a,../../Users}",
    "rm -rf /tmp/*/x",
    "rm -rf /tmp/foo/*/",
    "rm -rf /tmp/foo\\ bar",
    "rm -rf /tmp//foo",
    "rm -rf /tmp/./foo",
    "rm -rf",
    "rm -rf /private/tmp/claude-501",
    "rm -rf /private/tmp/claude-501/-proj",
    "rm -rf /private/tmp/claude-501/-proj/" + SID,
    "rm -rf " + PAD,
    "rm -rf " + PAD + "/",
    "rm -rf " + PAD + "/*",
    "rm -rf /private/tmp/claude-501/-proj/other-session/scratchpad/x",
    "rm -rf /tmp/claude-501/-proj/other-session/scratchpad/x",
    "rm -rf /var/folders/ab/cdef/T",
    "rm -rf /var/folders/ab/cdef/T/*",
    "rm -rf /var/folders/ab/cdef/C/x",
    "mkdir -p /Users/bryan/x && rm -rf /tmp/foo",
    "rm -rf /etc",
    "rm -rf /",
]

fail = 0
for c in ALLOW:
    if not m.decide(c, SID):
        fail += 1
        print("허용이어야 함:", repr(c))
for c in ASK:
    if m.decide(c, SID):
        fail += 1
        print("묻기여야 함:", repr(c))

# 심볼릭 링크: 임시 폴더 안의 링크가 밖을 가리키면 묻는다.
with tempfile.TemporaryDirectory(dir="/tmp") as d:
    outside = os.path.expanduser("~")
    os.symlink(outside, os.path.join(d, "link"))
    os.mkdir(os.path.join(d, "real"))
    for c, want in [
        ("rm -rf " + d + "/link/", False),
        ("rm -rf " + d + "/link", False),
        ("rm -rf " + d + "/link/Documents", False),
        ("rm -rf " + d + "/link/*", False),
        ("rm -rf " + d + "/real", True),
        ("rm -rf " + d + "/real/*", True),
    ]:
        if m.decide(c, SID) != want:
            fail += 1
            print("링크 검사 실패:", repr(c), "기대", want)


def run(payload):
    p = subprocess.run([sys.executable, HOOK], input=json.dumps(payload), capture_output=True, text=True)
    return p.returncode, p.stdout


base = {"tool_name": "Bash", "session_id": SID, "tool_input": {"command": "rm -rf /tmp/rm-temp-allow-selftest"}}
rc, out = run({**base, "permission_mode": "auto"})
if rc != 0 or json.loads(out)["hookSpecificOutput"]["decision"]["behavior"] != "allow":
    fail += 1
    print("auto 모드 허용 출력 실패:", rc, out)
for mode in ("default", "plan", "acceptEdits", None):
    rc, out = run({**base, "permission_mode": mode})
    if rc != 0 or out:
        fail += 1
        print("auto 가 아닌데 출력함:", mode, out)
rc, out = run({**base, "permission_mode": "auto", "tool_input": {"command": "rm -rf ~/x"}})
if rc != 0 or out:
    fail += 1
    print("위험 명령에 출력함:", out)
p = subprocess.run([sys.executable, HOOK], input="not json", capture_output=True, text=True)
if p.returncode != 0 or p.stdout:
    fail += 1
    print("잘못된 입력 처리 실패")

# PreToolUse: 형식이 틀린 rm 은 auto 모드에서 거절한다. 형식이 맞거나 rm 이 아니면 조용하다.
DENY = [
    "rm -rf r1 && mkdir r1 && cd r1 && git init -q",
    "rm -f CaseT",
    "S=/tmp/x; rm -rf $S/run1",
    "cd /x; S=/tmp/a; rm -f $S/perf.txt; cargo test",
    "rm -rf /tmp/foo && git push",
    "rm -rf /tmp/foo | cat",
    "rm -rf ./build",
    "rm -rf ~/x",
    'rm -rf "/tmp/a b"',
    "rtk rm -rf node_modules",
    "for i in 1 2; do rm -rf x$i; done",
    "rm -rf /tmp/../Users/bryan",
    "echo hi\nrm -rf build",
    "(rm -rf out)",
]
QUIET = [
    "rm -rf /tmp/foo",
    "rm -rf /tmp/foo && mkdir -p /tmp/foo && echo done",
    "rm -rf /Users/bryan/proj/node_modules",  # 형식은 맞다. 승인 창에서 사용자가 정한다.
    "rm file.txt",  # ask 규칙에 안 걸린다
    "ls /tmp",
    "git rm -r foo",
    'echo "rm -rf x"',
    "git commit -m 'rm -rf 를 막는다'",
    "git commit -F - <<'EOF'\nrm -rf 를 물으면 멈춘다\nEOF",
    'git commit -m "첫 줄\nrm -rf x 둘째 줄"',
    "find . -name x -exec rm -rf {} +",
    "grep -n 'rm -rf' a.sh; echo done",
]


def pre(cmd, mode="auto"):
    rc, out = run({"hook_event_name": "PreToolUse", "tool_name": "Bash", "session_id": SID,
                   "permission_mode": mode, "tool_input": {"command": cmd}})
    if rc != 0:
        return "error"
    if not out:
        return "quiet"
    return json.loads(out)["hookSpecificOutput"]["permissionDecision"]


for c in DENY:
    if pre(c) != "deny":
        fail += 1
        print("거절이어야 함:", repr(c))
    if pre(c, "default") != "quiet":
        fail += 1
        print("auto 가 아닌데 거절함:", repr(c))
for c in QUIET:
    if pre(c) != "quiet":
        fail += 1
        print("조용해야 함:", repr(c))

print("실패 %d건 (허용 %d, 묻기 %d, 거절 %d, 조용 %d 사례)" % (fail, len(ALLOW), len(ASK), len(DENY), len(QUIET)))
sys.exit(1 if fail else 0)
