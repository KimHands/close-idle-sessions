<!-- 한국어: [README.md](README.md) | English: this file -->

<div align="center">

# 💤 close-idle-sessions

**A Claude Code skill that closes idle Claude Code sessions without losing their memory**

*Closing the tab lets the sidebar reopen the session, and `kill -9` can corrupt the transcript.*
*This skill reads each session's Recap to judge whether the work is done, then closes only the sessions you approve, with a graceful termination signal.*

![macOS](https://img.shields.io/badge/macOS-only-000000?logo=apple&logoColor=white)
![zsh](https://img.shields.io/badge/shell-zsh-4EAA25)
![deps](https://img.shields.io/badge/deps-python3_stdlib_only-success)
![Claude Code](https://img.shields.io/badge/Claude_Code-skill-8A63D2)
[![tests](https://github.com/KimHands/close-idle-sessions/actions/workflows/test.yml/badge.svg?branch=main)](https://github.com/KimHands/close-idle-sessions/actions/workflows/test.yml)
![License](https://img.shields.io/badge/License-MIT-black)

</div>

> **Scope** — close-idle-sessions only touches sessions in **the current folder (including subfolders)**.
> It does not delete sessions. The transcript (jsonl) and memory stay, so you can reopen any of them with `claude --resume`.
> Nothing is closed without your approval.

---

## ✨ Features

- **Graceful close** — sends `kill -TERM` so Claude exits on its own. The transcript and memory are kept intact.
- **Recap-based judgment** — reads each session's Recap (conversation summary) and last reply, and sorts it into "close candidate / needs confirmation / keep".
- **Protects sessions waiting for replies** — a session that handed work to another session, an Orca worker or a background task, expects a reply and hasn't received it yet is never closed.
- **Re-check right before closing** — if a session's state changed even once after you approved it, it is not closed.
- **Relaunch detection** — reports a new claude that appears in the closed session's parent shell. A relaunched session is never closed automatically.
- **Scripts are deterministic, the model judges** — process checks, key matching and dispatch/reply pairing are done by scripts; reading the Recap and deciding is done by the model.

---

## 💬 Usage

After installing, just ask in a Claude Code conversation and the skill activates. The trigger phrases in `SKILL.md` are Korean, for example:

```
여기 세션 정리해줘        (clean up the sessions here)
닫을 수 있는 세션 닫아    (close the sessions that can be closed)
안 쓰는 세션 꺼줘         (shut down unused sessions)
```

You can also call it from the slash menu: `/close-idle-sessions`.

Claude then:
1. Builds the candidate list.
2. Drops sessions that are mechanically excluded.
3. Reads the Recap of the remaining sessions and judges them.
4. Shows you an **approval table**.
5. Closes only the sessions you approved.
6. Reports the result and how to reopen.

---

## 🔍 Approval table example

The values below are made up for illustration.

| Verdict | Key | Location | Idle | Recap (one line) | Reason |
|---------|-----|----------|------|------------------|--------|
| Close candidate | `41210@1764460800@1764461000000` | `/` | 95 min | Fixed the login bug and got tests passing | Nothing left to do |
| Needs confirmation | `41388@1764462000@1764462500000` | `/` | 52 min | Wrote up two design options, waiting for a pick | Waiting on a user decision |
| Needs confirmation | `41502@1764463000@1764463300000` | `/docs` | 40 min | Reorganized the docs outline | Subfolder session |
| Keep | `41623@1764464000@1764465000000` | `/` | 35 min | Handed the review to another session | Waiting for a dispatch reply |

`close` prints its results in Korean. They look like this:

```
41210 종료                                              (41210 exited)
41388 건너뜀: 승인 뒤 세션 상태가 바뀜(다시 목록부터)     (41388 skipped: state changed after approval — start over from the list)
```

A skipped session is not retried. To close it, build the list again from the start.

---

## 🛡 Safety guarantees

Right before sending the signal, `sessions.sh close` re-checks the following, in order.
It sends the signal only when the checks print exactly `OK` (fail-closed).

| Check | Prevents |
|-------|----------|
| Is it a claude process? | The process already exited, or another program now has that PID |
| Does the start time match the key? | PID reuse |
| Is it not this session? | The session running the skill closing itself |
| Is it inside the folder? | Sessions of other projects |
| No work processes? | Sessions running child processes such as builds or tests (MCP servers are ignored) |
| Is it a terminal (cli) session? | IDE or app sessions (close behavior unverified) |
| Is the registry status idle? | busy or waiting sessions |
| Does `statusUpdatedAt` match the key? | The session became active again after approval |
| No dispatch waiting for a reply? | A session that handed off work and is waiting for the answer |

The close method is a graceful termination signal. The alternatives are not used, for these reasons:

| Method | Used? | Why |
|--------|-------|-----|
| `kill -TERM` | ✅ | Claude exits on its own, so the transcript is kept |
| `orca terminal close --tab` | ❌ | Orca keeps its resume record, so clicking the sidebar entry reopens the session |
| `kill -9` | ❌ | Can cut Claude off in the middle of writing the transcript |

---

## 🔄 Pairing dispatches with replies

Each dispatch is released only by **its own matching reply**. One reply never releases a different dispatch.

| What was sent | Released when |
|---------------|---------------|
| Background Agent · `run_in_background` Bash · SendMessage to an agent | A `<task-notification>` with the same `tool-use-id` |
| SendMessage to another session | A `<cross-session-message>` whose `from`/`from-name` exactly equals the target name |
| `orca orchestration dispatch\|worker-start\|send` | One `worker_done` in an Orca query result or wake-up message |
| `orca orchestration ask` (a worker asking its coordinator) | One answer (`Re: Question`) in an Orca query result such as `check` |

Orca commands count only at the start of a command segment. An `orca …` written inside code or a string is not a dispatch.
`orca agent launch` hands work off and never gets a reply, so it does not count as waiting; the output only notes how many times it was run. Whether the session still expects the result is judged from its Recap and last reply.
If the last line of the transcript is broken because it is still being written, the session is excluded without a verdict.

---

## 🗂 Repository layout

```
close-idle-sessions/
├── skill/close-idle-sessions/
│   ├── SKILL.md        Skill definition loaded by the model (triggers, procedure, judgment rules)
│   ├── sessions.sh     list · inspect · close (process checks and closing)
│   └── inspect.py      Reads the registry and transcripts to build verdict material (read-only)
├── tests/
│   ├── sessions_test.zsh   Tests the close path with fake claude processes
│   └── inspect_test.py     Tests verdicts with a fake registry and jsonl files
├── .github/workflows/test.yml  CI (runs both suites on macOS runners)
└── README.md · README.en.md · LICENSE · AGENTS.md · CLAUDE.md
```

The runtime uses only built-in macOS tools (`ps`, `pgrep`, `lsof`, `date`), zsh and the Python 3 standard library. No network access or outbound messages.

---

## 🧰 CLI subcommands

These are the commands the skill uses internally. You can also run them directly.

| Command | What it does | Notes |
|---------|--------------|-------|
| `sessions.sh list <folder>` | Sessions in the folder and their close keys (found by process name and the session registry) | Key = `PID@start-time@status-updated-at` |
| `sessions.sh inspect <PID>…` | Status, idle time, Recap, last reply, dispatches waiting for replies | Read-only |
| `sessions.sh close <folder> <key>…` | Re-check, then `kill -TERM`, confirm exit, watch for relaunch | Non-zero exit code if anything failed or was skipped |

Environment variables:
- `CIS_EXIT_WAIT`: how long to wait for exit (default 10 s)
- `CIS_RELAUNCH_WAIT`: how long to watch for relaunch (default 5 s)
- `CIS_MIN_IDLE_MIN`: minimum idle time before `inspect` considers a session (default 30 min)
- `CIS_HOME`: home directory override (for tests)

`close` records each session it closes in `~/.claude/close-idle-sessions/closed.log`. If two sessions clean up the same folder at once, the later one sees `이미 종료됨 — <time>에 <session name>(PID n)이 닫음` (already closed — closed by that session at that time).

---

## 🚀 Install

```sh
git clone https://github.com/KimHands/close-idle-sessions
cp -R close-idle-sessions/skill/close-idle-sessions ~/.claude/skills/
```

---

## 🧪 Tests

```sh
python3 -I tests/inspect_test.py   # 41 verdict tests
zsh tests/sessions_test.zsh        # 48 close-path tests
```

| Scope | Details |
|-------|---------|
| Covered | Folder filter, key matching, refusing PID reuse / outside folder / busy / work process / state change after approval / pending reply, same-shell relaunch detection, dispatch/reply pairing |
| CI | GitHub Actions runs both suites on a macOS runner (`macos-latest`) |
| Not covered | Closing a real Claude Code session, tty number reuse (needs a PTY), Orca UI behavior |

The close-path tests only use fake processes: `/bin/sleep` and `/bin/zsh` copied under the name `claude`. Real sessions are never touched.
macOS SIGKILLs copied system binaries, so the tests ad-hoc re-sign them (`codesign -s -`).

---

## ⚠️ Non-goals · caveats

- Sessions in other folders are never touched.
- Sessions waiting for input (waiting) or for a reply are never closed.
- Nothing is closed without approval. It is not meant to run periodically via `/loop` or scheduled tasks.
- **macOS only** (`date -j`, BSD `ps`/`pgrep`).
- VS Code, other IDE extension and desktop app sessions (registry `entrypoint` other than `cli`) are listed with an `IDE·앱-세션` flag but never closed. How those apps react to the termination signal hasn't been measured yet.
- After a reboot or a `--resume`, a session's idle time starts counting from zero.
- A PID reused in the tiny gap between the last check and the signal cannot be prevented.
- The skill instructions and script messages are in Korean.

---

## 📚 Docs

| File | Contents |
|------|----------|
| `skill/close-idle-sessions/SKILL.md` | Skill definition · procedure · Recap judgment rules |
| `AGENTS.md` | Design decisions · measurements · safeguards · working rules (Korean) |
| `README.md` | Korean README |

---

## 📄 License

This project is released under the [MIT License](LICENSE).
