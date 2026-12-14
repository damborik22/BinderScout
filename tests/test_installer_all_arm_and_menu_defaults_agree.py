"""`--tool all` and the interactive menu must not disagree about what a full install is.

A registry row is `DO_ flag | display name | install fn | MENU default | description`, and the
fourth field is ONLY the interactive menu's tick. `--tool all` sets its own flags in the `all)`
arm, so the two lists are written in different places and nothing tied them together.

They had drifted: SoluProt was ticked by `--tool all` -- whose own comment calls it "a first-class
part of the pipeline" -- while the menu left it unticked, so an operator who ran `binderscout
install` and accepted the defaults got a pipeline that silently lacks the `soluprot_score` column
the report documents. Flipped 2026-12-14 on the owner's instruction.

The remaining disagreements are REAL and are not fixed here, because each costs a GPU-class
install and the owner has not asked for them to be ticked by default -- they are listed below
with the reason, so the claim is visible rather than implicit. What this test prevents is a NEW
tool joining `all)` with the menu quietly leaving it out.

Derived from each installer's own `all)` arm, never from a list restated here: the two platforms
ship different `all` sets (RFD3, BindCraft 2, Proteina-Complexa and Protein-Hunter are opt-in on
aarch64), so a hand-written expectation would be wrong on one of them.
"""

from __future__ import annotations

import re
import sys
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from tests.shell_helpers import INSTALLERS

# Tools that `--tool all` installs while the MENU deliberately leaves them unticked, with the
# reason. Each is a heavyweight install an operator should opt into, not a drift to fix silently.
_ALL_BUT_NOT_TICKED = {
    "DO_PXDESIGN": "a full Protenix stack with post-install site-packages patches",
    "DO_PROTEINA_COMPLEXA": "an NVIDIA flow-matching uv venv that also source-builds cpdb-protein",
    "DO_PROTEIN_HUNTER": "a vendored Boltz-2 + Chai-1 stack with PyRosetta",
    "DO_BINDCRAFT2": "needs --bc2-source; `all` attempts it and skips it with a warning without one",
}


def _registry_defaults(text: str) -> dict[str, str]:
    block = text.split("TOOL_REGISTRY=(", 1)[1].split("\n)", 1)[0]
    out = {}
    for line in block.splitlines():
        m = re.search(r'"(DO_[A-Z0-9_]+)\|[^|]*\|[^|]*\|(true|false)\|', line)
        if m:
            out[m.group(1)] = m.group(2)
    return out


def _all_arm_flags(text: str) -> set[str]:
    """The DO_ flags the `all)` arm sets true -- read from the arm itself."""
    arm = text.split("                all)\n", 1)[1].split(";;", 1)[0]
    return set(re.findall(r"\b(DO_[A-Z0-9_]+)=true", arm))


@pytest.mark.parametrize("platform", sorted(INSTALLERS))
def test_the_two_lists_were_both_read(platform):
    """Guard the derivation itself: an empty parse would make every assertion below vacuous."""
    text = INSTALLERS[platform].read_text()
    assert len(_registry_defaults(text)) >= 12
    assert len(_all_arm_flags(text)) >= 8


@pytest.mark.parametrize("platform", sorted(INSTALLERS))
def test_soluprot_is_ticked_in_the_menu(platform):
    defaults = _registry_defaults(INSTALLERS[platform].read_text())
    assert defaults["DO_SOLUPROT"] == "true", (
        f"{INSTALLERS[platform].name} leaves SoluProt unticked in the interactive menu while "
        "--tool all installs it, so a default install ships a report without soluprot_score"
    )


@pytest.mark.parametrize("platform", sorted(INSTALLERS))
def test_every_other_all_tool_is_ticked_or_documented(platform):
    text = INSTALLERS[platform].read_text()
    defaults = _registry_defaults(text)
    missing = sorted(
        flag for flag in _all_arm_flags(text) if defaults.get(flag) == "false" and flag not in _ALL_BUT_NOT_TICKED
    )
    assert not missing, (
        f"{INSTALLERS[platform].name}: --tool all installs {missing} but the interactive menu "
        "leaves them unticked. Either tick them, or add them to _ALL_BUT_NOT_TICKED with the reason."
    )


@pytest.mark.parametrize("platform", sorted(INSTALLERS))
def test_the_exemptions_are_still_true_of_this_platform(platform):
    """An exemption that no longer describes anything is a stale claim, not a safety net."""
    text = INSTALLERS[platform].read_text()
    defaults = _registry_defaults(text)
    in_all = _all_arm_flags(text)
    for flag in _ALL_BUT_NOT_TICKED:
        if flag not in defaults:
            continue  # not a tool on this platform at all
        if flag in in_all:
            assert defaults[flag] == "false", (
                f"{flag} is now ticked in {INSTALLERS[platform].name}'s menu -- drop it from "
                "_ALL_BUT_NOT_TICKED, the exemption no longer applies"
            )
