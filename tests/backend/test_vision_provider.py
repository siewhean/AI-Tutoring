from __future__ import annotations

import base64
import json
import threading
import time
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Any

import pytest
from fastapi.testclient import TestClient

from backend.app.api import Config, create_app
from backend.app.perception import OpenAICompatVisionProvider, ProviderUnavailable, read_twice
from backend.tools.bench_vision import evaluate_cases

PNG_BYTES = b"\x89PNG\r\n\x1a\n" + b"\x00" * 32
JPEG_BYTES = b"\xff\xd8\xff\xe0" + b"\x00" * 32


class _FakeVisionServer:
    def __init__(self, handler_fn) -> None:
        self.calls: list[dict[str, Any]] = []
        server_ref = self

        class _Handler(BaseHTTPRequestHandler):
            def do_POST(self) -> None:  # noqa: N802
                length = int(self.headers.get("Content-Length", "0"))
                raw = self.rfile.read(length)
                payload = json.loads(raw.decode("utf-8"))
                server_ref.calls.append({
                    "path": self.path,
                    "auth": self.headers.get("Authorization"),
                    "payload": payload,
                })
                status, body = handler_fn(len(server_ref.calls) - 1, payload)
                encoded = json.dumps(body).encode("utf-8") if isinstance(body, dict) else str(body).encode("utf-8")
                self.send_response(status)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(encoded)))
                self.end_headers()
                self.wfile.write(encoded)

            def log_message(self, format: str, *args: object) -> None:  # noqa: A002
                return

        self._httpd = ThreadingHTTPServer(("127.0.0.1", 0), _Handler)
        self._thread = threading.Thread(target=self._httpd.serve_forever, daemon=True)
        self._thread.start()

    @property
    def base_url(self) -> str:
        host, port = self._httpd.server_address
        return f"http://{host}:{port}/v1"

    def close(self) -> None:
        self._httpd.shutdown()
        self._httpd.server_close()
        self._thread.join(timeout=2)


def _chat_ok(content: str) -> tuple[int, dict]:
    return 200, {"choices": [{"message": {"content": content}}]}


def test_read_twice_agrees_with_distinct_variant_prompts() -> None:
    srv = _FakeVisionServer(lambda idx, _: _chat_ok(json.dumps({"L1": "3x + 7 = 22", "L2": "3x = 15"})))
    try:
        provider = OpenAICompatVisionProvider(srv.base_url, "qwen2.5vl:7b", api_key="secret-key")
        readings = read_twice(provider, PNG_BYTES, ["L1", "L2"], timeout_s=2.0)
        assert [r.text for r in readings] == ["3x+7=22", "3x=15"]
        assert all(r.confidence == "high" for r in readings)
        assert len(srv.calls) == 2
        assert all(c["path"] == "/v1/chat/completions" for c in srv.calls)
        assert all(c["auth"] == "Bearer secret-key" for c in srv.calls)
        p0 = srv.calls[0]["payload"]["messages"][0]["content"][0]["text"]
        p1 = srv.calls[1]["payload"]["messages"][0]["content"][0]["text"]
        assert p0 != p1
        img0 = srv.calls[0]["payload"]["messages"][0]["content"][1]["image_url"]["url"]
        assert img0.startswith("data:image/png;base64,")
    finally:
        srv.close()


def test_second_model_used_for_variant_one() -> None:
    srv = _FakeVisionServer(lambda idx, _: _chat_ok(json.dumps({"L1": "3x + 7 = 22"})))
    try:
        provider = OpenAICompatVisionProvider(srv.base_url.removesuffix("/v1"), "m1", second_model="m2")
        assert provider.model_version == "m1+m2"
        read_twice(provider, PNG_BYTES, ["L1"], timeout_s=2.0)
        assert srv.calls[0]["payload"]["model"] == "m1"
        assert srv.calls[1]["payload"]["model"] == "m2"
        assert srv.calls[0]["auth"] is None
    finally:
        srv.close()


def test_jpeg_and_code_fenced_json_parsed() -> None:
    fenced = '```json\n{"L1": "2x = 10"}\n```'
    srv = _FakeVisionServer(lambda idx, _: _chat_ok(fenced))
    try:
        provider = OpenAICompatVisionProvider(srv.base_url, "qwen2.5vl:3b")
        readings = read_twice(provider, JPEG_BYTES, ["L1"], timeout_s=2.0)
        assert readings[0].text == "2x=10"
        img_url = srv.calls[0]["payload"]["messages"][0]["content"][1]["image_url"]["url"]
        assert img_url.startswith("data:image/jpeg;base64,")
    finally:
        srv.close()


def test_invalid_image_bytes_and_bad_url_scheme_rejected() -> None:
    with pytest.raises(ValueError):
        OpenAICompatVisionProvider("file:///etc/passwd", "m1")
    provider = OpenAICompatVisionProvider("http://127.0.0.1:9999/v1", "m1")
    with pytest.raises(ProviderUnavailable):
        provider.read_lines(b"not-an-image", ["L1"], variant=0, timeout_s=1.0)


def test_malformed_json_response_becomes_provider_unavailable() -> None:
    srv = _FakeVisionServer(lambda idx, _: _chat_ok("not json at all"))
    try:
        provider = OpenAICompatVisionProvider(srv.base_url, "qwen2.5vl:7b")
        with pytest.raises(ProviderUnavailable):
            provider.read_lines(PNG_BYTES, ["L1"], variant=0, timeout_s=2.0)
    finally:
        srv.close()


def _redeem_and_start(client: TestClient, store, pack_sha: str) -> tuple[str, str]:
    code = store.create_invites(1)[0]
    token = client.post("/v1/access/redeem", json={"invite_code": code, "device_key_id": "dev-12345678"}).json()["token"]
    sid = client.post(
        "/v1/sessions",
        headers={"Authorization": f"Bearer {token}"},
        json={"page_id": "p1", "pack_sha256": pack_sha},
    ).json()["session_id"]
    return token, sid


def _make_mark_request(sid: str, *, labels: dict[str, str], question_id: str) -> dict[str, Any]:
    return {
        "protocol_version": "2.1",
        "idempotency_key": str(uuid.uuid4()),
        "session_id": sid,
        "page_id": "p1",
        "page_revision": 11,
        "cancel_epoch": 0,
        "intent": "mark",
        "crop": {"image_ref": "inline", "scale": 2.0, "labels": labels},
        "question": {"object_id": question_id, "confirmed_text": None},
        "offered_regions": [{"id": "rgn-ex-1", "w": 300, "h": 200}],
        "checkpoint_reply": None,
    }


def test_disagreement_returns_clarify_and_gates_protected_numbers(tmp_path: Path) -> None:
    responses = [
        json.dumps({"L1": "3x + 7 = 22", "L2": "3x = 15", "L3": "x = 6"}),
        json.dumps({"L1": "3x + 7 = 22", "L2": "3x = 15", "L3": "x = 5"}),
    ]
    srv = _FakeVisionServer(lambda idx, _: _chat_ok(responses[idx % 2]))
    try:
        app = create_app(Config(
            fp_key=b"k" * 32,
            data_dir=tmp_path,
            vision_url=srv.base_url,
            vision_model="qwen2.5vl:7b",
            provider_timeout_s=2.0,
        ))
        client = TestClient(app)
        token, sid = _redeem_and_start(client, app.state.store, app.state.pack.sha256)
        req = _make_mark_request(sid, labels={"L1": "o1", "L2": "o2", "L3": "o3"}, question_id="qr-1")
        r = client.post(
            f"/v1/sessions/{sid}/turn",
            headers={"Authorization": f"Bearer {token}"},
            json={"request": req, "image_base64": base64.b64encode(PNG_BYTES).decode("ascii")},
        )
        assert r.status_code == 422
        body = r.json()
        assert body["error"] == "clarify"
        # Protected answer 5 must be stripped by filter_clarify (D01).
        assert body["lines"] == [{"label": "L3", "candidates": [], "problem": "unsure"}]
    finally:
        srv.close()


def test_timeout_and_http_error_return_offline_and_release_spend(tmp_path: Path) -> None:
    from datetime import datetime, timezone

    def slow_handler(idx: int, _: dict):
        time.sleep(0.3)
        return _chat_ok(json.dumps({"L1": "3x + 7 = 22"}))

    srv = _FakeVisionServer(slow_handler)
    try:
        app = create_app(Config(
            fp_key=b"k" * 32,
            data_dir=tmp_path,
            vision_url=srv.base_url,
            vision_model="qwen2.5vl:7b",
            vision_cost_cents=2.5,
            provider_timeout_s=0.05,
        ))
        client = TestClient(app)
        token, sid = _redeem_and_start(client, app.state.store, app.state.pack.sha256)
        req = _make_mark_request(sid, labels={"L1": "o1"}, question_id="qr-1")
        r = client.post(
            f"/v1/sessions/{sid}/turn",
            headers={"Authorization": f"Bearer {token}"},
            json={"request": req, "image_base64": base64.b64encode(PNG_BYTES).decode("ascii")},
        )
        assert r.status_code == 503
        assert r.json()["error"] == "offline"
        month = datetime.now(timezone.utc).strftime("%Y-%m")
        assert app.state.store.spent(month) == 0.0
    finally:
        srv.close()


def test_config_from_env_wires_vision_provider(monkeypatch: pytest.MonkeyPatch, tmp_path: Path) -> None:
    monkeypatch.setenv("TUTOR_FP_KEY", "k" * 32)
    monkeypatch.setenv("TUTOR_DATA_DIR", str(tmp_path))
    monkeypatch.delenv("TUTOR_VISION_URL", raising=False)
    monkeypatch.delenv("TUTOR_VISION_MODEL", raising=False)
    cfg_none = Config.from_env()
    assert cfg_none.vision_url is None
    assert cfg_none.vision_model is None

    monkeypatch.setenv("TUTOR_VISION_URL", "http://127.0.0.1:11434/v1")
    monkeypatch.setenv("TUTOR_VISION_MODEL", "qwen2.5vl:7b")
    monkeypatch.setenv("TUTOR_VISION_MODEL_B", "qwen2.5vl:3b")
    monkeypatch.setenv("TUTOR_PROVIDER_TIMEOUT_S", "12.5")
    cfg = Config.from_env()
    assert cfg.vision_url == "http://127.0.0.1:11434/v1"
    assert cfg.vision_model == "qwen2.5vl:7b"
    assert cfg.vision_model_b == "qwen2.5vl:3b"
    assert cfg.provider_timeout_s == 12.5


def test_bench_vision_evaluate_cases() -> None:
    scripted = [
        # Case 1: exact agreement
        json.dumps({"L1": "3x + 7 = 22", "L2": "3x = 15"}),
        json.dumps({"L1": "3x + 7 = 22", "L2": "3x = 15"}),
        # Case 2: disagreement -> clarify
        json.dumps({"L1": "2x = 10"}),
        json.dumps({"L1": "2x = 16"}),
        # Case 3: agreed on wrong equation -> wrong_agreed
        json.dumps({"L1": "4x = 12"}),
        json.dumps({"L1": "4x = 12"}),
    ]
    srv = _FakeVisionServer(lambda idx, _: _chat_ok(scripted[idx]))
    try:
        provider = OpenAICompatVisionProvider(srv.base_url, "qwen2.5vl:7b")
        cases = [
            {"name": "c1", "image_bytes": PNG_BYTES, "labels": ["L1", "L2"], "expected": {"L1": "3x + 7 = 22", "L2": "3x = 15"}},
            {"name": "c2", "image_bytes": PNG_BYTES, "labels": ["L1"], "expected": {"L1": "2x = 10"}},
            {"name": "c3", "image_bytes": PNG_BYTES, "labels": ["L1"], "expected": {"L1": "4x = 20"}},
        ]
        summary = evaluate_cases(provider, cases, timeout_s=2.0)
        assert summary["total"] == 3
        assert summary["exact_agreed"] == 1
        assert summary["clarify"] == 1
        assert summary["wrong_agreed"] == 1
        assert summary["errors"] == 0
    finally:
        srv.close()
