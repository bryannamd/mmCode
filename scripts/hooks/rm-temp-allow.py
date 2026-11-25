#!/usr/bin/env python3
"""PermissionRequest 훅: 임시 경로만 지우는 rm 은 auto 모드에서 묻지 않고 허용한다.

허용이 아니면 아무것도 출력하지 않는다. 그러면 평소대로 승인 창이 뜬다(거절은 하지 않는다).
판단이 애매하면 항상 "출력 없음" 쪽으로 간다.

허용 조건(전부 만족):
- permission_mode 가 auto.
- 명령에 따옴표, 역슬래시, 변수·치환·리다이렉트·파이프·중괄호·물결표, 줄바꿈이 없다.
  (`2>/dev/null`, `>/dev/null`, `2>&1` 은 지우고 본다.)
  따옴표가 없으므로 공백 나누기가 셸의 단어 나누기와 같다.
- `&&`, `||`, `;` 로 나눈 모든 조각이 rm(안전한 대상), mkdir(안전한 대상), cd, echo, true, :, pwd 중 하나다.
- rm 대상은 절대 경로이고 `..` 이 없다. 심볼릭 링크를 풀어도 아래 뿌리 안에 있다.
  - /private/tmp/<이름>/…            (<이름> 이 claude- 로 시작하지 않음)
  - /private/tmp/claude-<uid>/<프로젝트>/<이 세션 id>/scratchpad/<이름>/…
  - /private/var/folders/<a>/<b>/T/<이름>/…
  뿌리 바로 아래 첫 이름에는 글롭을 못 쓴다(`/tmp/*` 불가). 글롭은 마지막 이름에만 쓸 수 있다.
"""
import json
import os
import re
import sys
import time

SAFE_REDIRECT = re.compile(r"\s*(?:2>&1|(?:&>|2>|1>|>)\s*/dev/null)(?=\s|$|;|&|\|)")
FORBIDDEN = set("'\"\\$`()<>{}~!#\n\r\t|&")  # &&·|| 는 미리 다른 문자로 바꾼 뒤 검사한다
GLOB = set("*?[]")
RM_SHORT = re.compile(r"^-[rRfvd]+$")
RM_LONG = {"--recursive", "--force", "--verbose", "--dir"}
LOG = os.path.expanduser("~/.claude/logs/rm-temp-allow.log")


def has_glob(s):
    return any(c in GLOB for c in s)


def under_root(real, session_id, globbed_last):
    """풀린 절대 경로 real 이 허용 뿌리 안이면 True. globbed_last: 마지막 이름이 글롭."""
    parts = [p for p in real.split("/") if p]

    def below(anchor_len):
        rest = parts[anchor_len:]
        if not rest:
            return False
        # 뿌리 바로 아래 첫 이름은 글롭이 아니어야 한다.
        return not (len(rest) == 1 and globbed_last)

    if parts[:2] == ["private", "tmp"] and len(parts) >= 3:
        if parts[2].startswith("claude-"):
            if not session_id or len(parts) < 7:
                return False
            return parts[4] == session_id and parts[5] == "scratchpad" and below(6)
        return below(2)
    if parts[:3] == ["private", "var", "folders"] and len(parts) >= 7 and parts[5] == "T":
        return below(6)
    return False


def safe_path(tok, session_id, allow_glob):
    if not tok.startswith("/") or "//" in tok:
        return False
    trailing = tok.endswith("/")
    comps = [c for c in tok.split("/") if c]
    if not comps or any(c in (".", "..") for c in comps):
        return False
    globbed = [has_glob(c) for c in comps]
    if any(globbed[:-1]):
        return False  # 글롭은 마지막 이름에만
    if globbed[-1]:
        if not allow_glob or trailing:
            return False
        parent = os.path.realpath("/" + "/".join(comps[:-1]))
        return under_root(parent + "/" + comps[-1], session_id, True)
    path = "/" + "/".join(comps)
    parent = os.path.realpath(os.path.dirname(path))
    # 링크 자체를 지우는 경우와, 링크를 따라가는 경우(끝 슬래시) 둘 다 뿌리 안이어야 한다.
    return under_root(parent + "/" + comps[-1], session_id, False) and under_root(
        os.path.realpath(path), session_id, False
    )


def safe_rm(args, session_id):
    targets = []
    opts_done = False
    for a in args:
        if not opts_done and a == "--":
            opts_done = True
        elif not opts_done and a.startswith("-"):
            if not (RM_SHORT.match(a) or a in RM_LONG):
                return False
        else:
            targets.append(a)
    return bool(targets) and all(safe_path(t, session_id, True) for t in targets)


def safe_mkdir(args, session_id):
    paths = [a for a in args if a not in ("-p", "-v", "-pv", "-vp")]
    if any(a.startswith("-") for a in paths):
        return False
    return bool(paths) and all(safe_path(p, session_id, False) for p in paths)


def safe_segment(words, session_id):
    if words and words[0] == "rtk":
        words = words[1:]
    if not words:
        return False
    cmd, args = words[0], words[1:]
    if cmd in ("rm", "/bin/rm"):
        return safe_rm(args, session_id)
    if cmd == "mkdir":
        return safe_mkdir(args, session_id)
    if cmd == "cd":
        return len(args) == 1 and not has_glob(args[0])
    if cmd in ("echo", "true", ":", "pwd"):
        return not any(has_glob(a) for a in args)
    return False


def decide(command, session_id):
    """허용이면 True. rm 이 하나도 없으면 False(이 훅이 맡을 일이 아니다)."""
    if not isinstance(command, str) or not command.strip():
        return False
    cmd = SAFE_REDIRECT.sub(" ", command)
    cmd = cmd.replace("&&", "\x00").replace("||", "\x00").replace(";", "\x00")
    if any(c in FORBIDDEN for c in cmd):
        return False
    segments = [s.split(" ") for s in cmd.split("\x00")]
    segments = [[w for w in s if w] for s in segments]
    if any(not s for s in segments):
        return False
    saw_rm = any(
        (s[1] if s[0] == "rtk" and len(s) > 1 else s[0]) in ("rm", "/bin/rm") for s in segments
    )
    return saw_rm and all(safe_segment(s, session_id) for s in segments)


def main():
    try:
        data = json.load(sys.stdin)
    except Exception:
        return
    if data.get("tool_name") != "Bash" or data.get("permission_mode") != "auto":
        return
    command = (data.get("tool_input") or {}).get("command")
    try:
        ok = decide(command, data.get("session_id") or "")
    except Exception:
        return
    if not ok:
        return
    try:
        os.makedirs(os.path.dirname(LOG), exist_ok=True)
        with open(LOG, "a") as f:
            f.write(time.strftime("%Y-%m-%d %H:%M:%S") + "\tallow\t" + command + "\n")
    except Exception:
        pass
    json.dump(
        {"hookSpecificOutput": {"hookEventName": "PermissionRequest", "decision": {"behavior": "allow"}}},
        sys.stdout,
    )


if __name__ == "__main__":
    main()
