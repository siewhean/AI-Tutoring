"""Perception: the only place a model is used, and only for closed answers.

A VisionProvider reads each labelled line of the crop and returns plain expression strings.
A ReplyClassifier maps a student's reply to one label from a fixed list. Both outputs are
checked here: a reading must parse in the restricted grammar, a label must be in the list.
No provider is wired in yet because the provider and its data terms are an open founder
decision; tests use the scripted fakes below.
"""
from __future__ import annotations

import base64
import json
import re
import urllib.error
import urllib.parse
import urllib.request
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


def _image_mime(image: bytes) -> str:
    if image.startswith(b"\x89PNG\r\n\x1a\n"):
        return "image/png"
    if image.startswith(b"\xff\xd8\xff"):
        return "image/jpeg"
    raise ProviderUnavailable("unsupported image format")


def _extract_json_object(raw: str) -> dict[str, str]:
    text = raw.strip()
    if text.startswith("```"):
        lines = text.splitlines()
        if len(lines) >= 3 and lines[-1].strip() == "```":
            text = "\n".join(lines[1:-1]).strip()
    try:
        parsed = json.loads(text)
    except ValueError as e:
        raise ProviderUnavailable("provider did not return a JSON object") from e
    if not isinstance(parsed, dict) or not all(isinstance(k, str) and isinstance(v, str) for k, v in parsed.items()):
        raise ProviderUnavailable("provider JSON must map string labels to strings")
    return {k: v.strip() for k, v in parsed.items()}


def _prompt_for_variant(labels: list[str], variant: int) -> str:
    keys = ", ".join(labels)
    if variant == 0:
        return (
            "Read each labelled handwritten algebra line from top to bottom in the image. "
            f"Return ONLY a JSON object with exact keys [{keys}] mapping each label to the "
            "plain ASCII equation exactly as written (digits, letters, +, -, =, (, )). "
            "Do not solve, simplify, or fix student mistakes."
        )
    return (
        "Perform an independent character-by-character visual audit of each labelled line "
        f"({keys}) in the image, checking every sign, coefficient, and digit from right to left. "
        "Preserve any student error verbatim in plain ASCII. Return ONLY a JSON object with those exact keys."
    )


def _chat_completions_url(base_url: str) -> str:
    parsed = urllib.parse.urlparse(base_url.strip())
    if parsed.scheme not in ("http", "https") or not parsed.netloc:
        raise ValueError("vision base_url must be http or https")
    clean = base_url.strip().rstrip("/")
    if clean.endswith("/chat/completions"):
        return clean
    if clean.endswith("/v1"):
        return f"{clean}/chat/completions"
    return f"{clean}/v1/chat/completions"


class OpenAICompatVisionProvider:
    """OpenAI-compatible VisionProvider for local VLMs (Ollama, MLX-VLM, vLLM) or hosted endpoints."""

    def __init__(
        self,
        base_url: str,
        model: str,
        *,
        second_model: str | None = None,
        api_key: str | None = None,
        cost_cents_per_call: float = 0.0,
    ) -> None:
        self.endpoint = _chat_completions_url(base_url)
        self.model = model
        self.second_model = second_model
        self.api_key = api_key
        self.model_version = f"{model}+{second_model}" if second_model and second_model != model else model
        self.cost_cents_per_call = float(cost_cents_per_call)

    def read_lines(self, image: bytes, labels: list[str], *, variant: int, timeout_s: float) -> dict[str, str]:
        mime = _image_mime(image)
        data_url = f"data:{mime};base64,{base64.b64encode(image).decode('ascii')}"
        chosen_model = self.second_model if (variant != 0 and self.second_model) else self.model
        payload = {
            "model": chosen_model,
            "temperature": 0,
            "max_tokens": 256,
            "response_format": {"type": "json_object"},
            "messages": [
                {
                    "role": "user",
                    "content": [
                        {"type": "text", "text": _prompt_for_variant(labels, variant)},
                        {"type": "image_url", "image_url": {"url": data_url}},
                    ],
                }
            ],
        }
        headers = {"Content-Type": "application/json"}
        if self.api_key:
            headers["Authorization"] = f"Bearer {self.api_key}"
        req = urllib.request.Request(
            self.endpoint,
            data=json.dumps(payload).encode("utf-8"),
            headers=headers,
            method="POST",
        )
        try:
            with urllib.request.urlopen(req, timeout=timeout_s) as resp:
                raw_body = resp.read().decode("utf-8")
        except (urllib.error.URLError, TimeoutError, OSError, UnicodeDecodeError) as e:
            raise ProviderUnavailable(f"vision request failed: {type(e).__name__}") from e
        try:
            body = json.loads(raw_body)
            content = body["choices"][0]["message"]["content"]
        except (ValueError, KeyError, IndexError, TypeError) as e:
            raise ProviderUnavailable("malformed chat completion response") from e
        if not isinstance(content, str):
            raise ProviderUnavailable("chat completion content is not a string")
        return _extract_json_object(content)
