"""D07, D11, D18: checkpoints close on a new mark, carry their accepted inputs, and revisions only rise."""
import json
import tempfile
from pathlib import Path

from backend.eval import run as evalrun

from .harness import T, wait_of


def test_mark_closes_open_checkpoint(tmp_path):
    t = T(tmp_path)
    status, body = t.send("mark", ["3x + 7 = 22", "3x = 22 + 7"])
    old = wait_of(body["envelope"])["checkpoint_id"]
    status, body = t.send("mark", ["3x + 7 = 22", "3x = 15"])
    assert body["envelope"]["purpose"] == "acknowledge"
    status, body = t.send("reply", reply="I moved it", checkpoint=old)
    assert status == 409 and body["error"] == "stale"


def _to_return_group(t):
    t.send("mark", ["3x + 7 = 22", "3x = 22 + 7"])
    t.send("reply", reply="I moved the 7")
    t.send("reply", reply="take it away")
    status, body = t.send("reply", reply="divide")
    assert body["envelope"]["purpose"] == "return"
    return body["envelope"]


def test_reply_to_ink_only_wait_is_wrong_input(tmp_path):
    t = T(tmp_path)
    env = _to_return_group(t)
    assert wait_of(env)["accepted_inputs"] == ["ink"]
    status, body = t.send("reply", reply="ok")
    assert status == 409 and body["error"] == "wrong_input"
    status, body = t.send("hint")
    assert body["envelope"]["purpose"] == "hint" and wait_of(body["envelope"])["accepted_inputs"] == ["ink"]
    status, body = t.send("reply", reply="ok")
    assert status == 409 and body["error"] == "wrong_input"


def test_ink_reply_to_probe_is_wrong_input(tmp_path):
    t = T(tmp_path)
    status, body = t.send("mark", ["3x + 7 = 22", "3x = 22 + 7"])
    assert wait_of(body["envelope"])["accepted_inputs"] == ["voice", "text"]
    status, body = t.send("reply", reply="I moved it", reply_input="ink")
    assert status == 409 and body["error"] == "wrong_input"
    # the checkpoint is still open for an accepted input
    status, body = t.send("reply", reply="I moved it", reply_input="voice")
    assert status == 200 and body["envelope"]["purpose"] == "example"


def test_lower_revision_is_stale(tmp_path):
    t = T(tmp_path)
    assert t.send("mark", ["3x + 7 = 22", "3x = 15"], rev=41)[0] == 200
    status, body = t.send("mark", ["3x + 7 = 22", "3x = 15"], rev=5)
    assert status == 409 and body["error"] == "stale"
    assert t.send("mark", ["3x + 7 = 22", "3x = 15"], rev=41)[0] == 200  # the same revision is fine


def _all_suite_envelopes():
    for name in ("dialogue", "adversarial"):
        doc = json.loads((evalrun.CASES / f"{name}.json").read_text())
        for c in doc["cases"]:
            with tempfile.TemporaryDirectory() as tmp:
                conv = evalrun.Conversation(Path(tmp))
                for step in c["steps"]:
                    conv.send(step)
                yield from conv.envelopes


def test_ask_waits_offer_voice_and_text():
    seen = 0
    for env in _all_suite_envelopes():
        acts = env["actions"]
        if acts[-1]["type"] != "WAIT":
            continue
        seen += 1
        inputs = acts[-1]["accepted_inputs"]
        if len(acts) > 1 and acts[-2]["type"] == "ASK":
            assert set(inputs) <= {"voice", "text"} and inputs, env
        elif env["purpose"] == "assessment":
            assert inputs == ["ink", "text"], env
        else:
            assert inputs == ["ink"], env
    assert seen > 30
