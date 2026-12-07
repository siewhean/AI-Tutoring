"""Revoke reviewer tokens. The next request with a revoked token gets 403.

  TUTOR_DATA_DIR=./var python3 -I backend/tools/revoke_token.py --token <token>
  TUTOR_DATA_DIR=./var python3 -I backend/tools/revoke_token.py --device <device key ID>

Only hashes are stored, so a token is matched by its hash; nothing is printed but a count.
"""
import argparse
import os
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[2]))

from backend.app.store import Store, _h  # noqa: E402


def main() -> int:
    ap = argparse.ArgumentParser()
    group = ap.add_mutually_exclusive_group(required=True)
    group.add_argument("--token")
    group.add_argument("--device")
    args = ap.parse_args()
    data = Path(os.environ.get("TUTOR_DATA_DIR", "./var"))
    store = Store(data / "tutor.sqlite3")
    n = store.revoke(_h(args.token)) if args.token else store.revoke_device(args.device)
    print(f"revoked {n}")
    return 0 if n else 1


if __name__ == "__main__":
    raise SystemExit(main())
