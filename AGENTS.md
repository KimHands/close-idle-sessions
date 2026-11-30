# close-idle-sessions — 에이전트 작업 규칙

현재 폴더에서 쉬고 있는 Claude Code 세션을 **기억 손실 없이** 닫는 Claude Code 스킬 저장소.
산출물은 스킬 폴더 하나: `skill/close-idle-sessions/` (설치 위치 `~/.claude/skills/close-idle-sessions/`, 복사 설치).

## 핵심 설계 (바꾸려면 사용자 확인)
- 닫는 방식은 `kill -TERM`(정상 종료). Claude가 스스로 끝나므로 대화 기록(jsonl)·memory가 남고 `claude --resume`으로 다시 열 수 있다.
- `orca terminal close --tab`은 쓰지 않는다. 탭은 닫히지만 Orca의 agent-resume 기록이 남아, 사이드바에서 누르면 세션이 다시 열린다.
  resume 기록까지 지우는 건 `--worktree … --all`뿐인데, 이건 호출한 세션까지 포함해 폴더 안의 모든 터미널을 닫는다.
- `kill -9`는 쓰지 않는다(기록 쓰는 도중 끊길 수 있음).
- macOS `pgrep`은 기본값으로 자기 조상 프로세스를 결과에서 뺀다. 그래서 `-a`가 필요하다(빼면 호출한 세션이 목록에서 사라진다).

## 해결된 이슈: "닫은 직후 같은 tty에서 --resume이 다시 뜸" (2026-11-29 실측)
- 원인: **tty 번호 재사용 오탐.** 탭이 닫혀 tty가 반납되면 다른 세션의 새 PTY가 같은 번호를 받는다
  (실측: 탭을 닫고 24초 뒤 다른 프로젝트로 디스패치된 세션이 같은 ttysNNN을 받음). 옛 `close`는 tty 번호만 비교해서 이를 재실행으로 보고했다.
- Orca 자동 재개는 재현되지 않았다: `kill -TERM` 후 그대로 두기(60초)·탭 클릭(120초) 모두 셸만 남고 아무것도 뜨지 않았다. Orca 로그에도 이벤트가 없었다.
- 수정: 재실행 판정은 **닫은 claude의 부모 셸 PID** 기준(종료 전부터 그 셸에 있던 claude는 제외). tty 번호는 판정에 쓰지 않는다.
- 관찰 근거: Orca `~/Library/Application Support/orca/logs/daemon.log`(`session-created`·`session-exited`), Orca가 보낸 시작 명령이 남는 `~/.zsh_history`.

## Recap 기반 판단 (`inspect`, 2026-11-30 추가)
- PID → `~/.claude/sessions/<PID>.json`(sessionId·status·statusUpdatedAt) → `~/.claude/projects/*/<sessionId>.jsonl`.
- Recap = jsonl의 `type=system, subtype=away_summary`. 판단은 스킬을 실행한 Claude가 Recap과 마지막 응답을 읽고 한다. 닫기는 여전히 사용자 승인 후에만.
- 디스패치는 **각각 짝이 되는 답장**이 와야 풀린다(하나의 답장이 다른 디스패치를 풀지 않음).
  - 백그라운드 Agent(`Async agent launched`)·`run_in_background` Bash·에이전트로 보낸 SendMessage → 같은 `tool-use-id`의 `<task-notification>`
  - 다른 세션으로 보낸 SendMessage → 그 이름이 from/from-name에 있는 `<cross-session-message`
  - `orca agent launch`, `orca orchestration dispatch|worker-start|send` → Orca 조회 결과나 깨우기 메시지의 `worker_done` 한 건(메시지 하나가 한 건만 푼다).
    명령은 `&&`·`;`·`|`·줄바꿈으로 나눠 판정하고, `--type worker_done`(워커의 완료 보고)·`--help`(따옴표 밖)는 디스패치가 아니다.
  - SendMessage 답장은 `from`/`from-name` 값이 `to`와 **정확히** 같아야 한다.
  - Orca `ask`(2026-11-30 실측: 워커 1개로 ask→reply→worker_done): ask 결과는 `Question msg_… sent.`, 깨우기 메시지는 "You have 1 orchestration message" 알림뿐이고,
    답은 `check` 결과에 `msg_… status from run:… / Re: Question / <답>`으로 온다(질문 id는 없음). 그래서 조회 결과의 `Re: Question` 한 건이 ask 한 건을 푼다.
  - Orca 명령은 명령 조각의 **맨 앞**(환경변수 대입·경로 허용)에 있을 때만 센다. 실측 오탐: 이 저장소를 고치던 세션의 heredoc·grep·테스트 문자열 속 `orca …`가 디스패치로 잡혀,
    실제 `worker-start`의 `worker_done`이 엉뚱한 건을 풀었다.
- 기록 마지막 줄이 깨졌거나(쓰는 중) 레지스트리가 비정상이면 `제외(판정 불가)`. 기록 파일을 못 찾으면 `확인 필요`.
- 정한 기본값(사용자 미응답으로 추천안 채택): 요청 시에만 실행 · 후보 표 승인 후 닫기 · 현재 폴더만 · 사용자 결정만 남은 세션은 "확인 필요".

## 종료 경로 안전장치 (Codex 리뷰 1회차, 2026-11-30)
- `list`가 `PID@시작시각(epoch)@statusUpdatedAt` 키를 내고, `close <폴더> <키>…`는 신호 직전에 다시 검사한다:
  claude 여부 → 시작 시각 일치(PID 재사용 방지) → 이 세션 아님 → 폴더 안 → 작업 프로세스 없음 →
  마지막으로 `inspect.py --gate`(레지스트리를 읽을 수 있고 idle, `statusUpdatedAt`이 키와 같음 = 승인 뒤 한 번도 바뀌지 않음, 답장 대기 디스패치 없음).
  재실행 감시용 조회(부모 셸·형제 claude)는 검사 **전에** 끝내고, gate가 `OK`를 낸 직후 바로 신호를 보낸다.
- 검사 함수가 정확히 `OK`를 낼 때만 신호를 보낸다(fail-closed). 실제 사례: zsh 읽기 전용 변수 `status`에 대입하다 오류가 났는데, 옛 구조에서는 빈 결과를 "통과"로 읽어 busy 세션을 닫았다(테스트가 잡음).
- `kill` 실패·종료 시간 초과는 따로 보고하고 종료 코드를 0이 아니게 낸다.
- 남은 위험: 검사와 `kill` 사이의 아주 짧은 틈에 PID가 재사용되는 경우는 셸에서 막을 수 없다.
- 리뷰 판정 기록: 1회차 13건 중 12건 수용·1건(`git status`) 부분 수용(승인 전으로 이동). 2회차 4건 모두 수용
  (레지스트리 읽기 실패 시 거부, 답장 1건=디스패치 1건·상대 이름 정확 일치·`ask`는 `worker_done`으로 안 풀림, 따옴표 안 `--help` 무시, 승인 뒤 상태 변화 거부).
  반영 루프 상한(2회)에 도달했으므로 이후 지적은 사용자가 판정한다.
- 3회차(2026-11-30, IDE·ask·CI 변경분 새 리뷰) blocker 4건 모두 수용(전부 "닫으면 안 되는 세션을 닫는" 방향):
  `env`·따옴표 값 대입 뒤의 orca를 놓침 → 실행 래퍼 허용 + 결과 문구(`Question msg_… sent.`·`dispatchId=… taskId=`)로도 디스패치 등록 /
  `echo '; orca orchestration check ; Re: Question'`가 답장으로 읽힘 → 조회 명령은 따옴표를 지운 뒤 판정, 답장은 `msg_ID 종류 from …` 레코드만 셈 /
  같은 답장 두 번 조회·사용자가 친 `Re: Question` → 메시지 ID로 중복 제거, 레코드 형식만 인정 /
  gate가 기록을 훑는 사이 상태가 바뀜 → 훑은 뒤 레지스트리를 다시 읽어 sessionId·entrypoint·status·statusUpdatedAt 비교.
  알려진 보수적 오탐(남김 쪽): 따옴표 안의 `&&`·`;`로 잘린 조각이 `orca …`로 시작하면 디스패치로 센다. 채팅 모드 깨우기 메시지 형식은 미실측이라 레코드 형식이 아니면 답장으로 안 센다.

## IDE·앱 세션 (2026-11-30)
- 세션 찾기 = 이름이 `claude`로 시작하는 프로세스 ∪ 레지스트리(`~/.claude/sessions/*.json`)의 PID. 전체 경로로 띄운 세션(IDE 확장 등)도 잡힌다.
- 레지스트리 `entrypoint`가 `cli`가 아니면 `IDE·앱-세션` 플래그를 붙이고 inspect·gate 모두 거부한다(없으면 거부 = fail-closed).
  이 컴퓨터에 VS Code·IDE가 없어 종료 신호에 대한 앱 반응을 실측하지 못했기 때문이다. 실측하면 이 제한을 다시 본다.

## 테스트
- `python3 -I tests/inspect_test.py`(38개) — 임시 HOME(`CIS_HOME`)에 가짜 레지스트리·jsonl을 만들어 판정을 검사한다.
- `zsh tests/sessions_test.zsh`(38개) — 가짜 claude(`/bin/sleep`·`/bin/zsh`를 `claude` 이름으로 복사해 ad-hoc 재서명)만 쓴다. 실제 세션은 건드리지 않는다.
- macOS는 복사한 시스템 바이너리를 재서명 없이 실행하면 SIGKILL(137)로 막는다.
- CI: `.github/workflows/test.yml`(macOS 러너에서 두 테스트).
- `CIS_SCRIPT=<경로>`로 다른 스크립트(예: 설치본)를 같은 테스트에 돌릴 수 있다.
- tty 재사용 상황 자체는 테스트에서 만들 수 없다(PTY 필요). 셸 기준 판정(다른 셸·기존 형제 claude 무시)으로 대신 검증한다.

## 작업 규칙
- 개발은 이 저장소의 `skill/`에서 한다. 설치본(`~/.claude/skills/close-idle-sessions/`)에 반영할 때는 사용자 확인 후 복사하고, 두 쪽이 같은지 `diff -r`로 확인한다.
- 실제 세션을 닫는 테스트는 사용자가 지정한 세션에만 한다. 대신 닫을 세션을 직접 고르지 않는다.
- 공개 저장소에는 개인정보(실명·이메일·개인 경로 속 프로젝트명·세션 제목)를 넣지 않는다. 예시는 가상 값으로 쓴다.
- 커밋 메시지는 `gitmsg` 초안 → 사용자 승인. GitHub 저장소 생성·푸시·공개 여부는 사용자 확인 후에만 한다.
