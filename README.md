<!-- 한국어: this file | English: [README.en.md](README.en.md) -->

<div align="center">

# 💤 close-idle-sessions

**쉬고 있는 Claude Code 세션을 기억 손실 없이 닫는 Claude Code 스킬**

*탭을 닫으면 사이드바에서 세션이 다시 열리고, `kill -9`로 끊으면 기록이 깨질 수 있습니다.*
*이 스킬은 Recap으로 작업이 끝났는지 판단하고, 승인받은 세션만 정상 종료 신호로 닫습니다.*

![macOS](https://img.shields.io/badge/macOS-only-000000?logo=apple&logoColor=white)
![zsh](https://img.shields.io/badge/shell-zsh-4EAA25)
![deps](https://img.shields.io/badge/deps-python3_stdlib_only-success)
![Claude Code](https://img.shields.io/badge/Claude_Code-skill-8A63D2)
[![tests](https://github.com/KimHands/close-idle-sessions/actions/workflows/test.yml/badge.svg?branch=main)](https://github.com/KimHands/close-idle-sessions/actions/workflows/test.yml)
![License](https://img.shields.io/badge/License-MIT-black)

</div>

> **범위** — close-idle-sessions는 **지금 폴더(하위 폴더 포함)** 의 세션만 다룹니다.
> 세션을 지우지 않습니다. 대화 기록(jsonl)과 memory가 남아서 `claude --resume`으로 다시 열 수 있습니다.
> 사용자 승인 없이는 아무것도 닫지 않습니다.

---

## ✨ 주요 기능

- **정상 종료로 닫기** — `kill -TERM`을 보내 Claude가 스스로 끝나게 합니다. 대화 기록과 memory가 그대로 남습니다.
- **Recap 기반 판단** — 세션마다 Recap(대화 요약)과 마지막 응답을 읽고 "닫을 후보 / 확인 필요 / 남김"으로 나눕니다.
- **답장 대기 세션 보호** — 다른 세션·Orca 워커·백그라운드 작업에 답장을 받기로 하고 일을 넘긴 뒤, 아직 답장을 받지 못한 세션은 닫지 않습니다.
- **종료 직전 재검사** — 승인한 뒤 세션 상태가 한 번이라도 바뀌었으면 닫지 않습니다.
- **재실행 감지** — 닫은 세션의 부모 셸에서 새 claude가 뜨면 알려 줍니다. 다시 뜬 세션은 자동으로 닫지 않습니다.
- **스크립트=결정론, 모델=판단** — 프로세스 검사·키 대조·디스패치 짝 맞추기는 스크립트가 하고, Recap을 읽고 내리는 판단은 모델이 합니다.

---

## 💬 사용법

설치한 뒤 Claude Code 대화창에 자연어로 말하면 스킬이 활성화됩니다.

```
여기 세션 정리해줘
닫을 수 있는 세션 닫아
안 쓰는 세션 꺼줘
```

슬래시 메뉴로도 부를 수 있습니다: `/close-idle-sessions`.

Claude가 하는 일은 이렇습니다.
1. 후보 목록을 만듭니다.
2. 기계적으로 제외할 세션을 뺍니다.
3. 남은 세션의 Recap을 읽고 판단합니다.
4. **승인 표**를 보여 줍니다.
5. 승인한 세션만 닫습니다.
6. 결과와 다시 여는 방법을 보고합니다.

---

## 🔍 승인 표 예시

아래 값은 설명을 위해 만든 예시입니다.

| 판단 | 키 | 위치 | idle | Recap 한 줄 | 이유 |
|------|----|------|------|-------------|------|
| 닫을 후보 | `41210@1764460800@1764461000000` | `/` | 95분 | 로그인 버그를 고치고 테스트를 통과시킴 | 남은 일이 없음 |
| 확인 필요 | `41388@1764462000@1764462500000` | `/` | 52분 | 설계안 두 가지를 정리함, 선택을 기다림 | 사용자 결정 대기 |
| 확인 필요 | `41502@1764463000@1764463300000` | `/docs` | 40분 | 문서 목차를 정리함 | 서브폴더 세션 |
| 남김 | `41623@1764464000@1764465000000` | `/` | 35분 | 리뷰를 다른 세션에 맡김 | 디스패치 후 답장 대기 |

닫은 뒤 `close`가 내는 결과는 이런 모양입니다.

```
41210 종료
41388 건너뜀: 승인 뒤 세션 상태가 바뀜(다시 목록부터)
```

`건너뜀`은 다시 시도하지 않습니다. 닫으려면 목록부터 새로 만듭니다.

---

## 🛡 안전 보장

`sessions.sh close`는 신호를 보내기 직전에 아래를 차례로 다시 검사합니다.
검사가 정확히 `OK`를 낼 때만 신호를 보냅니다(fail-closed).

| 검사 | 막는 상황 |
|------|-----------|
| claude 프로세스인가 | 이미 끝났거나 다른 프로그램이 그 PID를 쓰는 경우 |
| 시작 시각이 키와 같은가 | PID 재사용 |
| 이 세션이 아닌가 | 스킬을 실행한 세션 자신을 닫는 경우 |
| 폴더 안인가 | 다른 프로젝트의 세션 |
| 작업 프로세스가 없는가 | 빌드·테스트 같은 자식 프로세스가 도는 세션(MCP 서버는 제외) |
| 터미널(cli) 세션인가 | IDE·앱 세션(종료 동작 미검증) |
| 레지스트리가 idle인가 | busy·waiting 세션 |
| `statusUpdatedAt`이 키와 같은가 | 승인한 뒤 세션이 다시 움직인 경우 |
| 답장 대기 디스패치가 없는가 | 일을 넘기고 답을 기다리는 세션 |

닫는 방식은 정상 종료 신호입니다. 다른 방식은 아래 이유로 쓰지 않습니다.

| 방식 | 쓰는가 | 이유 |
|------|--------|------|
| `kill -TERM` | ✅ | Claude가 스스로 끝나므로 기록이 남음 |
| `orca terminal close --tab` | ❌ | Orca의 resume 기록이 남아, 사이드바에서 누르면 세션이 다시 열림 |
| `kill -9` | ❌ | 기록을 쓰는 도중 끊길 수 있음 |

---

## 🔄 디스패치 답장 짝 맞추기

디스패치는 **각각 짝이 되는 답장**이 와야 풀립니다. 답장 하나가 다른 디스패치를 풀지 않습니다.

| 보낸 것 | 풀리는 조건 |
|---------|-------------|
| 백그라운드 Agent · `run_in_background` Bash · 에이전트로 보낸 SendMessage | 같은 `tool-use-id`의 `<task-notification>` |
| 다른 세션으로 보낸 SendMessage | 보낸 대상 이름과 `from`/`from-name`이 정확히 같은 `<cross-session-message>` |
| `orca orchestration dispatch\|worker-start\|send` | Orca 조회 결과나 깨우기 메시지의 `worker_done` 한 건 |
| `orca orchestration ask`(워커가 코디네이터에게 묻기) | Orca 조회(`check` 등) 결과의 답장 한 건(`Re: Question`) |

Orca 명령은 명령 조각의 맨 앞에 있을 때만 셉니다. 코드나 문자열 안에 적힌 `orca …`는 디스패치가 아닙니다.
`orca agent launch`는 넘기고 끝내는 명령이라 답장이 오지 않습니다. 그래서 대기로 세지 않고 몇 번 불렀는지만 알립니다. 그 결과를 기다리는 세션인지는 Recap과 마지막 응답을 읽고 판단합니다.
대화 기록의 마지막 줄이 쓰는 중이라 깨져 있으면 판정하지 않고 제외합니다.

---

## 🗂 저장소 구성

```
close-idle-sessions/
├── skill/close-idle-sessions/
│   ├── SKILL.md        모델이 로드하는 스킬 정의(트리거·절차·판단 기준)
│   ├── sessions.sh     list · inspect · close (프로세스 검사와 종료)
│   └── inspect.py      레지스트리·대화 기록을 읽어 판정 재료를 만듦(읽기 전용)
├── tests/
│   ├── sessions_test.zsh   가짜 claude 프로세스로 종료 경로 검사
│   └── inspect_test.py     가짜 레지스트리·jsonl로 판정 검사
├── .github/workflows/test.yml  CI(macOS 러너에서 두 테스트 실행)
└── README.md · README.en.md · LICENSE · AGENTS.md · CLAUDE.md
```

런타임은 macOS 기본 도구(`ps`·`pgrep`·`lsof`·`date`)와 zsh, Python 3 표준 라이브러리만 씁니다. 네트워크나 외부 발송은 없습니다.

---

## 🧰 CLI 서브커맨드

스킬이 내부에서 쓰는 명령입니다. 직접 실행해도 됩니다.

| 명령 | 역할 | 비고 |
|------|------|------|
| `sessions.sh list <폴더>` | 폴더 안 세션 목록과 종료용 키(프로세스 이름 + 세션 레지스트리로 찾음) | 키 = `PID@시작시각@상태갱신시각` |
| `sessions.sh inspect <PID>…` | 상태·idle 시간·Recap·마지막 응답·답장 대기 디스패치 | 읽기 전용 |
| `sessions.sh close <폴더> <키>…` | 재검사 후 `kill -TERM`, 종료 확인, 재실행 감시 | 실패나 건너뜀이 있으면 종료 코드 ≠ 0 |

환경변수는 다음과 같습니다.
- `CIS_EXIT_WAIT`: 종료 대기 시간(기본 10초)
- `CIS_RELAUNCH_WAIT`: 재실행 감시 시간(기본 5초)
- `CIS_MIN_IDLE_MIN`: `inspect`가 판단 대상으로 볼 최소 idle 시간(기본 30분)
- `CIS_HOME`: 홈 디렉터리 대체(테스트용)

`close`는 닫은 세션을 `~/.claude/close-idle-sessions/closed.log`에 남깁니다. 두 세션이 같은 폴더를 동시에 정리하면, 늦게 닫는 쪽은 `이미 종료됨 — <시각>에 <세션 이름>(PID n)이 닫음`을 보게 됩니다.

---

## 🚀 설치

```sh
git clone https://github.com/KimHands/close-idle-sessions
cp -R close-idle-sessions/skill/close-idle-sessions ~/.claude/skills/
```

---

## 🧪 테스트

```sh
python3 -I tests/inspect_test.py   # 판정 41개
zsh tests/sessions_test.zsh        # 종료 경로 48개
```

| 범위 | 내용 |
|------|------|
| 검증하는 것 | 폴더 필터, 키 대조, PID 재사용·폴더 밖·busy·작업 프로세스·승인 뒤 상태 변화·답장 대기 거부, 같은 셸 재실행 감지, 디스패치 짝 맞추기 |
| CI | GitHub Actions가 macOS 러너(`macos-latest`)에서 두 테스트를 돌립니다 |
| 검증하지 못하는 것 | 실제 Claude Code 세션 종료, tty 번호 재사용(PTY가 필요함), Orca UI 동작 |

종료 경로 테스트는 `/bin/sleep`·`/bin/zsh`를 `claude` 이름으로 복사한 가짜 프로세스만 씁니다. 실제 세션은 건드리지 않습니다.
macOS는 복사한 시스템 바이너리를 SIGKILL로 막기 때문에 테스트가 ad-hoc 재서명(`codesign -s -`)을 합니다.

---

## ⚠️ 하지 않는 것 · 주의

- 다른 폴더의 세션은 건드리지 않습니다.
- 입력 대기(waiting) 세션이나 답장을 기다리는 세션은 닫지 않습니다.
- 승인 없이 닫지 않습니다. `/loop`이나 예약 작업으로 주기 실행하지 않습니다.
- **macOS 전용**입니다(`date -j`, BSD `ps`·`pgrep`).
- VS Code·IDE 확장·데스크톱 앱 세션(레지스트리 `entrypoint`가 `cli`가 아님)은 목록에 `IDE·앱-세션`으로 보여 주기만 하고 닫지 않습니다. 앱이 종료 신호에 어떻게 반응하는지 아직 실측하지 못했습니다.
- 재부팅하거나 `--resume`으로 다시 연 세션은 idle 시간이 처음부터 다시 셉니다.
- 마지막 검사와 신호 사이의 아주 짧은 틈에 PID가 재사용되는 경우는 막지 못합니다.

---

## 📚 문서

| 파일 | 내용 |
|------|------|
| `skill/close-idle-sessions/SKILL.md` | 스킬 정의 · 절차 · Recap 판단 기준 |
| `AGENTS.md` | 설계 결정 · 실측 기록 · 안전장치 · 작업 규칙 |
| `README.en.md` | English README |

---

## 📄 라이선스

이 프로젝트는 [MIT License](LICENSE)로 배포됩니다.
