#!/usr/bin/env bash
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
sandbox="$(mktemp -d /tmp/mmcode-entry-test.XXXXXXXX)"
export HOME="$sandbox"
trap 'rm -r "${sandbox:?}"' EXIT
mkdir -p "$HOME"/{.codex,.claude,.agents,.gemini/config}
cd "$HOME"
ln -s ../../.agents/AGENTS.md .gemini/config/AGENTS.md
for file in .claude/CLAUDE.md .codex/AGENTS.md .agents/AGENTS.md; do
  printf '## 코딩 원칙\n보존할 내용\n' > "$file"
done
printf '%s\n' '### 코딩 원칙' '[## 코딩 원칙](example.md)' > .codex/AGENTS.md
echo '- **코드를 고치거나 만들거나 저장소를 점검하는 요청이면 첫 도구 호출 전에 `mmcode:go` 스킬을 연다.** 단순 질문과 사소한 수정에는 열지 않는다. 스킬은 요청 기능과 사용 조건이 맞을 때만 연다.' >> .claude/CLAUDE.md
echo '보존할 내용' >> .codex/AGENTS.md
run() { python3 "$root/scripts/auto-entry.py" "$@" claude codex agy; }
if run; then exit 1; fi
if grep -q mmcode .codex/AGENTS.md; then exit 1; fi
run --apply
run --apply
run
test -L .gemini/config/AGENTS.md
grep -Fxq '### 코딩 원칙' .codex/AGENTS.md
grep -Fxq '[## 코딩 원칙](example.md)' .codex/AGENTS.md
grep -Fxq -- '- 스킬은 요청 기능과 사용 조건이 맞을 때만 연다.' .claude/CLAUDE.md
test "$(grep -c 'mmcode:go' .claude/CLAUDE.md)" = 1
grep -Fq 'mmcode:go' .claude/CLAUDE.md
grep -Fq '$mmcode:go' .codex/AGENTS.md
grep -Fq 'plugins/mmcode/skills/go/SKILL.md' .agents/AGENTS.md
for file in .claude/CLAUDE.md .codex/AGENTS.md .agents/AGENTS.md; do
  test "$(grep -c '## mmCode 자동 진입' "$file")" = 1
  grep -q '보존할 내용' "$file"
  grep -q 'effort' "$file"
done
echo '<!-- mmcode:auto-entry -->' >> .agents/AGENTS.md
if run --apply 2>/dev/null; then exit 1; fi
