"""Perception: the only place a model is used, and only for closed answers.

A VisionProvider reads each labelled line of the crop and returns plain expression strings.
A ReplyClassifier maps a student's reply to one label from a fixed list. Both outputs are
checked here: a reading must parse in the restricted grammar, a label must be in the list.
No provider is wired in yet because the provider and its data terms are an open founder
decision; tests use the scripted fakes below.
"""
from __future__ import annotations

import re
from dataclasses import dataclass
from typing import Protocol

from .algebra import AlgebraError, parse_equation

MAX_READING = 120
DEFAULT_TIMEOUT_S = 8.0


class ProviderUnavailable(RuntimeError):
    """No provider configured, provider error, or a malformed answer."""


class VisionProvider(Protocol):
    model_version: str
    cost_cents_per_call: float

    def read_lines(self, image: bytes, labels: list[str], *, variant: int, timeout_s: float) -> dict[str, str]: ...
    # variant 0 and 1 should differ (prompt wording or crop scale) so the two reads are less correlated


class ReplyClassifier(Protocol):
    model_version: str
    cost_cents_per_call: float

    def classify(self, text: str, labels: list[str]) -> str: ...


class NotConfigured:
    model_version = "none"
    cost_cents_per_call = 0.0

    def read_lines(self, image: bytes, labels: list[str], **_: object) -> dict[str, str]:
        raise ProviderUnavailable("no vision provider is configured")

    def classify(self, text: str, labels: list[str]) -> str:
        raise ProviderUnavailable("no reply classifier is configured")


@dataclass(frozen=True)
class LineReading:
    label: str
    candidates: tuple[str, ...]   # distinct readings, each already normalised by the parser
    text: str | None              # the agreed reading, or None when the student must confirm
    confidence: str               # high, medium, low
    problem: str | None = None    # set when both reads agree but the line is outside the grammar


def _checked(answer: object, labels: list[str]) -> dict[str, str]:
    if not isinstance(answer, dict) or set(answer) != set(labels):
        raise ProviderUnavailable("provider answer does not match the labels")
    out = {}
    for k, v in answer.items():
        if not isinstance(v, str) or len(v) > MAX_READING:
            raise ProviderUnavailable("provider reading is not a short string")
        out[k] = v
    return out


def _call(fn, *args, **kw):
    """A provider call: a timeout or any provider exception becomes ProviderUnavailable, so the
    turn answers `offline` and never guesses (D04, D19)."""
    try:
        return fn(*args, **kw)
    except ProviderUnavailable:
        raise
    except Exception as e:  # noqa: BLE001 - every provider failure is the same outcome
        raise ProviderUnavailable(f"provider call failed: {type(e).__name__}") from e


def read_twice(provider: VisionProvider, image: bytes, labels: list[str],
               timeout_s: float = DEFAULT_TIMEOUT_S) -> list[LineReading]:
    """Two independent reads per label. High: the normalised strings agree. Medium: they
    differ in writing but mean the same equation. Low: they disagree or do not parse,
    and the student is asked to confirm."""
    first = _checked(_call(provider.read_lines, image, labels, variant=0, timeout_s=timeout_s), labels)
    second = _checked(_call(provider.read_lines, image, labels, variant=1, timeout_s=timeout_s), labels)
    out = []
    for label in labels:
        parsed, codes = [], []
        for raw in (first[label], second[label]):
            try:
                parsed.append(parse_equation(raw))
                codes.append(None)
            except AlgebraError as e:
                parsed.append(None)
                codes.append(e.code)
        texts = tuple(dict.fromkeys(p.text for p in parsed if p is not None))
        if parsed[0] is not None and parsed[1] is not None:
            if parsed[0].text == parsed[1].text:
                out.append(LineReading(label, texts, parsed[0].text, "high"))
                continue
            if (parsed[0].lhs, parsed[0].rhs) == (parsed[1].lhs, parsed[1].rhs):
                out.append(LineReading(label, texts, parsed[0].text, "medium"))
                continue
        same_raw = "".join(first[label].split()) == "".join(second[label].split())
        if same_raw and codes[0] in ("nonlinear", "unsupported"):
            out.append(LineReading(label, texts, None, "high", problem=codes[0]))
            continue
        out.append(LineReading(label, texts, None, "low"))
    return out


# ------------------------------------------------------------------ replies
# asks_for_answer needs a request phrase together with what is requested (D16): "answer" or
# "solution" alone no longer match, so "I moved the 7 so the answer is on one side" is about
# moving a term, and "can you give me a hint?" is a request for help, not for the answer.
_REQUEST = ("tell me", "give me", "what is", "what's", "whats", "what does", "say the", "show me",
            "solve it for me", "do it for me", "just tell")
_TARGET = ("answer", "solution", " x ", " x?", "x equal", "result", "value of x", "what x is")
_UNSURE = ("don't know", "dont know", "do not know", "not sure", "no idea", "no clue", "i'm lost", "confused")
_KEYWORDS: list[tuple[str, tuple[str, ...]]] = [
    ("slip", ("typo", "oops", "careless", "misread", "wrote it wrong", "slip", "silly mistake", "made a mistake",
              "just a mistake", "by mistake", "miscopied")),
    ("keeps_sign_when_moving", ("other side", "move", "moved", "bring", "brought", "carry", "same sign", "plus",
                                "added", "add it", "shifted", "shift", "bring over", "brought over", "adding",
                                "added it")),
    ("one_side_only", ("one side", "only the left", "only the right", "just the left", "just the right",
                       "left side only", "right side only", "forgot the other", "didn't change the other")),
    ("inverse_confusion", ("times", "multiply", "minus the", "subtract the 3", "take away", "divided", "divide it",
                           "multiplied", "subtracted")),
]


class KeywordClassifier:
    """Deterministic baseline used when no model is configured, and as the comparison
    point for any model. It is deliberately simple; unclear replies fall to 'unclear'.
    backend/eval/cases/replies.json is its frozen reply set."""
    model_version = "keyword-0.2"
    cost_cents_per_call = 0.0

    def classify(self, text: str, labels: list[str]) -> str:
        t = " " + re.sub(r"\s+", " ", text.lower()) + " "
        if "asks_for_answer" in labels and any(r in t for r in _REQUEST) and any(w in t for w in _TARGET):
            return "asks_for_answer"
        if any(u in t for u in _UNSURE):
            return "unclear"
        for label, words in _KEYWORDS:
            if label in labels and any(w in t for w in words):
                return label
        return "unclear"


def classify_reply(classifier: ReplyClassifier, text: str, labels: list[str]) -> str:
    label = _call(classifier.classify, text, labels)
    if label not in labels and label != "unclear":
        raise ProviderUnavailable("classifier answered outside the label list")
    return label
