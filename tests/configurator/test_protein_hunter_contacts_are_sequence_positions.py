"""Protein-Hunter's ``--contact_residues`` are sequence positions, not author numbering.

Protein-Hunter is fed the target as a SEQUENCE (``--protein_seqs``), never as a
structure, so it has no author numbering to resolve against. Its contacts become a
Boltz-2 pocket constraint verbatim -- ``pipeline.py`` builds
``[[protein_chain_ids[i], int(res)]]`` and hands it to Boltz-2 as
``constraints: [{"pocket": {...}}]`` -- and Boltz-2 indexes a chain given as a
sequence from 1.

``cfg["hotspots"]`` is author numbering, because every other tool here is fed a
structure. Passing it through unconverted is wrong whenever the target's author
numbering does not start at 1, and it fails in the worst possible direction: a
hotspot numbered beyond the chain length is simply a residue that does not exist,
so the pocket constraint is silently wrong or out of range rather than refused.

Found 2026-12-17 generating a campaign whose target chain holds 141 residues
numbered 24-164. Six author-numbered hotspots were written straight into the run
script; the four above 141 are past the end of the chain.

The conversion already existed for the other sequence-fed tool:
``hotspots_to_epitope_idx`` returns 0-based indices into the target sequence and is
offset-safe (it locates the PDB-derived sequence inside ``target_sequence`` to
recover an N-terminal tag). Protein-Hunter needs the same answer, 1-based.
"""

from __future__ import annotations

import re
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "configurator"))

from configurator import hotspots_to_epitope_idx, write_run_protein_hunter

# A 10-residue chain A numbered 24-33: the same offset, in miniature.
_SEQ = "AEELKKLAEK"
_FIRST_RESNUM = 24


def _write_target_pdb(path: Path) -> None:
    three = {
        "A": "ALA",
        "E": "GLU",
        "G": "GLY",
        "K": "LYS",
        "L": "LEU",
    }
    lines = []
    for i, aa in enumerate(_SEQ):
        resnum = _FIRST_RESNUM + i
        lines.append(
            f"ATOM  {i + 1:5d}  CA  {three[aa]} A{resnum:4d}    "
            f"{i * 3.8:8.3f}{0.0:8.3f}{0.0:8.3f}  1.00  0.00           C"
        )
    path.write_text("\n".join(lines) + "\nEND\n")


def _cfg(tmp_path: Path) -> dict:
    pdb = tmp_path / "target.pdb"
    _write_target_pdb(pdb)
    return {
        "name": "contacts",
        "run_dir": str(tmp_path / "run"),
        "target_pdb": str(pdb),
        "target_sequence": _SEQ,
        "chains": "A",
        # Author numbering: first, middle and last residue of the chain.
        "hotspots": "24,28,33",
        "min_length": 16,
        "max_length": 30,
        "n_designs": 5,
    }


def _contact_args(script: str) -> list[str]:
    """Every value the generated script passes as --contact_residues."""
    return re.findall(r'--contact_residues\s+"([^"]*)"', script)


def _settings_contacts(script: str) -> list[str]:
    """What the per-run settings.json block records as contact_residues."""
    return re.findall(r'"contact_residues":\s*"([^"]*)"', script)


def test_contacts_are_one_based_sequence_positions(tmp_path: Path) -> None:
    cfg = _cfg(tmp_path)
    out = tmp_path / "run_protein_hunter.sh"
    out.parent.mkdir(parents=True, exist_ok=True)
    write_run_protein_hunter(out, cfg)
    script = out.read_text()

    # hotspots 24, 28, 33 on a chain numbered from 24 are sequence positions 1, 5, 10.
    assert _contact_args(script) == ["1,5,10"], (
        "Protein-Hunter must be passed 1-based sequence positions; got "
        f"{_contact_args(script)!r} for author-numbered hotspots 24,28,33 on a chain "
        "numbered 24-33."
    )


def test_no_contact_exceeds_the_chain_length(tmp_path: Path) -> None:
    """The failure that motivated this test: contacts past the end of the chain."""
    cfg = _cfg(tmp_path)
    out = tmp_path / "run_protein_hunter.sh"
    out.parent.mkdir(parents=True, exist_ok=True)
    write_run_protein_hunter(out, cfg)

    for group in _contact_args(out.read_text()):
        for res in filter(None, (r.strip() for r in group.split(","))):
            assert 1 <= int(res) <= len(_SEQ), (
                f"contact residue {res} is outside the {len(_SEQ)}-residue target chain -- Boltz-2 cannot resolve it"
            )


def test_settings_json_records_the_same_positions(tmp_path: Path) -> None:
    """settings.json is the reproducibility record; it must not disagree with the CLI."""
    cfg = _cfg(tmp_path)
    out = tmp_path / "run_protein_hunter.sh"
    out.parent.mkdir(parents=True, exist_ok=True)
    write_run_protein_hunter(out, cfg)
    script = out.read_text()

    assert _settings_contacts(script) == _contact_args(script)


def test_an_explicit_override_is_passed_through_unchanged(tmp_path: Path) -> None:
    """Someone who already converted by hand must not have it converted twice."""
    cfg = _cfg(tmp_path)
    cfg["protein_hunter_contact_residues"] = "2,6,9"
    out = tmp_path / "run_protein_hunter.sh"
    out.parent.mkdir(parents=True, exist_ok=True)
    write_run_protein_hunter(out, cfg)

    assert _contact_args(out.read_text()) == ["2,6,9"]


def test_no_hotspots_means_no_contact_flag(tmp_path: Path) -> None:
    cfg = _cfg(tmp_path)
    cfg["hotspots"] = ""
    out = tmp_path / "run_protein_hunter.sh"
    out.parent.mkdir(parents=True, exist_ok=True)
    write_run_protein_hunter(out, cfg)

    assert _contact_args(out.read_text()) == []


def test_agrees_with_the_converter_mosaic_already_uses(tmp_path: Path) -> None:
    """One conversion, two tools: PH's 1-based positions are Mosaic's 0-based +1."""
    cfg = _cfg(tmp_path)
    out = tmp_path / "run_protein_hunter.sh"
    out.parent.mkdir(parents=True, exist_ok=True)
    write_run_protein_hunter(out, cfg)

    expected = ",".join(str(i + 1) for i in (hotspots_to_epitope_idx(cfg) or []))
    assert _contact_args(out.read_text()) == [expected]
