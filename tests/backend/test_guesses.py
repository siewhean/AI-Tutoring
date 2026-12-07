"""T09 (D06 part): a guess without working plays mark.show_working and charges nothing."""
from backend.app.algebra import fingerprint, parse_equation
from backend.app.ledger import DisclosureLedger
from backend.app.store import _h

from .harness import T, slots


def test_guess_plays_show_working_without_charge(tmp_path):
    t = T(tmp_path)
    status, body = t.send("mark", ["3x + 7 = 22", "x = 1"])
    assert body["envelope"]["purpose"] == "fallback" and slots(body["envelope"]) == ["mark.show_working"]
    assert "verdict" not in body
    e = DisclosureLedger(t.app.state.store).read(_h(t.token), ("q", fingerprint(parse_equation("3x + 7 = 22"), b"k" * 32)))
    assert e.hints == 0 and e.assistance_total == 0 and e.first_attempt == "none"


def test_only_check_lines_ask_for_working(tmp_path):
    t = T(tmp_path)
    status, body = t.send("mark", ["3x + 7 = 22", "3(4) + 7 = 22"])
    assert slots(body["envelope"]) == ["mark.show_working"]


def test_check_line_after_correct_work_completes(tmp_path):
    t = T(tmp_path)
    status, body = t.send("mark", ["3x + 7 = 22", "3x = 15", "x = 5", "3(5) + 7 = 22"])
    assert body["envelope"]["purpose"] == "acknowledge" and "ack.complete" in slots(body["envelope"])
    targets = [a["target_id"] for a in body["envelope"]["actions"] if "target_id" in a]
    assert len(targets) == 1 and targets[0].endswith("-2")   # the final line L3, not the check line L4
