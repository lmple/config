from __future__ import annotations

import bootstrap


def test_an_old_python_needs_a_newer_one() -> None:
    assert bootstrap.needs_newer_python((3, 9))
    assert not bootstrap.needs_newer_python((3, 11))
    assert not bootstrap.needs_newer_python((3, 13))
