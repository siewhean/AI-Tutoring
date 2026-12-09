#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PACK_DIR="$ROOT/content/packs/algebra-linear-v1"
ASSET_DIR="$ROOT/apps/learning_app/assets/content"

: "${TUTOR_URL:?Set TUTOR_URL to your hosted HTTPS backend URL, e.g. https://tutor.example.com}"
: "${PACK_PUBLIC_KEY:?Set PACK_PUBLIC_KEY to the base64 Ed25519 public key}"
BUILD_NUMBER="${BUILD_NUMBER:-$(date +%Y%m%d%H)}"

if [[ "$TUTOR_URL" != https://* ]]; then
  echo "error: TUTOR_URL for TestFlight must use https:// (got: $TUTOR_URL)" >&2
  exit 1
fi

echo "==> Verifying bundled signed content pack..."
python3 - "$PACK_DIR" "$ASSET_DIR" "$PACK_PUBLIC_KEY" <<'PY'
import base64, hashlib, pathlib, sys
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PublicKey

pack_dir = pathlib.Path(sys.argv[1])
asset_dir = pathlib.Path(sys.argv[2])
pub = Ed25519PublicKey.from_public_bytes(base64.b64decode(sys.argv[3]))

raw = (asset_dir / "pack.json").read_bytes()
sig = base64.b64decode((asset_dir / "pack.sig").read_text(encoding="utf-8").strip())
sha = hashlib.sha256(raw).hexdigest()
expected_sha = (pack_dir / "pack.sha256").read_text(encoding="utf-8").strip()
if sha != expected_sha:
    raise SystemExit(f"pack.json sha256 mismatch: {sha} != {expected_sha}")
pub.verify(sig, raw)
print(f"verified signed asset pack sha256={sha}")
PY

echo "==> Building signed Release IPA (build $BUILD_NUMBER)..."
(
  cd "$ROOT/apps/learning_app"
  flutter build ipa --release \
    --build-number="$BUILD_NUMBER" \
    --dart-define="TUTOR_URL=$TUTOR_URL" \
    --dart-define="PACK_PUBLIC_KEY=$PACK_PUBLIC_KEY"
)

IPA_PATH="$(ls -1 "$ROOT"/apps/learning_app/build/ipa/*.ipa | head -n 1)"
echo ""
echo "Built TestFlight archive: $IPA_PATH"
echo "Upload via Apple Transporter or:"
echo "  xcrun altool --upload-app --type ios -f \"$IPA_PATH\" --apiKey <KEY_ID> --apiIssuer <ISSUER_ID>"
