"""inspect.py 테스트. 임시 HOME에 가짜 세션 레지스트리·대화 기록을 만들어 쓴다.
실행: python3 -I tests/inspect_test.py
"""
import json
import os
import subprocess
import sys
import tempfile
import time
import unittest

SCRIPT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "skill", "close-idle-sessions", "inspect.py")
HOUR_MS = 60 * 60 * 1000


def assistant(*blocks):
    return {"type": "assistant", "message": {"role": "assistant", "content": list(blocks)}}


def text(value):
    return {"type": "text", "text": value}


def tool(name, tool_id="toolu_a", **args):
    return {"type": "tool_use", "id": tool_id, "name": name, "input": args}


def result(tool_id, value):
    return {"type": "user", "message": {"role": "user", "content": [
        {"type": "tool_result", "tool_use_id": tool_id, "content": [{"type": "text", "text": value}]}]}}


def user(value):
    return {"type": "user", "message": {"role": "user", "content": value}}


def notification(tool_id):
    return user(f"<task-notification><task-id>t</task-id><tool-use-id>{tool_id}</tool-use-id></task-notification>")


def peer_message(name, body="완료"):
    return user(f'Another Claude session sent a message: <cross-session-message from="uds:/tmp/x.sock" '
                f'from-name="{name}">{body}</cross-session-message>')


def recap(value):
    return {"type": "system", "subtype": "away_summary", "content": value}


ASYNC = "Async agent launched successfully."


class InspectTest(unittest.TestCase):
    def setUp(self):
        self.home = tempfile.mkdtemp()
        os.makedirs(f"{self.home}/.claude/sessions")
        os.makedirs(f"{self.home}/.claude/projects/-fake-project")

    def add_session(self, pid, entries, status="idle", idle_ms=2 * HOUR_MS, raw_tail=None, registry=None):
        session_id = f"session-{pid}"
        registry = registry or {"pid": pid, "sessionId": session_id, "status": status,
                                "statusUpdatedAt": time.time() * 1000 - idle_ms}
        with open(f"{self.home}/.claude/sessions/{pid}.json", "w") as f:
            json.dump(registry, f)
        if entries is None:
            return
        with open(f"{self.home}/.claude/projects/-fake-project/{session_id}.jsonl", "w") as f:
            f.writelines(json.dumps(e, ensure_ascii=False) + "\n" for e in entries)
            if raw_tail:
                f.write(raw_tail)

    def run_inspect(self, *pids):
        env = {**os.environ, "CIS_HOME": self.home}
        done = subprocess.run([sys.executable, "-I", SCRIPT, *map(str, pids)],
                              capture_output=True, text=True, env=env, check=True)
        return done.stdout

    def verdict(self, pid):
        line = next(l for l in self.run_inspect(pid).splitlines() if l.startswith(f"== PID {pid} "))
        return line.split(" | ")[1]

    # 기본 판정
    def test_finished_session_needs_judgement_with_fresh_recap(self):
        self.add_session(101, [user("작업해줘"), assistant(text("다 끝났습니다.")),
                               recap("작업을 마쳤습니다. (turn off recaps in /config)")])
        out = self.run_inspect(101)
        self.assertIn("판단 필요", out)
        self.assertIn("recap(최신): 작업을 마쳤습니다.", out)
        self.assertNotIn("turn off recaps", out)

    def test_recap_older_than_last_reply_is_marked(self):
        self.add_session(102, [recap("예전 요약"), assistant(text("새 응답"))])
        self.assertIn("recap(마지막 응답보다 오래됨)", self.run_inspect(102))

    def test_busy_waiting_and_recent_idle_are_excluded(self):
        self.add_session(103, [], status="busy")
        self.add_session(104, [], status="waiting")
        self.add_session(105, [assistant(text("끝"))], idle_ms=5 * 60 * 1000)
        self.assertEqual(self.verdict(103), "제외(상태=busy)")
        self.assertEqual(self.verdict(104), "제외(상태=waiting)")
        self.assertEqual(self.verdict(105), "제외(idle 5분(<30분))")

    # 디스패치 짝 맞추기
    def test_async_agent_waits_for_its_own_notification(self):
        start = [assistant(tool("Agent", "toolu_a", prompt="조사")), result("toolu_a", ASYNC)]
        self.add_session(110, start)
        self.add_session(111, start + [notification("toolu_a")])
        self.assertTrue(self.verdict(110).startswith("제외(디스패치 후 답장 대기: 백그라운드 Agent"))
        self.assertEqual(self.verdict(111), "판단 필요")

    def test_sync_agent_is_not_a_dispatch(self):
        self.add_session(112, [assistant(tool("Agent", "toolu_a", prompt="조사")), result("toolu_a", "보고서 본문")])
        self.assertEqual(self.verdict(112), "판단 필요")

    def test_one_notification_does_not_release_another_dispatch(self):
        self.add_session(113, [
            assistant(tool("SendMessage", "toolu_a", to="worker-a", message="A 해줘")),
            assistant(tool("Bash", "toolu_b", command="make long", run_in_background=True)),
            notification("toolu_b"),
        ])
        self.assertEqual(self.verdict(113), "제외(디스패치 후 답장 대기: SendMessage→worker-a)")

    def test_cross_session_reply_must_come_from_the_same_peer(self):
        send = assistant(tool("SendMessage", "toolu_a", to="worker-a", message="해줘"))
        self.add_session(114, [send, peer_message("worker-b")])
        self.add_session(115, [send, peer_message("worker-a"), assistant(text("정리했습니다."))])
        self.assertTrue(self.verdict(114).startswith("제외(디스패치 후 답장 대기"))
        self.assertEqual(self.verdict(115), "판단 필요")

    def test_pasted_notification_without_matching_id_does_not_release(self):
        start = [assistant(tool("Agent", "toolu_a", prompt="조사")), result("toolu_a", ASYNC)]
        self.add_session(116, start + [notification("toolu_other")])
        self.assertTrue(self.verdict(116).startswith("제외(디스패치 후 답장 대기"))

    def test_orca_dispatch_needs_worker_done_not_just_a_check(self):
        dispatch = assistant(tool("Bash", "toolu_a", command="orca orchestration dispatch --task t1 --to term_a"))
        check = assistant(tool("Bash", "toolu_c", command="orca orchestration check --run run_1"))
        self.add_session(117, [dispatch, check, result("toolu_c", "no messages")])
        self.add_session(118, [dispatch, check, result("toolu_c", "type: worker_done subject: 끝")])
        self.assertTrue(self.verdict(117).startswith("제외(디스패치 후 답장 대기: Orca"))
        self.assertEqual(self.verdict(118), "판단 필요")

    def test_orca_agent_launch_without_reply_is_excluded(self):
        self.add_session(119, [assistant(tool("Bash", "toolu_a", command="orca agent launch --prompt '조사'"))])
        self.assertTrue(self.verdict(119).startswith("제외(디스패치 후 답장 대기: Orca"))

    def test_worker_done_report_alone_is_not_a_dispatch(self):
        report = tool("Bash", "toolu_a", command="orca orchestration send --from term_a --type worker_done --subject 끝")
        self.add_session(120, [assistant(report), assistant(text("보고했습니다."))])
        self.assertEqual(self.verdict(120), "판단 필요")

    def test_worker_done_does_not_hide_a_chained_dispatch(self):
        chained = ("orca orchestration send --type worker_done --subject 끝 && "
                   "orca orchestration dispatch --task t2 --to term_b")
        self.add_session(121, [assistant(tool("Bash", "toolu_a", command=chained))])
        self.assertTrue(self.verdict(121).startswith("제외(디스패치 후 답장 대기: Orca"))

    def test_orca_help_is_not_a_dispatch(self):
        self.add_session(122, [assistant(tool("Bash", "toolu_a", command="orca agent launch --help 2>&1 | head -40"))])
        self.assertEqual(self.verdict(122), "판단 필요")

    # 깨진 입력
    def test_incomplete_last_line_is_undecidable(self):
        self.add_session(130, [assistant(text("끝"))], raw_tail='{"type":"assistant","message":{"cont')
        self.assertEqual(self.verdict(130), "제외(판정 불가: 기록 마지막 줄 불완전(쓰는 중))")

    def test_bad_registry_does_not_stop_other_pids(self):
        self.add_session(131, None, registry={"pid": 131, "sessionId": "s", "status": "idle",
                                              "statusUpdatedAt": None})
        self.add_session(132, [assistant(text("끝"))])
        out = self.run_inspect(131, 132)
        self.assertIn("PID 131 | 제외(판정 불가", out)
        self.assertIn("PID 132 | 판단 필요", out)

    def test_missing_transcript_and_registry(self):
        self.add_session(133, None)
        out = self.run_inspect(133, 999)
        self.assertIn("PID 133 | 확인 필요(대화 기록을 찾지 못함)", out)
        self.assertIn("PID 999 | 제외(세션 레지스트리 없음)", out)

    # 2회차: 답장 한 건은 디스패치 한 건만 푼다
    def test_one_reply_releases_only_one_send_to_same_peer(self):
        self.add_session(140, [
            assistant(tool("SendMessage", "toolu_a", to="worker-a", message="1")),
            assistant(tool("SendMessage", "toolu_b", to="worker-a", message="2")),
            peer_message("worker-a"),
        ])
        self.assertEqual(self.verdict(140), "제외(디스패치 후 답장 대기: SendMessage→worker-a)")

    def test_peer_name_must_match_exactly(self):
        self.add_session(141, [assistant(tool("SendMessage", "toolu_a", to="worker-a", message="1")),
                               peer_message("worker-ab")])
        self.assertTrue(self.verdict(141).startswith("제외(디스패치 후 답장 대기"))

    def test_worker_done_releases_one_dispatch_and_never_ask(self):
        self.add_session(142, [
            assistant(tool("Bash", "toolu_a", command="orca orchestration ask --question 'q'")),
            assistant(tool("Bash", "toolu_b", command="orca orchestration dispatch --task t1")),
            assistant(tool("Bash", "toolu_c", command="orca orchestration check")),
            result("toolu_c", "type: worker_done subject: worker_done"),
        ])
        self.assertEqual(self.verdict(142), "제외(디스패치 후 답장 대기: Orca: orca orchestration ask --question 'q')")

    def test_help_inside_quotes_is_still_a_dispatch(self):
        self.add_session(143, [assistant(tool("Bash", "toolu_a", command='orca agent launch --prompt "Review --help output"'))])
        self.assertTrue(self.verdict(143).startswith("제외(디스패치 후 답장 대기: Orca"))

    # 종료 직전 검사(--gate)
    def run_gate(self, pid, updated):
        env = {**os.environ, "CIS_HOME": self.home}
        done = subprocess.run([sys.executable, "-I", SCRIPT, "--gate", str(pid), str(updated)],
                              capture_output=True, text=True, env=env, check=True)
        return done.stdout.strip()

    def gate_registry(self, pid, status="idle", updated=5000):
        return {"pid": pid, "sessionId": f"session-{pid}", "status": status, "statusUpdatedAt": updated}

    def test_gate_ok_only_when_idle_unchanged_and_nothing_pending(self):
        self.add_session(150, [assistant(text("끝"))], registry=self.gate_registry(150))
        self.assertEqual(self.run_gate(150, 5000), "OK")
        self.assertEqual(self.run_gate(150, 4999), "승인 뒤 세션 상태가 바뀜(다시 목록부터)")

    def test_gate_refuses_busy_missing_and_pending(self):
        self.add_session(151, [], registry=self.gate_registry(151, status="busy"))
        self.add_session(152, [assistant(tool("Bash", "toolu_a", command="orca agent launch --prompt x"))],
                         registry=self.gate_registry(152))
        self.assertEqual(self.run_gate(151, 5000), "상태=busy")
        self.assertEqual(self.run_gate(999, 5000), "세션 레지스트리 없음")
        self.assertTrue(self.run_gate(152, 5000).startswith("디스패치 후 답장 대기"))

    def test_gate_refuses_unknown_updated_marker(self):
        self.add_session(153, None, registry={"pid": 153, "sessionId": "x", "status": "idle"})
        self.assertEqual(self.run_gate(153, "-"), "승인 뒤 세션 상태가 바뀜(다시 목록부터)")

    def test_non_numeric_pid_is_rejected(self):
        self.assertIn("제외(PID 형식 아님)", self.run_inspect("12\n34"))

    def test_do_not_close_phrase_is_flagged_even_when_truncated(self):
        long_tail = "결과 설명 " * 200
        self.add_session(134, [assistant(text("이 세션은 닫지 마세요. " + long_tail))])
        self.assertIn("주의: 마지막 응답에 '닫지 마/말' 표현이 있음", self.run_inspect(134))


if __name__ == "__main__":
    unittest.main(verbosity=2)
