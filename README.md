<div align="center">

# close-idle-sessions

**쉬고 있는 Claude Code 세션을 대화 기록을 잃지 않고 닫는 스킬**

세션마다 *Recap*(대화 요약)을 읽어 작업이 끝났는지 표로 보여 주고,
승인받은 세션만 정상 종료 신호로 닫습니다.

[![test](https://github.com/KimHands/close-idle-sessions/actions/workflows/test.yml/badge.svg?branch=main)](https://github.com/KimHands/close-idle-sessions/actions/workflows/test.yml)
![Claude Code](https://img.shields.io/badge/Claude_Code-Skill-D97757?logo=anthropic&logoColor=white)
![macOS](https://img.shields.io/badge/macOS-only-000000?logo=apple&logoColor=white)
![zsh](https://img.shields.io/badge/Shell-zsh-4EAA25)
![Python](https://img.shields.io/badge/Python_3-stdlib_only-3776AB?logo=python&logoColor=white)
![License](https://img.shields.io/badge/License-MIT-black)

개인 프로젝트 · 1인 개발

한국어 · [English](README.en.md)

</div>

> [!IMPORTANT]
> **스킬은 승인받지 않은 세션을 닫지 않습니다.**
> 지금 폴더와 그 하위 폴더의 세션만 다루며, 대화 기록과 memory는 지우지 않습니다. 닫은 세션은 `claude --resume`으로 다시 열 수 있습니다.
> macOS의 터미널 세션만 닫습니다. IDE와 데스크톱 앱 세션은 목록에 보여 주기만 합니다.

---

## 목차

- [기획 배경](#기획-배경)
- [사용 흐름](#사용-흐름)
- [판단 기준](#판단-기준)
- [주요 기능](#주요-기능)
- [안전·개인정보 설계](#안전개인정보-설계)
- [동작 구조](#동작-구조)
- [설치](#설치)
- [사용법](#사용법)
- [테스트](#테스트)
- [프로젝트 구조](#프로젝트-구조)
- [개발 원칙](#개발-원칙)
- [문서](#문서)
- [라이선스](#라이선스)

---

## 기획 배경

Claude Code를 터미널 탭 여러 개에서 쓰다 보면 작업이 끝난 세션이 계속 남습니다. 닫으려면 탭마다 들어가 정말 끝난 일인지, 답을 기다리는 중은 아닌지 확인해야 합니다. close-idle-sessions는 이 확인을 대신 하고, 닫을지는 사용자에게 묻습니다.

| 문제 | close-idle-sessions의 접근 |
|------|--------------------------|
| 끝난 세션인지 탭마다 열어 봐야 알 수 있음 | Recap과 마지막 응답을 읽고 **닫을 후보 · 확인 필요 · 남김**으로 분류 |
| 강제로 끊으면 대화 기록이 깨질 수 있음 | `kill -9` 대신 **정상 종료 신호**를 보내 Claude가 스스로 끝나게 함 |
| 터미널 앱 [Orca](https://github.com/stablyai/orca)에서 탭을 닫아도 사이드바에서 누르면 세션이 다시 열림 | 탭이 아니라 **프로세스를 종료**하고, 같은 셸에서 다시 실행되는지 확인 |
| 다른 세션의 답장을 기다리던 세션을 닫으면 답장을 받을 곳이 없어짐 | 넘긴 일과 받은 답장을 **하나씩 맞춰** 답을 못 받은 세션은 제외 |
| 승인하는 사이 세션이 다시 움직일 수 있음 | 신호 직전에 **다시 검사**하고, 상태가 한 번이라도 바뀌었으면 닫지 않음 |

---

## 사용 흐름

<div align="center">
  <img src="docs/screenshots/01-close-flow.gif" width="860" alt="세션 정리를 요청하면 스킬이 세션 다섯 개를 읽어 승인 표를 보여 주고, 닫을 후보만 닫아 달라는 답을 받아 하나만 닫는 화면" />
</div>

**① 요청** — "여기 세션 정리해줘"라고 말하면 지금 폴더의 세션 목록과 상태를 읽습니다. 이 단계는 읽기만 합니다.

**② 판단** — 답장을 기다리는 세션처럼 닫으면 안 되는 것은 스크립트가 먼저 가려냅니다. 남은 세션은 Claude가 Recap과 마지막 응답을 읽고 분류합니다.

**③ 승인 표** — 표를 보여 주고 멈춥니다. 위 화면의 표에서 키를 빼고 옮기면 다음과 같습니다.

| 판단 | 위치 | idle(분) | Recap | 이유 |
|------|------|------|-------|------|
| **닫을 후보** | 루트 | 95 | 로그인 풀림 오류 수정, 커밋 완료 | 남은 일 없음 |
| **확인 필요** (닫기 추천) | `/docs` | 75 | 문서 목차 정리, 저장 완료 | 남은 일은 없지만 하위 폴더 세션이라 확인 필요 |
| **확인 필요** (유지 추천) | 루트 | 52 | 결제 화면 설계안 두 가지 정리 | 1안(한 화면)과 2안(단계별 화면) 중 선택을 기다림 |
| **남김** | 루트 | 130 | 접근성 조사를 다른 세션에 맡김 | 조사 결과를 받아 고칠 목록을 정하기로 함. 결과가 나왔는지는 확인하지 못함 |
| **남김** | 루트 | 40 | reviewer 세션에 리뷰 부탁 | 답장 대기 중 |

**④ 닫기와 보고** — 승인한 세션만 다시 검사해 닫고, 결과와 다시 여는 방법을 알려 줍니다. 위에서는 "닫을 후보만 닫아줘"라고 답해 하나만 닫았습니다. 닫기를 추천한 세션도 "확인 필요"였으므로 그대로 두었습니다.

> 가짜 세션 5개를 띄워 스킬을 실제로 돌린 대화를 터미널 모양으로 다시 그린 화면입니다. 명령의 경로와 키, 긴 출력, 일부 단계는 줄였습니다. 실제 세션이나 개인 대화는 쓰지 않았습니다.

---

## 판단 기준

"이 세션에서 더 할 일이 있는가"만 봅니다.

| 판단 | 대상 | 마지막 응답의 예 |
|------|------|----------------|
| **닫을 후보** | 작업이 끝났고, 남은 일이 없거나 사용자가 세션 밖에서 할 일만 남음 | "메일은 직접 보내시면 됩니다" |
| **확인 필요** | 작업은 끝났지만 사용자의 결정을 기다림. 넘긴 일의 결과가 이미 나온 세션, 하위 폴더 세션, 대화 기록을 찾지 못한 세션도 여기에 둠 | "추가할지 정해 주세요" |
| **남김** | 진행 중이거나 넘긴 일의 결과를 이어받기로 함. 마지막 응답에 "닫지 마"나 "닫지 말"이 있거나 판단이 애매해도 여기에 둠 | "결과가 나오면 보고 정하겠습니다" |

아래 세션은 판단하지 않고 닫을 대상에서 뺍니다.

- 스킬을 실행한 세션 자신
- 작업 중(busy)이거나 입력을 기다리는(waiting) 세션, 쉰 지 30분이 안 된 세션
- 다른 세션이나 백그라운드 작업에 일을 넘기고 답장을 받지 못한 세션
- 빌드·테스트 같은 자식 프로세스가 있거나 CPU를 5% 이상 쓰는 세션
- IDE·데스크톱 앱 세션, 상태 파일이 없거나 대화 기록이 깨져 읽을 수 없는 세션

Recap이 없거나 마지막 응답보다 오래됐으면 마지막 응답을 기준으로 판단합니다. 판단 절차 전문은 [`SKILL.md`](skill/close-idle-sessions/SKILL.md)에 있습니다.

---

## 주요 기능

| 기능 | 설명 |
|------|------|
| **정상 종료** | `kill -TERM`으로 Claude가 스스로 끝나게 합니다. 대화 기록(jsonl)과 memory가 그대로 남습니다. |
| **Recap 기반 판단** | 세션을 열어 보지 않고 Recap과 마지막 응답으로 끝난 일인지 판단합니다. |
| **답장 대기 보호** | 다른 세션 · Orca 워커 · 백그라운드 작업에 넘긴 일을 답장과 짝지어, 답을 못 받은 세션을 남깁니다. |
| **종료 직전 재검사** | 승인한 뒤 세션이 다시 움직였거나 PID의 주인이 바뀌었으면 닫지 않습니다. |
| **재실행 감지** | 닫은 뒤 5초 동안 1초마다 같은 셸을 살펴, 새 claude가 실행됐으면 알립니다. 자동으로 닫지는 않습니다. |
| **동시 실행 대비** | 두 세션이 같은 폴더를 함께 정리해도 파일 잠금으로 순서를 맞추고, 먼저 닫은 쪽이 누구인지 알려 줍니다. |
| **미커밋 변경 표시** | 커밋하지 않은 변경이 있으면 승인 표와 함께 보여 줍니다. |

---

## 안전·개인정보 설계

세션을 잘못 남기면 나중에 닫으면 되지만, 잘못 닫으면 하던 일이 끊깁니다. 그래서 확실하지 않으면 남기도록 설계했습니다.

### 종료 직전 검사

`sessions.sh close`는 신호를 보내기 직전에 아래를 차례로 확인합니다. 결과가 정확히 `OK`일 때만 신호를 보내며, 검사가 오류로 끝나도 닫지 않습니다.

```
키 → ① 이미 종료 신호를 보낸 세션인가 ─맞음→ 누가 언제 닫았는지 알림
   → ② claude 프로세스인가 ─아님→ 건너뜀 (이미 끝났거나 다른 프로그램이 PID를 씀)
   → ③ 시작 시각이 키와 같은가 ─다름→ 건너뜀 (PID 재사용)
   → ④ 이 세션이 아니고 폴더 안에 있는가 ─아님→ 건너뜀
   → ⑤ 작업 프로세스가 없는가 ─있음→ 건너뜀
   → ⑥ 터미널 세션이고 idle인가 ─아님→ 건너뜀 (IDE·앱, busy, waiting)
   → ⑦ 목록을 만든 뒤 상태가 그대로인가 ─바뀜→ 건너뜀
   → ⑧ 기다리는 답장이 없는가 ─있음→ 건너뜀
   → ⑨ 검사하는 사이 상태가 바뀌지 않았는가 ─바뀜→ 건너뜀
   → kill -TERM → 종료 확인 → 같은 셸에서 다시 실행되는지 감시
```

키는 `PID@시작시각@상태갱신시각`입니다. 목록을 만든 시점의 값을 담고 있어 그 뒤에 달라진 것을 알아챌 수 있습니다. 건너뛴 세션은 다시 시도하지 않고 이유를 보고합니다. 쉰 시간 30분과 CPU 사용률은 닫을 대상을 고를 때만 보고, 여기서는 다시 보지 않습니다.

구현은 [`sessions.sh`](skill/close-idle-sessions/sessions.sh)의 `refusal_reason`과 [`inspect.py`](skill/close-idle-sessions/inspect.py)의 `gate_reason`, 테스트는 [`sessions_test.zsh`](tests/sessions_test.zsh)와 [`inspect_test.py`](tests/inspect_test.py)에 있습니다.

### 닫는 방식

| 방식 | 사용 | 이유 |
|------|------|------|
| `kill -TERM` | ✅ | Claude가 스스로 끝나므로 기록이 남음 |
| `orca terminal close --tab` | ❌ | Orca에 이어서 열기(resume) 기록이 남아, 사이드바에서 누르면 세션이 다시 열림 |
| `kill -9` | ❌ | 기록을 쓰는 도중에 끊길 수 있음 |

### 답장 짝 맞추기

답장 하나는 대기 하나만 풉니다. 일을 셋 넘겼으면 답장도 셋이 와야 닫을 수 있습니다.

| 넘긴 일 | 풀리는 조건 |
|---------|-----------|
| 백그라운드 Agent · 백그라운드 Bash · 에이전트로 보낸 SendMessage | 같은 `tool-use-id`가 적힌 메시지(완료 알림) |
| 다른 세션으로 보낸 SendMessage | 보낸 대상과 이름이 정확히 같은 세션의 메시지 |
| `orca orchestration dispatch` · `worker-start` · `send` | `worker_done` 한 건 |
| `orca orchestration ask` | 질문의 답(`Re: Question`) 한 건 |

`orca agent launch`는 넘기고 끝내는 명령이라 답장이 오지 않습니다. 그래서 대기로 세지 않고 명령에 나온 횟수(실패·재시도 포함)만 알리며, 결과를 기다리는 세션인지는 Recap과 마지막 응답으로 판단합니다.

### 읽고 남기는 것

| 구분 | 내용 |
|------|------|
| 읽는 것 | 프로세스 정보(`ps`·`pgrep`·`lsof`), 세션 상태(`~/.claude/sessions/<PID>.json`), 대화 기록(`~/.claude/projects/*/<세션 ID>.jsonl`) |
| Claude에게 보여 주는 것 | 세션 목록(PID · 터미널 · 시작 시각 · 위치 · CPU)과 세션 ID, Recap 앞부분과 마지막 응답 끝부분(500자까지), 답장을 기다리는 상대의 이름이나 Orca 명령 앞부분, 다시 실행된 claude의 명령 앞부분. 더 봐야 판단할 수 있으면 마지막 응답 전체 |
| 남기는 것 | 종료 신호를 보낸 기록(`~/.claude/close-idle-sessions/closed.log`)과 잠금 파일. 시각, 받은 세션의 PID와 시작 시각, 스킬을 실행한 세션의 PID와 이름을 최근 1,000줄까지 보관 |
| 네트워크 | 스크립트는 쓰지 않음 |

### 한계

- 마지막 검사와 신호 사이의 아주 짧은 틈에 PID가 재사용되는 경우는 막지 못합니다.
- 샌드박스 안에서는 프로세스 정보를 읽을 수 없어 `list`와 `close`가 오류로 끝납니다.
- 대화 기록 파일을 찾지 못한 세션은 "확인 필요"로 보여 줍니다. 이런 세션은 승인하면 답장 대기를 확인하지 못한 채 닫습니다.
- `Monitor`, 예약 작업, `Workflow`의 결과를 기다리는 세션은 스크립트가 알아채지 못합니다. Recap과 마지막 응답으로만 가려냅니다.
- `worker_done`과 질문의 답은 어느 일의 것인지 구분하지 않고, 먼저 넘긴 일부터 답을 받은 것으로 봅니다.
- `orca orchestration send --type handoff`처럼 답장이 오지 않는 전달도 대기로 셉니다. 그래서 끝난 세션이 계속 남을 수 있습니다.
- MCP 서버(도구 연결 프로그램)는 작업 프로세스로 세지 않으며, 명령 앞부분에 `mcp`나 `chrome-native-host`가 있는지로 구분합니다. 이름이 다른 서버가 붙은 세션은 작업 중으로 보고 남기고, `mcp`가 들어간 작업은 알아채지 못합니다.
- 쉰 시간은 세션 상태가 마지막으로 바뀐 때부터 셉니다. 상태 파일은 프로세스마다 따로 생기므로, 재부팅하거나 `--resume`으로 다시 열면 처음부터 다시 셉니다.
- 세션 상태와 대화 기록은 Claude Code가 내부에서 쓰는 파일이라 업데이트로 형식이 바뀔 수 있습니다. 2.1.358에서 동작을 확인했습니다.

---

## 동작 구조

```mermaid
flowchart TD
    REQ[사용자 요청] --> LIST[sessions.sh list<br/>폴더 안 세션과 종료용 키]
    LIST --> INSPECT[sessions.sh inspect<br/>상태 · Recap · 마지막 응답 · 답장 대기]
    INSPECT -- 제외 --> TABLE
    INSPECT -- 판단 필요 --> JUDGE[Claude가 Recap을 읽고 분류]
    JUDGE --> TABLE[승인 표<br/>닫을 후보 · 확인 필요 · 남김]
    TABLE --> STOP((멈춤<br/>사용자 승인))
    STOP --> GATE{sessions.sh close<br/>종료 직전 검사}
    GATE -- OK --> TERM[kill -TERM<br/>종료 확인 · 재실행 감시]
    GATE -- 거부 --> SKIP[건너뜀 · 이유]
    TERM --> REPORT[결과와 다시 여는 방법 보고]
    SKIP --> REPORT
```

프로세스 검사, 키 대조, 답장 짝 맞추기는 스크립트가 정해진 규칙대로 합니다. Claude는 글을 읽어야 하는 판단만 합니다. 목록을 만들 때 Claude Code의 세션 목록(`ListAgents`)도 함께 보고, 승인 표를 내기 전에 `git status --short`로 커밋하지 않은 변경을 확인합니다.

---

## 설치

### 준비물

- macOS — 기본으로 들어 있는 zsh와 BSD `ps`·`pgrep`·`date -j`를 씁니다.
- [Claude Code](https://claude.com/claude-code)
- `git`과 `python3` — 없으면 `xcode-select --install`로 설치합니다. Python은 표준 라이브러리만 씁니다.

[Orca](https://github.com/stablyai/orca)는 없어도 됩니다. Orca로 다른 세션에 일을 넘겼을 때만 그 답장까지 확인합니다.

### 설치 명령

```bash
git clone https://github.com/KimHands/close-idle-sessions.git
mkdir -p ~/.claude/skills
cp -R close-idle-sessions/skill/close-idle-sessions ~/.claude/skills/
```

새 Claude Code 세션을 열면 스킬 목록에 `close-idle-sessions`가 나타납니다. 업데이트할 때는 같은 위치에서 `git -C close-idle-sessions pull`을 실행한 뒤 마지막 줄을 다시 실행합니다.

### 제거

```bash
rm -rf ~/.claude/skills/close-idle-sessions   # 스킬
rm -rf ~/.claude/close-idle-sessions          # 닫은 기록
```

---

## 사용법

정리할 폴더에서 연 Claude Code에 말합니다.

| 이렇게 말하면 | 동작 |
|-------------|------|
| "여기 세션 정리해줘" · "닫을 수 있는 세션 닫아" · "안 쓰는 세션 꺼줘" | 목록을 읽고 승인 표를 보여 줍니다 |
| `/close-idle-sessions` | 같은 동작을 메뉴에서 부릅니다 |
| (표를 받은 뒤) "닫을 후보만 닫아줘" | 닫을 후보로 표시한 세션만 닫습니다 |
| (표를 받은 뒤) "96128만 닫아줘" | 그 PID의 세션만 닫습니다 |

### 명령으로 직접 쓰기

스킬이 안에서 쓰는 명령입니다. **`close`를 직접 실행하면 승인을 묻지 않고, 쉰 시간도 보지 않고 닫습니다.**

```bash
S=~/.claude/skills/close-idle-sessions/sessions.sh
$S list "$PWD"                                   # 세션 목록. 첫 열이 키
$S inspect 96128                                 # PID로 상태 · Recap · 마지막 응답 · 답장 대기 보기
$S close "$PWD" 96128@1798601234@1798622080812   # 목록의 키를 그대로 붙여 닫기
```

`list`와 `inspect`는 읽기만 합니다. `list`는 프로세스 정보를 읽지 못하면 빈 목록 대신 오류와 0이 아닌 종료 코드를 냅니다. `close`는 닫지 못하거나 건너뛴 세션이 하나라도 있으면 0이 아닌 종료 코드를 냅니다.

| 환경 변수 | 뜻 | 기본값 |
|----------|----|-------|
| `CIS_MIN_IDLE_MIN` | 판단 대상으로 볼 최소 쉰 시간 | 30분 |
| `CIS_EXIT_WAIT` | 종료를 기다리는 시간 | 10초 |
| `CIS_RELAUNCH_WAIT` | 다시 실행되는지 지켜보는 시간 | 5초 |
| `CIS_HOME` | 홈 폴더 대체(테스트용) | `~` |

---

## 테스트

```bash
python3 -I tests/inspect_test.py   # 판정
zsh tests/sessions_test.zsh        # 종료 경로
```

GitHub Actions([`test.yml`](.github/workflows/test.yml))가 `main` 푸시와 PR마다 macOS 러너에서 두 테스트를 실행합니다.

| 구분 | 내용 |
|------|------|
| 확인하는 것 | 폴더 필터, 키 대조, 종료 직전 검사의 거부 조건, 같은 셸 재실행 감지, 동시 실행, 답장 짝 맞추기 |
| 확인하지 못하는 것 | 실제 Claude Code 세션의 종료, 스킬을 실행한 세션 자신을 거르는 경우, 터미널 번호(tty) 재사용, Orca 화면 동작 |

종료 경로 테스트는 `/bin/sleep`과 `/bin/zsh`를 `claude`라는 이름으로 복사한 가짜 프로세스만 씁니다. 실제 세션은 건드리지 않습니다.

---

## 프로젝트 구조

```
close-idle-sessions/
├── skill/close-idle-sessions/   ← 설치되는 스킬 폴더
│   ├── SKILL.md                 절차와 판단 기준
│   ├── sessions.sh              list · inspect · close
│   └── inspect.py               상태와 대화 기록을 읽어 판단 재료를 만듦(읽기 전용)
├── tests/
│   ├── inspect_test.py          가짜 대화 기록으로 판정 검사
│   └── sessions_test.zsh        가짜 프로세스로 종료 경로 검사
├── docs/screenshots/            README 화면
├── .github/workflows/test.yml   CI
└── AGENTS.md                    설계 결정과 실측 기록, 작업 규칙
```

---

## 개발 원칙

- 사용자가 승인하지 않은 세션은 닫지 않습니다. `/loop`이나 예약 작업으로 자동 실행하지 않습니다.
- 확실하지 않으면 남깁니다. 검사가 실패하면 통과가 아니라 거부로 봅니다.
- 규칙으로 가릴 수 있는 것은 스크립트가 하고, 글을 읽어야 하는 판단만 모델에 맡깁니다.
- 자동 테스트는 가짜 프로세스만 씁니다. 실제 세션으로 확인할 때는 사용자가 지정한 세션만 닫습니다.

---

## 문서

| 문서 | 내용 |
|------|------|
| [`SKILL.md`](skill/close-idle-sessions/SKILL.md) | 스킬 정의 · 절차 · 판단 기준 |
| [`AGENTS.md`](AGENTS.md) | 설계 결정 · 실측 기록 · 알려진 빈틈 · 작업 규칙 |
| [`README.en.md`](README.en.md) | English README |

---

## 라이선스

[MIT License](LICENSE)
