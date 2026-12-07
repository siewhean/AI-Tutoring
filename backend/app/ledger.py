"""Disclosure ledger (ARCHITECTURE 3.11): durable, atomic, per token counters of what was
disclosed and what help was given, keyed by a question key ("q") or an answer key ("a").

No field holds an equation, a value of the answer or reply text. Final values judged for an
answer are stored only as keyed hashes.
"""
from __future__ import annotations

import json
from dataclasses import dataclass, field, fields
from typing import Callable, Literal, TypeVar

from .store import Store

T = TypeVar("T")
LedgerKey = tuple[Literal["q", "a"], str]
ASSISTANCE_KINDS = ("feedback", "hint", "recheck", "example")


@dataclass
class LedgerEntry:
    hints: int = 0
    assistance: dict[str, int] = field(default_factory=dict)   # feedback, hint, recheck, example
    examples: list[dict] = field(default_factory=list)          # {"a","b","c"} shown as examples
    transfers: list[dict] = field(default_factory=list)         # {"a","b","c"} issued as transfer items
    bare_checks: int = 0                                        # answer rows only
    final_keys: list[str] = field(default_factory=list)         # answer rows only, HMACs
    first_attempt: Literal["none", "correct", "incorrect"] = "none"
    transfer_state: Literal["none", "issued", "answered"] = "none"

    @property
    def assistance_total(self) -> int:
        return sum(self.assistance.values())

    def charge(self, kind: str) -> None:
        self.assistance[kind] = self.assistance.get(kind, 0) + 1

    def to_json(self) -> str:
        return json.dumps({f.name: getattr(self, f.name) for f in fields(self)}, sort_keys=True)

    @classmethod
    def from_json(cls, raw: str | None) -> "LedgerEntry":
        """Loads every document shape written so far. The 7 December shape had
        `assistance` as one integer, `verdicts` and `assessed`; they map onto the new fields."""
        if not raw:
            return cls()
        doc = json.loads(raw)
        known = {f.name for f in fields(cls)}
        e = cls(**{k: v for k, v in doc.items() if k in known and k != "assistance"})
        a = doc.get("assistance", {})
        e.assistance = {"legacy": a} if isinstance(a, int) and a else dict(a) if isinstance(a, dict) else {}
        if doc.get("assessed") and e.transfer_state == "none":
            e.transfer_state = "issued"
        return e


class DisclosureLedger:
    def __init__(self, store: Store) -> None:
        self.store = store

    @staticmethod
    def _fp(key: LedgerKey) -> str:
        kind, value = key
        if kind not in ("q", "a"):
            raise ValueError(kind)
        return f"{kind}:{value}"

    def read(self, token_hash: str, key: LedgerKey) -> LedgerEntry:
        return LedgerEntry.from_json(self.store.ledger_doc(token_hash, self._fp(key)))

    def update(self, token_hash: str, key: LedgerKey, fn: Callable[[LedgerEntry], T]) -> T:
        """Read, apply fn, write, in one transaction (D14)."""
        box: list = []

        def step(raw: str | None) -> str:
            e = LedgerEntry.from_json(raw)
            box.append(fn(e))
            return e.to_json()

        self.store.update_ledger(token_hash, self._fp(key), step)
        return box[0]
