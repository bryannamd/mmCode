"""설치한 mmCode의 진입 규칙을 전역 지침에 한 번만 넣는다."""
import argparse
import re
from pathlib import Path
import shutil
import tempfile

TARGETS = {
    "claude": (".claude/CLAUDE.md", "`mmcode:go` 스킬을 호출한다"),
    "codex": (".codex/AGENTS.md", "`$mmcode:go` 스킬을 읽고 따른다"),
    "agy": (".gemini/config/AGENTS.md", "`~/.gemini/config/plugins/mmcode/skills/go/SKILL.md`를 읽고 따른다"),
}
START = "<!-- mmcode:auto-entry -->"
END = "<!-- /mmcode:auto-entry -->"
OLD = "- **코드를 고치거나 만들거나 저장소를 점검하는 요청이면 첫 도구 호출 전에 `mmcode:go` 스킬을 연다.** 단순 질문과 사소한 수정에는 열지 않는다. 스킬은 요청 기능과 사용 조건이 맞을 때만 연다."


def render(text, entry):
    block = f"""{START}
## mmCode 자동 진입

- 사용자가 코드 생성·수정이나 저장소 점검을 요청하면 첫 작업으로 {entry}. 단순 질문과 사소한 수정은 제외한다. 이미 분배받은 워커·검수자는 다시 시작하지 않는다.
- 선택한 경로를 먼저 알린다. 구현 전에는 작업 설명·분류·난이도와 단계별 워커 계획을 한 번 보여 준다. 각 단계에 담당자, 모델, 추론 수준(effort)을 적는다. 직접 처리하면 현재 세션이라고 쓴다.
- 실제 위임 시 담당자와 적용한 모델·effort를 알린다. 권장값은 계획으로만 표시하고 확인할 수 없는 값은 미확인으로 쓴다. 기존 권한·위임 제한과 명시한 사용자 지시를 지킨다.
- 스킬이 없으면 그 사실을 알리고 같은 형식으로 직접 진행한다.
{END}"""
    if START in text or END in text:
        if text.count(START) != 1 or text.count(END) != 1 or text.index(START) > text.index(END):
            raise ValueError("자동 진입 구역을 확인하세요")
        return text[:text.index(START)] + block + text[text.index(END) + len(END):]
    text = re.sub("^" + re.escape(OLD) + "$", "- 스킬은 요청 기능과 사용 조건이 맞을 때만 연다.", text, count=1, flags=re.M)
    heading = re.search(r"^## 코딩 원칙$", text, re.M)
    if heading:
        return text[:heading.start()] + block + "\n\n" + text[heading.start():]
    return text + ("\n\n" if text else "") + block + "\n"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--apply", action="store_true", help="백업 후 적용. 기본은 검사만")
    parser.add_argument("tools", nargs="+", choices=TARGETS)
    args = parser.parse_args()
    pending = {}
    for tool in dict.fromkeys(args.tools):
        name, entry = TARGETS[tool]
        path = (Path.home() / name).resolve(strict=True)
        if path in pending:
            parser.error("두 도구의 전역 지침이 같은 파일입니다")
        old = path.read_text(encoding="utf-8")
        new = render(old, entry)
        print(tool, path, "변경 필요" if old != new else "적용됨")
        pending[path] = (old, new)
    changed = [path for path, (old, new) in pending.items() if old != new]
    if not changed or not args.apply:
        return int(bool(changed))
    backup = Path(tempfile.mkdtemp(prefix="mmcode-entry-", dir=Path.home()))
    print("백업", backup)
    for index, path in enumerate(changed):
        shutil.copy2(path, backup / f"{index}-{path.parent.name}-{path.name}")
    for path in changed:
        old, new = pending[path]
        if path.read_text(encoding="utf-8") != old:
            raise RuntimeError(f"도중에 바뀐 파일: {path}")
        path.write_text(new, encoding="utf-8")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
