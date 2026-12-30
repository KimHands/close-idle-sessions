#!/bin/zsh
# sessions.sh 테스트. 가짜 claude(바이너리를 claude 이름으로 복사)만 쓰고 실제 세션은 건드리지 않는다.
# 실행: zsh tests/sessions_test.zsh   (다른 스크립트를 검사하려면 CIS_SCRIPT=<경로>)

SCRIPT=${CIS_SCRIPT:-${0:A:h:h}/skill/close-idle-sessions/sessions.sh}
TMP=$(mktemp -d)
WORK=$TMP/work
mkdir -p $WORK/sub $TMP/other $TMP/bin-sleep $TMP/bin-zsh $TMP/home/.claude/sessions
# macOS는 복사한 시스템 바이너리를 SIGKILL로 막으므로 ad-hoc 재서명한다
for src dst in /bin/sleep $TMP/bin-sleep/claude /bin/zsh $TMP/bin-zsh/claude; do
  cp $src $dst && codesign -s - -f $dst 2>/dev/null
done
export CIS_EXIT_WAIT=3 CIS_RELAUNCH_WAIT=3 CIS_HOME=$TMP/home

STARTED=()
PASS=0 FAIL=0

cleanup() {
  local p
  for p in $STARTED; do pkill -P $p 2>/dev/null; kill $p 2>/dev/null; done
  rm -rf $TMP
}
trap cleanup EXIT

# 셸을 띄워 그 안에서 명령을 돌리고, 셸 PID를 STARTED와 $REPLY에 남긴다
spawn_shell() {
  local dir=$1 cmd=$2
  ( cd $dir && exec zsh -c "PATH=$TMP/bin-sleep:\$PATH; $cmd" ) &
  REPLY=$!
  STARTED+=($REPLY)
}

# 셸 밑에 claude가 n번째로 뜰 때까지 기다렸다가 그 PID를 출력한다
claude_under() {
  local shell=$1 skip=${2:-} c i comm
  for i in {1..40}; do
    for c in $(pgrep -P $shell); do
      [[ $c == $skip ]] && continue
      comm=$(ps -o comm= -p $c)
      [[ ${comm:t} == claude ]] && { echo $c; return; }
    done
    sleep 0.1
  done
  echo "가짜 claude가 셸 $shell 밑에 뜨지 않음" >&2
}

UPDATED=1000

key_of() {
  local lstart=$(LC_ALL=C ps -o lstart= -p $1 | xargs)
  echo "$1@$(LC_ALL=C date -j -f "%a %b %d %T %Y" "$lstart" +%s)@$UPDATED"
}

# 가짜 세션 레지스트리. 기본은 idle·statusUpdatedAt=$UPDATED·entrypoint=cli
register() {
  local pid=$1 session_status=${2:-idle} updated=${3:-$UPDATED} entrypoint=${4:-cli}
  echo "{\"pid\":$pid,\"sessionId\":\"s-$pid\",\"status\":\"$session_status\",\"statusUpdatedAt\":$updated,\"entrypoint\":\"$entrypoint\"}" \
    > $CIS_HOME/.claude/sessions/$pid.json
}

# 가짜 대화 기록: 답장 없는 Orca 디스패치 하나
write_pending_dispatch() {
  mkdir -p $CIS_HOME/.claude/projects/-fake
  echo '{"type":"assistant","message":{"content":[{"type":"tool_use","id":"t1","name":"Bash","input":{"command":"orca orchestration dispatch --task t1 --to term_a"}}]}}' \
    > $CIS_HOME/.claude/projects/-fake/s-$1.jsonl
}

check() {
  local name=$1; shift
  if "$@"; then PASS=$((PASS+1)); echo "ok   $name"
  else FAIL=$((FAIL+1)); echo "FAIL $name"; echo "$OUT" | sed 's/^/     | /'; fi
}

contains()     { [[ "$OUT" == *"$1"* ]] }
not_contains() { [[ "$OUT" != *"$1"* ]] }
alive()        { [[ -n $1 ]] && ps -p $1 >/dev/null }
dead()         { [[ -n $1 ]] && ! ps -p $1 >/dev/null }
failed()       { (( STATUS != 0 )) }
succeeded()    { (( STATUS == 0 )) }

run_close() { OUT=$(zsh $SCRIPT close "$@" 2>&1); STATUS=$? }

test_list_filters_by_folder_and_prints_keys() {
  spawn_shell $WORK 'claude 300; :';      local s1=$REPLY
  spawn_shell $WORK/sub 'claude 300; :';  local s2=$REPLY
  spawn_shell $TMP/other 'claude 300; :'; local s3=$REPLY
  local root=$(claude_under $s1) sub=$(claude_under $s2) other=$(claude_under $s3)
  OUT=$(zsh $SCRIPT list $WORK)
  register $root
  OUT=$(zsh $SCRIPT list $WORK)
  check "list: 폴더 루트 세션이 키(PID@시작시각@갱신시각)로 나온다" contains "$(key_of $root)|"
  check "list: 하위 폴더 세션에 서브폴더 플래그"          contains "/sub|"
  check "list: 다른 폴더 세션은 안 나온다"                not_contains "$other@"
  kill $root $sub $other
}

test_list_flags_child_process() {
  ( cd $WORK && PATH=$TMP/bin-zsh:$PATH && exec claude -c 'sleep 300; :' ) &
  local fake=$!; STARTED+=($fake)
  sleep 0.5
  OUT=$(zsh $SCRIPT list $WORK)
  check "list: 자식 프로세스가 있으면 작업-프로세스-있음" contains "작업-프로세스-있음"
  pkill -P $fake; kill $fake
}

test_close_without_relaunch() {
  spawn_shell $WORK 'claude 300; :'; local shell=$REPLY
  local pid=$(claude_under $shell)
  register $pid
  run_close $WORK $(key_of $pid)
  check "close: 종료된다"                contains "$pid 종료"
  check "close: 재실행 오탐이 없다"       not_contains "재실행 감지"
  check "close: 프로세스가 실제로 죽었다" dead $pid
  check "close: 성공하면 종료 코드 0"     succeeded
}

test_close_detects_relaunch_in_same_shell() {
  spawn_shell $WORK 'claude 300; claude 300; :'; local shell=$REPLY
  local pid=$(claude_under $shell)
  register $pid
  run_close $WORK $(key_of $pid)
  check "close: 같은 셸의 재실행을 감지한다" contains "재실행 감지: 닫은 PID=$pid"
  pkill -P $shell
}

test_close_ignores_sibling_that_existed_before() {
  spawn_shell $WORK 'claude 300 & claude 300; wait'; local shell=$REPLY
  local first=$(claude_under $shell) second
  second=$(claude_under $shell $first)
  register $first
  run_close $WORK $(key_of $first)
  check "close: 종료 전부터 같은 셸에 있던 claude는 재실행이 아니다" not_contains "재실행 감지"
  check "close: 그 claude는 살아 있다" alive $second
  pkill -P $shell
}

test_close_ignores_other_shell_claude() {
  spawn_shell $WORK 'claude 300; :';           local target_shell=$REPLY
  spawn_shell $WORK 'sleep 1; claude 300; :';  local other_shell=$REPLY
  local pid=$(claude_under $target_shell)
  register $pid
  run_close $WORK $(key_of $pid)
  local other=$(claude_under $other_shell)
  check "close: 다른 셸에서 새로 뜬 claude는 재실행이 아니다" not_contains "재실행 감지"
  check "close: 다른 셸의 claude는 살아 있다" alive $other
  kill $other
}

test_close_refuses_changed_start_time() {
  spawn_shell $WORK 'claude 300; :'; local shell=$REPLY
  local pid=$(claude_under $shell)
  register $pid
  run_close $WORK "$pid@12345@$UPDATED"
  check "close: 시작 시각이 다르면(PID 재사용) 거부" contains "$pid 건너뜀: 시작 시각이 달라짐"
  check "close: 거부한 PID는 살아 있다" alive $pid
  check "close: 거부만 있으면 종료 코드가 0이 아님" failed
  kill $pid
}

test_close_refuses_outside_folder() {
  spawn_shell $TMP/other 'claude 300; :'; local shell=$REPLY
  local pid=$(claude_under $shell)
  register $pid
  run_close $WORK $(key_of $pid)
  check "close: 폴더 밖 세션은 거부" contains "$pid 건너뜀: 폴더 밖 세션"
  check "close: 폴더 밖 세션은 살아 있다" alive $pid
  kill $pid
}

test_close_refuses_non_idle_registry() {
  spawn_shell $WORK 'claude 300; :'; local shell=$REPLY
  local pid=$(claude_under $shell)
  register $pid busy
  run_close $WORK $(key_of $pid)
  check "close: 레지스트리 상태가 idle이 아니면 거부" contains "$pid 건너뜀: 상태=busy"
  check "close: busy 세션은 살아 있다" alive $pid
  kill $pid
}

test_close_refuses_session_with_work_process() {
  ( cd $WORK && PATH=$TMP/bin-zsh:$PATH && exec claude -c 'sleep 300; :' ) &
  local fake=$!; STARTED+=($fake)
  sleep 0.5
  register $fake
  run_close $WORK $(key_of $fake)
  check "close: 작업 프로세스가 있으면 거부" contains "$fake 건너뜀: 작업 프로세스 있음"
  check "close: 작업 중인 세션은 살아 있다" alive $fake
  pkill -P $fake; kill $fake
}

test_close_skips_non_claude_and_bad_keys() {
  sleep 300 & local plain=$!; STARTED+=($plain)
  sleep 0 & local gone=$!; wait $gone
  run_close $WORK $(key_of $plain) "$gone@1@1" "$plain@1"
  check "close: claude가 아닌 PID는 건너뛴다" contains "$plain 건너뜀: claude 프로세스가 아님"
  check "close: claude가 아닌 PID는 죽이지 않는다" alive $plain
  check "close: 이미 종료된 PID는 기록이 없으면 그렇게 말한다" contains "$gone 건너뜀: 이미 종료됨(닫은 기록 없음"
  check "close: 살아 있지만 claude가 아니면 PID 재사용 의심" contains "$plain 건너뜀: claude 프로세스가 아님(PID 재사용 의심)"
  check "close: 시작 시각 없는 키는 거부" contains "$plain@1 건너뜀: 키 형식이 아님"
  kill $plain
}

test_close_refuses_missing_registry() {
  spawn_shell $WORK 'claude 300; :'; local shell=$REPLY
  local pid=$(claude_under $shell)
  run_close $WORK $(key_of $pid)
  check "close: 레지스트리가 없으면 거부" contains "$pid 건너뜀: 세션 레지스트리 없음"
  check "close: 레지스트리 없는 세션은 살아 있다" alive $pid
  kill $pid
}

test_close_refuses_status_changed_after_approval() {
  spawn_shell $WORK 'claude 300; :'; local shell=$REPLY
  local pid=$(claude_under $shell)
  local key=$(key_of $pid)
  register $pid idle 2000
  run_close $WORK $key
  check "close: 승인 뒤 상태가 바뀌었으면 거부" contains "$pid 건너뜀: 승인 뒤 세션 상태가 바뀜"
  check "close: 상태가 바뀐 세션은 살아 있다" alive $pid
  kill $pid
}

test_close_refuses_pending_dispatch() {
  spawn_shell $WORK 'claude 300; :'; local shell=$REPLY
  local pid=$(claude_under $shell)
  register $pid
  write_pending_dispatch $pid
  run_close $WORK $(key_of $pid)
  check "close: 답장 대기 디스패치가 있으면 거부" contains "$pid 건너뜀: 디스패치 후 답장 대기"
  check "close: 답장 대기 세션은 살아 있다" alive $pid
  kill $pid
}

test_list_finds_registered_session_launched_by_full_path() {
  ( cd $WORK && exec $TMP/bin-sleep/claude 300 ) &
  local pid=$!; STARTED+=($pid)
  sleep 0.3
  OUT=$(zsh $SCRIPT list $WORK)
  check "list: 전체 경로로 띄운 세션은 레지스트리가 없으면 안 나온다" not_contains "$pid@"
  register $pid
  OUT=$(zsh $SCRIPT list $WORK)
  check "list: 전체 경로로 띄운 세션도 레지스트리에 있으면 나온다" contains "$(key_of $pid)|"
  kill $pid
}

test_ide_session_is_flagged_and_not_closed() {
  ( cd $WORK && exec $TMP/bin-sleep/claude 300 ) &
  local pid=$!; STARTED+=($pid)
  sleep 0.3
  register $pid idle $UPDATED claude-vscode
  OUT=$(zsh $SCRIPT list $WORK)
  check "list: cli가 아닌 세션에 IDE·앱-세션 플래그" contains "IDE·앱-세션"
  run_close $WORK $(key_of $pid)
  check "close: IDE·앱 세션은 거부" contains "$pid 건너뜀: IDE·앱 세션(entrypoint=claude-vscode"
  check "close: IDE·앱 세션은 살아 있다" alive $pid
  kill $pid
}

test_second_close_reports_who_closed_it() {
  spawn_shell $WORK 'claude 300; :'; local shell=$REPLY
  local pid=$(claude_under $shell)
  register $pid
  local key=$(key_of $pid)
  run_close $WORK $key
  check "close: 첫 close는 닫는다" contains "$pid 종료"
  check "close: 닫은 기록이 로그에 남는다" grep -q "	$pid	${${key#*@}%@*}	" $CIS_HOME/.claude/close-idle-sessions/closed.log
  run_close $WORK $key
  check "close: 다시 닫으면 누가 언제 닫았는지 알려 준다" contains "$pid 건너뜀: 이미 종료됨 — "
  check "close: 그 메시지에 닫은 세션이 나온다" contains "이 닫음"
}

test_concurrent_closes_signal_once() {
  spawn_shell $WORK 'claude 300; :'; local shell=$REPLY
  local pid=$(claude_under $shell)
  register $pid
  local key=$(key_of $pid)
  ( zsh $SCRIPT close $WORK $key > $TMP/close-a.out 2>&1 ) &
  ( zsh $SCRIPT close $WORK $key > $TMP/close-b.out 2>&1 ) &
  wait
  OUT="$(cat $TMP/close-a.out $TMP/close-b.out)"
  check "close: 동시에 닫아도 한쪽만 신호를 보낸다" [ $(grep -c "^$pid 종료" <<< "$OUT") -eq 1 ]
  check "close: 다른 쪽은 먼저 닫은 세션을 알려 준다" contains "$pid 건너뜀: 이미 종료됨 — "
  check "close: 기록은 한 줄만 남는다" [ $(grep -c "	$pid	" $CIS_HOME/.claude/close-idle-sessions/closed.log) -eq 1 ]
}

test_signaled_but_still_running_is_reported() {
  spawn_shell $WORK 'claude 300; :'; local shell=$REPLY
  local pid=$(claude_under $shell)
  register $pid
  local key=$(key_of $pid)
  print -r -- "2026-01-01 00:00:00	$pid	${${key#*@}%@*}	1	other-session" >> $CIS_HOME/.claude/close-idle-sessions/closed.log
  run_close $WORK $key
  check "close: 신호 기록이 있는데 살아 있으면 아직 실행 중이라고 알린다" contains "$pid 건너뜀: 이미 종료 신호를 보냄 — 2026-01-01 00:00:00에 other-session(PID 1)이 닫음 — 아직 실행 중"
  check "close: 다시 신호를 보내지 않는다" alive $pid
  kill $pid
}

test_close_requires_folder() {
  run_close 12345@1@1
  check "close: 폴더 인자가 없으면 거부" failed
}

test_list_filters_by_folder_and_prints_keys
test_list_flags_child_process
test_close_without_relaunch
test_close_detects_relaunch_in_same_shell
test_close_ignores_sibling_that_existed_before
test_close_ignores_other_shell_claude
test_close_refuses_changed_start_time
test_close_refuses_outside_folder
test_close_refuses_non_idle_registry
test_close_refuses_session_with_work_process
test_close_skips_non_claude_and_bad_keys
test_close_refuses_missing_registry
test_close_refuses_status_changed_after_approval
test_close_refuses_pending_dispatch
test_list_finds_registered_session_launched_by_full_path
test_ide_session_is_flagged_and_not_closed
test_second_close_reports_who_closed_it
test_concurrent_closes_signal_once
test_signaled_but_still_running_is_reported
test_close_requires_folder

echo "---- 통과 $PASS / 실패 $FAIL"
(( FAIL == 0 ))
