"""HTTP API: the five routes of chapter 31, plus invite redemption.

Run locally:
  TUTOR_FP_KEY=$(python3 -c "import secrets; print(secrets.token_hex(32))") \\
  TUTOR_DATA_DIR=./var uvicorn backend.app.api:app --port 8080

Every route checks the token; every turn checks ownership, schema, epoch, idempotency,
caps and the kill switch before any model call. Logs hold codes and timings only.
"""
from __future__ import annotations

import base64
import binascii
import logging
import os
import time
import uuid
from dataclasses import dataclass, field
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

from fastapi import Depends, FastAPI, Header, Request
from fastapi.responses import JSONResponse

from .content import Pack
from .perception import NotConfigured, ReplyClassifier, VisionProvider
from .policy import Limits, Session, TurnError, Tutor
from .store import Store

log = logging.getLogger("tutor")
ROOT = Path(__file__).resolve().parents[2]
MAX_IMAGE_BYTES = 2_000_000
MAX_BODY_BYTES = 3_000_000


@dataclass
class Config:
    fp_key: bytes
    data_dir: Path
    pack_dir: Path = ROOT / "content" / "packs" / "algebra-linear-v1"
    tutor_enabled: bool = True
    turns_per_token_per_day: int = 300
    turns_global_per_day: int = 3000
    monthly_spend_cap_cents: float = 9000.0   # the plan's S$90 API line, in Singapore cents
    session_idle_seconds: int = 45 * 60
    limits: Limits = field(default_factory=Limits)

    @classmethod
    def from_env(cls) -> "Config":
        key = os.environ.get("TUTOR_FP_KEY")
        if not key or len(key) < 32:
            raise RuntimeError("TUTOR_FP_KEY must be set to a long random secret")
        return cls(
            fp_key=key.encode(),
            data_dir=Path(os.environ.get("TUTOR_DATA_DIR", "./var")),
            tutor_enabled=os.environ.get("TUTOR_ENABLED", "1") == "1",
            turns_per_token_per_day=int(os.environ.get("TUTOR_TURNS_PER_TOKEN_PER_DAY", "300")),
            turns_global_per_day=int(os.environ.get("TUTOR_TURNS_GLOBAL_PER_DAY", "3000")),
            monthly_spend_cap_cents=float(os.environ.get("TUTOR_MONTHLY_SPEND_CAP_CENTS", "9000")),
            session_idle_seconds=int(os.environ.get("TUTOR_SESSION_IDLE_SECONDS", str(45 * 60))),
        )


def _err(code: str, status: int, **extra: Any) -> JSONResponse:
    return JSONResponse({"error": code, **extra}, status_code=status)


def create_app(config: Config, vision: VisionProvider | None = None, replies: ReplyClassifier | None = None) -> FastAPI:
    config.data_dir.mkdir(parents=True, exist_ok=True)
    store = Store(config.data_dir / "tutor.sqlite3")
    pack = Pack.load(config.pack_dir / "pack.json")
    tutor = Tutor(pack, store, vision or NotConfigured(), replies, config.fp_key, config.limits)
    sessions: dict[str, Session] = {}
    app = FastAPI(title="AI Learning Notebook tutor", version="0.1.0", docs_url=None, redoc_url=None)
    app.state.store, app.state.sessions, app.state.config, app.state.pack = store, sessions, config, pack

    @app.middleware("http")
    async def limit_body(request: Request, call_next):
        length = request.headers.get("content-length")
        if length is not None and int(length) > MAX_BODY_BYTES:
            return _err("too_large", 413)
        started = time.perf_counter()
        response = await call_next(request)
        log.info("route=%s status=%s ms=%.0f", request.url.path.split("/")[-1] or "root", response.status_code,
                 (time.perf_counter() - started) * 1000)
        return response

    def auth(authorization: str | None = Header(default=None)) -> str:
        if not authorization or not authorization.startswith("Bearer "):
            raise _Forbidden()
        th = store.token_hash_if_valid(authorization[7:])
        if th is None:
            raise _Forbidden()
        return th

    class _Forbidden(Exception):
        pass

    @app.exception_handler(_Forbidden)
    async def forbidden(_: Request, __: _Forbidden):
        return _err("forbidden", 403)

    def live_session(session_id: str, token_hash: str) -> Session | JSONResponse:
        s = sessions.get(session_id)
        if s is None:
            return _err("expired", 410)
        if s.token_hash != token_hash:
            return _err("forbidden", 403)
        if time.time() - s.last_used > config.session_idle_seconds:
            sessions.pop(session_id, None)
            return _err("expired", 410)
        return s

    @app.get("/health")
    def health():
        return {"ok": True, "tutor_enabled": config.tutor_enabled, "pack_sha256": pack.sha256}

    @app.post("/v1/access/redeem")
    async def redeem(request: Request):
        body = await request.json()
        code, device = body.get("invite_code"), body.get("device_key_id")
        if not isinstance(code, str) or not isinstance(device, str) or not (8 <= len(device) <= 128):
            return _err("bad_request", 422)
        token = store.redeem(code, device)
        return {"token": token} if token else _err("forbidden", 403)

    @app.post("/v1/sessions")
    async def start(request: Request, token_hash: str = Depends(auth)):
        if not config.tutor_enabled:
            return _err("disabled", 503)
        body = await request.json()
        page_id = body.get("page_id")
        if not isinstance(page_id, str) or not (1 <= len(page_id) <= 128):
            return _err("bad_request", 422)
        if body.get("pack_sha256") != pack.sha256:
            return _err("pack", 409, server_pack_sha256=pack.sha256)
        sid = f"s-{uuid.uuid4().hex}"
        sessions[sid] = Session(sid, token_hash, page_id)
        return {"session_id": sid, "pack_sha256": pack.sha256, "idle_timeout_seconds": config.session_idle_seconds}

    @app.post("/v1/sessions/{session_id}/turn")
    async def turn(session_id: str, request: Request, token_hash: str = Depends(auth)):
        if not config.tutor_enabled:
            return _err("disabled", 503)
        s = live_session(session_id, token_hash)
        if isinstance(s, JSONResponse):
            return s
        body = await request.json()
        req = body.get("request") if isinstance(body, dict) else None
        if not isinstance(req, dict):
            return _err("bad_request", 422)
        image = None
        if body.get("image_base64") is not None:
            try:
                image = base64.b64decode(body["image_base64"], validate=True)
            except (binascii.Error, TypeError):
                return _err("bad_request", 422, detail="image is not base64")
            if len(image) > MAX_IMAGE_BYTES or not (image.startswith(b"\x89PNG\r\n\x1a\n") or image.startswith(b"\xff\xd8\xff")):
                return _err("bad_request", 422, detail="image must be a PNG or JPEG under 2 MB")
        now = datetime.now(timezone.utc)
        if not store.count_turn(token_hash, now.strftime("%Y-%m-%d"), config.turns_per_token_per_day,
                                config.turns_global_per_day):
            return _err("quota", 429)

        def spend(cents: float) -> None:
            if cents > 0 and not store.reserve_spend(now.strftime("%Y-%m"), cents, config.monthly_spend_cap_cents):
                raise TurnError("quota", 429, detail="monthly model budget reached")

        try:
            return tutor.turn(s, req, image, spend)
        except TurnError as e:
            log.info("turn_error code=%s", e.code)
            return _err(e.code, e.status, **e.extra)

    @app.post("/v1/sessions/{session_id}/cancel")
    async def cancel(session_id: str, request: Request, token_hash: str = Depends(auth)):
        s = live_session(session_id, token_hash)
        if isinstance(s, JSONResponse):
            return s
        body = await request.json()
        epoch = body.get("cancel_epoch")
        if not isinstance(epoch, int) or epoch < s.epoch:
            return _err("bad_request", 422)
        s.epoch, s.checkpoint, s.phase = epoch, None, "observe"
        return {"cancel_epoch": s.epoch}

    @app.delete("/v1/sessions/{session_id}")
    def delete(session_id: str, token_hash: str = Depends(auth)):
        s = sessions.get(session_id)
        if s is not None and s.token_hash == token_hash:
            sessions.pop(session_id, None)
        return {"deleted": True}

    return app


def _app_from_env() -> FastAPI:
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(name)s %(message)s")
    return create_app(Config.from_env())


app = _app_from_env() if os.environ.get("TUTOR_FP_KEY") else None
