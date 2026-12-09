"""Write the shared contract fixtures used by the Python and Dart test suites.

Run from the repo root:  python3 -I tools/make_contract_fixtures.py
The output is committed. tests/contracts/test_fixtures_current.py fails if the
committed files differ from what this script produces, so edit fixtures here.
Each fixture file: {"name", "context", "doc", "expect"} where expect is "ok" or an error code.
"""
from __future__ import annotations

import hashlib
import json
from copy import deepcopy
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / "contracts" / "fixtures"

PACK_SHA = hashlib.sha256(b"content-pack-algebra-linear-v1").hexdigest()
CARD = "math.algebra.linear.inverse_ops"

ENVELOPE_CTX = {
    "page_id": "p1",
    "page_revision": 12,
    "cancel_epoch": 0,
    "pack_sha256": PACK_SHA,
    "objects": {
        "qr-1": {"kind": "question_region", "created_rev": 0, "invalidated_rev": None},
        "line-a": {"kind": "line", "created_rev": 10, "invalidated_rev": None},
        "line-b": {"kind": "line", "created_rev": 12, "invalidated_rev": None},
        "line-old": {"kind": "line", "created_rev": 5, "invalidated_rev": 11},
        "rgn-ex-1": {"kind": "example_region", "created_rev": 12, "invalidated_rev": None},
    },
    "cards": {
        CARD: {
            "version": 1,
            "slots": [
                "ack.correct_step",
                "fallback.unsupported",
                "hint.inverse_operation",
                "probe.why_operation",
                "example.equation",
                "example.step_subtract",
                "example.balance",
                "return.try_original",
                "assess.transfer",
            ],
            # Param types per slot, as in the content pack (validator rule card_params, D12).
            "params": {
                "ack.correct_step": {},
                "fallback.unsupported": {},
                "hint.inverse_operation": {},
                "probe.why_operation": {"line": "int"},
                "example.equation": {"a": "int", "b": "int", "c": "int", "v": "var"},
                "example.step_subtract": {"b": "int"},
                "example.balance": {"a": "int", "b": "int", "c": "int", "v": "var"},
                "return.try_original": {},
                "assess.transfer": {"a": "int", "b": "int", "c": "int", "v": "var"},
            },
        }
    },
}


def card(slot, **params):
    return {"id": CARD, "version": 1, "slot": slot, "params": params}


def envelope(purpose, actions, **over):
    ev = {
        "protocol_version": "2.1",
        "event_id": "evt-3",
        "session_id": "s-1",
        "turn_id": "turn-3",
        "page_id": "p1",
        "page_revision": 12,
        "cancel_epoch": 0,
        "purpose": purpose,
        "policy_version": "policy-0.1",
        "model_version": "none",
        "gate_version": "gate-0.1",
        "gate_decision_id": "gd-3",
        "pack_sha256": PACK_SHA,
        "verification_status": "verified",
        "confidence": "high",
        "interrupt_policy": "cancel_on_edit_or_stop",
        "actions": [dict(a, seq=i + 1) for i, a in enumerate(actions)],
    }
    ev.update(over)
    return ev


DIAGNOSE = envelope("diagnose", [
    {"type": "POINT", "start_ms": 0, "duration_ms": 600, "target_id": "line-b"},
    {"type": "CIRCLE", "start_ms": 700, "duration_ms": 900, "target_id": "line-b"},
    {"type": "ASK", "start_ms": 1700, "duration_ms": 2500, "checkpoint_id": "cp-1", "card": card("probe.why_operation", line=2)},
    {"type": "WAIT", "start_ms": 4300, "checkpoint_id": "cp-1", "accepted_inputs": ["ink", "text"]},
])

EXAMPLE = envelope("example", [
    {"type": "EQUATION", "start_ms": 0, "duration_ms": 2400, "region_id": "rgn-ex-1", "placement": "reserved_example",
     "card": card("example.equation", a=2, b=4, c=12, v="y")},
    {"type": "DRAW", "start_ms": 2500, "duration_ms": 1800, "region_id": "rgn-ex-1", "placement": "reserved_example",
     "template": "balance_scale", "card": card("example.balance", a=2, b=4, c=12, v="y")},
    {"type": "ASK", "start_ms": 4400, "duration_ms": 2000, "checkpoint_id": "cp-2", "card": card("example.step_subtract", b=4)},
    {"type": "WAIT", "start_ms": 6500, "checkpoint_id": "cp-2", "accepted_inputs": ["ink", "text"]},
])

RETURN = envelope("return", [
    {"type": "RETURN_TO_ORIGINAL", "start_ms": 0, "duration_ms": 800, "target_id": "qr-1"},
    {"type": "SPEAK", "start_ms": 900, "duration_ms": 1800, "card": card("return.try_original")},
    {"type": "WAIT", "start_ms": 2800, "checkpoint_id": "cp-3", "accepted_inputs": ["ink"]},
])

ACK = envelope("acknowledge", [
    {"type": "HIGHLIGHT", "start_ms": 0, "duration_ms": 600, "target_id": "line-a"},
    {"type": "SPEAK", "start_ms": 700, "duration_ms": 1200, "card": card("ack.correct_step")},
])

HINT = envelope("hint", [
    {"type": "POINT", "start_ms": 0, "duration_ms": 600, "target_id": "line-b"},
    {"type": "WRITE", "start_ms": 700, "duration_ms": 1500, "region_id": "rgn-ex-1", "placement": "concept_note",
     "card": card("hint.inverse_operation")},
    {"type": "ASK", "start_ms": 2300, "duration_ms": 1500, "checkpoint_id": "cp-4", "card": card("probe.why_operation", line=2)},
    {"type": "WAIT", "start_ms": 3900, "checkpoint_id": "cp-4", "accepted_inputs": ["ink", "voice", "text"]},
])


def mutate(base, fn):
    doc = deepcopy(base)
    fn(doc)
    return doc


def renumber(doc):
    for i, a in enumerate(doc["actions"]):
        a["seq"] = i + 1


ENVELOPE_CASES = [
    ("ok_diagnose", DIAGNOSE, "ok"),
    ("ok_example", EXAMPLE, "ok"),
    ("ok_return", RETURN, "ok"),
    ("ok_acknowledge", ACK, "ok"),
    ("ok_hint", HINT, "ok"),
    # Carried over from the V2 pack's nine negative fixtures.
    ("stale_revision", mutate(DIAGNOSE, lambda d: d.update(page_revision=13)), "stale"),
    ("stale_page", mutate(DIAGNOSE, lambda d: d.update(page_id="p2")), "stale"),
    ("cancelled_epoch", mutate(DIAGNOSE, lambda d: d.update(cancel_epoch=1)), "epoch"),
    ("unknown_target", mutate(DIAGNOSE, lambda d: d["actions"][0].update(target_id="absent")), "unknown_target"),
    ("extra_field_solution", mutate(DIAGNOSE, lambda d: d.update(solution="private")), "schema"),
    ("bad_sequence", mutate(DIAGNOSE, lambda d: d["actions"][0].update(seq=3)), "sequence"),
    ("wait_checkpoint_mismatch", mutate(DIAGNOSE, lambda d: d["actions"][-1].update(checkpoint_id="cp-x")), "ask_wait"),
    ("missing_wait", mutate(DIAGNOSE, lambda d: d["actions"].pop()), "ask_wait"),
    ("unapproved_action", mutate(DIAGNOSE, lambda d: d["actions"][0].update(type="EXECUTE")), "schema"),
    ("leakage_flag_removed_in_2_1", mutate(DIAGNOSE, lambda d: d.update(leakage_check="pass")), "schema"),
    # The ten audit probes, as they apply to protocol 2.1.
    ("probe_write_free_text", mutate(EXAMPLE, lambda d: d["actions"][0].update(content="x = 5")), "schema"),
    ("probe_draw_raw_parameters", mutate(EXAMPLE, lambda d: (d["actions"][1].pop("card"), d["actions"][1].update(parameters=[5]))), "schema"),
    ("probe_mark_with_concept_note", mutate(DIAGNOSE, lambda d: (d.update(purpose="mark"), d["actions"].insert(2, {
        "type": "WRITE", "start_ms": 1600, "duration_ms": 10, "region_id": "rgn-ex-1", "placement": "concept_note",
        "card": card("hint.inverse_operation")}), renumber(d))), "purpose_action"),
    ("probe_return_without_wait", mutate(RETURN, lambda d: d["actions"].pop()), "group_end"),
    ("probe_speak_free_text", mutate(RETURN, lambda d: d["actions"][1].update(text="The answer is 5")), "schema"),
    # New 2.1 rules.
    ("dead_target", mutate(DIAGNOSE, lambda d: [a.update(target_id="line-old") for a in d["actions"][:2]]), "dead_target"),
    ("circle_question_region", mutate(DIAGNOSE, lambda d: d["actions"][1].update(target_id="qr-1")), "target_kind"),
    ("return_to_a_line", mutate(RETURN, lambda d: d["actions"][0].update(target_id="line-b")), "target_kind"),
    ("region_is_a_line", mutate(EXAMPLE, lambda d: d["actions"][0].update(region_id="line-b")), "unknown_region"),
    ("example_as_concept_note", mutate(EXAMPLE, lambda d: d["actions"][0].update(placement="concept_note")), "placement"),
    ("unknown_card_slot", mutate(DIAGNOSE, lambda d: d["actions"][2]["card"].update(slot="probe.reveal_answer")), "unknown_card"),
    ("old_card_version", mutate(DIAGNOSE, lambda d: d["actions"][2]["card"].update(version=2)), "unknown_card"),
    ("other_pack", mutate(DIAGNOSE, lambda d: d.update(pack_sha256="0" * 64)), "pack"),
    ("timing_backwards", mutate(DIAGNOSE, lambda d: d["actions"][1].update(start_ms=0, duration_ms=10) or d["actions"][0].update(start_ms=100)), "timing"),
    ("wait_not_last", mutate(DIAGNOSE, lambda d: (d["actions"].append({"type": "POINT", "start_ms": 5000, "duration_ms": 10, "target_id": "line-a"}), renumber(d))), "wait_barrier"),
    ("param_long_string", mutate(EXAMPLE, lambda d: d["actions"][0]["card"]["params"].update(v="the answer")), "schema"),
    ("param_out_of_range", mutate(EXAMPLE, lambda d: d["actions"][0]["card"]["params"].update(a=99999)), "schema"),
    ("acknowledge_with_ask", mutate(ACK, lambda d: (d["actions"].extend([
        {"type": "ASK", "start_ms": 2000, "duration_ms": 10, "checkpoint_id": "cp-9", "card": card("probe.why_operation", line=2)},
        {"type": "WAIT", "start_ms": 2100, "checkpoint_id": "cp-9", "accepted_inputs": ["ink"]}]), renumber(d))), "purpose_action"),
    # Card params checked against the pack (D12).
    ("card_missing_param", mutate(EXAMPLE, lambda d: d["actions"][0]["card"]["params"].pop("c")), "card_params"),
    ("card_extra_param", mutate(DIAGNOSE, lambda d: d["actions"][2]["card"]["params"].update(answer=5)), "card_params"),
    ("card_param_type", mutate(EXAMPLE, lambda d: d["actions"][0]["card"]["params"].update(v=7)), "card_params"),
    # Patterns match the whole string: Python `$` alone would accept a trailing newline.
    ("param_var_trailing_newline", mutate(EXAMPLE, lambda d: d["actions"][0]["card"]["params"].update(v="y\n")), "schema"),
    ("target_id_trailing_newline", mutate(DIAGNOSE, lambda d: [a.update(target_id="line-b\n") for a in d["actions"][:2]]), "schema"),
    ("pack_sha_trailing_newline", mutate(DIAGNOSE, lambda d: d.update(pack_sha256=PACK_SHA + "\n")), "schema"),
]

STROKE = {
    "schema_version": "2.1", "stroke_id": "s-1", "document_id": "d-1", "page_id": "p1",
    "page_size": {"width": 768, "height": 1024}, "layer": "student_ink", "author": "student",
    "brush_version": "pen-1", "width": 2.5, "color": "#1C1C1E", "tool": "stylus",
    "points": [{"x": 120, "y": 240, "t_ms": 0, "pressure": 0.7}, {"x": 124, "y": 246, "t_ms": 16, "pressure": 0.75}],
    "parent_stroke_ids": [],
}
STROKE_CASES = [
    ("ok_student_stroke", STROKE, "ok"),
    ("ok_ai_stroke", mutate(STROKE, lambda s: s.update(layer="ai_teaching", author="ai", tool="generated")), "ok"),
    ("probe_student_on_ai_mark", mutate(STROKE, lambda s: s.update(layer="ai_mark")), "schema"),
    ("probe_ai_on_student_ink", mutate(STROKE, lambda s: s.update(author="ai", tool="generated")), "schema"),
    ("probe_point_outside_page", mutate(STROKE, lambda s: s["points"][1].update(x=5000)), "out_of_page"),
    ("stroke_id_trailing_newline", mutate(STROKE, lambda s: s.update(stroke_id="s-1\n")), "schema"),
    ("color_trailing_newline", mutate(STROKE, lambda s: s.update(color="#1C1C1E\n")), "schema"),
    ("probe_time_backwards", mutate(STROKE, lambda s: (s["points"][0].update(t_ms=50), s["points"][1].update(t_ms=0))), "time_order"),
]

EVIDENCE = {
    "schema_version": "2.1", "event_id": "e-2", "turn_id": "turn-9", "verdict_id": "v-9",
    "concept_id": "math.algebra.linear.inverse_ops", "item_id": "transfer-01", "item_version": "1",
    "assessment_type": "transfer", "independent": True, "assistance_count": 0,
    "assistance_source": "server_ledger", "verdict": "correct", "verification": "verified",
    "observed_at": "2026-12-07T04:00:00Z", "policy_version": "policy-0.1", "rubric_version": "1",
    "correction_of": None,
}
EVIDENCE_CTX = {"earlier_event_ids": ["e-1"]}
EVIDENCE_CASES = [
    ("ok_independent", EVIDENCE, "ok"),
    ("ok_correction", mutate(EVIDENCE, lambda e: e.update(correction_of="e-1", verdict="incorrect")), "ok"),
    ("probe_self_correction", mutate(EVIDENCE, lambda e: e.update(correction_of="e-2")), "self_correction"),
    ("unknown_correction", mutate(EVIDENCE, lambda e: e.update(correction_of="e-0")), "unknown_correction"),
    ("independent_but_assisted", mutate(EVIDENCE, lambda e: e.update(assistance_count=2)), "schema"),
    ("ui_claimed_assistance", mutate(EVIDENCE, lambda e: e.update(assistance_source="ui")), "schema"),
    # format date-time (RFC 3339), checked the same way in Python and Dart.
    ("ok_observed_at_offset", mutate(EVIDENCE, lambda e: e.update(observed_at="2024-02-29T23:59:60.250+08:00")), "ok"),
    ("observed_at_not_a_date", mutate(EVIDENCE, lambda e: e.update(observed_at="yesterday")), "schema"),
    ("observed_at_no_zone", mutate(EVIDENCE, lambda e: e.update(observed_at="2026-12-07T04:00:00")), "schema"),
    ("observed_at_feb_30", mutate(EVIDENCE, lambda e: e.update(observed_at="2026-02-30T04:00:00Z")), "schema"),
    ("observed_at_feb_29_common_year", mutate(EVIDENCE, lambda e: e.update(observed_at="2026-02-29T04:00:00Z")), "schema"),
    ("observed_at_hour_24", mutate(EVIDENCE, lambda e: e.update(observed_at="2026-12-07T24:00:00Z")), "schema"),
    ("observed_at_trailing_newline", mutate(EVIDENCE, lambda e: e.update(observed_at="2026-12-07T04:00:00Z\n")), "schema"),
    ("event_id_trailing_newline", mutate(EVIDENCE, lambda e: e.update(event_id="e-2\n")), "schema"),
]


VERDICT = {
    "verdict_id": "v-9", "turn_id": "turn-9", "item_id": "transfer-2-4-12", "item_version": "1",
    "concept_id": "math.algebra.linear.inverse_ops", "assessment_type": "transfer", "independent": True,
    "assistance_count": 0, "assistance_source": "server_ledger", "verdict": "correct", "verification": "verified",
    "policy_version": "policy-0.1", "rubric_version": "1",
}
TURN_RESPONSE = {"envelope": ACK, "verdict": VERDICT}
VERDICT_CASES = [
    ("ok_with_verdict", TURN_RESPONSE, "ok"),
    ("ok_envelope_only", {"envelope": ACK}, "ok"),
    ("independent_but_assisted", mutate(TURN_RESPONSE, lambda r: r["verdict"].update(assistance_count=1)), "schema"),
    ("answer_field_added", mutate(TURN_RESPONSE, lambda r: r["verdict"].update(answer="5")), "schema"),
    ("ui_assistance_source", mutate(TURN_RESPONSE, lambda r: r["verdict"].update(assistance_source="ui")), "schema"),
    ("verdict_id_trailing_newline", mutate(TURN_RESPONSE, lambda r: r["verdict"].update(verdict_id="v-9\n")), "schema"),
]


def write(kind, name, context, doc, expect):
    path = OUT / kind / f"{name}.json"
    path.parent.mkdir(parents=True, exist_ok=True)
    body = {"name": name, "context": context, "doc": doc, "expect": expect}
    path.write_text(json.dumps(body, indent=2, sort_keys=True) + "\n", encoding="utf-8")


def main():
    for kind in ("envelope", "stroke", "evidence", "verdict"):
        for old in (OUT / kind).glob("*.json"):
            old.unlink()
    for name, doc, expect in ENVELOPE_CASES:
        write("envelope", name, ENVELOPE_CTX, doc, expect)
    for name, doc, expect in STROKE_CASES:
        write("stroke", name, {}, doc, expect)
    for name, doc, expect in EVIDENCE_CASES:
        write("evidence", name, EVIDENCE_CTX, doc, expect)
    for name, doc, expect in VERDICT_CASES:
        write("verdict", name, {}, doc, expect)
    print(f"wrote {len(ENVELOPE_CASES)} envelope, {len(STROKE_CASES)} stroke, {len(EVIDENCE_CASES)} evidence, "
          f"{len(VERDICT_CASES)} verdict fixtures")


if __name__ == "__main__":
    main()
