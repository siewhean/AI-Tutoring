# Hosted Backend Deployment Guide (`R02` / `A01`)

This backend is a single stateless-code FastAPI container with one SQLite database (`$TUTOR_DATA_DIR/tutor.sqlite3`). Because the iPad runs Apple Vision math OCR on-device (`ON_DEVICE_OCR=true`), the hosted container needs **no GPUs or ML weights**.

## Option A: Render (Blueprint)
1. Push `main` to GitHub and create a **Blueprint** in Render pointing to [render.yaml](file:///Users/Siew%20Hean/Documents/GitHub/AI-Tutoring/render.yaml).
2. Render builds [Dockerfile](file:///Users/Siew%20Hean/Documents/GitHub/AI-Tutoring/Dockerfile), mounts a persistent `/data` disk (`TUTOR_DATA_DIR=/data`), generates `TUTOR_FP_KEY`, and exposes an HTTPS URL such as `https://ai-learning-notebook-tutor.onrender.com`.

## Option B: Any Docker Host (Fly.io / Railway / VPS)
```bash
docker build -t ai-tutor-backend .
docker run -d --name ai-tutor \
  -p 8080:8080 \
  -v tutor_data:/data \
  -e TUTOR_DATA_DIR=/data \
  -e TUTOR_FP_KEY="$(python3 -c 'import secrets; print(secrets.token_hex(32))')" \
  ai-tutor-backend
```

## Verify Health
```bash
curl -fsS https://<your-host>/health
# {"ok":true,"tutor_enabled":true,"pack_sha256":"b2bd43f053b1f8da5f8da57b643ae1ab9f335b793cb41e1d6b0c26e0c7bb5912"}
```

## Reviewer Invites & Operations
Run inside the hosted shell (with `TUTOR_DATA_DIR=/data`):
- **Issue single-use reviewer invite codes:**
  `python3 -I backend/tools/issue_invites.py 5`
- **Revoke a compromised token:**
  `python3 -I backend/tools/revoke_token.py <token_or_prefix>`
- **Emergency kill switch:** Set `TUTOR_ENABLED=0` (or `TUTOR_KILL_SWITCH=1`) and restart/redeploy. `/turn` and `/sessions` disable immediately while the iPad notebook remains usable offline.
