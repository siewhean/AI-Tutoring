"""Runtime contract checks for protocol 2.1.

JSON Schema covers shape. This module adds the rules that compare fields with each
other or with the current page state. The client (Dart) must apply the same rules;
both sides are tested against the shared fixtures in contracts/fixtures/.

Every rejection raises ContractError with a stable code so tests in both languages
can assert on the reason, not only on failure.
"""
from __future__ import annotations

import json
import re
from functools import lru_cache
from pathlib import Path
from typing import Any, Mapping

from jsonschema import Draft202012Validator, FormatChecker

SCHEMA_DIR = Path(__file__).parent / "schemas"

TERMINAL_PURPOSES = {"acknowledge", "fallback"}

ALLOWED_ACTIONS: dict[str, set[str]] = {
    "acknowledge": {"POINT", "HIGHLIGHT", "SPEAK"},
    "mark": {"POINT", "CIRCLE", "HIGHLIGHT", "SPEAK", "ASK", "WAIT"},
    "clarify": {"POINT", "HIGHLIGHT", "SPEAK", "ASK", "WAIT"},
    "diagnose": {"POINT", "CIRCLE", "HIGHLIGHT", "SPEAK", "ASK", "WAIT"},
    "hint": {"POINT", "HIGHLIGHT", "WRITE", "EQUATION", "SPEAK", "ASK", "WAIT"},
    "example": {"WRITE", "EQUATION", "DRAW", "SPEAK", "ASK", "WAIT"},
    "return": {"RETURN_TO_ORIGINAL", "POINT", "SPEAK", "WAIT"},
    "assessment": {"WRITE", "EQUATION", "SPEAK", "WAIT"},
    "fallback": {"SPEAK", "WRITE"},
}

# Where content may be placed for each purpose that allows WRITE, EQUATION or DRAW.
ALLOWED_PLACEMENT: dict[str, str] = {
    "hint": "concept_note",
    "fallback": "concept_note",
    "example": "reserved_example",
    "assessment": "reserved_example",
}

TARGET_KINDS = {
    "POINT": {"line", "question_region"},
    "CIRCLE": {"line"},
    "HIGHLIGHT": {"line", "question_region"},
    "RETURN_TO_ORIGINAL": {"question_region"},
}


class ContractError(ValueError):
    def __init__(self, code: str, detail: str = "") -> None:
        super().__init__(f"{code}: {detail}" if detail else code)
        self.code = code
        self.detail = detail


@lru_cache(maxsize=None)
def _validator(name: str) -> Draft202012Validator:
    schema = json.loads((SCHEMA_DIR / name).read_text(encoding="utf-8"))
    Draft202012Validator.check_schema(schema)
    return Draft202012Validator(schema, format_checker=FormatChecker())


def check_schema(name: str, doc: Any) -> None:
    errors = sorted(_validator(name).iter_errors(doc), key=lambda e: list(e.path))
    if errors:
        first = errors[0]
        raise ContractError("schema", f"{'/'.join(map(str, first.path))}: {first.message}")


def _live(obj: Mapping[str, Any], revision: int) -> bool:
    return obj["created_rev"] <= revision and obj.get("invalidated_rev") is None


def validate_envelope(event: Mapping[str, Any], ctx: Mapping[str, Any]) -> None:
    """ctx keys: page_id, page_revision, cancel_epoch, pack_sha256,
    objects {id: {kind, created_rev, invalidated_rev}},
    cards {id: {version, slots, params?}} where params, when present, maps every slot to its
    param types {name: "int" | "var" | "position"}; a card reference must then carry exactly
    those params with values of those types (code card_params)."""
    check_schema("lesson-event-2.1.schema.json", event)

    if event["page_id"] != ctx["page_id"] or event["page_revision"] != ctx["page_revision"]:
        raise ContractError("stale", "page or revision differs from the current page")
    if event["cancel_epoch"] != ctx["cancel_epoch"]:
        raise ContractError("epoch", "event belongs to a cancelled turn")
    if event["pack_sha256"] != ctx["pack_sha256"]:
        raise ContractError("pack", "server used a different content pack")

    actions = event["actions"]
    purpose = event["purpose"]
    revision = ctx["page_revision"]
    objects = ctx["objects"]
    cards = ctx["cards"]

    if [a["seq"] for a in actions] != list(range(1, len(actions) + 1)):
        raise ContractError("sequence", "seq must run 1..n with no gaps")
    starts = [a["start_ms"] for a in actions]
    if starts != sorted(starts):
        raise ContractError("timing", "start_ms must not decrease")

    asks = [i for i, a in enumerate(actions) if a["type"] == "ASK"]
    waits = [i for i, a in enumerate(actions) if a["type"] == "WAIT"]
    if len(asks) > 1 or len(waits) > 1:
        raise ContractError("wait_barrier", "at most one ASK and one WAIT per group")

    for i, a in enumerate(actions):
        kind = a["type"]
        if kind not in ALLOWED_ACTIONS[purpose]:
            raise ContractError("purpose_action", f"{kind} not allowed for purpose {purpose}")

        if "target_id" in a:
            obj = objects.get(a["target_id"])
            if obj is None:
                raise ContractError("unknown_target", a["target_id"])
            if not _live(obj, revision):
                raise ContractError("dead_target", a["target_id"])
            if obj["kind"] not in TARGET_KINDS[kind]:
                raise ContractError("target_kind", f"{kind} cannot target {obj['kind']}")

        if "region_id" in a:
            reg = objects.get(a["region_id"])
            if reg is None or reg["kind"] != "example_region" or not _live(reg, revision):
                raise ContractError("unknown_region", a["region_id"])

        if "placement" in a and a["placement"] != ALLOWED_PLACEMENT.get(purpose):
            raise ContractError("placement", f"{a['placement']} not allowed for purpose {purpose}")

        if "card" in a:
            ref = a["card"]
            card = cards.get(ref["id"])
            if card is None or card["version"] != ref["version"] or ref["slot"] not in card["slots"]:
                raise ContractError("unknown_card", f"{ref['id']} v{ref['version']} {ref['slot']}")
            if "params" in card:
                _check_card_params(ref, card["params"].get(ref["slot"], {}))

        if kind == "ASK":
            nxt = actions[i + 1] if i + 1 < len(actions) else None
            if nxt is None or nxt["type"] != "WAIT" or nxt["checkpoint_id"] != a["checkpoint_id"]:
                raise ContractError("ask_wait", "ASK must be followed by a WAIT with the same checkpoint")

        if kind == "WAIT" and i != len(actions) - 1:
            raise ContractError("wait_barrier", "WAIT must be the last action")

    if purpose not in TERMINAL_PURPOSES and actions[-1]["type"] != "WAIT":
        raise ContractError("group_end", f"a {purpose} group must end with WAIT")


_VAR = re.compile(r"^[a-z]$")


def _check_card_params(ref: Mapping[str, Any], spec: Mapping[str, str]) -> None:
    """A renderer given a missing param shows a raw placeholder, and an extra one is a channel
    the pack did not approve (D12). Same key set, and each value of its declared type."""
    params = ref["params"]
    slot = ref["slot"]
    if set(params) != set(spec):
        raise ContractError("card_params", f"{slot}: params {sorted(params)} but the pack declares {sorted(spec)}")
    for name, kind in spec.items():
        v = params[name]
        if kind in ("int", "position"):
            if not isinstance(v, int) or isinstance(v, bool):
                raise ContractError("card_params", f"{slot}.{name} must be an integer")
        elif kind == "var":
            if not isinstance(v, str) or not _VAR.match(v):
                raise ContractError("card_params", f"{slot}.{name} must be one lower case letter")
        else:
            raise ContractError("card_params", f"{slot}.{name} has unknown type {kind}")


def validate_turn_response(body: Mapping[str, Any], ctx: Mapping[str, Any] | None = None) -> None:
    """The turn route's 200 body: {envelope, verdict?}. The verdict is checked by the
    turn-response schema; the envelope by validate_envelope when a context is given."""
    check_schema("turn-response-2.1.schema.json", body)
    if ctx is not None:
        validate_envelope(body["envelope"], ctx)


def validate_stroke(stroke: Mapping[str, Any]) -> None:
    check_schema("ink-stroke-2.1.schema.json", stroke)
    w, h = stroke["page_size"]["width"], stroke["page_size"]["height"]
    last_t = -1
    for p in stroke["points"]:
        if p["x"] > w or p["y"] > h:
            raise ContractError("out_of_page", f"point ({p['x']}, {p['y']}) outside {w} x {h}")
        if p["t_ms"] < last_t:
            raise ContractError("time_order", "t_ms decreased within a stroke")
        last_t = p["t_ms"]


def validate_evidence(event: Mapping[str, Any], earlier_event_ids: set[str]) -> None:
    check_schema("learning-evidence-2.1.schema.json", event)
    ref = event["correction_of"]
    if ref is not None:
        if ref == event["event_id"]:
            raise ContractError("self_correction", "an event cannot correct itself")
        if ref not in earlier_event_ids:
            raise ContractError("unknown_correction", ref)


def validate_turn_request(req: Mapping[str, Any], live_object_ids: set[str]) -> None:
    check_schema("turn-request-2.1.schema.json", req)
    crop = req["crop"]
    if crop is not None:
        for label, oid in crop["labels"].items():
            if oid not in live_object_ids:
                raise ContractError("dead_target", f"{label} -> {oid}")
    if req["question"]["object_id"] not in live_object_ids:
        raise ContractError("dead_target", req["question"]["object_id"])
    for reg in req["offered_regions"]:
        if reg["id"] not in live_object_ids:
            raise ContractError("unknown_region", reg["id"])
