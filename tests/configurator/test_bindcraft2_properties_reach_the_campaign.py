"""Every BindCraft 2 design property set in a config must reach campaign.json.

``configurator.py`` documents the split in as many words: the wizard prompts for
three properties, and "the other six (disulfide_staple, hard_target, large_complex,
mixed_topology, protease_stable, termini_together) are likewise --config only".
The loop that writes them iterated the wizard's three, so the other six were
accepted in a config, never written, and never complained about -- the silent-drop
shape this repo treats as a failure rather than a nuisance.

They are real BindCraft 2 settings, not invented names: ``BindCraft2/settings/property/``
holds one preset per name, and upstream's own ``examples/pdl1_disulfide.json`` passes
``"disulfide_staple": true`` as a top-level campaign key.

It bites hardest on short binders. A 16-30 aa helix pays a large folding-entropy
penalty on binding, and ``disulfide_staple`` is the most direct way to ask BindCraft 2
for a pre-organised one. A config requesting it produced an ordinary linear campaign
whose ``campaign.json`` looked correct.
"""

from __future__ import annotations

import json
import sys
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "configurator"))

from configurator import (
    _BINDCRAFT2_ALL_PROPERTIES,
    _BINDCRAFT2_PROPERTIES,
    known_cfg_keys,
    write_bindcraft2_campaign,
)

REPO = Path(__file__).resolve().parents[2]
PROPERTY_PRESETS = REPO / "BindCraft2" / "settings" / "property"

# The six the wizard does not prompt for; reachable only through --config.
CONFIG_ONLY = (
    "disulfide_staple",
    "hard_target",
    "large_complex",
    "mixed_topology",
    "protease_stable",
    "termini_together",
)


def _cfg(tmp_path: Path, **over) -> dict:
    pdb = tmp_path / "target.pdb"
    pdb.write_text("ATOM      1  CA  ALA A   1       0.000   0.000   0.000  1.00  0.00           C\nEND\n")
    cfg = {
        "name": "bc2",
        "run_dir": str(tmp_path / "run"),
        "target_pdb": str(pdb),
        "chains": "A",
        "hotspots": "1",
        "min_length": 16,
        "max_length": 30,
        "n_designs": 5,
    }
    cfg.update(over)
    return cfg


def _campaign(tmp_path: Path, **over) -> dict:
    out = tmp_path / "campaign.json"
    write_bindcraft2_campaign(out, _cfg(tmp_path, **over))
    return json.loads(out.read_text())


@pytest.mark.parametrize("prop", CONFIG_ONLY)
def test_config_only_properties_are_written(tmp_path: Path, prop: str) -> None:
    campaign = _campaign(tmp_path, **{f"bindcraft2_{prop}": True})
    assert campaign.get(prop) is True, f"bindcraft2_{prop} was set in the config but never reached campaign.json"


@pytest.mark.parametrize("prop", _BINDCRAFT2_PROPERTIES)
def test_wizard_properties_still_work(tmp_path: Path, prop: str) -> None:
    campaign = _campaign(tmp_path, **{f"bindcraft2_{prop}": True})
    assert campaign.get(prop) is True


def test_unset_properties_are_absent(tmp_path: Path) -> None:
    """Absent, not false: BindCraft 2 layers presets, and a false key is still a key."""
    campaign = _campaign(tmp_path)
    for prop in _BINDCRAFT2_ALL_PROPERTIES:
        assert prop not in campaign


def test_a_false_property_is_not_written(tmp_path: Path) -> None:
    campaign = _campaign(tmp_path, bindcraft2_disulfide_staple=False)
    assert "disulfide_staple" not in campaign


def test_several_properties_combine(tmp_path: Path) -> None:
    campaign = _campaign(
        tmp_path,
        bindcraft2_disulfide_staple=True,
        bindcraft2_protease_stable=True,
        bindcraft2_humanize=True,
    )
    assert campaign.get("disulfide_staple") is True
    assert campaign.get("protease_stable") is True
    assert campaign.get("humanize") is True


def test_the_wizard_set_is_a_subset_of_all(tmp_path: Path) -> None:
    assert set(_BINDCRAFT2_PROPERTIES) <= set(_BINDCRAFT2_ALL_PROPERTIES)
    assert set(CONFIG_ONLY) <= set(_BINDCRAFT2_ALL_PROPERTIES)


@pytest.mark.skipif(not PROPERTY_PRESETS.is_dir(), reason="BindCraft 2 is not installed here")
def test_every_name_matches_an_upstream_preset() -> None:
    """Guard against inventing a key BindCraft 2 does not read."""
    upstream = {p.stem for p in PROPERTY_PRESETS.glob("*.json")}
    assert set(_BINDCRAFT2_ALL_PROPERTIES) <= upstream, (
        f"not BindCraft 2 properties: {sorted(set(_BINDCRAFT2_ALL_PROPERTIES) - upstream)}"
    )


@pytest.mark.parametrize("prop", _BINDCRAFT2_ALL_PROPERTIES)
def test_each_property_key_is_accepted_by_the_config_guard(prop: str) -> None:
    """check_cfg_keys refuses keys this module does not read.

    known_cfg_keys() recovers them from the AST by finding literal cfg["x"] /
    cfg.get("x"). The property loop builds its keys with an f-string, so none of them
    is literal and the guard would reject a config that sets one -- turning a silent
    drop into a hard refusal, which is better but still wrong.
    """
    assert f"bindcraft2_{prop}" in known_cfg_keys()
