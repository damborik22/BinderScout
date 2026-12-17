"""There is one answer to "where is conda?" (binderscout_paths.find_conda_base).

binderscout.py, tui/app.py and the configurator each carried their own candidate list.
With conda on PATH and CONDA_EXE exported but no checkout-local conda, `binderscout
evaluate` said "conda not found -- install the evaluator first" (wrong advice, and a
miss silently drops refold engines), while the configurator found it.
"""

from __future__ import annotations

import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import binderscout_paths as bp


def _fake_base(root: Path) -> Path:
    (root / "etc" / "profile.d").mkdir(parents=True)
    (root / "etc" / "profile.d" / "conda.sh").write_text("# conda\n")
    (root / "bin").mkdir()
    return root


def _env(tmp_path, **extra):
    return {"HOME": str(tmp_path / "home"), "PATH": "", **extra}


def test_a_conda_in_an_unusual_place_is_found_through_conda_exe(tmp_path, monkeypatch):
    base = _fake_base(tmp_path / "somewhere" / "odd")
    (base / "bin" / "conda").write_text("#!/bin/sh\n")
    monkeypatch.setenv("HOME", str(tmp_path / "home"))
    assert bp.find_conda_base(None, _env(tmp_path, CONDA_EXE=str(base / "bin" / "conda"))) == base


def test_an_activated_env_leads_back_to_its_base(tmp_path, monkeypatch):
    base = _fake_base(tmp_path / "odd")
    (base / "envs" / "x").mkdir(parents=True)
    monkeypatch.setenv("HOME", str(tmp_path / "home"))
    assert bp.find_conda_base(None, _env(tmp_path, CONDA_PREFIX=str(base / "envs" / "x"))) == base


def test_the_checkouts_own_standalone_conda_wins_over_the_system_one(tmp_path, monkeypatch):
    monkeypatch.setenv("HOME", str(tmp_path / "home"))
    repo = tmp_path / "my repo"  # a space on purpose
    local = _fake_base(repo / "conda")
    other = _fake_base(tmp_path / "odd")
    got = bp.find_conda_base(repo, _env(tmp_path, BINDERSCOUT_CONDA="", CONDA_PREFIX=str(other)))
    assert got == local


def test_the_explicit_override_beats_everything(tmp_path, monkeypatch):
    monkeypatch.setenv("HOME", str(tmp_path / "home"))
    repo = tmp_path / "r"
    _fake_base(repo / "conda")
    chosen = _fake_base(tmp_path / "chosen")
    assert bp.find_conda_base(repo, _env(tmp_path, BINDERSCOUT_CONDA=str(chosen))) == chosen


def test_a_directory_without_conda_sh_is_not_a_base(tmp_path, monkeypatch):
    monkeypatch.setenv("HOME", str(tmp_path / "home"))
    (tmp_path / "x" / "bin").mkdir(parents=True)
    assert not bp._is_base(tmp_path / "x")


def test_require_skips_a_base_that_lacks_the_named_file(tmp_path, monkeypatch):
    monkeypatch.setattr(bp, "_FIXED_SYSTEM_DIRS", ())
    shadow = _fake_base(tmp_path / "repo" / "conda")
    good = _fake_base(tmp_path / "good")
    (good / "bin" / "conda").write_text("#!/bin/sh\n")
    env = _env(tmp_path, CONDA_EXE=str(good / "bin" / "conda"))
    assert bp.find_conda_base(tmp_path / "repo", env) == shadow
    assert bp.find_conda_base(tmp_path / "repo", env, require="bin/conda") == good
    assert bp.find_conda_base(tmp_path / "repo", _env(tmp_path), require="bin/conda") is None


def test_the_home_candidates_come_from_the_passed_environ_not_the_process(tmp_path, monkeypatch):
    """`find_conda_base` takes an environ; the home lookup must read THAT, not os.environ.

    It built the `~/miniforge3`-style candidates from `Path.home()`, which resolves against the
    PROCESS environment however carefully a caller sanitised the dict it passed. No shipped caller
    passes an explicit environ, so nothing was broken in production -- but it made the function
    host-dependent, and it is why
    `test_require_skips_a_base_that_lacks_the_named_file` passed on a box whose conda lives in the
    checkout and FAILED on every box with a real `~/miniforge3` (measured on two machines
    2026-12-17). A test that only passes where the developer happens to work is not a test.
    """
    monkeypatch.setattr(bp, "_FIXED_SYSTEM_DIRS", ())
    process_home = tmp_path / "process_home"
    real = _fake_base(process_home / "miniforge3")
    (real / "bin" / "conda").write_text("#!/bin/sh\n")
    monkeypatch.setenv("HOME", str(process_home))  # what Path.home() would answer

    # The caller hands us a different home, which holds no conda at all.
    given = {"HOME": str(tmp_path / "given_home"), "PATH": ""}
    assert bp.find_conda_base(tmp_path / "repo", given, require="bin/conda") is None


def test_a_base_under_the_passed_homes_usual_names_is_still_found(tmp_path, monkeypatch):
    """The other direction: honouring the dict must not stop the home candidates working."""
    monkeypatch.setattr(bp, "_FIXED_SYSTEM_DIRS", ())
    monkeypatch.setenv("HOME", str(tmp_path / "irrelevant"))
    given_home = tmp_path / "given_home"
    base = _fake_base(given_home / "mambaforge")
    (base / "bin" / "conda").write_text("#!/bin/sh\n")
    env = {"HOME": str(given_home), "PATH": ""}
    assert bp.find_conda_base(tmp_path / "repo", env, require="bin/conda") == base
