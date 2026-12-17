"""`--verify` must adopt a tool it has proved usable, or the TUI keeps calling it missing.

Marker enforcement is all-or-nothing PER BOX -- `tui/app.py:_detect_tools` says it in as
many words: "once any marker exists, a tool needs both a marker and its probe". But markers
are written PER TOOL INSTALL. So on a box whose tools predate markers, the first new install
flips enforcement on and silently orphans every older one: `install --verify` reports them
usable while the TUI reports them missing, and nothing reconciles the two.

Measured across four machines on 2026-12-17. The only box whose TUI was correct was the one
with no markers at all; on another, our own single-tool RFD4 repair had written the first
marker that morning and made eight working tools invisible. Two tools' worth of state was
never the question -- the install was fine, the bookkeeping was not.

`adopt_tool_mark` is the reconciliation: `--verify` already runs each tool's real probe, so
where that probe passes and no marker exists, the marker is written. **It is opt-in, behind
`--adopt`, and that is not timidity:** `tests/test_installer_verify_is_read_only.py` pins a hard
invariant that `--verify` creates nothing, which exists because `--verify` once downloaded and
installed an ~80 MB Miniforge before it looked at the flag. Writing a marker is a small mutation
but it is still a mutation, so a plain `--verify` only REPORTS an unmarked-but-usable tool and
names the remedy. What is pinned here:

* the commit field reads `unknown`, which is the TRUTH and not a placeholder -- an adopted
  install was not built by this run. `tool_marker_is_stale` already answers "not stale" for
  an unknowable commit, which is the conservative answer: claiming HEAD would hide a genuinely
  stale build, and claiming a difference would re-install ~4 GB of AF2 weights on no evidence;
* Protenix is refused, because its marker also carries the licence text that was shown and the
  time it was accepted, and `--verify` cannot manufacture an acceptance nobody gave;
* an existing marker is never overwritten -- adoption must not relabel a real install
  `unknown` and so erase the staleness signal the previous test file pins;
* the call site, not only the function (a helper nothing calls is a green no-op), and that the
  call site is gated on `ADOPT_MARKS`, so a plain `--verify` keeps writing nothing;
* that a plain `--verify` still SAYS so, naming `--verify --adopt` — the whole defect was state
  that two readers disagreed about silently, and a silent correct audit would repeat it;
* and that BOTH the adoption and the notice are gated on this box already holding a marker. On a
  box with none, enforcement is off, every unmarked env is still reported installed, and there is
  nothing to reconcile — so the notice would be a false alarm, and `--adopt --tool mosaic` there
  would write the FIRST marker and orphan every other install. That is the defect itself, produced
  by its own fix; it was caught by `test_verify_without_conda_fails_only_the_conda_backed_tools`,
  whose sandbox has no markers.
"""

from __future__ import annotations

import sys
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from tests.shell_helpers import INSTALLERS, extract_functions, run_bash

_HELPERS = ("adopt_tool_mark", "is_tool_marked", "any_tool_marked", "marker_recorded_sha", "tool_marker_is_stale")


def _prog(script: Path, body: str) -> str:
    return "\n".join(
        [
            "set -u",
            extract_functions(script, *_HELPERS),
            'current_repo_sha() { printf "%s" abc1234; }',
            'INSTALL_STATE_DIR="$PWD/.install_state"',
            body,
        ]
    )


@pytest.mark.parametrize("platform", sorted(INSTALLERS))
def test_an_unmarked_tool_gets_a_marker(platform, tmp_path):
    r = run_bash(
        _prog(INSTALLERS[platform], "adopt_tool_mark bindcraft && is_tool_marked bindcraft && echo ADOPTED"),
        {"PATH": "/usr/bin:/bin", "LC_ALL": "C"},
        tmp_path,
    )
    assert "ADOPTED" in r.stdout, r.stdout + r.stderr
    marker = (tmp_path / ".install_state" / "bindcraft").read_text()
    first, second = marker.splitlines()[:2]
    assert first.split("\t")[1] == "unknown", first
    assert "adopted by --verify" in second, second


@pytest.mark.parametrize("platform", sorted(INSTALLERS))
def test_an_adopted_tool_is_not_reported_stale(platform, tmp_path):
    """The commit is unknowable, so the honest answer is "cannot tell", i.e. not stale."""
    r = run_bash(
        _prog(
            INSTALLERS[platform],
            "adopt_tool_mark bindcraft\ntool_marker_is_stale bindcraft && echo STALE || echo NOT_STALE",
        ),
        {"PATH": "/usr/bin:/bin", "LC_ALL": "C"},
        tmp_path,
    )
    assert r.stdout.strip().endswith("NOT_STALE"), r.stdout + r.stderr


@pytest.mark.parametrize("platform", sorted(INSTALLERS))
def test_protenix_is_refused(platform, tmp_path):
    """Its marker records a licence acceptance that --verify has no way to obtain."""
    r = run_bash(
        _prog(
            INSTALLERS[platform], "adopt_tool_mark protenix && echo UNEXPECTED\nis_tool_marked protenix && echo MARKED"
        ),
        {"PATH": "/usr/bin:/bin", "LC_ALL": "C"},
        tmp_path,
    )
    assert "UNEXPECTED" not in r.stdout, r.stdout
    assert "MARKED" not in r.stdout, r.stdout
    assert not (tmp_path / ".install_state" / "protenix").exists()


@pytest.mark.parametrize("platform", sorted(INSTALLERS))
def test_adoption_never_overwrites_a_real_marker(platform, tmp_path):
    """The call site guards this with `! is_tool_marked`; prove the guard is what decides."""
    state = tmp_path / ".install_state"
    state.mkdir()
    (state / "bindcraft").write_text("2026-01-01T00:00:00+00:00\tdeadbee\n")
    r = run_bash(
        _prog(
            INSTALLERS[platform],
            "! is_tool_marked bindcraft && adopt_tool_mark bindcraft\ntool_marker_is_stale bindcraft && echo STILL_STALE",
        ),
        {"PATH": "/usr/bin:/bin", "LC_ALL": "C"},
        tmp_path,
    )
    assert "STILL_STALE" in r.stdout, r.stdout + r.stderr
    assert (state / "bindcraft").read_text().startswith("2026-01-01")


@pytest.mark.parametrize("platform", sorted(INSTALLERS))
def test_the_verify_arm_actually_calls_it(platform):
    """Mutation guard: the helper is worthless if verify_selected_tools does not reach it."""
    body = extract_functions(INSTALLERS[platform], "verify_selected_tools")
    assert 'adopt_tool_mark "${mkey}"' in body, (
        "verify_selected_tools no longer adopts the tools it proves usable, or no longer gates it on --adopt"
    )
    assert "NOT MARKED" in body, "an unmarked but usable tool is no longer reported at all"


@pytest.mark.parametrize("platform", sorted(INSTALLERS))
def test_adopt_is_a_real_flag_defaulting_to_off(platform):
    """A gate nothing can open is a disabled feature; a gate open by default breaks the
    read-only invariant. Both halves are the point."""
    text = INSTALLERS[platform].read_text()
    assert "ADOPT_MARKS=false" in text, "the flag no longer defaults to off"
    assert "        --adopt)\n            ADOPT_MARKS=true" in text, "--adopt is not parsed"
    assert "--adopt       With --verify" in text, "--adopt is undocumented in --help"


@pytest.mark.parametrize("platform", sorted(INSTALLERS))
def test_enforcement_is_off_until_a_marker_exists(platform, tmp_path):
    r = run_bash(
        _prog(
            INSTALLERS[platform],
            "any_tool_marked && echo ON || echo OFF\nadopt_tool_mark rfd3 >/dev/null\nany_tool_marked && echo ON || echo OFF",
        ),
        {"PATH": "/usr/bin:/bin", "LC_ALL": "C"},
        tmp_path,
    )
    assert r.stdout.split() == ["OFF", "ON"], r.stdout + r.stderr


@pytest.mark.parametrize("platform", sorted(INSTALLERS))
def test_adoption_and_the_notice_both_wait_for_enforcement(platform):
    """Mutation guard for the foot-gun: adopting ONE tool on a marker-free box would write the
    first marker and make every other install read as missing -- the defect, caused by the fix."""
    body = extract_functions(INSTALLERS[platform], "verify_selected_tools")
    assert 'ADOPT_MARKS}" == true ]] && any_tool_marked && ! is_tool_marked' in body, (
        "adoption no longer waits for enforcement to be on"
    )
    assert 'elif any_tool_marked && ! is_tool_marked "${mkey}"; then' in body, (
        "the unmarked-tool notice no longer waits for enforcement to be on"
    )
