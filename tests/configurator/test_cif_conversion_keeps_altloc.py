"""Alternate conformers must survive CIF->PDB as altlocs, or they are silently duplicated.

``prepare_target_pdb`` already drops them: ``if line[16].strip() not in ("", "A")``.
That filter reads column 17 of a PDB line, and ``cif_to_pdb_atoms`` never wrote it --
it does not read ``_atom_site.label_alt_id`` at all. So every conformer of an
alternate-conformation residue came out as its own ATOM record with a BLANK altloc,
the filter saw nothing to drop, and the prepared target carried one extra copy of
each affected atom.

Nothing reports it. The residue count is right, the sequence is right, the file opens
in any viewer. What breaks is downstream code that counts atoms and residues
separately: RFD3 builds its token axis per residue and gathers ``ref_pos[is_ca]`` per
atom, so a target with 9 alternate-conformation residues failed with
``The size of tensor a (166) must match the size of tensor b (175)`` -- a constant
offset equal to the number of extra conformers, from a message naming neither.

Measured 2026-12-17 on a target chain of 141 residues that carried 150 CA atoms.
Alternate conformations are routine in crystal structures and cluster on long surface
side chains -- exactly the Arg and Lys that tend to be chosen as hotspots.

Fixing the converter is the whole fix: a PDB supplied directly already carries its
altloc column, so the existing filter has always handled that path.
"""

from __future__ import annotations

import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "configurator"))

from configurator import cif_to_pdb_atoms, prepare_target_pdb

# Three residues; the middle one (ARG 25) has A/B conformers for every atom.
_CIF = """data_test
loop_
_atom_site.group_PDB
_atom_site.id
_atom_site.label_atom_id
_atom_site.label_alt_id
_atom_site.label_comp_id
_atom_site.label_asym_id
_atom_site.label_seq_id
_atom_site.auth_seq_id
_atom_site.Cartn_x
_atom_site.Cartn_y
_atom_site.Cartn_z
ATOM 1  N  . ALA A 1 24 0.000 0.000 0.000
ATOM 2  CA . ALA A 1 24 1.500 0.000 0.000
ATOM 3  C  . ALA A 1 24 2.400 1.000 0.000
ATOM 4  N  A ARG A 2 25 3.800 0.000 0.000
ATOM 5  CA A ARG A 2 25 5.300 0.000 0.000
ATOM 6  C  A ARG A 2 25 6.200 1.000 0.000
ATOM 7  N  B ARG A 2 25 3.810 0.100 0.000
ATOM 8  CA B ARG A 2 25 5.310 0.100 0.000
ATOM 9  C  B ARG A 2 25 6.210 1.100 0.000
ATOM 10 N  . LEU A 3 26 7.600 0.000 0.000
ATOM 11 CA . LEU A 3 26 9.100 0.000 0.000
ATOM 12 C  . LEU A 3 26 10.00 1.000 0.000
"""


def _counts(pdb: Path) -> tuple[int, int]:
    """(CA atoms, distinct residues) in a PDB file."""
    lines = [ln for ln in pdb.read_text().splitlines() if ln.startswith("ATOM")]
    ca = sum(1 for ln in lines if ln[12:16] == " CA ")
    res = len({ln[21] + ln[22:27] for ln in lines})
    return ca, res


def test_converter_writes_the_altloc_column(tmp_path: Path) -> None:
    cif = tmp_path / "t.cif"
    cif.write_text(_CIF)
    raw = tmp_path / "raw.pdb"
    assert cif_to_pdb_atoms(str(cif), str(raw))

    alts = {ln[16] for ln in raw.read_text().splitlines() if ln.startswith("ATOM")}
    assert "A" in alts and "B" in alts, f"converter dropped label_alt_id; altloc column holds {sorted(alts)!r}"


def test_prepared_target_has_one_ca_per_residue(tmp_path: Path) -> None:
    """The failure this exists to stop: more CA atoms than residues."""
    cif = tmp_path / "t.cif"
    cif.write_text(_CIF)
    raw = tmp_path / "raw.pdb"
    assert cif_to_pdb_atoms(str(cif), str(raw))

    dest = tmp_path / "target.pdb"
    report = prepare_target_pdb(raw, dest, "A", "", None)
    assert report is not None

    ca, res = _counts(dest)
    assert ca == res == 3, f"expected 3 CA over 3 residues, got {ca} CA over {res} residues"


def test_the_kept_conformer_is_a_not_b(tmp_path: Path) -> None:
    """Conformer A is the convention (usually the higher-occupancy one)."""
    cif = tmp_path / "t.cif"
    cif.write_text(_CIF)
    raw = tmp_path / "raw.pdb"
    cif_to_pdb_atoms(str(cif), str(raw))
    dest = tmp_path / "target.pdb"
    prepare_target_pdb(raw, dest, "A", "", None)

    arg_ca = [
        ln
        for ln in dest.read_text().splitlines()
        if ln.startswith("ATOM") and ln[12:16] == " CA " and ln[17:20] == "ARG"
    ]
    assert len(arg_ca) == 1
    # Conformer A sits at y=0.000, conformer B at y=0.100.
    assert abs(float(arg_ca[0][46:54])) < 0.05, "kept the B conformer instead of A"


def test_a_cif_without_altlocs_is_unchanged(tmp_path: Path) -> None:
    """No regression for the ordinary case: a '.' alt_id is not an altloc."""
    cif = tmp_path / "t.cif"
    cif.write_text(_CIF.replace(" A ARG", " . ARG").replace(" B ARG", " . ARG"))
    raw = tmp_path / "raw.pdb"
    cif_to_pdb_atoms(str(cif), str(raw))

    alts = {ln[16] for ln in raw.read_text().splitlines() if ln.startswith("ATOM")}
    assert alts == {" "}, f"a '.' alt_id must become a blank column, got {sorted(alts)!r}"
