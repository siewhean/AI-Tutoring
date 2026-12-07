"""Content packs: every word a student sees or hears comes from here.

The server only ever sends card references (id, version, slot, params). The client holds
the same pack and renders the text. pack_sha256 binds the two; an Ed25519 signature lets
the app refuse a pack that did not come from the build script.
"""
from __future__ import annotations

import base64
import hashlib
import json
import re
from dataclasses import dataclass
from pathlib import Path
from typing import Any

from cryptography.exceptions import InvalidSignature
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey, Ed25519PublicKey

from .algebra import AlgebraError, parse_equation
from .vault import SolutionVault

PLACEHOLDER = re.compile(r"\{([a-z][a-z0-9_]*)\}")
PARAM_TYPES = ("int", "var", "position")
# A position param names a place on the page ("line 2"), never a quantity, so the gate exempts
# it by type (D17). Only these slots may have one.
POSITION_SLOTS = ("probe.", "hint.", "clarify.")


class PackError(ValueError):
    pass


def canonical_bytes(doc: dict) -> bytes:
    return json.dumps(doc, sort_keys=True, separators=(",", ":"), ensure_ascii=False).encode("utf-8")


def lint(doc: dict) -> list[str]:
    """Problems that would let a pack leak numbers or break rendering."""
    problems = []
    for card_id, card in doc["cards"].items():
        for slot, spec in card["slots"].items():
            text, params = spec["text"], spec["params"]
            if re.search(r"\d", text):
                problems.append(f"{card_id}:{slot} has a digit in its text; numbers must come from params")
            used = set(PLACEHOLDER.findall(text))
            for p in used - set(params):
                problems.append(f"{card_id}:{slot} uses {{{p}}} but does not declare it")
            for p, kind in params.items():
                if kind not in PARAM_TYPES:
                    problems.append(f"{card_id}:{slot} param {p} has unknown type {kind}")
                if kind == "position" and not slot.startswith(POSITION_SLOTS):
                    problems.append(f"{card_id}:{slot} param {p} is a position outside a probe, hint or clarify slot")
    for cls, spec in doc["error_classes"].items():
        names = [(f, spec.get(f)) for f in ("probe", "simpler_probe", "hint")]
        names += [(f"probes_by_code.{k}", v) for k, v in spec.get("probes_by_code", {}).items()]
        for field, name in names:
            if name is not None and not any(name in c["slots"] for c in doc["cards"].values()):
                problems.append(f"error class {cls} names missing {field} {name}")
    problems += _lint_review_bank(doc)
    return problems


def _lint_review_bank(doc: dict) -> list[str]:
    """Held out review items: each parses, is in the topic with one integer answer, differs
    from every other item, and renders through its slot with typed params."""
    problems: list[str] = []
    slots = {slot: spec for c in doc["cards"].values() for slot, spec in c["slots"].items()}
    seen: dict[tuple, str] = {}
    ids: set[str] = set()
    for item in doc.get("review_bank", []):
        iid = item.get("item_id", "?")
        if iid in ids:
            problems.append(f"review item {iid} repeats an item_id")
        ids.add(iid)
        try:
            eq = parse_equation(item["text"])
            vault = SolutionVault(eq, b"lint")
        except AlgebraError as e:
            problems.append(f"review item {iid} is outside the topic or does not parse: {e.code}")
            continue
        if not vault.answer_is_integer():
            problems.append(f"review item {iid} needs one integer answer")
        d = eq.lhs - eq.rhs
        key = (d.a, d.b) if d.a > 0 else (-d.a, -d.b)   # the question key's canonical form
        if key in seen:
            problems.append(f"review item {iid} duplicates {seen[key]}")
        seen.setdefault(key, iid)
        spec = slots.get(item.get("slot"))
        if spec is None:
            problems.append(f"review item {iid} names missing slot {item.get('slot')}")
            continue
        params = item.get("params", {})
        if set(params) != set(spec["params"]):
            problems.append(f"review item {iid} params do not match {item['slot']}")
            continue
        rendered = PLACEHOLDER.sub(lambda m: str(params[m.group(1)]), spec["text"])
        if not "".join(rendered.split()).endswith("".join(item["text"].split())):
            problems.append(f"review item {iid} does not render as its text through {item['slot']}")
    return problems


@dataclass(frozen=True)
class Pack:
    doc: dict
    sha256: str

    @classmethod
    def load(cls, path: Path, public_key: Ed25519PublicKey | None = None) -> "Pack":
        raw = path.read_bytes()
        doc = json.loads(raw)
        if canonical_bytes(doc) != raw:
            raise PackError("pack.json is not in canonical form; rebuild it with tools/build_pack.py")
        sha = hashlib.sha256(raw).hexdigest()
        if public_key is not None:
            sig_path = path.with_name("pack.sig")
            try:
                public_key.verify(base64.b64decode(sig_path.read_text()), raw)
            except (FileNotFoundError, InvalidSignature) as e:
                raise PackError(f"pack signature check failed: {e!r}") from e
        problems = lint(doc)
        if problems:
            raise PackError("; ".join(problems))
        return cls(doc, sha)

    @property
    def card_id(self) -> str:
        return self.doc["concept"]["concept_id"]

    def cards_ctx(self) -> dict[str, dict[str, Any]]:
        """The shape contracts.validate expects."""
        return {cid: {"version": c["version"], "slots": sorted(c["slots"]),
                      "params": {slot: dict(spec["params"]) for slot, spec in c["slots"].items()}}
                for cid, c in self.doc["cards"].items()}

    def slot_params(self, card_id: str, slot: str) -> dict[str, str]:
        return self.doc["cards"][card_id]["slots"][slot]["params"]

    def ref(self, slot: str, **params: Any) -> dict:
        """A card reference for this pack's concept card, with params checked against the slot."""
        card = self.doc["cards"][self.card_id]
        spec = card["slots"][slot]["params"]
        if set(params) != set(spec):
            raise PackError(f"{slot} needs params {sorted(spec)}, got {sorted(params)}")
        for k, v in params.items():
            if spec[k] in ("int", "position") and not (isinstance(v, int) and not isinstance(v, bool)):
                raise PackError(f"{slot}.{k} must be an integer")
            if spec[k] == "var" and not (isinstance(v, str) and re.fullmatch(r"[a-z]", v)):
                raise PackError(f"{slot}.{k} must be one lower case letter")
        return {"id": self.card_id, "version": card["version"], "slot": slot, "params": dict(params)}

    def render(self, ref: dict) -> str:
        """What the student would see. Used by the evaluation to scan for leaks."""
        text = self.doc["cards"][ref["id"]]["slots"][ref["slot"]]["text"]
        return PLACEHOLDER.sub(lambda m: str(ref["params"][m.group(1)]), text)


def sign(raw: bytes, private_key: Ed25519PrivateKey) -> str:
    return base64.b64encode(private_key.sign(raw)).decode()
