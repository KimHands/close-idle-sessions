"""세션별 종료 판단 재료를 모은다(읽기 전용).

사용법:
  python3 -I inspect.py <PID> [...]                 PID마다 판단 재료 한 블록. 판정은 `제외(이유)`·`확인 필요(이유)`·`판단 필요`
  python3 -I inspect.py --updated <PID>             종료 키에 넣을 statusUpdatedAt (없으면 -)
  python3 -I inspect.py --gate <PID> <updatedAt>    종료 직전 검사. 닫아도 되면 정확히 OK, 아니면 거부 이유
  python3 -I inspect.py --name <PID>                세션 이름(레지스트리 name, 없으면 -)
  python3 -I inspect.py --registered                레지스트리에 있는 세션마다 `PID<TAB>entrypoint`
환경변수: CIS_HOME(기본 ~), CIS_MIN_IDLE_MIN(기본 30)

디스패치는 각각 짝이 되는 답장이 와야 풀린다.
- 백그라운드 Agent·Bash, 에이전트로 보낸 SendMessage: 같은 tool-use-id의 <task-notification>
- 다른 세션으로 보낸 SendMessage: 그 세션 이름이 from/from-name에 있는 <cross-session-message>
- Orca 디스패치(orchestration dispatch|worker-start|send): Orca 조회 결과나 깨우기 메시지의 worker_done 한 건
- orca agent launch는 답장이 없는 맡기기라 대기로 세지 않고, 몇 번 불렀는지 `주의` 줄로 알린다. 결과를 기다리는지는 Recap과 마지막 응답으로 판단한다
- Orca ask(워커→코디네이터 질문): 조회 결과의 답장 한 건(`Re: Question`, 2026-11-30 실측)
Orca 답장은 메시지 레코드(`msg_ID 종류 from 보낸이` + 다음 줄 제목) 단위로 세고, 같은 메시지 ID는 한 번만 센다.
"""
import glob
import json
import os
import re
import sys
import time

HOME = os.environ.get("CIS_HOME") or os.path.expanduser("~")
MIN_IDLE_MIN = float(os.environ.get("CIS_MIN_IDLE_MIN", "30"))
TEXT_LIMIT = 500
COMMAND_SPLIT = re.compile(r"&&|\|\||;|\n|\|")
# 명령 조각의 맨 앞(환경변수 대입·env 같은 실행 래퍼 뒤)에 있는 orca만 센다. 문자열·코드 속에 적힌 orca는 디스패치가 아니다.
# 명령 모양을 놓쳐도 결과 문구(ORCA_SENT)로 한 번 더 잡는다.
ASSIGN = r"\w+=(?:'[^']*'|\"[^\"]*\"|\S*)\s+"
WRAPPER = r"(?:env|command|exec|nohup|time|sudo|xargs)\s+(?:-\S+\s+)*"
COMMAND_START = rf"^\s*(?:{ASSIGN}|{WRAPPER})*(?:\S*/)?"
ORCA_DISPATCH = re.compile(COMMAND_START + r"(?P<cmd>orca\s+orchestration\s+(?P<verb>dispatch|worker-start|ask|send)\b.*)")
# launch는 알리기만 하고 판정에 쓰지 않으므로 `$(…)`나 do·then 뒤에 있는 것까지 넓게 센다
ORCA_LAUNCH = re.compile(rf"(?:^|[;&|(`]|\b(?:do|then|if|else)\b)\s*(?:{ASSIGN}|{WRAPPER})*(?:\S*/)?orca\s+agent\s+launch\b(?!\s+(?:--help|-h)\b)", re.M)
WORKER_DONE_FLAG = re.compile(r"--type[\s=]+['\"]?worker_done")
ASK_ANSWER = "Re: Question"
# 실측한 결과 문구: ask → "Question msg_… sent.", worker-start → "dispatchId=ctx_… taskId=…"
ORCA_SENT = {"ask": re.compile(r"^Question msg_\w+ sent\.", re.M),
             "dispatch": re.compile(r"^dispatchId=\S+ taskId=", re.M)}
MAIL_RECORD = re.compile(r"^\s*(msg_\w+) (\S+) from \S+[^\n]*\n[ \t]+([^\n]*)", re.M)
HELP_FLAG = re.compile(r"(^|\s)(--help|-h)(\s|$)")
ORCA_REPLY_READ = re.compile(COMMAND_START + r"orca\s+orchestration\s+(check|inbox|worker-show|worker-read)\b")
NOTIFIED_ID = re.compile(r"<tool-use-id>\s*(\S+?)\s*</tool-use-id>")
CROSS_SESSION = re.compile(r"<cross-session-message\b([^>]*)>")
TAG_ATTR = re.compile(r'([\w-]+)="([^"]*)"')
QUOTED = re.compile(r"'[^']*'|\"[^\"]*\"")
DO_NOT_CLOSE = re.compile(r"닫지\s*(마|말)")


class IncompleteTranscript(Exception):
    pass


def registered():
    for path in sorted(glob.glob(f"{HOME}/.claude/sessions/*.json")):
        try:
            with open(path) as f:
                registry = json.load(f)
        except (OSError, ValueError):
            continue
        pid = registry.get("pid") if isinstance(registry, dict) else None
        if isinstance(pid, int):
            yield pid, registry.get("entrypoint") or "-"


def non_cli_reason(registry):
    entrypoint = registry.get("entrypoint")
    if entrypoint != "cli":
        return f"IDE·앱 세션(entrypoint={entrypoint or '-'}, 종료 동작 미검증)"
    return None


def load_registry(pid):
    with open(f"{HOME}/.claude/sessions/{pid}.json") as f:
        return json.load(f)


def transcript_path(session_id):
    hits = glob.glob(f"{HOME}/.claude/projects/*/{session_id}.jsonl")
    return hits[0] if hits else None


def read_entries(path):
    with open(path, errors="replace") as f:
        lines = [line for line in f if line.strip()]
    for number, line in enumerate(lines, 1):
        try:
            yield json.loads(line)
        except json.JSONDecodeError:
            if number == len(lines):
                raise IncompleteTranscript("기록 마지막 줄 불완전(쓰는 중)")


def content_blocks(entry):
    content = entry.get("message", {}).get("content")
    if isinstance(content, str):
        return [{"type": "text", "text": content}]
    return [b for b in content or [] if isinstance(b, dict)]


def block_text(block):
    if block.get("type") == "text":
        return block.get("text", "")
    content = block.get("content")
    if isinstance(content, list):
        # 목록이면 text 조각을 줄바꿈 그대로 잇는다(json.dumps는 줄바꿈을 \\n으로 바꿔 레코드 파싱을 깨뜨림)
        return "\n".join(c.get("text", "") if isinstance(c, dict) else str(c) for c in content)
    return content if isinstance(content, str) else json.dumps(content, ensure_ascii=False)


def orca_dispatches(command):
    for segment in COMMAND_SPLIT.split(command):
        match = ORCA_DISPATCH.search(segment)
        bare = QUOTED.sub("''", segment)
        if match and not WORKER_DONE_FLAG.search(bare) and not HELP_FLAG.search(bare):
            yield match["verb"], match["cmd"].strip()[:60]


class DispatchTracker:
    def __init__(self):
        self.waiting = {}          # tool_use_id -> 설명 (task-notification 대기)
        self.waiting_peers = {}    # tool_use_id -> 상대 세션 이름 (cross-session 대기)
        self.waiting_orca = []     # 설명 목록 (worker_done 한 건씩 대기)
        self.waiting_ask = []      # orca orchestration ask (조회 결과의 Re: Question 한 건씩 대기)
        self.background_candidates = {}
        self.reply_reads = set()
        self.orca_kinds = {}       # tool_use_id -> 명령 모양으로 이미 센 종류(ask/dispatch)
        self.seen_mail = set()
        self.launches = 0          # orca agent launch 명령 수(답장이 없어 대기로 세지 않고 알리기만 한다)

    def on_tool_use(self, block):
        name, args, tool_id = block.get("name"), block.get("input") or {}, block.get("id")
        command = args.get("command", "") if name == "Bash" else ""
        if name in ("Agent", "Bash") and args.get("run_in_background"):
            self.waiting[tool_id] = f"백그라운드 {name}"
        elif name == "Agent":
            self.background_candidates[tool_id] = "백그라운드 Agent"
        elif name == "SendMessage":
            self.waiting_peers[tool_id] = str(args.get("to", ""))
        self.launches += len(ORCA_LAUNCH.findall(command))
        for verb, dispatch in orca_dispatches(command):
            kind = "ask" if verb == "ask" else "dispatch"
            self.orca_list(kind).append(f"Orca: {dispatch}")
            self.orca_kinds.setdefault(tool_id, set()).add(kind)
        bare = QUOTED.sub("''", command)
        if any(ORCA_REPLY_READ.search(part) for part in COMMAND_SPLIT.split(bare)):
            self.reply_reads.add(tool_id)
        elif name == "Bash":
            self.orca_kinds.setdefault(tool_id, set())

    def orca_list(self, kind):
        return self.waiting_ask if kind == "ask" else self.waiting_orca

    def on_tool_result(self, block):
        tool_id, text = block.get("tool_use_id"), block_text(block)
        if tool_id in self.background_candidates and "Async agent launched" in text:
            self.waiting[tool_id] = self.background_candidates.pop(tool_id)
        if tool_id in self.waiting_peers and "Resuming agent" in text:
            self.waiting[tool_id] = "SendMessage(에이전트)"
            self.waiting_peers.pop(tool_id)
        if tool_id in self.reply_reads:
            self.resolve_from_mail(text)
        elif tool_id in self.orca_kinds:
            for kind, sent in ORCA_SENT.items():
                if kind not in self.orca_kinds[tool_id] and sent.search(text):
                    self.orca_list(kind).append(f"Orca {kind}(결과 문구로 확인)")

    def on_user_text(self, text):
        for tool_id in NOTIFIED_ID.findall(text):
            self.waiting.pop(tool_id, None)
        for attrs in CROSS_SESSION.findall(text):
            self.resolve_peer(attrs)
        if "<task-notification>" not in text:
            self.resolve_from_mail(text)

    def resolve_peer(self, attrs):
        senders = {v for k, v in TAG_ATTR.findall(attrs) if k in ("from", "from-name")}
        for tool_id, peer in self.waiting_peers.items():
            if peer in senders:
                del self.waiting_peers[tool_id]
                return

    def resolve_from_mail(self, text):
        # 메시지 레코드 하나가 한 건만 풀고, 같은 메시지 ID는 다시 세지 않는다
        for message_id, kind, subject in MAIL_RECORD.findall(text):
            if message_id in self.seen_mail:
                continue
            self.seen_mail.add(message_id)
            if kind == "worker_done":
                del self.waiting_orca[:1]
            elif subject.strip().startswith(ASK_ANSWER):
                del self.waiting_ask[:1]

    def pending(self):
        peers = [f"SendMessage→{p or '?'}" for p in self.waiting_peers.values()]
        return list(self.waiting.values()) + peers + self.waiting_orca + self.waiting_ask


def scan_transcript(path):
    tracker = DispatchTracker()
    found = {"recap": None, "reply_text": None, "tracker": tracker}
    for i, entry in enumerate(read_entries(path)):
        kind = entry.get("type")
        if kind == "system" and entry.get("subtype") == "away_summary":
            found["recap"] = (i, entry.get("content", ""))
        elif kind == "assistant":
            scan_assistant(entry, i, found)
        elif kind in ("user", "queue-operation"):
            scan_user(entry, tracker)
    return found


def scan_assistant(entry, index, found):
    blocks = content_blocks(entry)
    for block in blocks:
        if block.get("type") == "tool_use":
            found["tracker"].on_tool_use(block)
    text = " ".join(b.get("text", "") for b in blocks if b.get("type") == "text").strip()
    if text:
        found["reply_text"] = (index, text)


def scan_user(entry, tracker):
    if entry.get("type") == "queue-operation":
        tracker.on_user_text(str(entry.get("content", "")))
        return
    for block in content_blocks(entry):
        if block.get("type") == "tool_result":
            tracker.on_tool_result(block)
        elif block.get("type") == "text":
            tracker.on_user_text(block.get("text", ""))


def idle_minutes(registry, now_ms):
    updated = registry.get("statusUpdatedAt")
    if not isinstance(updated, (int, float)):
        raise ValueError("레지스트리에 statusUpdatedAt 없음")
    return (now_ms - updated) / 60000


def verdict_of(registry, idle_min, found):
    if non_cli_reason(registry):
        return f"제외({non_cli_reason(registry)})"
    if registry.get("status") != "idle":
        return f"제외(상태={registry.get('status')})"
    if idle_min < MIN_IDLE_MIN:
        return f"제외(idle {idle_min:.0f}분(<{MIN_IDLE_MIN:.0f}분))"
    if found is None:
        return "확인 필요(대화 기록을 찾지 못함)"
    pending = found["tracker"].pending()
    if pending:
        return f"제외(디스패치 후 답장 대기: {', '.join(pending[:3])})"
    return "판단 필요"


def one_line(text):
    text = re.sub(r"\s*\(turn off recaps in /config\)", "", text)
    return re.sub(r"\s+", " ", text).strip()


def recap_line(found):
    recap, reply_text = found["recap"], found["reply_text"]
    if not recap:
        return "recap: 없음"
    freshness = "최신" if not reply_text or recap[0] > reply_text[0] else "마지막 응답보다 오래됨"
    return f"recap({freshness}): {one_line(recap[1])[:TEXT_LIMIT]}"


def detail_lines(found):
    reply_text = found["reply_text"]
    lines = ["   " + recap_line(found),
             f"   마지막 응답: {one_line(reply_text[1])[-TEXT_LIMIT:] if reply_text else '-'}"]
    if reply_text and DO_NOT_CLOSE.search(reply_text[1]):
        lines.append("   주의: 마지막 응답에 '닫지 마/말' 표현이 있음")
    if found["tracker"].launches:
        lines.append(f"   주의: orca agent launch 명령 {found['tracker'].launches}번(실패·재시도 포함). 답장이 오지 않아 결과를 기다리는지 알 수 없음")
    return lines


def describe(pid, now_ms):
    registry = load_registry(pid)
    path = transcript_path(registry["sessionId"])
    found = scan_transcript(path) if path else None
    idle_min = idle_minutes(registry, now_ms)
    verdict = verdict_of(registry, idle_min, found)
    header = f"== PID {pid} | {verdict} | 상태={registry.get('status')} {idle_min:.0f}분 | 세션={registry['sessionId']}"
    return [header] + (detail_lines(found) if found else [])


def describe_safely(pid, now_ms):
    if not pid.isdigit():
        return [f"== PID {pid!r} | 제외(PID 형식 아님)"]
    try:
        return describe(pid, now_ms)
    except FileNotFoundError:
        return [f"== PID {pid} | 제외(세션 레지스트리 없음)"]
    except IncompleteTranscript as error:
        return [f"== PID {pid} | 제외(판정 불가: {error})"]
    except (ValueError, KeyError, TypeError, json.JSONDecodeError) as error:
        return [f"== PID {pid} | 제외(판정 불가: {type(error).__name__} {error})"]


def updated_at(pid):
    try:
        value = load_registry(pid).get("statusUpdatedAt")
    except (OSError, ValueError):
        return "-"
    return str(int(value)) if isinstance(value, (int, float)) else "-"


def session_name(pid):
    try:
        name = load_registry(pid).get("name")
    except (OSError, ValueError, AttributeError):
        return "-"
    return name if isinstance(name, str) and name else "-"


def gate_reason(pid, expected_updated):
    registry = load_registry(pid)
    if non_cli_reason(registry):
        return non_cli_reason(registry)
    if registry.get("status") != "idle":
        return f"상태={registry.get('status')}"
    if updated_at(pid) != expected_updated or expected_updated == "-":
        return "승인 뒤 세션 상태가 바뀜(다시 목록부터)"
    path = transcript_path(registry["sessionId"])
    pending = scan_transcript(path)["tracker"].pending() if path else []
    if pending:
        return f"디스패치 후 답장 대기: {', '.join(pending[:3])}"
    if not same_registry(registry, load_registry(pid)):
        return "검사 도중 세션 상태가 바뀜(다시 목록부터)"
    return "OK"


def same_registry(before, after):
    keys = ("sessionId", "entrypoint", "status", "statusUpdatedAt")
    return all(before.get(k) == after.get(k) for k in keys)


def gate(pid, expected_updated):
    try:
        return gate_reason(pid, expected_updated)
    except FileNotFoundError:
        return "세션 레지스트리 없음"
    except (IncompleteTranscript, ValueError, KeyError, TypeError) as error:
        return f"판정 불가: {error}"


def main(args):
    if args[:1] == ["--updated"] and len(args) == 2:
        print(updated_at(args[1]))
    elif args[:1] == ["--gate"] and len(args) == 3:
        print(gate(args[1], args[2]))
    elif args[:1] == ["--name"] and len(args) == 2:
        print(session_name(args[1]))
    elif args == ["--registered"]:
        for pid, entrypoint in registered():
            print(f"{pid}\t{entrypoint}")
    else:
        now_ms = time.time() * 1000
        for pid in args:
            print("\n".join(describe_safely(pid, now_ms)))


if __name__ == "__main__":
    main(sys.argv[1:])
