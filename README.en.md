<div align="center">

# close-idle-sessions

**A Claude Code skill that closes idle sessions without losing the conversation**

It reads each session's *Recap* (conversation summary), shows you a table of what looks finished,
and closes only the sessions you approve, with a normal exit signal.

[![test](https://github.com/KimHands/close-idle-sessions/actions/workflows/test.yml/badge.svg?branch=main)](https://github.com/KimHands/close-idle-sessions/actions/workflows/test.yml)
![Claude Code](https://img.shields.io/badge/Claude_Code-Skill-D97757?logo=anthropic&logoColor=white)
![macOS](https://img.shields.io/badge/macOS-only-000000?logo=apple&logoColor=white)
![zsh](https://img.shields.io/badge/Shell-zsh-4EAA25)
![Python](https://img.shields.io/badge/Python_3-stdlib_only-3776AB?logo=python&logoColor=white)
![License](https://img.shields.io/badge/License-MIT-black)

Personal project · solo developer

[한국어](README.md) · English

</div>

> [!IMPORTANT]
> **The skill never closes a session without your approval.**
> The skill only looks at sessions in the current folder and its subfolders, and never deletes conversation history or memory. You can reopen a closed session with `claude --resume`.
> It closes macOS terminal sessions only. IDE and desktop app sessions are listed but never closed.

The skill's instructions and output are in Korean.

---

## Contents

- [Background](#background)
- [How it works in use](#how-it-works-in-use)
- [How sessions are judged](#how-sessions-are-judged)
- [Features](#features)
- [Safety and privacy](#safety-and-privacy)
- [Architecture](#architecture)
- [Installation](#installation)
- [Usage](#usage)
- [Tests](#tests)
- [Project structure](#project-structure)
- [Principles](#principles)
- [Documents](#documents)
- [License](#license)

---

## Background

When you run Claude Code in several terminal tabs, finished sessions pile up. Before closing one, you have to open its tab and check whether the work is really done or whether it is still waiting for an answer. close-idle-sessions does that check for you and then asks what to close.

| Problem | Approach |
|---------|----------|
| You have to open every tab to see which sessions are finished | Reads the Recap and last reply, then sorts sessions into **close · ask · keep** |
| Killing a process by force can corrupt its history | Sends a **normal exit signal** instead of `kill -9`, so Claude shuts itself down |
| In the terminal app [Orca](https://github.com/stablyai/orca), a closed tab comes back when you click it in the sidebar | Ends the **process**, not the tab, and checks that it does not start again in the same shell |
| Closing a session that is waiting for another session's reply leaves the reply with nowhere to go | **Matches handed-over tasks with replies one by one** and leaves out sessions still waiting |
| A session can start working again while you are deciding | **Checks again** right before the signal and skips the session if its state changed even once |

---

## How it works in use

<div align="center">
  <img src="docs/screenshots/01-close-flow.gif" width="860" alt="The user asks to tidy up sessions, the skill reads five sessions and shows an approval table, and after the user approves only the close candidates it closes one session" />
</div>

**① Request** — Say "tidy up the sessions here". The skill reads the list and state of the sessions in the current folder. This step is read-only.

**② Judgement** — The script first rules out sessions that must not be closed, such as those waiting for a reply. Claude reads the Recap and last reply of the rest and sorts them.

**③ Approval table** — The skill shows the table and stops. This is the table from the recording, translated and without the key column.

| Verdict | Location | Idle | Recap | Reason |
|---------|----------|------|-------|--------|
| **Close** | root | 95 min | Fixed the login error and committed | Nothing left to do |
| **Ask** (suggests closing) | `/docs` | 75 min | Reorganized the table of contents and saved it | Nothing left, but it runs in a subfolder |
| **Ask** (suggests keeping) | root | 52 min | Drafted two checkout screen designs | Waiting for a choice between option 1 (one page) and option 2 (step by step) |
| **Keep** | root | 130 min | Handed an accessibility survey to another session | Will use the result to decide what to fix. Could not confirm whether the result is in |
| **Keep** | root | 40 min | Asked the reviewer session for a review | Waiting for the reply |

**④ Close and report** — Only approved sessions are checked once more and closed. The skill then reports the result and how to reopen them. In the recording the answer was "close only the close candidates", so one session was closed. The session it suggested closing was still marked "ask", so it was left alone.

> The recording redraws a real run of the skill in terminal style, using five fake sessions. Command paths, keys, long output and some steps are shortened. No real sessions or private conversations were used.

---

## How sessions are judged

The only question is "is there anything left to do in this session?"

| Verdict | Applies to | Example of a last reply |
|---------|-----------|-------------------------|
| **Close** | The work is done, and nothing is left or only something you do outside the session | "You can send the email yourself" |
| **Ask** | The work is done but the session waits for your decision. Sessions whose handed-over result is already in, sessions in subfolders and sessions whose history cannot be found also go here | "Please decide whether to add it" |
| **Keep** | Still in progress, or it will pick up the result of a task it handed over. Sessions whose last reply contains the Korean for "don't close" ("닫지 마") and unclear cases also go here | "I'll decide once the result is in" |

These sessions are left out without judging them.

- The session running the skill
- Sessions that are busy or waiting for input, and sessions idle for less than 30 minutes
- Sessions that handed a task to another session or a background job and have not received the reply
- Sessions with a child process such as a build or test, or that use 5% CPU or more
- IDE and desktop app sessions, sessions without a state file, and sessions whose history is broken and cannot be read

If the Recap is missing or older than the last reply, the last reply decides. The full procedure is in [`SKILL.md`](skill/close-idle-sessions/SKILL.md) (Korean).

---

## Features

| Feature | Description |
|---------|-------------|
| **Normal exit** | Uses `kill -TERM` so Claude shuts itself down. The history (jsonl) and memory stay intact. |
| **Recap-based judgement** | Decides whether the work is finished from the Recap and last reply, without opening the session. |
| **Protects sessions waiting for replies** | Matches tasks handed to other sessions, Orca workers and background jobs with their replies, and keeps sessions still waiting. |
| **Check right before closing** | Skips a session that moved after your approval or whose PID now belongs to something else. |
| **Relaunch detection** | Checks the same shell every second for 5 seconds after closing and tells you if a new claude has started. It is not closed automatically. |
| **Safe to run twice** | If two sessions tidy the same folder at once, a file lock keeps them in order and the later one is told who closed the session. |
| **Uncommitted changes** | Shows uncommitted changes together with the approval table. |

---

## Safety and privacy

A session left open by mistake can be closed later. A session closed by mistake interrupts work. So whenever something is uncertain, the skill keeps the session.

### Checks right before closing

`sessions.sh close` runs these checks in order just before sending the signal. It sends the signal only when the result is exactly `OK`, and a check that fails with an error also counts as a refusal.

```
key → ① exit signal already sent? ─yes→ report who closed it and when
    → ② is it a claude process? ─no→ skip (already ended, or another program has the PID)
    → ③ same start time as the key? ─no→ skip (PID reused)
    → ④ not this session, and inside the folder? ─no→ skip
    → ⑤ no work process? ─found→ skip
    → ⑥ a terminal session, and idle? ─no→ skip (IDE or app, busy, waiting)
    → ⑦ unchanged since the list was made? ─changed→ skip
    → ⑧ no reply pending? ─pending→ skip
    → ⑨ unchanged during these checks? ─changed→ skip
    → kill -TERM → confirm the exit → watch for a relaunch in the same shell
```

A key is `PID@start time@last state change`. It holds the values from when the list was made, so later changes can be detected. Skipped sessions are not retried; the reason is reported. The 30-minute idle time and CPU use are only checked when choosing candidates, not here.

The checks are `refusal_reason` in [`sessions.sh`](skill/close-idle-sessions/sessions.sh) and `gate_reason` in [`inspect.py`](skill/close-idle-sessions/inspect.py). The tests are [`sessions_test.zsh`](tests/sessions_test.zsh) and [`inspect_test.py`](tests/inspect_test.py).

### How sessions are closed

| Method | Used | Why |
|--------|------|-----|
| `kill -TERM` | ✅ | Claude shuts itself down, so the history stays intact |
| `orca terminal close --tab` | ❌ | Orca keeps a resume record, so clicking the session in the sidebar opens it again |
| `kill -9` | ❌ | Can cut the process off while it is writing history |

### Matching tasks with replies

One reply clears one wait. A session that handed over three tasks needs three replies before it can be closed.

| Task handed over | Cleared by |
|------------------|-----------|
| Background Agent · background Bash · SendMessage to an agent | A message with the same `tool-use-id` (the completion notice) |
| SendMessage to another session | A message from the session with exactly the same name |
| `orca orchestration dispatch` · `worker-start` · `send` | One `worker_done` |
| `orca orchestration ask` | One answer (`Re: Question`) |

`orca agent launch` hands work over for good, so no reply comes back. It is not counted as waiting. The skill only reports how many times the command appears, including failures and retries, and the Recap and last reply decide whether the session is waiting for the result.

### What it reads and keeps

| | |
|---|---|
| Reads | Process information (`ps`, `pgrep`, `lsof`), session state (`~/.claude/sessions/<PID>.json`), conversation history (`~/.claude/projects/*/<session ID>.jsonl`) |
| Shows to Claude | The session list (PID, terminal, start time, location, CPU) and session ID, up to 500 characters each from the start of the Recap and the end of the last reply, the name of the session or the start of the Orca command it is waiting on, and the start of the command of a relaunched claude. The whole last reply if more is needed to judge |
| Keeps | A log of exit signals sent (`~/.claude/close-idle-sessions/closed.log`) and its lock file. The log holds the time, the PID and start time of the session that got the signal, and the PID and name of the session that ran the skill, up to the latest 1,000 lines |
| Network | Not used by the scripts |

### Limitations

- A PID reused in the very short gap between the last check and the signal cannot be caught.
- Inside a sandbox, process information cannot be read, so `list` and `close` stop with an error.
- A session whose history file cannot be found is shown as "ask". If you approve it, it is closed without checking for pending replies.
- The script cannot tell when a session is waiting for `Monitor`, a scheduled job or a `Workflow`. Only the Recap and last reply can show that.
- It does not match a `worker_done` or an answer to a specific task. The earliest task is treated as answered.
- Handing work over with no reply expected, such as `orca orchestration send --type handoff`, still counts as waiting. A finished session can therefore be kept.
- MCP servers (programs that connect tools) are not counted as work, and are recognized by `mcp` or `chrome-native-host` near the start of the command. A session with a server named differently is kept as busy, and a job with `mcp` in that place goes unnoticed.
- Idle time is counted from the last change of the session state. Each process has its own state file, so the count starts again after a reboot or after `--resume`.
- Session state and history are files Claude Code uses internally, so an update can change their format. Checked with 2.1.358.

---

## Architecture

```mermaid
flowchart TD
    REQ[User request] --> LIST[sessions.sh list<br/>sessions in the folder and their keys]
    LIST --> INSPECT[sessions.sh inspect<br/>state · Recap · last reply · pending replies]
    INSPECT -- left out --> TABLE
    INSPECT -- needs judgement --> JUDGE[Claude reads the Recap and sorts]
    JUDGE --> TABLE[Approval table<br/>close · ask · keep]
    TABLE --> STOP((Stop<br/>user approval))
    STOP --> GATE{sessions.sh close<br/>checks right before closing}
    GATE -- OK --> TERM[kill -TERM<br/>confirm exit · watch for relaunch]
    GATE -- refused --> SKIP[Skip · reason]
    TERM --> REPORT[Report the result and how to reopen]
    SKIP --> REPORT
```

Process checks, key comparison and reply matching follow fixed rules in the scripts. Claude only makes the judgement that requires reading. While making the list the skill also looks at Claude Code's own session list (`ListAgents`), and before showing the table it runs `git status --short` to find uncommitted changes.

---

## Installation

### Requirements

- macOS — uses the built-in zsh and BSD `ps`, `pgrep` and `date -j`.
- [Claude Code](https://claude.com/claude-code)
- `git` and `python3` — if missing, install them with `xcode-select --install`. Python uses the standard library only.

[Orca](https://github.com/stablyai/orca) is optional. Its replies are checked only if you used it to hand work to another session.

### Install

```bash
git clone https://github.com/KimHands/close-idle-sessions.git
mkdir -p ~/.claude/skills
cp -R close-idle-sessions/skill/close-idle-sessions ~/.claude/skills/
```

Open a new Claude Code session and `close-idle-sessions` appears in the skill list. To update, run `git -C close-idle-sessions pull` in the same place and then the last line again.

### Uninstall

```bash
rm -rf ~/.claude/skills/close-idle-sessions   # the skill
rm -rf ~/.claude/close-idle-sessions          # the close log
```

---

## Usage

Ask in a Claude Code session opened in the folder you want to tidy.

| Say | What happens |
|-----|--------------|
| "여기 세션 정리해줘" (tidy up the sessions here) · "안 쓰는 세션 꺼줘" (close the ones I'm not using) | Reads the list and shows the approval table |
| `/close-idle-sessions` | The same, from the menu |
| (after the table) "닫을 후보만 닫아줘" (close only the close candidates) | Closes only the sessions marked "close" |
| (after the table) "96128만 닫아줘" (close only 96128) | Closes only the session with that PID |

### Running the commands yourself

These are the commands the skill uses internally. **Running `close` yourself does not ask for approval and does not check the idle time.**

```bash
S=~/.claude/skills/close-idle-sessions/sessions.sh
$S list "$PWD"                                   # list sessions; the first column is the key
$S inspect 96128                                 # state, Recap, last reply and pending replies by PID
$S close "$PWD" 96128@1798601234@1798622080812   # close, using the key exactly as listed
```

`list` and `inspect` are read-only. If `list` cannot read process information, it prints an error and returns a non-zero exit code instead of an empty list. `close` returns a non-zero exit code if any session could not be closed or was skipped.

| Environment variable | Meaning | Default |
|----------------------|---------|---------|
| `CIS_MIN_IDLE_MIN` | Minimum idle time to be judged | 30 min |
| `CIS_EXIT_WAIT` | How long to wait for the exit | 10 s |
| `CIS_RELAUNCH_WAIT` | How long to watch for a relaunch | 5 s |
| `CIS_HOME` | Replaces the home folder (for tests) | `~` |

---

## Tests

```bash
python3 -I tests/inspect_test.py   # judgement
zsh tests/sessions_test.zsh        # closing
```

GitHub Actions ([`test.yml`](.github/workflows/test.yml)) runs both on a macOS runner for every push to `main` and every pull request.

| | |
|---|---|
| Covered | Folder filter, key comparison, the refusals right before closing, relaunch in the same shell, concurrent runs, matching tasks with replies |
| Not covered | Closing a real Claude Code session, leaving out the session that runs the skill, reuse of terminal numbers (tty), Orca's own screens |

The closing tests use only fake processes: copies of `/bin/sleep` and `/bin/zsh` named `claude`. Real sessions are never touched.

---

## Project structure

```
close-idle-sessions/
├── skill/close-idle-sessions/   ← the skill folder you install
│   ├── SKILL.md                 procedure and judging criteria
│   ├── sessions.sh              list · inspect · close
│   └── inspect.py               reads state and history to prepare the judgement (read-only)
├── tests/
│   ├── inspect_test.py          judgement tests with fake history
│   └── sessions_test.zsh        closing tests with fake processes
├── docs/screenshots/            README recording
├── .github/workflows/test.yml   CI
└── AGENTS.md                    design decisions, measurements, working rules
```

---

## Principles

- Sessions you did not approve are never closed. The skill is not run automatically through `/loop` or scheduled jobs.
- When something is uncertain, keep the session. A failed check counts as a refusal, not a pass.
- Scripts handle whatever fixed rules can decide. The model only makes judgements that require reading.
- Automated tests use fake processes only. When checking with real sessions, only sessions the user named are closed.

---

## Documents

| Document | Contents |
|----------|----------|
| [`SKILL.md`](skill/close-idle-sessions/SKILL.md) | Skill definition, procedure, judging criteria (Korean) |
| [`AGENTS.md`](AGENTS.md) | Design decisions, measurements, known gaps, working rules (Korean) |
| [`README.md`](README.md) | Korean README |

---

## License

[MIT License](LICENSE)
