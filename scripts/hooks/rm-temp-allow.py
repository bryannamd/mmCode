#!/usr/bin/env python3
"""auto 모드에서 rm 때문에 승인 창이 뜨지 않게 하는 훅. 두 이벤트에 등록한다.

- PermissionRequest: 임시 경로만 지우는 rm 은 묻지 않고 허용한다.
- PreToolUse: 형식이 틀린 rm(상대 경로·변수·따옴표·다른 명령과 섞임)은 승인 창을 띄우지 않고 거절한다.
  거절 사유에 올바른 형식을 적어 에이전트가 다시 부르게 한다. 새로 허용하는 것은 없다.
  형식은 맞지만 임시 경로 밖을 지우는 rm 은 거절하지 않는다. 평소대로 승인 창이 뜬다.

- PreToolUse(모든 모드): `rtk proxy`·`rtk bypass` 로 감싼 `rm -r/-f` 와 git 변경 명령은 거절한다.
  전역 ask·deny 규칙은 명령 앞부분만 보므로 감싼 명령은 걸리지 않는다. 감싸지 않은 형태로 다시 부르게 한다.
  읽기 명령(grep·cat·git log 등)을 감싼 것은 건드리지 않는다.

rm 판단이 애매하면 항상 "출력 없음" 쪽으로 간다. 그러면 평소대로 승인 창이 뜬다.
감싼 명령을 나누지 못하면(따옴표가 줄을 넘음) 명령 전체에서 찾는다. 이때는 거절 쪽으로 간다.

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
import shlex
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


def safe_path(tok, session_id, allow_glob, roots=True):
    """roots=False 면 형식(절대 경로, .. 없음, 글롭 위치)만 보고 뿌리는 보지 않는다."""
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
        if not roots:
            return True
        parent = os.path.realpath("/" + "/".join(comps[:-1]))
        return under_root(parent + "/" + comps[-1], session_id, True)
    if not roots:
        return True
    path = "/" + "/".join(comps)
    parent = os.path.realpath(os.path.dirname(path))
    # 링크 자체를 지우는 경우와, 링크를 따라가는 경우(끝 슬래시) 둘 다 뿌리 안이어야 한다.
    return under_root(parent + "/" + comps[-1], session_id, False) and under_root(
        os.path.realpath(path), session_id, False
    )


def safe_rm(args, session_id, roots=True):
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
    return bool(targets) and all(safe_path(t, session_id, True, roots) for t in targets)


def safe_mkdir(args, session_id, roots=True):
    paths = [a for a in args if a not in ("-p", "-v", "-pv", "-vp")]
    if any(a.startswith("-") for a in paths):
        return False
    return bool(paths) and all(safe_path(p, session_id, False, roots) for p in paths)


def safe_segment(words, session_id, roots=True):
    if words and words[0] == "rtk":
        words = words[1:]
    if not words:
        return False
    cmd, args = words[0], words[1:]
    if cmd in ("rm", "/bin/rm"):
        return safe_rm(args, session_id, roots)
    if cmd == "mkdir":
        return safe_mkdir(args, session_id, roots)
    if cmd == "cd":
        return len(args) == 1 and not has_glob(args[0])
    if cmd in ("echo", "true", ":", "pwd"):
        return not any(has_glob(a) for a in args)
    return False


def decide(command, session_id, roots=True):
    """허용이면 True. rm 이 하나도 없으면 False(이 훅이 맡을 일이 아니다).
    roots=False 면 형식만 본다(대상이 임시 경로 안인지는 보지 않는다)."""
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
    return saw_rm and all(safe_segment(s, session_id, roots) for s in segments)


OPS = set("();<>|&")
LEAD = {"do", "then", "else", "{", "!", "time"}
DENY_REASON = (
    "rm 형식 위반(auto 모드). 이 형태는 사용자 승인 창을 띄워 작업을 멈추므로 실행하지 않았다. "
    "이렇게 다시 불러라: "
    "(1) rm 만 든 별도 Bash 호출로 부른다. 다른 명령과 ; && | 로 잇지 않는다. "
    "(2) 대상은 절대 경로 전체로 적는다. 변수($S), 따옴표, ~, .., 상대 경로를 쓰지 않는다. "
    "(3) /tmp, 이 세션 scratchpad, /var/folders/…/T/ 안의 경로는 묻지 않고 실행된다. "
    "예: rm -rf /private/tmp/claude-501/<프로젝트>/<세션>/scratchpad/work/r1 . "
    "임시 폴더를 새로 만들 때는 rm 대신 새 이름을 쓰거나 mktemp -d 를 쓴다. "
    "저장소 안 파일은 지우지 말고 보고에 '삭제 가능'으로 적는다."
)


def segments(command):
    """명령을 단순 명령 하나씩의 단어 목록으로 나눠 낸다.
    heredoc 본문은 건너뛰고 그 뒤 줄은 계속 본다(본문 뒤 줄의 rm 을 놓쳐 승인 창이 떴다. 2026-11-27).
    따옴표가 줄을 넘으면 ValueError 를 낸다."""
    tags = []  # 아직 안 닫힌 heredoc 의 (끝 표시, 앞 탭 무시 여부)
    for line in command.split("\n"):
        if tags:
            tag, dash = tags[0]
            if (line.lstrip("\t") if dash else line) == tag:
                tags.pop(0)
            continue
        lex = shlex.shlex(line, posix=True, punctuation_chars=True)
        lex.whitespace_split = True
        toks = list(lex) + [";"]
        seg = []
        for i, t in enumerate(toks):
            if all(c in OPS for c in t):
                if t.endswith("<<") and not t.endswith("<<<"):  # `<<<` 는 heredoc 이 아니다
                    word = toks[i + 1]
                    dash = word.startswith("-")
                    if dash:
                        word = word[1:] or toks[i + 2]
                    tags.append((word, dash))
                while seg and seg[0] in LEAD:
                    seg = seg[1:]
                if seg:
                    yield seg
                seg = []
            else:
                seg.append(t)


def asks_rm(command):
    """`rm -r…`·`rm -f…` 로 시작하는 조각이 있으면 True(전역 ask 규칙이 묻는 형태).
    따옴표가 줄을 넘어 판단이 애매하면 False."""
    if not isinstance(command, str):
        return False
    try:
        for seg in segments(command):
            if seg[0] == "rtk":
                seg = seg[1:]
            if len(seg) > 1 and seg[0] in ("rm", "/bin/rm") and seg[1][:2] in ("-r", "-f"):
                return True
    except ValueError:
        return False
    return False


# rtk proxy·bypass 는 뒤 명령을 그대로 실행한다. 감싼 명령에서 전역 ask·deny 규칙과 같은 대상을 찾는다.
PROXY_WORDS = ("proxy", "bypass")  # bypass 가 새 이름이고 proxy 는 옛 이름이다(rtk 1.1.0)
PROXY_READ = {"grep", "egrep", "fgrep", "rg", "cat", "head", "tail", "wc", "ls"}  # 인자가 실행되지 않는 명령
PROXY_RM = re.compile(r"(?<![\w-])rm\s+(?:-\S+\s+)*(?:-[a-zA-Z]*[rRf]|--recursive|--force)")
PROXY_GIT = re.compile(
    r"(?<![\w-])git\s+(?:-\S+\s+(?:[^-\s]\S*\s+)?)*?"  # git 뒤의 전역 옵션(-C 경로 등)
    r"(?:(?:push|rebase|stash|restore|clean)(?![\w-])"
    r"|reset\s+(?:\S+\s+)*?--hard|checkout\s+--|branch\s+(?:\S+\s+)*?-D(?![\w-]))"
)
PROXY_REASON = (
    "rtk proxy(bypass) 로 감싼 rm -r/-f 와 git push·rebase·stash·restore·reset --hard·clean·checkout --·branch -D 는 "
    "실행하지 않았다. 감싸면 전역 확인·차단 규칙을 건너뛰기 때문이다. "
    "rtk proxy 를 빼고 같은 명령을 다시 불러라. 그러면 평소 규칙이 허용·확인·거절을 정한다. "
    "rtk proxy 는 원본 출력이 필요한 읽기 명령에만 쓴다. 다른 방법으로 돌아가지 않는다."
)


def proxy_danger(command):
    """`rtk proxy`·`rtk bypass` 로 감싼 rm -r/-f·git 변경 명령이 있으면 True."""
    if not isinstance(command, str) or not re.search(r"rtk\s+(?:proxy|bypass)\s", command):
        return False
    try:
        texts = []
        for seg in segments(command):
            for i in range(len(seg) - 2):
                if os.path.basename(seg[i]) == "rtk" and seg[i + 1] in PROXY_WORDS:
                    inner = seg[i + 2 :]
                    while inner and inner[0].startswith("-"):  # --skip-env
                        inner = inner[1:]
                    if inner and os.path.basename(inner[0]) not in PROXY_READ:
                        texts.append(" ".join(inner))
                    break
    except Exception:
        texts = [command]  # 나누지 못하면 전체에서 찾는다
    return any(PROXY_RM.search(t) or PROXY_GIT.search(t) for t in texts)


def log(kind, command):
    try:
        os.makedirs(os.path.dirname(LOG), exist_ok=True)
        with open(LOG, "a") as f:
            f.write(time.strftime("%Y-%m-%d %H:%M:%S") + "\t" + kind + "\t" + command.replace("\n", "\\n")[:400] + "\n")
    except Exception:
        pass


def deny(reason):
    json.dump(
        {
            "hookSpecificOutput": {
                "hookEventName": "PreToolUse",
                "permissionDecision": "deny",
                "permissionDecisionReason": reason,
            }
        },
        sys.stdout,
    )


def main():
    try:
        data = json.load(sys.stdin)
    except Exception:
        return
    if data.get("tool_name") != "Bash":
        return
    command = (data.get("tool_input") or {}).get("command")
    pre = data.get("hook_event_name") == "PreToolUse"
    if pre and proxy_danger(command):  # 모든 모드에서 본다. 감싼 명령은 어느 모드에서도 규칙에 안 걸린다.
        log("deny-proxy", command)
        deny(PROXY_REASON)
        return
    if data.get("permission_mode") != "auto":
        return
    session_id = data.get("session_id") or ""
    if pre:
        try:
            bad = asks_rm(command) and not decide(command, session_id, roots=False)
        except Exception:
            return
        if bad:
            log("deny", command)
            deny(DENY_REASON)
        return
    try:
        ok = decide(command, session_id)
    except Exception:
        return
    if not ok:
        return
    log("allow", command)
    json.dump(
        {"hookSpecificOutput": {"hookEventName": "PermissionRequest", "decision": {"behavior": "allow"}}},
        sys.stdout,
    )


if __name__ == "__main__":
    main()
