"""T16: the diagnostic engine's rules (chapter 6, ARCHITECTURE 3.7)."""
from pathlib import Path

import pytest

from backend.app.content import Pack
from backend.app.curriculum import CurriculumPack
from backend.app.diagnosis import DiagnosticEngine

from .harness import T, slots

ROOT = Path(__file__).resolve().parents[2]
ENGINE = DiagnosticEngine(CurriculumPack(Pack.load(ROOT / "content" / "packs" / "algebra-linear-v1" / "pack.json")))


@pytest.mark.parametrize("observed,labels,kinds,status", [
    ("moved_term_kept_sign", ["keeps_sign_when_moving"], ["teach_example"], "confirmed"),
    ("moved_term_kept_sign", ["one_side_only"], ["teach_example"], "rejected"),
    ("operation_one_side", ["one_side_only"], ["teach_example"], "confirmed"),
    ("moved_term_kept_sign", ["slip"], ["recheck"], "unconfirmed"),
    ("moved_term_kept_sign", ["unclear"], ["simpler_probe"], "unconfirmed"),
    ("moved_term_kept_sign", ["unclear", "unclear"], ["simpler_probe", "teach_example"], "unconfirmed"),
    ("moved_term_kept_sign", ["asks_for_answer"], ["refuse_answer"], "unconfirmed"),
    ("unclassified", ["keeps_sign_when_moving"], ["teach_example"], "unconfirmed"),
])
def test_rules(observed, labels, kinds, status):
    h = ENGINE.observe(observed, "L2", "line-1")
    assert ENGINE.first_step(h).kind == "probe"
    got = [ENGINE.interpret(h, label).kind for label in labels]
    assert got == kinds and h.status == status and h.reply_labels == labels


def test_simpler_probe_names_the_pack_slot():
    h = ENGINE.observe("operation_one_side", "L2", "line-1")
    assert ENGINE.interpret(h, "unclear").probe_slot == "probe.simpler"


def test_unclear_reply_gets_a_simpler_probe_then_an_example(tmp_path):
    t = T(tmp_path)
    t.send("mark", ["3x + 7 = 22", "3x = 22 + 7"])
    status, body = t.send("reply", reply="hmm no idea")
    assert body["envelope"]["purpose"] == "diagnose" and slots(body["envelope"]) == ["probe.simpler"]
    status, body = t.send("reply", reply="still not sure")
    assert body["envelope"]["purpose"] == "example"


def test_no_reply_text_is_stored(tmp_path):
    t = T(tmp_path)
    t.send("mark", ["3x + 7 = 22", "3x = 22 + 7"])
    secret = "my secret reply zebra"
    t.send("reply", reply=secret)
    s = t.app.state.sessions[t.sid]

    def walk(obj, depth=0):
        if depth > 4:
            return
        if isinstance(obj, str):
            assert "zebra" not in obj
        elif isinstance(obj, dict):
            for k, v in obj.items():
                walk(k, depth + 1)
                walk(v, depth + 1)
        elif isinstance(obj, (list, tuple, set, frozenset)):
            for v in obj:
                walk(v, depth + 1)
        elif hasattr(obj, "__dict__") and not callable(obj):
            walk(vars(obj), depth + 1)

    for name, value in vars(s).items():
        if name == "idem":   # cached response bodies, which hold no reply text either
            continue
        walk(value)
    assert s.hypothesis is not None and s.hypothesis.reply_labels == ["unclear"]


def test_new_probes_reach_the_student(tmp_path):
    t = T(tmp_path)
    status, body = t.send("mark", ["3x + 7 = 22", "3x = 22 / 7"])
    assert slots(body["envelope"]) == ["probe.which_operation"]
    status, body = t.send("mark", ["2(x + 1) = 10", "2x + 1 = 10"])
    assert slots(body["envelope"]) == ["probe.rewrite"]
