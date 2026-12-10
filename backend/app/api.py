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
import hashlib
import json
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
from starlette.concurrency import run_in_threadpool

from .content import Pack
from .perception import NotConfigured, OpenAICompatVisionProvider, ReplyClassifier, VisionProvider
from .policy import Phase
from .tutor import Limits, Session, SpendBudget, TurnError, TurnRunner
from .store import Store

log = logging.getLogger("tutor")
ROOT = Path(__file__).resolve().parents[2]
MAX_IMAGE_BYTES = 2_000_000
MAX_BODY_BYTES = 3_000_000
IDEMPOTENCY_CACHE = 32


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
    sessions_per_token: int = 3
    ledger_retention_days: int = 90           # chapter 31: the disclosure ledger is short lived
    vision_url: str | None = None
    vision_model: str | None = None
    vision_model_b: str | None = None
    vision_api_key: str | None = None
    vision_cost_cents: float = 0.0
    provider_timeout_s: float = 8.0
    limits: Limits = field(default_factory=Limits)

    @classmethod
    def from_env(cls) -> "Config":
        key = os.environ.get("TUTOR_FP_KEY")
        if not key or len(key) < 32:
            raise RuntimeError("TUTOR_FP_KEY must be set to a long random secret")
        return cls(
            fp_key=key.encode(),
            data_dir=Path(os.environ.get("TUTOR_DATA_DIR", "./var")),
            tutor_enabled=(
                os.environ.get("TUTOR_ENABLED", "1") == "1"
                and os.environ.get("TUTOR_KILL_SWITCH", "0") != "1"
            ),
            turns_per_token_per_day=int(os.environ.get("TUTOR_TURNS_PER_TOKEN_PER_DAY", "300")),
            turns_global_per_day=int(os.environ.get("TUTOR_TURNS_GLOBAL_PER_DAY", "3000")),
            monthly_spend_cap_cents=float(os.environ.get("TUTOR_MONTHLY_SPEND_CAP_CENTS", "9000")),
            session_idle_seconds=int(os.environ.get("TUTOR_SESSION_IDLE_SECONDS", str(45 * 60))),
            ledger_retention_days=int(os.environ.get("TUTOR_LEDGER_RETENTION_DAYS", "90")),
            vision_url=os.environ.get("TUTOR_VISION_URL", "").strip() or None,
            vision_model=os.environ.get("TUTOR_VISION_MODEL", "").strip() or None,
            vision_model_b=os.environ.get("TUTOR_VISION_MODEL_B", "").strip() or None,
            vision_api_key=os.environ.get("TUTOR_VISION_API_KEY", "").strip() or None,
            vision_cost_cents=float(os.environ.get("TUTOR_VISION_COST_CENTS", "0")),
            provider_timeout_s=float(os.environ.get("TUTOR_PROVIDER_TIMEOUT_S", "8.0")),
        )


def _err(code: str, status: int, **extra: Any) -> JSONResponse:
    return JSONResponse({"error": code, **extra}, status_code=status)


class _BadRequest(Exception):
    pass


async def _json_object(request: Request) -> dict:
    """The body as a JSON object, or a typed 422 (D08): never a 500 for bad input."""
    try:
        body = json.loads(await request.body())
    except (ValueError, UnicodeDecodeError) as e:
        raise _BadRequest() from e
    if not isinstance(body, dict):
        raise _BadRequest()
    return body


def _request_digest(req: dict, image_b64: Any) -> str:
    canon = json.dumps({"request": req, "image_base64": image_b64}, sort_keys=True, separators=(",", ":"))
    return hashlib.sha256(canon.encode()).hexdigest()


def create_app(config: Config, vision: VisionProvider | None = None, replies: ReplyClassifier | None = None) -> FastAPI:
    config.data_dir.mkdir(parents=True, exist_ok=True)
    store = Store(config.data_dir / "tutor.sqlite3")
    pack = Pack.load(config.pack_dir / "pack.json")
    if vision is None and config.vision_url and config.vision_model:
        vision = OpenAICompatVisionProvider(
            config.vision_url,
            config.vision_model,
            second_model=config.vision_model_b,
            api_key=config.vision_api_key,
            cost_cents_per_call=config.vision_cost_cents,
        )
    tutor = TurnRunner(pack, store, vision or NotConfigured(), replies, config.fp_key, config.limits)
    tutor.provider_timeout_s = config.provider_timeout_s
    sessions: dict[str, Session] = {}
    app = FastAPI(title="AI Learning Notebook tutor", version="0.1.0", docs_url=None, redoc_url=None)
    app.state.store, app.state.sessions, app.state.config, app.state.pack = store, sessions, config, pack
    app.state.last_sweep = 0.0

    def sweep_if_due() -> None:
        """Retention sweep at start up and then at most once a day (D19)."""
        now = time.time()
        if now - app.state.last_sweep >= 86400:
            app.state.last_sweep = now
            counts = store.sweep(now, ledger_days=config.ledger_retention_days)
            log.info("sweep %s", " ".join(f"{k}={v}" for k, v in sorted(counts.items())))

    sweep_if_due()

    @app.middleware("http")
    async def limit_body(request: Request, call_next):
        length = request.headers.get("content-length")
        if length is not None:
            if not length.isdigit():
                return _err("bad_request", 400, detail="content-length is not a number")
            if int(length) > MAX_BODY_BYTES:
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

    @app.exception_handler(_BadRequest)
    async def bad_request(_: Request, __: _BadRequest):
        return _err("bad_request", 422, detail="the body must be a JSON object")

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
        body = await _json_object(request)
        code, device = body.get("invite_code"), body.get("device_key_id")
        if not isinstance(code, str) or not isinstance(device, str) or not (8 <= len(device) <= 128):
            return _err("bad_request", 422)
        token = store.redeem(code, device)
        return {"token": token} if token else _err("forbidden", 403)

    @app.post("/v1/sessions")
    async def start(request: Request, token_hash: str = Depends(auth)):
        if not config.tutor_enabled:
            return _err("disabled", 503)
        body = await _json_object(request)
        page_id = body.get("page_id")
        if not isinstance(page_id, str) or not (1 <= len(page_id) <= 128):
            return _err("bad_request", 422)
        if body.get("pack_sha256") != pack.sha256:
            return _err("pack", 409, server_pack_sha256=pack.sha256)
        sweep_if_due()
        # D13: sweep expired sessions on every start, and keep at most sessions_per_token live
        # sessions for one token (the least recently used is dropped).
        now = time.time()
        for old in [k for k, v in sessions.items() if now - v.last_used > config.session_idle_seconds]:
            sessions.pop(old, None)
        mine = sorted((v.last_used, k) for k, v in sessions.items() if v.token_hash == token_hash)
        for _, old in mine[: max(0, len(mine) - config.sessions_per_token + 1)]:
            sessions.pop(old, None)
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
        body = await _json_object(request)
        req = body.get("request")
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
        # One active turn per session (chapter 27): a second concurrent turn is refused, never queued.
        if not s.lock.acquire(blocking=False):
            return _err("busy", 409)
        try:
            return await _locked_turn(s, req, body, image, token_hash)
        finally:
            s.lock.release()

    async def _locked_turn(s: Session, req: dict, body: dict, image: bytes | None, token_hash: str):
        # Idempotent retries (D19): the same key and the same request get the cached answer and
        # are not counted again; the same key with a different request is refused.
        key = req.get("idempotency_key")
        digest = _request_digest(req, body.get("image_base64"))
        if isinstance(key, str) and key in s.idem:
            cached_digest, cached = s.idem[key]
            if cached_digest != digest:
                return _err("idempotency_mismatch", 422)
            return cached
        now = datetime.now(timezone.utc)
        if not store.count_turn(token_hash, now.strftime("%Y-%m-%d"), config.turns_per_token_per_day,
                                config.turns_global_per_day):
            return _err("quota", 429)

        month = now.strftime("%Y-%m")
        spend = SpendBudget(lambda c: store.reserve_spend(month, c, config.monthly_spend_cap_cents),
                            lambda c: store.release_spend(month, c))
        try:
            # A worker thread, so a slow provider never blocks other sessions (D04).
            result = await run_in_threadpool(tutor.turn, s, req, image, spend)
        except TurnError as e:
            log.info("turn_error code=%s", e.code)
            return _err(e.code, e.status, **e.extra)
        s.idem[key] = (digest, result)
        while len(s.idem) > IDEMPOTENCY_CACHE:
            s.idem.pop(next(iter(s.idem)))
        return result

    @app.post("/v1/sessions/{session_id}/cancel")
    async def cancel(session_id: str, request: Request, token_hash: str = Depends(auth)):
        s = live_session(session_id, token_hash)
        if isinstance(s, JSONResponse):
            return s
        body = await _json_object(request)
        epoch = body.get("cancel_epoch")
        if not isinstance(epoch, int) or isinstance(epoch, bool) or epoch < s.epoch:
            return _err("bad_request", 422)
        # Stop closes the open question and any open assessment item (its transfer state stays
        # "issued", so a later completion after help may get a new item within the budget).
        s.epoch, s.checkpoint, s.phase, s.open_ask = epoch, None, Phase.OBSERVE, None
        s.pending, s.assess_item = None, None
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
