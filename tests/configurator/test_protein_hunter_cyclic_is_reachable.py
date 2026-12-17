"""Protein-Hunter's cyclic-peptide mode must be reachable from a config.

``boltz_ph/design.py`` has had ``--cyclic`` ("Enable cyclic peptide design") since we
pinned it, but nothing in BinderScout could switch it on: the configurator never wrote
the flag, so the only way to run a cyclic arm was to hand-edit a generated script --
which then disagrees with its own ``settings.json`` and with ``config.json``, breaking
the reproducibility convention that every run records the parameters that produced it.

It matters for short binders specifically. A 16-30 aa helix pays a large folding-entropy
penalty on binding; cyclisation pre-organises it and is the main way to buy affinity
without buying residues.

Default stays OFF: ``--cyclic`` changes what the tool designs, so it is opt-in, and a
config that does not mention it must generate exactly what it generated before.
"""

from __future__ import annotations

import json
import re
import sys
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "configurator"))

from configurator import write_run_protein_hunter

REPO = Path(__file__).resolve().parents[2]
TEMPLATE = REPO / "binderscout_examples" / "run_protein_hunter.sh.template"

_SEQ = "AEELKKLAEELRRLAEKLGG"


def _cfg(tmp_path: Path, **over) -> dict:
    cfg = {
        "name": "cyc",
        "run_dir": str(tmp_path / "run"),
        "target_sequence": _SEQ,
        "chains": "A",
        "min_length": 16,
        "max_length": 30,
        "n_designs": 5,
    }
    cfg.update(over)
    return cfg


def _generate(tmp_path: Path, **over) -> str:
    out = tmp_path / "run_protein_hunter.sh"
    out.parent.mkdir(parents=True, exist_ok=True)
    write_run_protein_hunter(out, _cfg(tmp_path, **over))
    return out.read_text()


def _settings_block(script: str) -> dict:
    """The settings.json heredoc the generated script writes, as a dict."""
    body = re.search(r"<<SETTINGS_JSON_EOF\n(.*?)\nSETTINGS_JSON_EOF", script, re.S)
    assert body, "generated script writes no settings.json heredoc"
    text = body.group(1)
    # Shell expansions are not JSON; blank them out before parsing.
    text = re.sub(r'"\$[A-Za-z_][A-Za-z0-9_]*"', '""', text)
    text = re.sub(r"\$\{?#?[A-Za-z_][A-Za-z0-9_]*\}?", "0", text)
    text = re.sub(r'"\$\(.*?\)"', '""', text)
    return json.loads(text)


def test_cyclic_off_by_default(tmp_path: Path) -> None:
    script = _generate(tmp_path)
    assert "--cyclic" not in script


def test_cyclic_true_passes_the_flag(tmp_path: Path) -> None:
    script = _generate(tmp_path, protein_hunter_cyclic=True)
    assert "--cyclic" in script


def test_cyclic_false_passes_nothing(tmp_path: Path) -> None:
    """False is not 'the flag with a false value' -- argparse store_true takes no value."""
    script = _generate(tmp_path, protein_hunter_cyclic=False)
    assert "--cyclic" not in script


@pytest.mark.parametrize("cyclic", [True, False])
def test_settings_json_records_the_mode(tmp_path: Path, cyclic: bool) -> None:
    """settings.json answers 'what params produced these designs' -- cyclic is one."""
    script = _generate(tmp_path, protein_hunter_cyclic=cyclic)
    assert _settings_block(script)["design_params"]["cyclic"] is cyclic


def test_the_flag_is_not_glued_to_another_argument(tmp_path: Path) -> None:
    """A flag appended without its own separator silently corrupts its neighbour."""
    script = _generate(tmp_path, protein_hunter_cyclic=True)
    assert re.search(r"(?:^|\s)--cyclic(?:\s|\\|$)", script, re.M), "--cyclic must stand as its own token"


def test_the_template_documents_cyclic_too(tmp_path: Path) -> None:
    """The template is the hand-written reference the generator mirrors."""
    text = TEMPLATE.read_text()
    assert "{{CYCLIC_FLAG}}" in text, "template exposes no cyclic placeholder"
    assert "cyclic" in text.lower()
