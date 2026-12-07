"""Both installers build USEARCH v12 from a PINNED upstream commit.

Upstream (rcedgar/usearch12) publishes rolling "daily_git" snapshots with no tags. The 2026-11-22 snapshot
added ``clustercirc.cpp`` and referenced it from the command table but not from its generated Makefile, so an
unpinned ``git clone --depth 1`` failed to link (``undefined reference to cmd_cluster_circ()``) and a clean
``--tool all`` install lost SoluProt. A moving HEAD can do that again at any time.
"""

import re
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parent.parent
INSTALLERS = ["install/install.sh", "install/install_aarch.sh"]


@pytest.mark.parametrize("rel", INSTALLERS)
def test_usearch12_is_cloned_then_checked_out_at_a_full_sha(rel):
    text = (ROOT / rel).read_text()
    m = re.search(r'^USEARCH12_COMMIT="([0-9a-f]{40})"$', text, re.M)
    assert m, f"{rel}: USEARCH12_COMMIT must be a full 40-hex sha"
    assert 'checkout --quiet "${USEARCH12_COMMIT}"' in text, f"{rel}: the pinned commit is never checked out"


@pytest.mark.parametrize("rel", INSTALLERS)
def test_no_unpinned_usearch12_clone_remains(rel):
    text = (ROOT / rel).read_text()
    assert not re.search(r'git clone --depth 1 "\$\{USEARCH12_REPO\}"', text), f"{rel}: unpinned shallow clone"


def test_both_installers_pin_the_same_commit():
    shas = {
        re.search(r'^USEARCH12_COMMIT="([0-9a-f]{40})"$', (ROOT / r).read_text(), re.M).group(1) for r in INSTALLERS
    }
    assert len(shas) == 1, shas
