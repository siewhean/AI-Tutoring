"""Curriculum and content pack (ARCHITECTURE 3.14): typed access to one signed pack.

The pack file itself is loaded and linted by content.Pack; this module gives every engine a
typed view of it (concept, error classes, reply labels, example families, held out review
items, cards with typed params), so no engine reads the raw JSON.
"""
from __future__ import annotations

from dataclasses import dataclass
from typing import Literal

from .content import Pack

ParamType = Literal["int", "var", "position"]


@dataclass(frozen=True)
class Concept:
    concept_id: str
    version: int
    prerequisites: tuple[str, ...]
    assessment_types: tuple[str, ...]
    curriculum_mappings: tuple[dict, ...]


@dataclass(frozen=True)
class ErrorClassSpec:
    name: str
    misconception: str | None
    probe: str | None
    simpler_probe: str | None
    hint: str | None
    probes_by_code: tuple[tuple[str, str], ...] = ()

    def probe_for(self, code: str | None) -> str | None:
        """The probe for this error, refined by the verifier's code when the pack has one."""
        return dict(self.probes_by_code).get(code, self.probe) if code else self.probe


@dataclass(frozen=True)
class ReviewBankItem:
    item_id: str                          # stable, e.g. "rb-001"
    version: int
    text: str                             # "4m + 9 = 37"; parsed by lint, never shown as free text
    slot: str                             # card slot that renders it, e.g. "review.item"
    params: dict


@dataclass(frozen=True)
class ExampleFamily:
    family_id: str
    a: tuple[int, int]
    b: tuple[int, int]
    solution: tuple[int, int]
    variables: tuple[str, ...]
    forms: tuple[str, ...] = ("a v + b = c",)


class CurriculumPack:
    def __init__(self, pack: Pack) -> None:
        self.pack = pack
        doc = pack.doc
        c = doc["concept"]
        self.concept = Concept(c["concept_id"], c["version"], tuple(c["prerequisites"]),
                               tuple(c["assessment_types"]), tuple(c["curriculum_mappings"]))
        self._errors = {name: ErrorClassSpec(name, spec.get("misconception"), spec.get("probe"),
                                             spec.get("simpler_probe"), spec.get("hint"),
                                             tuple(sorted(spec.get("probes_by_code", {}).items())))
                        for name, spec in doc["error_classes"].items()}
        self._bank = tuple(ReviewBankItem(i["item_id"], i["version"], i["text"], i["slot"], dict(i["params"]))
                           for i in doc.get("review_bank", []))

    @property
    def sha256(self) -> str:
        return self.pack.sha256

    @property
    def card_id(self) -> str:
        return self.pack.card_id

    def error_class(self, name: str) -> ErrorClassSpec:
        return self._errors.get(name) or ErrorClassSpec(name, None, None, None, None)

    def reply_labels(self) -> list[str]:
        return list(self.pack.doc["reply_labels"])

    def misconception_of_reply(self, label: str) -> str | None:
        return self.pack.doc["reply_labels"].get(label)

    def family(self, family_id: str = "distinct_integer_linear_equation") -> ExampleFamily:
        f = self.pack.doc["example_families"][family_id]
        return ExampleFamily(family_id, tuple(f["a"]), tuple(f["b"]), tuple(f["solution"]), tuple(f["variables"]),
                             tuple(f.get("forms", ["a v + b = c"])))

    def review_bank(self) -> tuple[ReviewBankItem, ...]:
        return self._bank

    def ref(self, slot: str, **params: int | str) -> dict:
        return self.pack.ref(slot, **params)

    def param_types(self, slot: str) -> dict[str, str]:
        return dict(self.pack.slot_params(self.card_id, slot))

    def has_slot(self, slot: str) -> bool:
        return slot in self.pack.doc["cards"][self.card_id]["slots"]

    def cards_ctx(self) -> dict:
        return self.pack.cards_ctx()

    def render(self, ref: dict) -> str:
        return self.pack.render(ref)
