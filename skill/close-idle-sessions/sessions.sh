#!/bin/zsh
# 사용법:
#   sessions.sh list    <폴더>              — 그 폴더(하위 포함)의 Claude 세션 후보와 종료용 키(PID@시작시각@상태갱신시각)를 보여준다
#   sessions.sh inspect <PID> [...]         — 상태·Recap·마지막 응답·답장 대기 디스패치를 보여준다(읽기 전용)
#   sessions.sh close   <폴더> <키> [...]   — 신호 직전에 다시 검사하고 SIGTERM으로 정상 종료한 뒤, 같은 셸에서 다시 뜨는지 본다
# 환경변수: CIS_EXIT_WAIT(기본 10초), CIS_RELAUNCH_WAIT(기본 5초), CIS_HOME(기본 ~)
# 닫은 기록: $CIS_HOME/.claude/close-idle-sessions/closed.log (시각·PID·시작시각·닫은 세션 PID·이름, 탭 구분, 최근 1000줄)

PATH="$PATH:/usr/sbin"  # lsof가 여기 있다. PATH에 없는 셸에서도 찾게 맨 뒤에 붙인다
typeset -gA SHELL_OF EXISTING_SIBLINGS REPORTED
INSPECT="${0:A:h}/inspect.py"
CLOSE_LOG="${CIS_HOME:-$HOME}/.claude/close-idle-sessions/closed.log"
CLOSE_LOG_KEEP=1000
LOCK_FILE="$CLOSE_LOG.lock"
zmodload zsh/system

is_claude() {
  local comm=$(ps -o comm= -p "$1" 2>/dev/null)
  [[ ${comm:t} == claude ]]
}

# 살아 있는데(신호 0으로 확인) 이름을 읽지 못하는 프로세스. 끝난 프로세스는 여기에 걸리지 않는다
is_unreadable() { [[ -z $(ps -o comm= -p "$1" 2>/dev/null) ]] && kill -0 "$1" 2>/dev/null }

own_session_pid() {
  local p=$$
  while (( p > 1 )); do
    is_claude $p && { echo $p; return; }
    p=$(ps -o ppid= -p $p | tr -d ' ')
  done
}

parent_of() { ps -o ppid= -p "$1" 2>/dev/null | tr -d ' ' }
is_alive()  { ps -p "$1" >/dev/null 2>&1 }

start_epoch() {
  local lstart=$(LC_ALL=C ps -o lstart= -p "$1" 2>/dev/null | xargs)
  [[ -n $lstart ]] && LC_ALL=C date -j -f "%a %b %d %T %Y" "$lstart" +%s 2>/dev/null
}

# UTF-8 로캘이 아닌 셸에서는 lsof가 한글을 \xeb\x8b… 같은 글자로 바꿔 내므로 원래대로 되돌린다
cwd_of() {
  local raw=$(lsof -a -p "$1" -d cwd -Fn 2>/dev/null | grep '^n' | cut -c2-)
  print -r -- "${(g::)raw}"
}

is_inside() { [[ "$1" == "$2" || "$1" == "$2"/* ]] }

# 조회가 실패하면 세션이 없는 것이 아니라 볼 수 없는 것이다(샌드박스 등). 빈 목록 대신 오류를 내고 끝낸다
stop_unreadable() { echo "$1. 세션이 없다는 뜻이 아님" >&2; exit 1 }

require_process_info() {
  [[ -n $(ps -o comm= -p $$ 2>/dev/null) && -n $(cwd_of $$) ]] || stop_unreadable "프로세스 정보를 읽지 못함(ps·lsof 실행 실패)"
}

status_updated_at() { python3 -I "$INSPECT" --updated "$1" 2>/dev/null || echo - }

# 이름이 claude로 시작하는 프로세스 + 레지스트리에 있는 세션(전체 경로로 띄운 IDE·앱 세션도 잡힘)
# load_candidates가 CANDIDATES(PID 목록)와 ENTRYPOINT[PID]를 채운다(서브셸에서 부르면 안 됨)
typeset -gA ENTRYPOINT
typeset -ga CANDIDATES
load_candidates() {
  local pid entrypoint registered named
  registered=$(python3 -I "$INSPECT" --registered 2>/dev/null) || stop_unreadable "세션 레지스트리를 읽지 못함(python3 실행 실패)"
  named=$(pgrep -a -f '^claude')
  (( $? > 1 )) && stop_unreadable "프로세스 목록을 읽지 못함(pgrep 실행 실패)"
  while IFS=$'\t' read -r pid entrypoint; do
    [[ -n $pid ]] && ENTRYPOINT[$pid]=$entrypoint
  done <<< "$registered"
  CANDIDATES=()
  for pid in $(print -l ${(f)named} ${(k)ENTRYPOINT} | sort -un); do
    if is_claude $pid; then CANDIDATES+=($pid)
    elif is_unreadable $pid; then echo "$pid: 이름을 읽지 못해 목록에서 뺌(Claude 세션일 수 있음)" >&2; fi
  done
}

# pgrep의 종료 코드 1은 자식 없음, 2 이상은 조회 실패다. 실패를 '작업 없음'으로 읽지 않는다
non_mcp_children() {
  local c head kids
  kids=$(pgrep -P "$1")
  (( $? > 1 )) && { echo 조회-실패; return; }
  for c in ${(f)kids}; do
    head=$(ps -o command= -p "$c" | awk '{print $1, $2, $3}')
    [[ ${head:l} == *mcp* || $head == *chrome-native-host* ]] || echo "$c"
  done
}

list_sessions() {
  local root="${1:A}" me=$(own_session_pid) pid
  echo "키|TTY|시작|위치|CPU%|플래그"
  load_candidates
  for pid in $CANDIDATES; do
    local cwd=$(cwd_of $pid)
    [[ -z $cwd ]] && kill -0 $pid 2>/dev/null && echo "$pid: 위치를 읽지 못해 목록에서 뺌(이 폴더의 세션일 수 있음)" >&2
    is_inside "$cwd" "$root" || continue
    local flags=()
    [[ $pid == $me ]] && flags+=(이-세션)
    [[ -n ${ENTRYPOINT[$pid]} && ${ENTRYPOINT[$pid]} != cli ]] && flags+=(IDE·앱-세션)
    [[ "$cwd" != "$root" ]] && flags+=(서브폴더)
    local kids=$(non_mcp_children $pid)
    [[ $kids == 조회-실패 ]] && flags+=(작업-확인-못함)
    [[ -n $kids && $kids != 조회-실패 ]] && flags+=(작업-프로세스-있음)
    local cpu=$(ps -o %cpu= -p $pid | tr -d ' ')
    [[ -n $cpu ]] || continue  # 확인하는 사이에 끝난 세션
    (( ${cpu%.*} >= 5 )) && flags+=(CPU-사용중)
    echo "$pid@$(start_epoch $pid)@$(status_updated_at $pid)|$(ps -o tty= -p $pid)|$(ps -o lstart= -p $pid)|${cwd#$root}|$cpu|${(j:,:)flags}"
  done
}

session_name() { python3 -I "$INSPECT" --name "$1" 2>/dev/null | tr '\t\r\n' '   ' | sed 's/ *$//' }

# 검사→신호→기록, 그리고 이미 닫힌 PID의 기록 조회를 한 잠금으로 묶는다(동시에 도는 close끼리 순서를 맞춤).
# 커널 파일 잠금(zsystem flock)이라 잠금을 쥔 프로세스가 죽으면 저절로 풀린다.
acquire_lock() {
  mkdir -p "${CLOSE_LOG:h}" 2>/dev/null && : >> "$LOCK_FILE" 2>/dev/null || return 1
  zsystem flock -t 10 -f LOCK_FD "$LOCK_FILE" 2>/dev/null
}

release_lock() { [[ -n $LOCK_FD ]] && zsystem flock -u $LOCK_FD; LOCK_FD= }

record_close() {
  local pid=$1 epoch=$2 me=$3
  print -r -- "$(date '+%Y-%m-%d %H:%M:%S')"$'\t'"$pid"$'\t'"$epoch"$'\t'"${me:--}"$'\t'"$(session_name $me)" >> "$CLOSE_LOG"
  if (( $(wc -l < "$CLOSE_LOG") > CLOSE_LOG_KEEP )); then
    local kept=$(tail -n $CLOSE_LOG_KEEP "$CLOSE_LOG")
    print -r -- "$kept" > "$CLOSE_LOG"
  fi
}

# 이 스크립트가 같은 PID·시작시각에 이미 신호를 보낸 기록이 있으면 누가 언제 닫았는지 한 줄로 출력한다
close_record() {
  local when closed_pid closed_epoch closer name
  local hit=$(awk -F'\t' -v p="$1" -v e="$2" '$2 == p && $3 == e' "$CLOSE_LOG" 2>/dev/null | tail -n 1)
  [[ -n $hit ]] || return 1
  IFS=$'\t' read -r when closed_pid closed_epoch closer name <<< "$hit"
  echo "이미 종료됨 — ${when}에 ${name:--}(PID ${closer:--})이 닫음"
}

refusal_reason() {
  local pid=$1 epoch=$2 root=$3 me=$4
  # 다른 close가 먼저 신호를 보냈으면, 아직 종료 중이라 살아 있어도 다시 보내지 않는다
  local record
  if record=$(close_record $pid $epoch); then
    [[ $(start_epoch $pid) == $epoch ]] && record="${record/이미 종료됨/이미 종료 신호를 보냄} — 아직 실행 중(SIGTERM에 반응하지 않았을 수 있음)"
    echo "$record"; return
  fi
  is_alive $pid || { echo "이미 종료됨(닫은 기록 없음: 사용자가 닫았거나 스스로 종료)"; return; }
  is_claude $pid || { echo "claude 프로세스가 아님(PID 재사용 의심)"; return; }
  [[ $(start_epoch $pid) == $epoch ]] || { echo "시작 시각이 달라짐(PID 재사용)"; return; }
  [[ $pid == $me ]] && { echo "이 세션"; return; }
  local cwd=$(cwd_of $pid)
  [[ -n $cwd ]] || { echo "위치를 읽지 못함"; return; }
  is_inside "$cwd" "$root" || { echo "폴더 밖 세션"; return; }
  local kids=$(non_mcp_children $pid)
  [[ $kids == 조회-실패 ]] && { echo "작업 프로세스가 있는지 확인하지 못함"; return; }
  [[ -n $kids ]] && { echo "작업 프로세스 있음"; return; }
  echo OK
}

claude_children_of() {
  local c
  [[ -n $1 ]] || return
  for c in $(pgrep -P "$1"); do is_claude $c && echo $c; done
}

parse_key() {
  local parts=("${(@s:@:)1}")
  (( ${#parts} == 3 )) && [[ ${parts[1]} == <-> && ${parts[2]} == <-> && ${parts[3]} == <-> ]] || return 1
  KEY_PID=${parts[1]} KEY_EPOCH=${parts[2]} KEY_UPDATED=${parts[3]}
}

send_term() {
  acquire_lock || { echo "$1 건너뜀: 닫은 기록 잠금을 얻지 못함(10초, 다른 close가 도는 중)"; return 1; }
  send_term_locked "$@"
  local result=$?
  release_lock
  return $result
}

send_term_locked() {
  local key=$1 root=$2 me=$3 reason shell siblings
  parse_key "$key" || { echo "$key 건너뜀: 키 형식이 아님(PID@시작시각@상태갱신시각)"; return 1; }
  local pid=$KEY_PID
  shell=$(parent_of $pid)
  siblings="$(claude_children_of $shell | tr '\n' ' ')"
  reason=$(refusal_reason $pid $KEY_EPOCH $root $me 2>&1)
  [[ $reason == OK ]] && reason=$(python3 -I "$INSPECT" --gate $pid $KEY_UPDATED 2>&1)
  [[ $reason == OK ]] || { echo "$pid 건너뜀: ${reason:-검사 실패}"; return 1; }
  kill -TERM $pid 2>/dev/null || { echo "$pid 신호 실패"; return 1; }
  record_close $pid $KEY_EPOCH $me
  SHELL_OF[$pid]=$shell
  EXISTING_SIBLINGS[$pid]=$siblings
}

any_alive() {
  local pid
  for pid in "$@"; do is_alive $pid && return 0; done
  return 1
}

wait_for_exit() {
  local deadline=$(( SECONDS + ${CIS_EXIT_WAIT:-10} )) pid failed=0
  while any_alive "$@" && (( SECONDS < deadline )); do sleep 1; done
  for pid in "$@"; do
    if is_alive $pid; then echo "$pid 아직 살아있음"; failed=1; else echo "$pid 종료"; fi
  done
  return $failed
}

report_relaunch() {
  local pid=$1 shell=${SHELL_OF[$1]} c
  for c in $(claude_children_of $shell); do
    [[ $c == $pid || -n ${REPORTED[$c]} ]] && continue
    [[ " ${EXISTING_SIBLINGS[$pid]} " == *" $c "* ]] && continue
    REPORTED[$c]=1
    echo "재실행 감지: 닫은 PID=$pid 와 같은 셸($shell)에서 새 PID=$c ($(ps -o command= -p $c | cut -c1-120))"
  done
}

watch_relaunch() {
  local deadline=$(( SECONDS + ${CIS_RELAUNCH_WAIT:-5} )) pid
  while (( SECONDS < deadline )); do
    for pid in "$@"; do report_relaunch $pid; done
    sleep 1
  done
}

close_sessions() {
  local root="${1:A}" me=$(own_session_pid) key failed=0
  shift
  for key in "$@"; do send_term "$key" "$root" "$me" || failed=1; done
  (( ${#SHELL_OF} )) || return 1
  wait_for_exit ${(k)SHELL_OF} || failed=1
  watch_relaunch ${(k)SHELL_OF}
  return $failed
}

case "$1" in
  list)    require_process_info; list_sessions "${2:-$PWD}" ;;
  inspect) shift; python3 -I "${0:A:h}/inspect.py" "$@" ;;
  close)   shift; [[ -d "$1" ]] || { echo "usage: $0 close <폴더> <PID@시작시각@상태갱신시각>..." >&2; exit 1; }
           require_process_info; close_sessions "$@" ;;
  *)       echo "usage: $0 list <dir> | inspect <PID>... | close <dir> <PID@start@updated>..." >&2; exit 1 ;;
esac
