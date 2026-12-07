"""Python must be as strict as the Dart validator on patterns and date-time."""
import pytest

from contracts.validate import (ContractError, _check_card_params, check_schema, ecma_pattern,
                                is_rfc3339_date_time)


@pytest.mark.parametrize("pattern, expected", [
    (r"^[a-z]$", r"^[a-z]\Z"),
    (r"^[A-Za-z0-9._:-]+$", r"^[A-Za-z0-9._:-]+\Z"),
    (r"^a\$b$", r"^a\$b\Z"),       # escaped $ is a literal
    (r"^[$]+$", r"^[$]+\Z"),       # $ inside a class is a literal
    (r"^a(b|c$)", r"^a(b|c\Z)"),
])
def test_ecma_pattern_anchors_dollar_at_true_end(pattern, expected):
    assert ecma_pattern(pattern) == expected


def test_var_param_rejects_trailing_newline():
    spec = {"v": "var"}
    _check_card_params({"slot": "s", "params": {"v": "y"}}, spec)
    for bad in ("y\n", "yy", "Y", ""):
        with pytest.raises(ContractError) as err:
            _check_card_params({"slot": "s", "params": {"v": bad}}, spec)
        assert err.value.code == "card_params"


@pytest.mark.parametrize("value", ["abc\n", "abc\r\n", "a b", "é", ""])
def test_ids_must_match_the_whole_string(value):
    doc = {"schema_version": "2.1", "stroke_id": value, "document_id": "d-1", "page_id": "p1",
           "page_size": {"width": 768, "height": 1024}, "layer": "student_ink", "author": "student",
           "brush_version": "pen-1", "width": 2.5, "color": "#1C1C1E", "tool": "stylus",
           "points": [{"x": 1, "y": 1, "t_ms": 0, "pressure": 0.5}], "parent_stroke_ids": []}
    with pytest.raises(ContractError) as err:
        check_schema("ink-stroke-2.1.schema.json", doc)
    assert err.value.code == "schema"


@pytest.mark.parametrize("value", [
    "2026-12-07T04:00:00Z", "2026-12-07t04:00:00z", "2026-12-07T04:00:00.5-05:30",
    "2024-02-29T00:00:00Z", "2000-02-29T00:00:00Z", "2026-12-31T23:59:60Z",
])
def test_date_time_accepts(value):
    assert is_rfc3339_date_time(value)


@pytest.mark.parametrize("value", [
    "2026-12-07", "2026-12-07T04:00:00", "2026-12-07 04:00:00Z", "2026-13-01T00:00:00Z",
    "2026-00-01T00:00:00Z", "2026-04-31T00:00:00Z", "1900-02-29T00:00:00Z", "2026-12-07T04:60:00Z",
    "2026-12-07T04:00:61Z", "2026-12-07T04:00:00+24:00", "2026-12-07T04:00:00Z\n",
    "٢026-12-07T04:00:00Z",  # a non-ASCII digit
])
def test_date_time_rejects(value):
    assert not is_rfc3339_date_time(value)
