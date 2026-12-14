"""Every directory an installer clones into the checkout must be gitignored.

This repo is MIT and several tools are not: BindCraft 2 is source-available and hosting-restricted,
TmProt is GPL-3.0. They are CLONED, never vendored, so staging one would redistribute someone
else's source under the wrong licence — and a plain `git add -A` is all it takes.

The gap is only reachable once a tool is actually installed into a checkout laid out this way,
which is why TmProt's went unnoticed: it became standard in `--tool all` on 2026-11-22 and was
first installed into such a checkout on 2026-12-14, where `git status` showed an untracked
`TmProt/` holding GPL-3.0 source. `BindCraft2/` already carried the same note, for the same reason
(157 source files).

So the check is derived, not listed: every `*_DIR="${BINDERSCOUT_DIR}/<name>"` an installer
defines is a directory it will create inside the repo, and each one has to be matched by
`.gitignore`. A new tool therefore cannot be added without its ignore rule.
"""

from __future__ import annotations

import re
import subprocess
import sys
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from tests.shell_helpers import INSTALLERS

REPO = Path(__file__).resolve().parents[1]

# Directories an installer names under the checkout that are NOT clones of foreign source, with
# why. Each is asserted below to still be what the exemption claims.
_NOT_A_CLONE = {
    "conda": "the local Miniforge prefix, created by this installer",
    "bin": "our own shortcuts, created by this installer",
    "weights": "downloaded model weights, not source",
    "runs": "generated experiment directories",
    "Evaluator": "ours, and tracked",
    "install": "ours, and tracked",
    ".install_state": "our own per-tool success markers",
    # Nothing creates this one. `rc-foundry` is pip-installed into a conda env, so RFD3 has no
    # clone directory at all; FOUNDRY_DIR survives only in an `rm -rf` on the uninstall path and
    # is not defined in install_aarch.sh. Asserted below rather than assumed.
    "Foundry": "never created -- only removed on uninstall; rc-foundry is a pip install",
}


def _checkout_dirs(script: Path) -> set[str]:
    """Directories the installer builds inside the checkout, read from its own *_DIR assignments."""
    pattern = re.compile(r'^[A-Z0-9_]+_DIR="\$\{BINDERSCOUT_DIR\}/([^/"$]+)', re.MULTILINE)
    return set(pattern.findall(script.read_text()))


@pytest.mark.parametrize("platform", sorted(INSTALLERS))
def test_every_cloned_checkout_directory_is_ignored(platform):
    missing = []
    for name in sorted(_checkout_dirs(INSTALLERS[platform])):
        if name in _NOT_A_CLONE:
            continue
        probe = REPO / name
        r = subprocess.run(
            ["git", "check-ignore", "-q", f"{name}/"],
            cwd=REPO,
            capture_output=True,
            check=False,
        )
        if r.returncode != 0:
            missing.append(f"{name}/ (exists on this box: {probe.exists()})")
    assert not missing, (
        f"{INSTALLERS[platform].name} clones these into the checkout and .gitignore does not "
        f"cover them, so `git add -A` would stage foreign source: {missing}"
    )


def test_the_exemptions_are_still_ours_rather_than_clones():
    """An exemption is a claim. `Evaluator/` and `install/` must still be tracked by this repo."""
    for name in ("Evaluator", "install"):
        r = subprocess.run(
            ["git", "ls-files", "--error-unmatch", f"{name}/"],
            cwd=REPO,
            capture_output=True,
            check=False,
        )
        assert r.returncode == 0, f"{name}/ is exempted as ours but this repo tracks nothing in it"


def test_the_foundry_directory_is_still_never_created():
    """The exemption's claim: FOUNDRY_DIR is only ever deleted. If something starts cloning
    into it, it needs an ignore rule like every other checkout."""
    text = INSTALLERS["x86"].read_text()
    uses = [ln.strip() for ln in text.splitlines() if "${FOUNDRY_DIR}" in ln]
    assert uses, "FOUNDRY_DIR vanished -- drop the exemption with it"
    for line in uses:
        assert "rm -rf" in line or line.startswith("[[ -d"), (
            f"FOUNDRY_DIR is no longer uninstall-only, so Foundry/ needs a .gitignore rule: {line}"
        )
    assert "FOUNDRY_DIR" not in INSTALLERS["aarch64"].read_text(), (
        "install_aarch.sh gained FOUNDRY_DIR -- re-check whether anything now creates it"
    )
