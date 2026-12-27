#!/usr/bin/env bash
# handoff.sh 시험. 가짜 hc·herdr-app 과 임시 폴더에서만 돈다 — 실제 터미널을 건드리지 않는다.
# 사용: tests/relay/handoff.test.sh   종료 코드: 0 전부 통과 · 1 실패 있음 · 2 실행 환경 문제
set -u
root="$(cd "$(dirname "$0")/../.." && pwd)"
sh="${HANDOFF_SH:-$root/plugins/mmcode/skills/relay/scripts/handoff.sh}"
command -v jq >/dev/null || { echo "jq 이 없다" >&2; exit 2; }
[ -f "$sh" ] || { echo "시험 대상 없음: $sh" >&2; exit 2; }
tmp="$(mktemp -d "${TMPDIR:-/tmp}/handoff-test.XXXXXX")"
case "$tmp" in */handoff-test.*) trap 'rm -rf "$tmp"' EXIT ;; *) exit 2 ;; esac
mkdir -p "$tmp/bin"
# 가짜 hc: 터미널마다 $D/<주소>.json. <주소>.next 가 있으면 get 한 번마다 그 첫 줄로 상태를 바꾼다.
cat > "$tmp/bin/hc" <<'FAKE'
#!/usr/bin/env bash
echo "$*" >> "$D/calls.log"; a=${!#}
[ -z "${HC_DENIED:-}" ] || { echo '{"error":{"kind":"unavailable","message":"cannot open core start lock: Operation not permitted (os error 1)"}}' >&2; exit 5; }
gone() { echo '{"error":{"kind":"not_found"}}' >&2; exit 3; }
case "$1" in
  get) [ -f "$D/$a.json" ] || gone
       if [ -s "$D/$a.next" ]; then l=$(head -1 "$D/$a.next"); sed '1d' "$D/$a.next" > "$D/n"; mv "$D/n" "$D/$a.next"
         if [ "$l" = gone ]; then mv "$D/$a.json" "$D/$a.was"; gone; fi; echo "$l" > "$D/$a.json"; fi
       cat "$D/$a.json" ;;
  ls) cat "$D/ls.json" 2>/dev/null || echo '{"terminals":[]}' ;;
  read) cat "$D/$a.screen" 2>/dev/null; [ ! -f "$D/$a.moving" ] || echo $(($(grep -c '^read' "$D/calls.log") / $(cat "$D/$a.moving"))) ;;   # .moving 의 N: N 번 읽을 때마다 화면이 바뀐다
  run) [ -z "${RUN_FAIL:-}" ] || exit 1; echo '{"address":"t99"}' ;;
  kill) [ -n "${KILL_FAIL:-}" ] || touch "$D/$a.killed" ;;
  rm) [ -f "$D/$a.killed" ] || exit 1; mv "$D/$a.json" "$D/$a.was" ;;
esac
FAKE
printf '#!/bin/sh\necho "app $*" >> "$D/calls.log"\n[ -z "${APP_WARN:-}" ] || echo warning >&2\n[ -z "${APP_FAIL:-}" ] || { echo "{\\"error\\":\\"x\\"}"; exit 1; }\necho "{\\"pane\\":\\"p9\\",\\"terminal\\":\\"t9\\"}"\n' > "$tmp/bin/herdr-app"
printf '#!/bin/sh\necho "notify $*" >> "$D/calls.log"\n' > "$tmp/bin/osascript"
printf '#!/bin/sh\nexit 0\n' > "$tmp/bin/sleep"
# 실행한 셸의 계보가 섞이지 않게 handoff.sh → 모의 부모 → PID 1로 고정한다.
cat > "$tmp/bin/ps" <<'FAKE'
#!/bin/sh
[ -z "${PS_DENIED:-}" ] || { echo "Operation not permitted" >&2; exit 126; }
case "$*" in
  "-o ppid= -p $TEST_PARENT_PID") echo 1 ;;
  "-o ppid= -p "*) echo "$TEST_PARENT_PID" ;;
  "-o comm= -p $TEST_PARENT_PID") echo "$TEST_PARENT_COMM" ;;
  "-o comm= -p "*) echo bash ;;
  *) exit 1 ;;
esac
FAKE
chmod +x "$tmp/bin/"*

n=0; pass=0; fail=0; why=
T() { printf '{"address":"%s","state":"live","pid":%s,"turn":%s,"status":%s,"labels":{"herdr.space":"s1"},"foreground":{"name":"%s"}}' "$1" "$2" "$3" "$4" "${5:-codex}"; }
W='{"state":"working"}'; I='{"state":"idle"}'; N='{"state":"done"}'
mk() { n=$((n + 1)); D="$tmp/c$n"; export D; mkdir "$D"; T t1 $$ 3 "$W" > "$D/t1.json"; T t9 5 0 "$W" > "$D/t9.json"; self=t1; ex=(); }
h() {
  rc=0
  out=$(env "PATH=$tmp/bin:$PATH" "HANDOFF_HC_BIN=$tmp/bin/hc" "HC_TERMINAL_ID=$self" \
    HANDOFF_POLL=0 "HANDOFF_LOG=$D/log" "HANDOFF_LIMIT=${lim:-20}" \
    CODEX_THREAD_ID=x CODEX_SANDBOX= "TEST_PARENT_PID=$$" TEST_PARENT_COMM=bash \
    ${ex[@]+"${ex[@]}"} bash "$sh" "$@" 2>&1) || rc=$?
}
go() { h --name "인계 2" --kind "${1:-claude}" --folder "$tmp" --task "문서를 읽고 이어서 진행"; }
eq() { [ "$1" = "$2" ] || { why="$3: '$1' ≠ '$2' ($out)"; return 1; }; }
called() { grep -q -- "$1" "$D/calls.log" 2>/dev/null || { why="호출 없음: $1 ($out)"; return 1; }; }
never() { ! grep -q -- "$1" "$D/calls.log" 2>/dev/null || { why="호출됨: $1"; return 1; }; }

t_claude_to_codex() { mk; go codex; eq $rc 0 rc && called 'app do tab.new --space s1 --name 인계 2 .*--argv \["codex","--no-daemon"\] --task 문서를' && called '^run .*--no-parent --no-notify --rm --name close-t1-t9 .*--watch t1 t9 3'; }
t_to_claude() { mk; go claude; eq $rc 0 rc && called '--argv \["claude"\]' && never '^kill'; }   # 예약만 하고 자기 자신은 닫지 않는다
daemon() { T t1 5 3 "$W" > "$D/t1.json"; T t2 6 7 "$W" > "$D/t2.json"; echo '{"terminals":[{"address":"t1","agent":"codex","status":"working"},{"address":"t2","agent":"codex","status":"working"}]}' > "$D/ls.json"; }
t_daemon_wrong_env() {   # 환경 변수는 살아 있는 남의 codex(t1), 실제로는 t2: t2 만 예약한다
  mk; daemon; printf 'Running bash /x/scripts/hand\n  │ off.sh --name "인계\n  │  2" --kind claude\n' > "$D/t2.screen"; echo '다른 작업' > "$D/t1.screen"
  go; eq $rc 0 rc && called '--watch t2 t9 7' && never '--watch t1'; }
t_daemon_stale_env() { mk; daemon; self=t77; echo 'handoff.sh --name "인계 2" --kind claude' > "$D/t2.screen"; go; eq $rc 0 rc && called '--watch t2 t9 7'; }
t_daemon_empty_env() { mk; daemon; self=; echo 'handoff.sh --name "인계 2" --kind claude' > "$D/t2.screen"; go; eq $rc 0 rc && called '--watch t2 t9 7'; }
t_empty_env_ancestor() { mk; daemon; self=; T t2 $$ 7 "$W" > "$D/t2.json"; go; eq $rc 0 rc && called '--watch t2 t9 7' && never '^read'; }   # codex --no-daemon: 화면 없이 계보로 찾는다
t_codex_ps_denied() {   # Codex 샌드박스는 ps 를 막고 화면의 명령은 한 줄로 잘린다(2026-12-27). 그래도 실제 계보로 찾는다
  mk; daemon; self=; T t2 $$ 7 "$W" > "$D/t2.json"; ex=(PS_DENIED=1); go; eq $rc 0 rc && called '--watch t2 t9 7' && never '^read'; }
t_daemon_ambiguous() { mk; daemon; for x in t1 t2; do echo 'handoff.sh --name "인계 2" --kind claude' > "$D/$x.screen"; done; go; eq $rc 3 rc && never '^app' && never '^run'; }
t_unknown_self() { mk; daemon; go; eq $rc 3 rc && never '^app' && never '^run'; }
t_outside() { mk; self=; go; eq $rc 3 rc && never '^app'; }
t_to_agy() {   # 폴더 신뢰 창을 막고, 첫 지시는 입력이 아니라 실행 인자로 준다
  mk; go agy; eq $rc 0 rc && called '--argv \["agy","--settings","{.*trustedWorkspaces.*handoff-test.*}","-i","문서를 읽고 이어서 진행"\]' && never '--task' && called '--watch t1 t9 3'; }
t_agy_sandbox() { mk; ex=(HC_DENIED=1 ANTIGRAVITY_AGENT=1); go; eq $rc 3 rc && never '^app' && case "$out" in *"샌드박스 밖"*) ;; *) why="안내 없음: $out"; return 1 ;; esac; }
t_app_fail() { mk; ex=(APP_FAIL=1); go; eq $rc 1 rc && never '^run'; }
t_run_fail() { mk; ex=(RUN_FAIL=1); go; eq $rc 4 rc && never '^kill'; }
t_bad_input() { mk; go gemini; eq $rc 2 rc; h --name a --kind claude --folder rel --task b; eq $rc 2 "상대 경로" && never '^app'; }
t_daemon_split_words() { mk; daemon; self=; echo 'handoff.sh 를 고친다. 이름은 "인계 2"' > "$D/t1.screen"; go; eq $rc 3 rc && never '^app'; }   # 글자가 따로 보이는 남의 화면
t_daemon_name_prefix() { mk; daemon; self=; echo 'handoff.sh --name "인계 2 후속" --kind claude' > "$D/t1.screen"; go; eq $rc 3 rc && never '^app'; }   # 내 이름으로 시작하는 남의 이름
t_daemon_addr_prefix() { mk; daemon; self=; echo 'handoff.sh --close-after t91' > "$D/t1.screen"; h --close-after t9; eq $rc 3 rc && never '^run' || return 1; echo 'handoff.sh --close-after t9' > "$D/t2.screen"; h --close-after t9; eq $rc 0 rc && called '--watch t2 t9 7'; }
without_thread_id() {
  mk; daemon; self=; ex=(CODEX_THREAD_ID= "$@")
  echo 'handoff.sh --name "인계 2" --kind claude' > "$D/t2.screen"
  go
}
t_not_codex() { without_thread_id; eq $rc 3 rc && never '^read ' && never '^app' && never '^run'; }   # Codex 가 아닌 곳에서는 화면으로 찾지 않는다
t_codex_sandbox() { without_thread_id CODEX_SANDBOX=seatbelt; eq $rc 0 rc && called '--watch t2 t9 7'; }
t_codex_parent() { without_thread_id TEST_PARENT_COMM=/usr/bin/codex; eq $rc 0 rc && called '--watch t2 t9 7'; }
t_app_warn() { mk; ex=(APP_WARN=1); go; eq $rc 0 rc && called '--watch t1 t9 3'; }
t_bad_new() { mk; h --close-after t55; eq $rc 4 rc && never '^run'; }
# 감시
t_watch_ls_fails() { mk; lim=2; T t1 1 4 "$N" > "$D/t1.json"; echo broken > "$D/ls.json"; h --watch t1 t9 3; lim=; eq $rc 1 rc && never '^kill'; }
t_watch_grandchild() { mk; lim=2; T t1 1 4 "$N" > "$D/t1.json"; echo '{"terminals":[{"address":"t5","parent":"t1","status":"idle"},{"address":"t6","parent":"t5","status":"working"}]}' > "$D/ls.json"; h --watch t1 t9 3; lim=; eq $rc 1 rc && never '^kill'; }
t_watch_reused_same_turn() { mk; { T t1 1 3 "$I"; echo; T t1 1 3 "$W"; echo; T t1 1 4 "$N"; echo; } > "$D/t1.next"; h --watch t1 t9 3; eq $rc 1 rc && never '^kill'; }
t_watch_waits() { mk; { T t1 1 3 "$W"; echo; T t1 1 3 "$W"; echo; T t1 1 4 "$N"; echo; } > "$D/t1.next"; h --watch t1 t9 3; eq $rc 0 rc && called '^kill t1' && called '^rm t1' && eq "$(grep -c '^kill' "$D/calls.log")" 1 "kill 수"; }
t_watch_working() { mk; lim=2; h --watch t1 t9 3; lim=; eq $rc 1 rc && never '^kill' && called notify; }   # 일하는 동안은 닫지 않는다
t_watch_new_dead() { mk; T t1 1 4 "$N" > "$D/t1.json"; mv "$D/t9.json" "$D/x"; h --watch t1 t9 3; eq $rc 1 rc && never '^kill'; }
t_watch_new_blocked() { mk; lim=2; T t1 1 4 "$N" > "$D/t1.json"; T t9 5 0 '{"state":"blocked"}' > "$D/t9.json"; h --watch t1 t9 3; lim=; eq $rc 1 rc && never '^kill'; }
t_watch_reused() { mk; T t1 1 4 "$W" > "$D/t1.json"; h --watch t1 t9 3; eq $rc 1 rc && never '^kill'; }   # 인계 뒤 사용자가 다시 쓰는 세션
t_watch_child() { mk; lim=2; T t1 1 4 "$N" > "$D/t1.json"; echo '{"terminals":[{"address":"t5","parent":"t1","status":"working"}]}' > "$D/ls.json"; h --watch t1 t9 3; lim=; eq $rc 1 rc && never '^kill'; }
bg() { printf '{"state":"working","app":"%s","msg":"%s"}' "$1" "${2:-}"; }
t_watch_background_shells() {   # Claude 는 턴이 끝나도 뒤에서 도는 명령이 있으면 working 이다(2026-12-27 실제 응답)
  local m; for m in "1 shell still running" "2 shells still running" "1 monitor still running" "1 shell, 1 monitor still running"; do
    mk; lim=2; T t1 1 3 "$(bg claude-code "$m")" > "$D/t1.json"; h --watch t1 t9 3; lim=; eq $rc 0 "$m" && called '^rm t1' || return 1; done; }
t_watch_background_agent() {   # 하위 에이전트가 일하거나 턴이 진행 중이면 닫지 않는다
  local m; for m in "" "1 agent still running" "1 shell, 1 agent still running" "check 1 shell still running"; do
    mk; lim=1; T t1 1 3 "$(bg claude-code "$m")" > "$D/t1.json"; h --watch t1 t9 3; lim=; eq $rc 1 "$m" && never '^kill' || return 1; done; }
t_watch_background_reused() { mk; { T t1 1 3 "$(bg claude-code "1 shell still running")"; echo; T t1 1 3 "$W"; echo; } > "$D/t1.next"; h --watch t1 t9 3; eq $rc 1 rc && never '^kill'; }
t_watch_agy_still() { mk; T t1 1 3 "$(bg antigravity)" agy > "$D/t1.json"; echo READY > "$D/t1.screen"; h --watch t1 t9 3; eq $rc 0 rc && called '^rm t1' && { [ "$(grep -c '^read' "$D/calls.log")" -ge 6 ] || { why="화면을 너무 적게 봤다"; return 1; }; }; }
t_watch_agy_moving() {   # 화면이 가끔만 바뀌어도 일하는 중이다
  local k; for k in 1 3; do mk; lim=5; T t1 1 3 "$(bg antigravity)" agy > "$D/t1.json"; echo READY > "$D/t1.screen"; echo $k > "$D/t1.moving"; h --watch t1 t9 3; lim=; eq $rc 1 "$k" && never '^kill' || return 1
    [ "$(grep -c '^read' "$D/calls.log")" -ge 12 ] || { why="화면을 너무 적게 봐서 판정할 수 없다"; return 1; }; done; }
t_watch_agy_unreadable() { mk; lim=2; T t1 1 3 "$(bg antigravity)" agy > "$D/t1.json"; h --watch t1 t9 3; lim=; eq $rc 1 rc && never '^kill'; }
busy3_done() { { T t1 1 3 "$W"; echo; T t1 1 3 "$W"; echo; T t1 1 3 "$W"; echo; T t1 1 4 "$N"; echo; } > "$D/t1.next"; }
t_watch_new_handed_on() {   # 새 세션이 일하다 다음 세션으로 넘기고(닫기 감시가 보였다) 사라졌다. 옛 세션은 그래도 닫는다
  mk; { T t9 5 0 "$W"; echo; echo gone; } > "$D/t9.next"; busy3_done; echo '{"terminals":[{"address":"t20","name":"close-t9-t10"}]}' > "$D/ls.json"; h --watch t1 t9 3; eq $rc 0 rc && called '^rm t1'; }
t_watch_new_closed_by_user() {   # 넘긴 적 없이 사라졌다(사용자가 새 탭을 닫음). 옛 세션을 남긴다
  mk; { T t9 5 0 "$W"; echo; echo gone; } > "$D/t9.next"; busy3_done; echo '{"terminals":[{"address":"t20","name":"close-t99-t10"}]}' > "$D/ls.json"; h --watch t1 t9 3; eq $rc 1 rc && never '^kill'; }
crashed() { T t9 5 1 null | sed 's/"live"/"finished"/'; }
t_watch_new_crashed() {   # 새 세션이 일하다 끝난 채 남아 있으면(오류) 옛 세션이 일하든 쉬든 남긴다
  local st; for st in "$W" "$N"; do
    mk; lim=5; T t1 1 3 "$st" > "$D/t1.json"; { T t9 5 0 "$W"; echo; crashed; echo; } > "$D/t9.next"; h --watch t1 t9 3; lim=; eq $rc 1 "$st" && never '^kill' || return 1
    case "$out" in *"일하다가 끝났거나"*) ;; *) why="이유가 다르다: $out"; return 1 ;; esac; done; }
t_watch_new_closing() {   # 넘기고 닫히는 중에는 잠깐 finished 로 보인다. 바로 포기하지 않는다
  mk; { T t9 5 0 "$W"; echo; crashed; echo; echo gone; } > "$D/t9.next"; busy3_done; echo '{"terminals":[{"address":"t20","name":"close-t9-t10"}]}' > "$D/ls.json"; h --watch t1 t9 3; eq $rc 0 rc && called '^rm t1'; }
t_watch_new_back_to_shell() {   # 새 탭은 셸 안에서 에이전트를 띄운다. 에이전트가 죽으면 finished 가 아니라 빈 셸로 남는다
  mk; T t1 1 4 "$N" > "$D/t1.json"; { T t9 5 0 "$W"; echo; T t9 5 0 null mv; echo; T t9 5 0 null zsh; echo; } > "$D/t9.next"; h --watch t1 t9 3; eq $rc 1 rc && never '^kill'; }
t_watch_new_booting() { mk; T t1 1 4 "$N" > "$D/t1.json"; { for _ in 1 2 3 4 5; do T t9 5 0 null zsh; echo; done; T t9 5 0 "$W"; echo; } > "$D/t9.next"; h --watch t1 t9 3; eq $rc 0 rc && called '^rm t1'; }   # 아직 뜨는 중인 셸은 기다린다
t_watch_new_recovers() { mk; T t1 1 4 "$N" > "$D/t1.json"; { T t9 5 0 '{"state":"error"}'; echo; T t9 5 0 '{"state":"error"}'; echo; T t9 5 0 "$W"; echo; } > "$D/t9.next"; h --watch t1 t9 3; eq $rc 0 rc && called '^rm t1'; }
t_watch_new_error() { mk; lim=2; T t1 1 4 "$N" > "$D/t1.json"; { T t9 5 0 "$W"; echo; T t9 5 1 '{"state":"error"}'; echo; } > "$D/t9.next"; h --watch t1 t9 3; lim=; eq $rc 1 rc && never '^kill'; }
t_watch_shell() { mk; T t1 1 3 null zsh > "$D/t1.json"; h --watch t1 t9 3; eq $rc 0 rc && called '^rm t1'; }
t_watch_gone() { mk; echo gone > "$D/t1.next"; h --watch t1 t9 3; eq $rc 0 rc && never '^kill'; }
t_watch_kill_fails() { mk; ex=(KILL_FAIL=1); T t1 1 4 "$I" > "$D/t1.json"; h --watch t1 t9 3; eq $rc 1 rc && called notify; }

for t in $(declare -F | awk '$3 ~ /^t_/ { print $3 }'); do why=; if "$t"; then pass=$((pass + 1)); echo "PASS ${t#t_}"; else fail=$((fail + 1)); echo "FAIL ${t#t_}: $why"; fi; done
echo "시험 $((pass + fail))개 · 실패 ${fail}개"
[ "$fail" -eq 0 ]
