"""Create single use reviewer invite codes. Only hashes are stored; print the codes once
and hand each to one reviewer.

  TUTOR_DATA_DIR=./var python3 -I backend/tools/issue_invites.py 5
"""
import os
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[2]))

from backend.app.store import Store  # noqa: E402

n = int(sys.argv[1]) if len(sys.argv) > 1 else 1
data = Path(os.environ.get("TUTOR_DATA_DIR", "./var"))
data.mkdir(parents=True, exist_ok=True)
for code in Store(data / "tutor.sqlite3").create_invites(n):
    print(code)
