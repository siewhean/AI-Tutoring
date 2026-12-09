from __future__ import annotations

from pathlib import Path

from backend.app.api import Config


def test_config_from_env_kill_switch_and_tutor_enabled(monkeypatch, tmp_path: Path) -> None:
    monkeypatch.setenv("TUTOR_FP_KEY", "k" * 32)
    monkeypatch.setenv("TUTOR_DATA_DIR", str(tmp_path))

    monkeypatch.delenv("TUTOR_ENABLED", raising=False)
    monkeypatch.delenv("TUTOR_KILL_SWITCH", raising=False)
    assert Config.from_env().tutor_enabled is True

    monkeypatch.setenv("TUTOR_KILL_SWITCH", "1")
    assert Config.from_env().tutor_enabled is False

    monkeypatch.setenv("TUTOR_KILL_SWITCH", "0")
    monkeypatch.setenv("TUTOR_ENABLED", "0")
    assert Config.from_env().tutor_enabled is False
