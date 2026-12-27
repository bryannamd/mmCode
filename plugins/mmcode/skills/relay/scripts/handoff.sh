#!/usr/bin/env bash
# 새 세션 탭을 띄우고, 이 세션(옛 세션)의 턴이 끝나면 옛 터미널과 탭을 닫는다. Claude·Codex·agy 공용, Herdr 전용.
# 사용: handoff.sh --name <탭 이름> --kind claude|codex|agy --folder <절대 경로> --task <첫 지시> [--no-focus]
#       --name 을 맨 앞에 쓴다(아래 2번이 화면에서 "handoff.sh --name <탭 이름>" 을 찾는다).
#       handoff.sh --close-after <새 터미널 주소>      새 세션은 이미 띄웠고 닫기 예약만 한다
#       handoff.sh --whoami [표시 글자]                검증한 내 터미널 주소를 출력한다(rotate.sh 가 쓴다)
#       handoff.sh --reserve <옛 주소> <새 주소>       --whoami 로 이미 검증한 주소의 닫기를 예약한다(rotate.sh 가 쓴다)
#       handoff.sh --watch <옛 주소> <새 주소> <옛 턴 수>           예약된 감시 터미널이 실행한다. 직접 부르지 않는다
# 닫는 일을 새 세션의 AI 에게 맡기지 않는다: 안내문을 놓치거나, 옛 세션이 아직 working 이면 그대로 잊혀 탭이 남았다.
# HC_TERMINAL_ID 를 그대로 믿지 않는다: Codex 배경 서버(daemon)는 자기를 처음 띄운 터미널의 값을 모든 세션에 물려준다.
# 또 Codex 설정 shell_environment_policy.inherit 가 "core" 면 값이 비어 있다. 그래서 비었다고 Herdr 밖으로 판정하지 않는다.
#   1) 그 터미널(값이 틀렸으면 작업 중인 에이전트 터미널 전부)의 프로세스가 내 조상이면 그것이 내 터미널이다.
#   2) 아니면, 내가 Codex 안에서 돌 때만, 작업 중인 codex 화면에서 이 명령 글자(표시 글자)가 보이는 터미널을 찾는다.
#      정확히 하나이고 두 번 연속 같을 때만 쓴다(내 화면이 늦게 그려지는 동안 남의 화면 하나만 맞는 경우를 거른다).
# agy 는 명령을 샌드박스 안에서 돌려 Herdr 소켓과 ps 를 막는다. agy 에서는 이 명령을 샌드박스 밖에서 실행하도록 요청해야 한다.
# 종료 코드: 0 성공 · 1 새 탭 실패 · 2 입력 오류 · 3 Herdr 밖이거나 내 주소·스페이스를 확인하지 못함(이 스크립트는 아무것도 안 띄움) · 4 새 탭은 떴거나 떴을 수 있으나 닫기 예약 실패
set -uo pipefail
hc_bin=${HANDOFF_HC_BIN:-hc}
poll=${HANDOFF_POLL:-3}        # 감시 간격(초)
limit=${HANDOFF_LIMIT:-3600}   # 감시 제한(초). 새 세션이 신뢰 창에서 오래 멈출 수 있다

die() { echo "$2" >&2; exit "$1"; }
field() { printf '%s' "$1" | jq -r "$2 // empty" 2>/dev/null; }

parent_of() {  # Codex 샌드박스는 ps 를 막는다. 그때는 macOS sysctl(KERN_PROC_PID)의 kinfo_proc 에서 e_ppid(560번째 바이트)를 읽는다
  ps -o ppid= -p "$1" 2>/dev/null | tr -d ' ' | grep . || python3 -I -c 'import ctypes, sys
b = ctypes.create_string_buffer(648); n = ctypes.c_size_t(648)
if ctypes.CDLL(None).sysctl((ctypes.c_int * 4)(1, 14, 1, int(sys.argv[1])), 4, b, ctypes.byref(n), None, 0) == 0 and n.value == 648:
    print(int.from_bytes(b.raw[560:564], "little"))' "$1" 2>/dev/null
}
is_ancestor() {  # $1 이 이 프로세스의 조상인가
  local p=$$
  while [ -n "$p" ] && [ "$p" -gt 1 ] 2>/dev/null; do
    [ "$p" != "$1" ] || return 0
    p=$(parent_of "$p")
  done
  return 1
}
in_codex() {
  local p=$$
  [ -z "${CODEX_THREAD_ID:-}${CODEX_SANDBOX:-}" ] || return 0
  while [ -n "$p" ] && [ "$p" -gt 1 ] 2>/dev/null; do
    case "$(ps -o comm= -p "$p" 2>/dev/null)" in codex|*/codex|*/codex-*) return 0 ;; esac
    p=$(parent_of "$p")
  done
  return 1
}
squash() {  # 줄바꿈으로 끊긴 명령도 찾도록 공백·따옴표·줄 머리 기호를 지운다
  local s; s=$(tr -d '[:space:]"'"'"); s=${s//│/}; s=${s//└/}; printf '%s' "$s"
}
whoami_term() {  # $1 표시 글자(없어도 된다) · $2 가 word 면 바로 뒤에 영문·숫자가 이어지는 일치를 버린다(t9 와 t91)
  local g t s m hits n try prev=
  if [ -n "${HC_TERMINAL_ID:-}" ] && g=$("$hc_bin" get --json "$HC_TERMINAL_ID" 2>/dev/null); then
    if [ "$(field "$g" .state)" = live ] && is_ancestor "$(field "$g" .pid)"; then printf '%s\n' "$HC_TERMINAL_ID"; return 0; fi
  fi
  for t in $("$hc_bin" ls --json 2>/dev/null | jq -r '.terminals[] | select(.status == "working") | .address'); do
    if is_ancestor "$(field "$("$hc_bin" get --json "$t" 2>/dev/null)" .pid)"; then printf '%s\n' "$t"; return 0; fi
  done
  [ -n "${1:-}" ] && in_codex || return 1
  m=$(printf '%s' "$1" | squash)
  for try in 1 2 3 4 5 6; do   # 화면에 명령이 그려질 때까지 잠깐 기다린다
    hits=; n=0
    for t in $("$hc_bin" ls --json 2>/dev/null | jq -r '.terminals[] | select(.agent == "codex" and .status == "working") | .address'); do
      s=$("$hc_bin" read --lines 0 "$t" 2>/dev/null | squash)
      [ "${2:-}" != word ] || case "$s" in *"$m"[a-z0-9]*) continue ;; esac
      case "$s" in *"$m"*) hits=$t; n=$((n + 1)) ;; esac
    done
    if [ "$n" = 1 ]; then
      [ "$hits" != "$prev" ] || { printf '%s\n' "$hits"; return 0; }
      prev=$hits
    else prev=; fi
    sleep 1
  done
  return 1
}
busy_children() {  # 손자까지 본다. 목록을 읽지 못하면 실패로 끝난다(없다고 보지 않는다)
  "$hc_bin" ls --json 2>/dev/null | jq -er --arg o "$1" '.terminals as $a | def d($p): $a[] | select(.parent == $p) | ., d(.address);
    [d($o) | select(.status == "working" or .status == "blocked") | .address] | "n=\(length)"'
}

close_after() {  # $1 옛 주소 $2 새 주소: 옛 터미널과 무관하게 사는 숨은 감시 터미널을 띄운다
  local old=$1 new=$2 g turn kids hc_abs
  [ "$old" != "$new" ] || { echo "새 터미널과 옛 터미널이 같다: $old" >&2; return 1; }
  g=$("$hc_bin" get --json "$new" 2>/dev/null) && [ "$(field "$g" .address)" = "$new" ] || { echo "새 터미널 주소가 아니다: $new" >&2; return 1; }
  g=$("$hc_bin" get --json "$old" 2>/dev/null) || { echo "옛 터미널을 읽지 못했다: $old" >&2; return 1; }
  turn=$(field "$g" .turn); [ -n "$turn" ] || { echo "옛 터미널의 턴 수를 읽지 못했다: $old" >&2; return 1; }
  kids=$("$hc_bin" ls --json 2>/dev/null | jq -r --arg o "$old" '[.terminals[] | select(.parent == $o and .state == "live") | .address + (if .name then "(" + .name + ")" else "" end)] | join(" ")')
  [ -z "$kids" ] || echo "알림: 옛 세션이 띄운 터미널이다. 서버·빌드 같은 프로그램은 실행 중이어도 함께 끝날 수 있다: $kids" >&2
  hc_abs=$(command -v "$hc_bin") || return 1
  "$hc_bin" run --bg --json --no-parent --no-notify --rm --name "close-$old-$new" --cwd / -- \
    env "PATH=$PATH" "HANDOFF_HC_BIN=$hc_abs" "HANDOFF_POLL=$poll" "HANDOFF_LIMIT=$limit" \
    bash "$self_path" --watch "$old" "$new" "$turn" >/dev/null || { echo "감시 터미널을 띄우지 못했다" >&2; return 1; }
}

# 턴은 끝났고 뒤에서 도는 명령(서버 등)만 남았는가. Claude 와 agy 는 이때도 working 으로 보고한다(2026-12-27 확인. Codex 는 done 으로 바뀐다).
#   Claude: 셸·감시(monitor)만 남으면 msg 가 "2 shells still running" 이다. 하위 에이전트가 일하면 이 글자가 나오지 않는다.
#   agy: 알려 주는 값이 없다. 일하는 동안은 화면이 1~3초마다 바뀌므로, 화면이 다섯 번 연속 그대로면(기본 15초) 끝난 것으로 본다.
screen=; still=0
only_background() {  # $1 hc get 결과 $2 주소
  local s item='[0-9]+ (shell|monitor)s?'
  case "$(field "$1" .status.app)" in
    claude-code) [[ "$(field "$1" .status.msg)" =~ ^$item(,\ $item)*\ still\ running$ ]] ;;
    antigravity)
      s=$("$hc_bin" read --lines 0 "$2" 2>/dev/null) || s=
      if [ -n "$s" ] && [ "$s" = "$screen" ]; then still=$((still + 1)); else still=0; fi
      screen=$s; [ "$still" -ge 5 ] ;;
    *) return 1 ;;
  esac
}

watch() {  # $1 옛 주소 $2 새 주소 $3 예약할 때 옛 세션이 끝낸 턴 수
  local old=$1 new=$2 base=$3 g rc st turn fg quiet=0 started=0 rested=0 dead=0 handed=0 nst end=$((SECONDS + limit)) i
  give_up() {
    osascript -e "display notification \"$1\" with title \"이전 세션 $old 을 닫지 않았습니다\"" >/dev/null 2>&1 || true
    echo "$(date '+%F %T') 닫지 않음($old → $new): $1" | tee -a "${HANDOFF_LOG:-/tmp/mmcode-handoff.log}"; exit 1   # 이 터미널은 --rm 이라 기록을 파일에 남긴다
  }
  while [ "$SECONDS" -lt "$end" ]; do
    rc=0; g=$("$hc_bin" get --json "$new" 2>/dev/null) || rc=$?
    nst=$(field "$g" .status.state)
    # 새 세션이 다음 세션으로 넘기면 close-<새 주소>-… 감시가 생긴다. 그것을 본 뒤 사라졌으면 정상이므로 옛 세션을 계속 지켜본다.
    # 넘긴 적 없이 사라졌으면(사용자가 닫음) 옛 세션을 남긴다. 닫는 중에도 잠깐 finished 로 보이므로 세 번 연속일 때만 포기한다.
    # tab.new 는 셸 안에서 에이전트를 띄운다. 에이전트가 죽으면 finished 가 아니라 상태 보고가 사라진 셸로 남는다.
    if [ "$rc" = 3 ] || [ "$(field "$g" .state)" = finished ] || [ "$started:$nst" = 1: ]; then
      [ "$started" = 1 ] || give_up "새 세션 $new 이 시작하지 못하고 끝났습니다"
      if [ "$rc" = 3 ] && [ "$handed" = 1 ]; then dead=0; else dead=$((dead + 1)); fi
      [ "$dead" -lt 3 ] || give_up "새 세션 $new 이 일하다가 끝났거나 닫혔습니다"
    else
      dead=0
      ! "$hc_bin" ls --json 2>/dev/null | jq -e --arg p "close-$new-" 'any(.terminals[]; (.name // "") | startswith($p))' >/dev/null 2>&1 || handed=1
    fi
    if [ "$nst" = working ] || [ "$(field "$g" '(.turn | select(. > 0))')" ]; then started=1; fi
    rc=0; g=$("$hc_bin" get --json "$old" 2>/dev/null) || rc=$?
    [ "$rc" != 3 ] || { echo "이미 닫혔다: $old"; exit 0; }
    st=$(field "$g" .status.state); turn=$(field "$g" .turn); turn=${turn:-$base}
    if [ "$st" = working ] && only_background "$g" "$old"; then st=idle; fi
    if [ "$turn" -gt $((base + 1)) ] || { [ "$st" = working ] && { [ "$turn" -gt "$base" ] || [ "$rested" = 1 ]; }; }; then give_up "인계 뒤에 다시 사용한 세션입니다"; fi
    if [ "$(field "$g" .state)" = finished ]; then st=idle; fi
    if [ "$rc" = 0 ] && [ -z "$st" ]; then   # 에이전트를 직접 끝내 셸만 남은 탭
      fg=$(field "$g" .foreground.name); case "$fg" in zsh|-zsh|bash|-bash|sh|fish) st=idle ;; esac
    fi
    case "$st" in idle|done) rested=1 ;; esac
    [ "$nst" != error ] || dead=1   # 새 세션이 오류로 멈췄으면 풀릴 때까지 닫지 않는다
    case "$started:$dead:$st" in   # 새 세션이 끝난 것처럼 보이는 동안(dead)에는 닫지 않는다
      1:0:idle|1:0:done) if [ "$(busy_children "$old")" = n=0 ]; then quiet=$((quiet + 1)); else quiet=0; fi ;;
      *) quiet=0 ;;
    esac
    if [ "$quiet" -ge 2 ]; then   # 두 번 연속 조용할 때만 닫는다(턴 사이의 짧은 idle 을 거른다)
      for i in 1 2 3 4 5; do
        "$hc_bin" kill "$old" >/dev/null 2>&1 || true
        sleep 1
        "$hc_bin" rm "$old" >/dev/null 2>&1 || true
        rc=0; "$hc_bin" get --json "$old" >/dev/null 2>&1 || rc=$?
        [ "$rc" != 3 ] || { echo "닫았다: $old"; exit 0; }
      done
      give_up "종료 명령이 다섯 번 실패했습니다"
    fi
    sleep "$poll"
  done
  give_up "제한 시간 안에 새 세션 시작과 이전 세션 종료를 확인하지 못했습니다"
}

main() {
  command -v jq >/dev/null || die 2 "jq 필요"
  self_path="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/$(basename "${BASH_SOURCE[0]}")"
  local name= kind= folder= task= focus=1 old new out err rc space argv
  case "$("$hc_bin" ls --json 2>&1 >/dev/null)" in *"Operation not permitted"*)
    die 3 "샌드박스가 Herdr 접속을 막았다. 아무것도 띄우거나 닫지 않았다. 같은 명령을 샌드박스 밖에서 실행하도록 요청해 다시 실행한다." ;; esac
  case "${1:-}" in
    --watch) [ $# = 4 ] || die 2 "사용: handoff.sh --watch <옛> <새> <턴>"; watch "$2" "$3" "$4" ;;
    --whoami) shift; whoami_term "$@" || die 3 "내 터미널 주소를 확인하지 못했다"; return 0 ;;
    --reserve) [ $# = 3 ] || die 2 "사용: handoff.sh --reserve <옛 주소> <새 주소>"; close_after "$2" "$3" || exit 4; return 0 ;;
    --close-after)
      [ $# = 2 ] || die 2 "사용: handoff.sh --close-after <새 주소>"
      new=$2
      old=$(whoami_term "handoff.sh --close-after $new" word) || die 3 "내 터미널 주소를 확인하지 못해 닫기를 예약하지 않았다. 사용자에게 이 세션의 패널만 직접 닫아 달라고 알린다."
      close_after "$old" "$new" || exit 4
      echo "닫기 예약 완료: 이 턴이 끝나면 이 터미널($old)이 자동으로 닫힌다."; return 0 ;;
  esac
  [ "${1:-}" = --name ] || die 2 "사용: handoff.sh --name <탭 이름> --kind claude|codex|agy --folder <절대 경로> --task <첫 지시> (--name 을 맨 앞에 쓴다)"
  while [ $# -gt 0 ]; do
    case "$1" in
      --no-focus) focus=0; shift; continue ;;
      --name|--kind|--folder|--task) [ $# -ge 2 ] || die 2 "$1 값이 없다" ;;
      *) die 2 "알 수 없는 인자: $1" ;;
    esac
    case "$1" in --name) name=$2 ;; --kind) kind=$2 ;; --folder) folder=$2 ;; --task) task=$2 ;; esac
    shift 2
  done
  [ -n "$name" ] && [ -n "$task" ] || die 2 "--name 과 --task 가 필요하다"
  case "$folder" in /*) [ -d "$folder" ] || die 2 "폴더가 없다: $folder" ;; *) die 2 "--folder 는 절대 경로여야 한다" ;; esac
  # codex 는 --no-daemon 이 없으면 명령이 Herdr 밖의 배경 서버에서 돌아 자기 터미널 주소를 잃는다.
  # agy 는 처음 여는 폴더에서 신뢰 창에 멈춘다. 이번 실행에만 그 폴더를 신뢰한다(terminals.md 1.1절). 첫 지시는 로그인 확인이 끝난 뒤 들어가도록 -i 로 준다.
  case "$kind" in
    claude) argv='["claude"]' ;;
    codex) argv='["codex","--no-daemon"]' ;;
    agy) argv=$(jq -cn --arg f "$folder" --arg t "$task" '["agy","--settings",({trustedWorkspaces:[$f]}|tojson),"-i",$t]') ;;
    *) die 2 "--kind 는 claude·codex·agy 가운데 하나다" ;;
  esac
  old=$(whoami_term "handoff.sh --name $name --") || die 3 "Herdr 밖이거나 내 터미널 주소를 확인하지 못했다(HC_TERMINAL_ID=${HC_TERMINAL_ID:-없음}). 새 탭을 띄우지 않았다. 인계 문서 경로와 새 세션 시작 명령을 사용자에게 알린다."
  space=$(field "$("$hc_bin" get --json "$old" 2>/dev/null)" '.labels["herdr.space"]')
  [ -n "$space" ] || die 3 "내 터미널($old)에 herdr.space 라벨이 없다. 새 탭을 띄우지 않았다."
  set -- --space "$space" --name "$name" --folder "$folder" --argv "$argv"
  [ "$kind" = agy ] || set -- "$@" --task "$task"
  [ "$focus" = 1 ] || set -- "$@" --focus false
  err=$(mktemp "${TMPDIR:-/tmp}/handoff.XXXXXX") || die 1 "임시 파일을 만들지 못했다"
  rc=0; out=$(herdr-app do tab.new "$@" 2>"$err") || rc=$?; set -- "$(cat "$err")"; rm -f "$err"
  [ "$rc" = 0 ] || die 1 "새 탭을 띄우지 못했다: $out $1"
  new=$(field "$out" .terminal)
  [ -n "$new" ] || die 4 "새 탭이 떴을 수 있지만 주소를 읽지 못했다. 다시 실행하지 말고 herdr-app ls 로 확인한다: $out $1"
  close_after "$old" "$new" || die 4 "새 세션은 $new 에 떴지만 닫기 예약에 실패했다. 사용자에게 이 세션의 패널($old)만 직접 닫아 달라고 알린다."
  echo "인계 완료: 새 세션 $new($kind). 이 턴이 끝나면 이 터미널($old)이 자동으로 닫힌다. 한 줄만 보고하고 바로 턴을 끝낸다."
}
main "$@"; exit $?
