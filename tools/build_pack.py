"""Build a content pack: lint source.json, write canonical pack.json, pack.sha256 and,
when a signing key is given, pack.sig.

  python3 -I tools/build_pack.py content/packs/algebra-linear-v1
  python3 -I tools/build_pack.py content/packs/algebra-linear-v1 --key ~/.keys/pack_signing.pem
  python3 -I tools/build_pack.py --new-key ~/.keys/pack_signing.pem   (prints the public key for the app)

Keep the private key out of the repo. The app embeds only the public key.
"""
from __future__ import annotations

import argparse
import base64
import hashlib
import json
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

from cryptography.hazmat.primitives import serialization  # noqa: E402
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey  # noqa: E402

from backend.app.content import canonical_bytes, lint, sign  # noqa: E402


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("pack_dir", nargs="?")
    ap.add_argument("--key")
    ap.add_argument("--new-key")
    args = ap.parse_args()

    if args.new_key:
        k = Ed25519PrivateKey.generate()
        Path(args.new_key).write_bytes(k.private_bytes(serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8,
                                                       serialization.NoEncryption()))
        pub = k.public_key().public_bytes(serialization.Encoding.Raw, serialization.PublicFormat.Raw)
        print("public key (base64, embed in the app):", base64.b64encode(pub).decode())
        return 0

    d = Path(args.pack_dir)
    doc = json.loads((d / "source.json").read_text(encoding="utf-8"))
    problems = lint(doc)
    if problems:
        print("\n".join(problems), file=sys.stderr)
        return 1
    raw = canonical_bytes(doc)
    (d / "pack.json").write_bytes(raw)
    sha = hashlib.sha256(raw).hexdigest()
    (d / "pack.sha256").write_text(sha + "\n")
    if args.key:
        key = serialization.load_pem_private_key(Path(args.key).read_bytes(), password=None)
        (d / "pack.sig").write_text(sign(raw, key) + "\n")
    print(f"built {d.name}: sha256 {sha}{' (signed)' if args.key else ' (unsigned)'}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
