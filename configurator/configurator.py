#!/usr/bin/env python3
"""
BinderScout Configurator — interactive CLI wizard for setting up
protein binder design runs (Mosaic → BoltzGen → BindCraft).

Usage:
    binderscout configure        # via unified CLI
    binderscout-config           # via legacy shortcut
    python configurator/configurator.py  # directly
"""

import argparse
import ast
import datetime as _dt
import difflib
import json
import os
import re
import shlex
import shutil
import subprocess
import sys
import tarfile
from pathlib import Path

# This file is launched by path, so the repo root (where binderscout_paths.py lives) is
# not on sys.path. Appended, never prepended: nothing here may shadow a module.
_REPO_ROOT = Path(__file__).resolve().parent.parent
if str(_REPO_ROOT) not in sys.path:
    sys.path.append(str(_REPO_ROOT))
from binderscout_paths import find_conda_base, find_env_prefix  # noqa: E402

# ─── Colors ──────────────────────────────────────────────────────────────────

RED = "\033[0;31m"
GREEN = "\033[0;32m"
YELLOW = "\033[1;33m"
CYAN = "\033[0;36m"
BOLD = "\033[1m"
RESET = "\033[0m"

# How to spell the CLI in a hint we print. A fresh clone has no `binderscout`
# shortcut -- the installer is what creates it -- so a hint that says
# "run: binderscout install" hands that user a command that exits 127. Resolved
# once at import, the same way binderscout.py's own USAGE does it.


def _resolve_invoke() -> str:
    """How to spell the CLI in a hint, given this machine's PATH.

    Its own function so a test can exercise both answers; a test machine can only
    be in one of the two states at a time, and asserting the hint's literal text
    made the assertion depend on whether the dev box happened to have run the
    installer (green locally, red in CI on a fresh clone).
    """
    return "binderscout" if shutil.which("binderscout") else "./binderscout.py"


_INVOKE = _resolve_invoke()


def print_step(msg):
    print(f"\n{CYAN}{BOLD}▶ {msg}{RESET}")


def print_ok(msg):
    print(f"{GREEN}✓ {msg}{RESET}")


def print_warn(msg):
    print(f"{YELLOW}⚠ {msg}{RESET}")


def print_fail(msg):
    print(f"{RED}✗ {msg}{RESET}")


# ─── Runtime detection ────────────────────────────────────────────────────────


def _find_conda_base() -> Path | None:
    """Find the conda base directory -- the one answer shared with the CLI and the TUI."""
    return find_conda_base(BINDERSCOUT_DIR)


def _find_binderscout_dir() -> Path:
    """
    Find the BinderScout repo root (the one containing install/install.sh
    and the cloned tool subdirectories).

    Search order:
      1. BINDERSCOUT_DIR environment variable
      2. Parent of this script (new layout: configurator/configurator.py)
      3. This script's own dir (legacy: configurator.py at repo root)
      4. Sibling / standard locations
      5. Fallback: parent of this script
    """
    # BINDMASTER_DIR is the pre-2.0 spelling and is still honoured, so an
    # operator who exported it in a shell rc or a CI job keeps working.
    if env := (os.environ.get("BINDERSCOUT_DIR") or os.environ.get("BINDMASTER_DIR")):
        return Path(env).expanduser()
    script_parent = Path(__file__).resolve().parent
    # New layout: configurator lives in configurator/ subdir
    if (script_parent.parent / "binderscout.py").exists():
        return script_parent.parent
    if (script_parent.parent / "install" / "install.sh").exists():
        return script_parent.parent
    # Legacy: configurator at repo root
    if (script_parent / "install.sh").exists():
        return script_parent
    if (script_parent / "install" / "install.sh").exists():
        return script_parent
    for candidate in [
        script_parent.parent / "BinderScout-installator",
        script_parent.parent / "BinderScout",
        Path.home() / "BinderScout-installator",
        Path.home() / "BinderScout",
    ]:
        if (candidate / "install" / "install.sh").exists():
            return candidate
        if (candidate / "install.sh").exists():
            return candidate
    return script_parent.parent  # best-effort fallback


# ─── Paths ───────────────────────────────────────────────────────────────────

BINDERSCOUT_DIR = _find_binderscout_dir()
CONDA_BASE = _find_conda_base()
CONDA_ENVS_DIR = (CONDA_BASE / "envs") if CONDA_BASE else None
BINDCRAFT_DIR = BINDERSCOUT_DIR / "BindCraft"
BOLTZGEN_DIR = BINDERSCOUT_DIR / "BoltzGen"
MOSAIC_DIR = BINDERSCOUT_DIR / "Mosaic"
RUNS_DIR = BINDERSCOUT_DIR / "runs"
FILTERS_DIR = BINDCRAFT_DIR / "settings_filters"
ADVANCED_DIR = BINDCRAFT_DIR / "settings_advanced"
EVALUATOR_DIR = BINDERSCOUT_DIR / "Evaluator"
PXDESIGN_DIR = BINDERSCOUT_DIR / "PXDesign"
PROTEINA_COMPLEXA_DIR = BINDERSCOUT_DIR / "Proteina-Complexa"
PROTEINA_COMPLEXA_VENV = PROTEINA_COMPLEXA_DIR / ".venv"
PROTEIN_HUNTER_DIR = BINDERSCOUT_DIR / "Protein-Hunter"
# RFD4-Proteina installs editable into a uv venv beside its own checkout, like
# Mosaic and BindCraft 2 — there is no conda env to activate.
RFD4_DIR = BINDERSCOUT_DIR / "RFD4-Proteina"
RFD4_VENV = RFD4_DIR / ".venv"
FOUNDRY_WEIGHTS_DIR = BINDERSCOUT_DIR / "weights" / "foundry"
# Per-tool success markers written by the installer (install/install.sh:
# mark_tool_installed). Gitignored; see detect_installs() for why they exist and
# why their absence is not treated as "not installed".
INSTALL_STATE_DIR = BINDERSCOUT_DIR / ".install_state"
# Pre-MPNN backbone-geometry gate (config-correctness check, not a quality filter).
RFD3_GATE = BINDERSCOUT_DIR / "tools" / "rfd3_gate.py"
# BindCraft 2 installs EDITABLE into a venv beside its own checkout, so the
# directory is the installation: both halves must exist for it to be usable.
BINDCRAFT2_DIR = BINDERSCOUT_DIR / "BindCraft2"
BINDCRAFT2_VENV = BINDCRAFT2_DIR / ".venv"
MOSAIC_VENV = MOSAIC_DIR / ".venv"
# The maintained template lives in this repo. The copy under Mosaic/ is written
# at install time and then goes stale: a checkout installed before the 2026-07-08
# epitope work carries a parameter block with no TARGET_PDB and no EPITOPE_IDX,
# so the exact-match injection below silently missed and emitted a hallucinate.py
# still containing TARGET_SEQUENCE = "REPLACE_ME". Prefer the repo copy; fall back
# to the installed one only if the repo template is absent.
MOSAIC_HALLUCINATE_SRC_REPO = BINDERSCOUT_DIR / "binderscout_examples" / "hallucinate_binderscout.py"
MOSAIC_HALLUCINATE_SRC_INSTALLED = MOSAIC_DIR / "examples" / "binderscout_examples" / "hallucinate_binderscout.py"
MOSAIC_HALLUCINATE_SRC = (
    MOSAIC_HALLUCINATE_SRC_REPO if MOSAIC_HALLUCINATE_SRC_REPO.is_file() else MOSAIC_HALLUCINATE_SRC_INSTALLED
)
# BindCraft 2's binder formats. Identifiers only — the tuned contents of its
# preset files are its own and are not reproduced here. A scaffolded modality
# takes its length from the scaffold, so binder_lengths must NOT be written
# alongside one.
_BINDCRAFT2_SCAFFOLDED = frozenset({"VHH", "ARP", "scFv", "Fab"})
# The subset the wizard prompts for: the de novo formats. Everything else —
# VHH, ARP, scFv, Fab, cyclic_peptide, homo_oligomer, multidomain, induced_fit,
# fold_switch — stays reachable through `binderscout configure --config`, the same
# scoping RFD3 and Protein-Hunter got.
#
# The scaffolded formats are out deliberately rather than by omission: VHH, scFv
# and Fab belong to the separate nano effort, where antibody-format design and its
# scoring are handled together. VHH has a measured reason on top of that — our
# ranking cannot score nanobodies (a validated 6.8 nM VHH scores 0.21 through it,
# with no binder/non-binder separation for the class), so offering it here would
# invite a campaign whose output the report cannot rank. That evidence is specific
# to nanobodies and is NOT assumed to carry to scFv or Fab.
_BINDCRAFT2_WIZARD_MODALITIES = ("binder", "large_binder", "peptide")
# Design properties the wizard offers; the other six (disulfide_staple, hard_target,
# large_complex, mixed_topology, protease_stable, termini_together) are likewise
# --config only. Written as JSON booleans, which is the campaign-file equivalent
# of BindCraft 2's --<property> command-line switches.
_BINDCRAFT2_PROPERTIES = ("forced_targeting", "humanize", "termini_accessible")
# Every property BindCraft 2 reads as a top-level campaign key -- one per preset in
# BindCraft2/settings/property/, and upstream's own examples/pdl1_disulfide.json passes
# "disulfide_staple": true exactly this way. The writer used to iterate the wizard subset
# above, so the six --config-only ones named in the comment were accepted in a config and
# then silently dropped. Writing them is what makes "--config only" true.
_BINDCRAFT2_ALL_PROPERTIES = _BINDCRAFT2_PROPERTIES + (
    "disulfide_staple",
    "hard_target",
    "large_complex",
    "mixed_topology",
    "protease_stable",
    "termini_together",
)

NANOBODY_SCAFFOLDS_SRC = BOLTZGEN_DIR / "example" / "nanobody_scaffolds"
NANOBODY_SCAFFOLD_NAMES = ["7eow", "7xl0", "8coh", "8z8v"]

# ── Design tools, in execution order — the single source of truth ────────────
# (tools_enabled key, run-script filename, display label, output subdir)
#
# Every UI surface iterates this: the Step 7 preview tree, the "To run later"
# list, run_pipeline() and write_run_all(). They were four independently
# maintained if-chains, and three of them fell behind: the preview tree knew 4
# of the 7 tools, the next-steps list and run_pipeline knew 5. A user could
# enable RFD3 or Protein-Hunter, watch the wizard generate run_rfd3.sh, and then
# never be told the script existed — while "Run the pipeline now?" silently
# skipped it. Adding a tool must not require editing four places.
TOOL_SEQUENCE: list[tuple[str, str, str, str]] = [
    ("mosaic", "run_mosaic.sh", "Mosaic", "mosaic"),
    ("boltzgen", "run_boltzgen.sh", "BoltzGen", "boltzgen"),
    ("bindcraft", "run_bindcraft.sh", "BindCraft", "bindcraft"),
    ("bindcraft2", "run_bindcraft2.sh", "BindCraft 2", "bindcraft2"),
    ("pxdesign_local", "run_pxdesign.sh", "PXDesign", "pxdesign"),
    ("proteina_complexa", "run_proteina_complexa.sh", "Proteina-Complexa", "proteina_complexa"),
    ("rfd3", "run_rfd3.sh", "RFD3", "rfd3"),
    ("protein_hunter", "run_protein_hunter.sh", "Protein-Hunter", "protein_hunter"),
    ("rfd4", "run_rfd4.sh", "RFD4-Proteina", "rfd4"),
]


def enabled_tools(tools_enabled: dict) -> list[tuple[str, str, str, str]]:
    """TOOL_SEQUENCE entries whose tools_enabled key is truthy, in execution order."""
    return [entry for entry in TOOL_SEQUENCE if tools_enabled.get(entry[0])]


def print_evaluator_hint(tools_enabled: dict, run_dir: Path) -> None:
    """One line, when a run has design tools but no Evaluator, saying how to get run_evaluate.sh.

    The Evaluator is a separate yes/no; leaving it off writes no run_evaluate.sh, and nothing
    said so, so the missing ranking step looked like a generator bug rather than an answer.
    """
    if tools_enabled.get("evaluator") or not enabled_tools(tools_enabled):
        return
    print(
        f"  No run_evaluate.sh: the Evaluator is off for this run. To get it, answer y to "
        f"'Enable cross-evaluation' in the wizard, or set tools_enabled.evaluator to true in "
        f"{run_dir}/{CONFIG_FILENAME} and re-run `binderscout configure --config` on it."
    )


# ─── Amino-acid 3→1 mapping ──────────────────────────────────────────────────

AA3TO1 = {
    "ALA": "A",
    "ARG": "R",
    "ASN": "N",
    "ASP": "D",
    "CYS": "C",
    "GLN": "Q",
    "GLU": "E",
    "GLY": "G",
    "HIS": "H",
    "ILE": "I",
    "LEU": "L",
    "LYS": "K",
    "MET": "M",
    "PHE": "F",
    "PRO": "P",
    "SER": "S",
    "THR": "T",
    "TRP": "W",
    "TYR": "Y",
    "VAL": "V",
    # common non-standard aliases
    "MSE": "M",
    "HSD": "H",
    "HSE": "H",
    "HSP": "H",
    "SEC": "U",
    "PYL": "O",
}

# ─── Install detection ───────────────────────────────────────────────────────


def detect_installs() -> dict:
    """What is installed, per tool: the installer's own success marker AND a probe.

    The probes below ask the filesystem what a working install looks like. Several
    are strong (Protein-Hunter's pyrosetta, RFD3's checkpoint, BindCraft 2's and
    RFD4's console scripts) and a few can only ask whether a conda env directory
    exists -- and a conda env directory is not an install. Conda creates it when it
    STARTS solving and leaves it behind when the solve fails, so a half-built or
    outright failed tool reported as installed: the wizard printed
    `BindCraft [installed]`, defaulted "Enable BindCraft?" to Y, and the run died
    with `ModuleNotFoundError: No module named 'pyrosetta'`. Tightening the probe to
    bin/python does not help; that symlink exists just as early. Measured over a
    tree of EMPTY env directories, eight of fourteen tools reported installed.

    So the installer now records success per tool (INSTALL_STATE_DIR), and a tool
    counts as installed only when it has BOTH a marker and a passing probe. AND,
    not OR: a marker alone would trust a tool whose env was deleted afterwards, and
    a probe alone is the bug.

    The markers are only consulted once at least one exists. Every env installed before the
    markers existed lacks one, so requiring one unconditionally would report a working
    installation as absent and refuse to configure any of it. That makes the marker
    directory a one-way upgrade: the first install after this change starts
    enforcing, and nothing has to be migrated.
    """
    markers_present = INSTALL_STATE_DIR.is_dir() and any(INSTALL_STATE_DIR.iterdir())

    def _marked(key: str) -> bool:
        return (INSTALL_STATE_DIR / key).is_file()

    def _installed(key: str, probe: bool) -> bool:
        """Marker AND probe once markers exist; probe alone before then."""
        return (_marked(key) and probe) if markers_present else probe

    def _env_prefix(name: str) -> Path | None:
        """Where conda env `name` lives (CONDA_ENVS_PATH, <base>/envs, condarc envs_dirs), or None."""
        if CONDA_ENVS_DIR is None:
            return None
        return find_env_prefix(name, CONDA_ENVS_DIR.parent)

    def _env_exists(name: str) -> bool:
        return _env_prefix(name) is not None

    def _env_has_package(env: str, package: str) -> bool:
        """True if `package` is importable-on-disk in `env`'s site-packages.

        Checked by looking for the directory rather than by importing, because
        importing costs an interpreter start per tool on every wizard launch.
        """
        prefix = _env_prefix(env)
        if prefix is None:
            return False
        return any((lib / package).is_dir() for lib in (prefix / "lib").glob("python3.*/site-packages"))

    def _resolve_env(name: str) -> str:
        """Return `name`, or its pre-rename `bindmaster_*` twin when only that exists.

        2.0 renamed three envs. The installer reuses an env created under the previous
        project name in place rather than cloning 13 GB of it, so the wizard has to probe
        the name the installer will actually use -- otherwise it reports a working tool as
        not installed and refuses to configure it.
        """
        if CONDA_ENVS_DIR is None or _env_exists(name):
            return name
        legacy = name.replace("binderscout_", "bindmaster_", 1)
        return legacy if legacy != name and _env_exists(legacy) else name

    pxdesign_env = _resolve_env("binderscout_pxdesign")
    rfd3_env = _resolve_env("binderscout_rfd3")
    protein_hunter_env = _resolve_env("binderscout_protein_hunter")

    # The marker key is the installer's DO_ flag lowercased, which is this dict's
    # own key everywhere except pxdesign_local -- "local" is a configurator-side
    # mode, not something the installer knows about.
    return {
        "bindcraft": _installed("bindcraft", _env_exists("BindCraft")),
        "boltzgen": _installed("boltzgen", _env_exists("BoltzGen")),
        "mosaic": _installed("mosaic", (MOSAIC_VENV / "bin" / "python").exists()),
        "evaluator": _installed("evaluator", (EVALUATOR_DIR / "evaluate.sh").exists() and _env_exists("binder-eval")),
        "pxdesign_local": _installed("pxdesign", _env_exists(pxdesign_env)),
        "proteina_complexa": _installed("proteina_complexa", (PROTEINA_COMPLEXA_VENV / "bin" / "python").exists()),
        # Not a conda env: BindCraft 2 builds its own venv, and the `bindcraft`
        # console script only exists once the editable install succeeded, so it
        # distinguishes a finished install from a staged-but-unbuilt checkout.
        "bindcraft2": _installed("bindcraft2", (BINDCRAFT2_VENV / "bin" / "bindcraft").exists()),
        "rfd3": _installed("rfd3", _env_exists(rfd3_env) and (FOUNDRY_WEIGHTS_DIR / "rfd3_latest.ckpt").exists()),
        # The console script, not the checkout: RFD4-Proteina is installed editable
        # into its own venv, so the clone exists before anything is importable.
        "rfd4": _installed("rfd4", (RFD4_VENV / "bin" / "rfd4-generate").exists()),
        # An env directory is not an install: an aarch64 box carried a `binderscout_protein_hunter`
        # env for months that held only pip and setuptools — no PyRosetta, no boltz_ph —
        # and this probe reported the tool as ready. Look for PyRosetta, which is the
        # part that actually fails to install, and which design.py imports at startup.
        "protein_hunter": _installed(
            "protein_hunter",
            _env_exists(protein_hunter_env)
            and PROTEIN_HUNTER_DIR.exists()
            and _env_has_package(protein_hunter_env, "pyrosetta"),
        ),
        "af3": _installed("af3", _env_exists("binder-eval-af3")),
        # The opt-in alternative second engine (Part 2). Same rule as AF3: an env directory
        # alone is not an install, so a marker AND the env are both required.
        "protenix": _installed("protenix", _env_exists("binder-eval-protenix")),
        "esmfold2": _installed("esmfold2", _env_exists("binder-eval-esmfold2")),
        # The permanent, non-racy form of the bug: a `--tool all` run that failed at
        # SoluProt (no `make`) had already created binder-eval-soluprot, so the
        # configurator offered the solubility screen forever after and it failed at
        # run time, every time.
        "soluprot": _installed("soluprot", _env_exists("binder-eval-soluprot")),
        "tmprot": _installed("tmprot", _env_exists("binder-eval-tmprot")),
    }


# ─── Helpers ─────────────────────────────────────────────────────────────────


def banner():
    print()
    print(f"{BOLD}{'═' * 60}{RESET}")
    print(f"{BOLD}  BinderScout Configurator{RESET}")
    print("  Protein Binder Design Pipeline Setup Wizard")
    print(f"{BOLD}{'═' * 60}{RESET}")
    print(f"  {CYAN}Tools dir{RESET} : {BINDERSCOUT_DIR}")
    if CONDA_BASE:
        print(f"  {CYAN}Conda base{RESET}: {CONDA_BASE}")
    else:
        print(f"  {CYAN}Conda base{RESET}: {RED}not found — install Miniconda/Mambaforge{RESET}")
    print()
    if CONDA_BASE is None:
        print_warn("conda/mamba not found. Install detection will be disabled.")
        print()
    if not (BINDERSCOUT_DIR / "install" / "install.sh").exists():
        print_warn(f"install/install.sh not found in {BINDERSCOUT_DIR}")
        print(f"  Set {YELLOW}BINDERSCOUT_DIR{RESET} env var to the correct path if tools are elsewhere.")
        print()


def ask(prompt, default=None, validator=None):
    """Prompt the user for input with optional default and validator."""
    if default is not None and str(default) != "":
        display = f"{CYAN}{prompt}{RESET} {YELLOW}[{default}]{RESET}: "
    else:
        display = f"{CYAN}{prompt}{RESET}: "
    while True:
        raw = input(display).strip()
        if raw == "" and default is not None:
            raw = str(default)
        if raw == "" and default is None:
            print(f"  {RED}(required — please enter a value){RESET}")
            continue
        if validator:
            result = validator(raw)
            if result is not True:
                print(f"  {RED}{result}{RESET}")
                continue
        return raw


def ask_yn(prompt, default=True):
    """Prompt for yes/no, returns bool."""
    hint = f"{GREEN}Y{RESET}/n" if default else f"y/{GREEN}N{RESET}"
    while True:
        raw = input(f"{CYAN}{prompt}{RESET} [{hint}]: ").strip().lower()
        if raw == "":
            return default
        if raw in ("y", "yes"):
            return True
        if raw in ("n", "no"):
            return False
        print(f"  {RED}Please enter y or n.{RESET}")


def ask_choice(prompt, choices, default_index=0):
    """Present a numbered list; returns (index, choice_string)."""
    print(f"\n{BOLD}{prompt}{RESET}")
    for i, c in enumerate(choices):
        if i == default_index:
            print(f"  {GREEN}[{i + 1}]{RESET} {c} {YELLOW}(default){RESET}")
        else:
            print(f"  {CYAN}[{i + 1}]{RESET} {c}")
    while True:
        raw = input(f"  {YELLOW}Choice [1-{len(choices)}]{RESET} (default {default_index + 1}): ").strip()
        if raw == "":
            return default_index, choices[default_index]
        if raw.isdigit():
            idx = int(raw) - 1
            if 0 <= idx < len(choices):
                return idx, choices[idx]
        print(f"  {RED}Please enter a number between 1 and {len(choices)}.{RESET}")


# ─── Validators ──────────────────────────────────────────────────────────────


def validate_name(s):
    if re.fullmatch(r"[A-Za-z0-9_\-]+", s):
        return True
    return "Name must contain only letters, digits, underscores, and hyphens (no spaces)."


def validate_int(min_val=None, max_val=None):
    def _v(s):
        if not s.isdigit():
            return "Please enter a whole number."
        n = int(s)
        if min_val is not None and n < min_val:
            return f"Value must be at least {min_val}."
        if max_val is not None and n > max_val:
            return f"Value must be at most {max_val}."
        return True

    return _v


def validate_hotspots(s):
    if s == "":
        return True
    pattern = r"^(\d+(-\d+)?)(\s*,\s*(\d+(-\d+)?))*$"
    if re.fullmatch(pattern, s.replace(" ", "")):
        return True
    return "Use format like: 56  or  1-10,20  or leave blank for auto."


def validate_hotspots_required(s):
    """validate_hotspots, minus the blank: for a tool that cannot run without hotspots (RFD3)."""
    if not s.strip():
        return "RFD3 cannot aim without hotspots. Enter residues like: 56  or  1-10,20"
    return validate_hotspots(s)


def validate_chains(s):
    if re.fullmatch(r"[A-Za-z,]+", s):
        return True
    return "Chains should be letter(s), e.g. A or A,B"


def validate_structure_path(s):
    p = Path(s).expanduser()
    if not p.exists():
        return f"File not found: {p}"
    if p.suffix.lower() not in (".pdb", ".cif", ".mmcif"):
        return "File must be .pdb, .cif, or .mmcif"
    return True


def validate_sequence(s):
    valid = set("ACDEFGHIKLMNPQRSTVWY")
    bad = set(s.upper()) - valid
    if bad:
        return f"Invalid amino acid characters: {''.join(sorted(bad))}"
    if len(s) < 5:
        return "Sequence seems too short (< 5 residues)."
    return True


# ─── PDB / hotspot utilities ─────────────────────────────────────────────────


def extract_sequence_from_pdb(pdb_path: str, chain_id: str) -> str | None:
    """
    Extract the amino-acid sequence for chain_id from a PDB file using CA atoms.
    Returns a 1-letter string, or None on failure.
    """
    seen: dict = {}
    try:
        with open(Path(pdb_path).expanduser()) as f:
            for line in f:
                if line[:4] != "ATOM":
                    continue
                if line[12:16].strip() != "CA":
                    continue
                if line[21].strip().upper() != chain_id.upper():
                    continue
                res_name = line[17:20].strip().upper()
                key = (line[22:26].strip(), line[26].strip())
                if key not in seen:
                    seen[key] = AA3TO1.get(res_name, "X")
    except OSError:
        return None
    return "".join(seen.values()) if seen else None


def pdb_chain_residue_numbers(pdb_path: str, chain_id: str) -> list[int]:
    """Ordered residue numbers for CA atoms of chain_id.

    Parallels extract_sequence_from_pdb: element i here is residue i of that
    sequence, so it maps a hotspot residue number to its 0-based sequence index.
    """
    out: list[int] = []
    seen: set = set()
    try:
        with open(Path(pdb_path).expanduser()) as f:
            for line in f:
                if line[:4] != "ATOM":
                    continue
                if line[12:16].strip() != "CA":
                    continue
                if line[21].strip().upper() != chain_id.upper():
                    continue
                key = (line[22:26].strip(), line[26].strip())
                if key not in seen:
                    seen.add(key)
                    try:
                        out.append(int(line[22:26]))
                    except ValueError:
                        out.append(-1)
    except OSError:
        return []
    return out


def _cif_tokenize(text: str) -> list:
    """Tokenize an mmCIF file into a flat list of string tokens.

    Pure-Python tokenizer (no external deps).  Handles semicolon-delimited
    multi-line values, single/double quoted strings, and # comments.
    Ported from Evaluator/binder_comparison/io/read.py.
    """
    tokens: list = []
    lines = text.splitlines()
    i = 0
    while i < len(lines):
        line = lines[i]
        if line.startswith(";"):
            parts = [line[1:]]
            i += 1
            while i < len(lines) and not lines[i].startswith(";"):
                parts.append(lines[i])
                i += 1
            tokens.append("\n".join(parts).rstrip())
            i += 1
            continue
        stripped = line.strip()
        if not stripped or stripped.startswith("#"):
            i += 1
            continue
        j = 0
        while j < len(stripped):
            if stripped[j].isspace():
                j += 1
                continue
            if stripped[j] == "#":
                break
            if stripped[j] in ('"', "'"):
                q = stripped[j]
                j += 1
                start = j
                while j < len(stripped) and stripped[j] != q:
                    j += 1
                tokens.append(stripped[start:j])
                if j < len(stripped):
                    j += 1
            else:
                start = j
                while j < len(stripped) and not stripped[j].isspace():
                    j += 1
                tokens.append(stripped[start:j])
        i += 1
    return tokens


def _cif_entity_poly_seq(text: str) -> str | None:
    """Extract the longest canonical one-letter sequence from _entity_poly."""
    tokens = _cif_tokenize(text)
    i = 0
    while i < len(tokens):
        if tokens[i].lower() != "loop_":
            i += 1
            continue
        i += 1
        cols: list = []
        while i < len(tokens) and tokens[i].startswith("_"):
            cols.append(tokens[i].lower())
            i += 1
        if not any(c.startswith("_entity_poly.") for c in cols):
            continue
        seq_col = None
        for preferred in (
            "_entity_poly.pdbx_seq_one_letter_code_can",
            "_entity_poly.pdbx_seq_one_letter_code",
        ):
            if preferred in cols:
                seq_col = cols.index(preferred)
                break
        if seq_col is None:
            continue
        n_cols = len(cols)
        seqs: list = []
        while i < len(tokens):
            tok = tokens[i]
            if tok.lower() == "loop_" or (tok.startswith("_") and "." in tok):
                break
            if i + n_cols > len(tokens):
                break
            row = tokens[i : i + n_cols]
            seq = re.sub(r"[^A-Za-z]", "", row[seq_col]).upper()
            if len(seq) >= 5:
                seqs.append(seq)
            i += n_cols
        if seqs:
            return max(seqs, key=len)
    return None


def _cif_atom_site_seq(text: str) -> str | None:
    """Fallback: extract sequence from _atom_site CA records."""
    tokens = _cif_tokenize(text)
    i = 0
    while i < len(tokens):
        if tokens[i].lower() != "loop_":
            i += 1
            continue
        i += 1
        cols: list = []
        while i < len(tokens) and tokens[i].startswith("_"):
            cols.append(tokens[i].lower())
            i += 1
        if not any(c.startswith("_atom_site.") for c in cols):
            continue
        col = {c.split(".", 1)[1]: idx for idx, c in enumerate(cols)}
        needed = {"label_atom_id", "label_comp_id", "label_asym_id", "label_seq_id"}
        if not needed.issubset(col):
            continue
        n_cols = len(cols)
        seen: dict = {}
        while i < len(tokens):
            if tokens[i].lower() == "loop_" or (tokens[i].startswith("_") and "." in tokens[i]):
                break
            if i + n_cols > len(tokens):
                break
            row = tokens[i : i + n_cols]
            if row[col["label_atom_id"]].strip("'\"") == "CA":
                chain = row[col["label_asym_id"]].strip("'\"")
                try:
                    resnum = int(row[col["label_seq_id"]])
                except ValueError:
                    i += n_cols
                    continue
                resname = row[col["label_comp_id"]].strip("'\"")
                key = (chain, resnum)
                if key not in seen:
                    seen[key] = AA3TO1.get(resname, "X")
            i += n_cols
        if seen:
            return "".join(seen[k] for k in sorted(seen))
    return None


def _cif_chain_ca_residues(text: str, chain_id: str) -> tuple[list[int], str]:
    """Ordered label_seq_ids and the 1-letter sequence of chain_id's CA atoms in a CIF.

    The mmCIF counterpart of _pdb_chain_ca_residues: element i of the id list is residue
    i of the returned sequence, so a per-residue annotation keyed on label_seq_id can be
    mapped onto a position in the extracted sequence. ([], "") when the chain has no CA
    records (or the file has no _atom_site loop at all).

    This is the reader extract_sequence_from_cif already had, lifted out rather than
    copied, so the construct-annotation path and the sequence path cannot disagree about
    which residues a chain has. It is deliberately NOT folded into cif_chain_numbering(),
    which answers a different question (the label-vs-author numbering RANGE for the RFD4
    contig) and reads a column this one does not.
    """
    tokens = _cif_tokenize(text)
    i = 0
    while i < len(tokens):
        if tokens[i].lower() != "loop_":
            i += 1
            continue
        i += 1
        cols: list = []
        while i < len(tokens) and tokens[i].startswith("_"):
            cols.append(tokens[i].lower())
            i += 1
        if not any(c.startswith("_atom_site.") for c in cols):
            continue
        col = {c.split(".", 1)[1]: idx for idx, c in enumerate(cols)}
        needed = {"label_atom_id", "label_comp_id", "label_asym_id", "label_seq_id"}
        if not needed.issubset(col):
            continue
        n_cols = len(cols)
        seen: dict = {}
        while i < len(tokens):
            if tokens[i].lower() == "loop_" or (tokens[i].startswith("_") and "." in tokens[i]):
                break
            if i + n_cols > len(tokens):
                break
            row = tokens[i : i + n_cols]
            if row[col["label_atom_id"]].strip("'\"") == "CA":
                ch = row[col["label_asym_id"]].strip("'\"")
                if ch.upper() != chain_id.upper():
                    i += n_cols
                    continue
                try:
                    resnum = int(row[col["label_seq_id"]])
                except ValueError:
                    i += n_cols
                    continue
                resname = row[col["label_comp_id"]].strip("'\"")
                if resnum not in seen:
                    seen[resnum] = AA3TO1.get(resname, "X")
            i += n_cols
        if seen:
            ids = sorted(seen)
            return ids, "".join(seen[k] for k in ids)
    return [], ""


def extract_sequence_from_cif(cif_path: str, chain_id: str) -> str | None:
    """Extract amino-acid sequence for chain_id from a CIF/mmCIF file.

    Returns a 1-letter string, or None on failure.
    """
    try:
        text = Path(cif_path).expanduser().read_text(errors="replace")
    except OSError:
        return None

    # _atom_site CA records for the requested chain FIRST: this is the only branch that can
    # honour chain_id. _entity_poly is chain-agnostic (it returns the longest entity), so trying
    # it first silently discarded the user's chain answer for every mmCIF that has one — i.e.
    # essentially every structure downloaded from the PDB.
    _ids, seq_from_atoms = _cif_chain_ca_residues(text, chain_id)
    if seq_from_atoms:
        return seq_from_atoms

    # No CA records for that chain (or no _atom_site at all — e.g. a sequence-only mmCIF).
    # _entity_poly is the last resort, but it cannot honour chain_id, so say so rather than
    # returning a different chain's sequence as if it were the requested one.
    seq = _cif_entity_poly_seq(text)
    if seq:
        print_warn(
            f"Chain {chain_id} has no CA records in {Path(cif_path).name} — falling back to the "
            f"longest _entity_poly entity ({len(seq)} aa), which may be a different chain. "
            f"Check the length before continuing."
        )
        return seq
    return None


def cif_chain_numbering(cif_path: str, chain_id: str) -> dict | None:
    """Residue numbering of `chain_id` in an mmCIF, in BOTH numbering schemes.

    Returns {"label_lo", "label_hi", "n_residues", "auth_lo", "auth_hi"} for the
    chain's CA records, or None when `chain_id` matches no `label_asym_id`.
    `auth_lo` / `auth_hi` are None when the file carries no `auth_seq_id` column.

    Why both are read: RFD4-Proteina resolves a contig's `res_id` against the
    mmCIF `label_seq_id`, never `auth_seq_id` (upstream
    `docs/reference/yaml-json.md`, "contig tokens"), and on a structure taken
    from the PDB the two numberings routinely differ. That is a hard failure
    rather than a silent one, and it cost two queued GPU jobs on the PD-L1 /
    TrkA pool run of 2026-10-23: `Preserved segment 'A18-132' runs outside chain
    A, whose residues are 2-116`, and `Preserved segment 'A282-382' matched no
    atoms in the input structure`. So the configurator takes the range from the
    label column and names the difference, instead of letting a user rediscover
    it from a job log.

    Chains are matched on `label_asym_id`, the same column
    `extract_sequence_from_cif` matches, so the chain answer means one thing
    across the wizard.
    """
    try:
        text = Path(cif_path).expanduser().read_text(errors="replace")
    except OSError:
        return None

    tokens = _cif_tokenize(text)
    i = 0
    while i < len(tokens):
        if tokens[i].lower() != "loop_":
            i += 1
            continue
        i += 1
        cols: list = []
        while i < len(tokens) and tokens[i].startswith("_"):
            cols.append(tokens[i].lower())
            i += 1
        if not any(c.startswith("_atom_site.") for c in cols):
            continue
        col = {c.split(".", 1)[1]: idx for idx, c in enumerate(cols)}
        if not {"label_atom_id", "label_asym_id", "label_seq_id"}.issubset(col):
            continue
        n_cols = len(cols)
        label_ids: list[int] = []
        auth_ids: list[int] = []
        while i < len(tokens):
            if tokens[i].lower() == "loop_" or (tokens[i].startswith("_") and "." in tokens[i]):
                break
            if i + n_cols > len(tokens):
                break
            row = tokens[i : i + n_cols]
            i += n_cols
            if row[col["label_atom_id"]].strip("'\"") != "CA":
                continue
            if row[col["label_asym_id"]].strip("'\"").upper() != chain_id.upper():
                continue
            try:
                label_ids.append(int(row[col["label_seq_id"]]))
            except ValueError:
                continue
            if "auth_seq_id" in col:
                try:
                    auth_ids.append(int(row[col["auth_seq_id"]]))
                except ValueError:
                    pass
        if label_ids:
            return {
                "label_lo": min(label_ids),
                "label_hi": max(label_ids),
                "n_residues": len(set(label_ids)),
                "auth_lo": min(auth_ids) if auth_ids else None,
                "auth_hi": max(auth_ids) if auth_ids else None,
            }
    return None


def extract_sequence_from_structure(path: str, chain_id: str) -> str | None:
    """Dispatcher: extract sequence from PDB or mmCIF file."""
    p = Path(path).expanduser()
    if p.suffix.lower() in (".cif", ".mmcif"):
        return extract_sequence_from_cif(str(p), chain_id)
    return extract_sequence_from_pdb(str(p), chain_id)


def target_chain_sequences(path: str, chains: str, primary_sequence: str | None = None) -> list[dict]:
    """One entry per targeted chain: ``[{"chain": "A", "sequence": "..."}, ...]``.

    ``cfg["target_sequence"]`` is the PRIMARY chain only, and the tools that take a
    target *sequence* rather than a target *structure* used to receive just that. On a
    three-chain pMHC (HLA + beta-2m + peptide) that silently designed every binder
    against the bare HLA heavy chain: Protein-Hunter shipped 400 sequences whose Boltz-2
    inputs contained no peptide and no beta-2m at all, so the peptide the campaign
    exists to discriminate was never in the complex (measured 2026-10-30, campaign
    P-59). Nothing downstream can detect that -- the run looks healthy and reports
    ipTM 0.82 about a complex that is not the target.

    The primary chain's sequence is taken from ``primary_sequence`` when given, so an
    expression-tag trim applied upstream is not silently undone here. A chain whose
    sequence cannot be read is skipped rather than emitted empty.
    """
    out: list[dict] = []
    wanted = [c.strip() for c in (chains or "A").split(",") if c.strip()] or ["A"]
    for idx, cid in enumerate(wanted):
        seq = primary_sequence if idx == 0 and primary_sequence else extract_sequence_from_structure(path, cid)
        if seq:
            out.append({"chain": cid, "sequence": seq})
    return out


def cfg_target_chain_sequences(cfg: dict) -> list[dict]:
    """``cfg["target_chain_sequences"]``, or the primary chain alone as a fallback.

    The fallback keeps ``--config`` replay of a config written before this key existed
    working; it reproduces the old single-chain behaviour rather than guessing.
    """
    entries = cfg.get("target_chain_sequences") or []
    cleaned = [e for e in entries if isinstance(e, dict) and e.get("sequence")]
    if cleaned:
        return cleaned
    seq = cfg.get("target_sequence") or ""
    if not seq:
        return []
    primary = (cfg.get("chains") or "A").split(",")[0].strip() or "A"
    return [{"chain": primary, "sequence": seq}]


# ─── Expression-tag detection ────────────────────────────────────────────────
#
# A stock RCSB entry is the CONSTRUCT that was crystallised, not the biological target.
# 5O45 (PD-L1) carries eleven extra residues on chain A — AAALE + His6 — and in the
# extracted sequence they are indistinguishable from the protein. Left in, they become
# designable surface AND are baked into the target-MSA cache key (the target sequence's
# SHA-256, shared by every refold engine), so a "hit" can be designed against a cloning
# linker that does not exist in vivo.
#
# The depositor already said which residues those are, per residue, by hand, at
# deposition time: SEQADV in a PDB file, _struct_ref_seq_dif in an mmCIF. That is
# authoritative. A regex over the sequence is a guess, and guessing the LINKER cannot
# work in general — real constructs use AAALE, LE (an XhoI site), GSGS, ENLYFQG (TEV),
# LVPRGS (thrombin), GGGGS repeats — which is exactly how a [GSAL]{0,3} character class
# stops at the 'E' of AAALE on 5O45 and trims 6 of 11 residues.

# Free-text annotations treated as "this residue is construct, not protein".
# ACCEPTED: EXPRESSION TAG, CLONING ARTIFACT, LINKER — all three describe sequence added
# in order to express or purify the protein, i.e. sequence that is not in the organism.
# NOT accepted: CONFLICT, VARIANT, ENGINEERED MUTATION, MICROHETEROGENEITY, INSERTION,
# DELETION, SEE REMARK 999. The first four are real residues of the (possibly mutated)
# protein that was crystallised; INSERTION/DELETION record a difference from the
# reference database entry — an isoform, a renumbering — not added sequence. Dropping
# any of them would change the protein rather than undo the construct.
_CONSTRUCT_ANNOTATIONS = ("EXPRESSION TAG", "CLONING ARTIFACT", "LINKER")

# FALLBACK ONLY, for files that carry no per-residue annotation (a predicted structure, a
# hand-built PDB, a pasted sequence). The linker beside a poly-His run is matched by NAME
# — the forms that actually occur: 5O45's AAALE, LE from an XhoI site, GS/GGGGS repeats,
# ENLYFQG for TEV, LVPRGS for thrombin, pET's SSGLVPRGS.
#
# "Up to five residues of anything" was tried first and is WRONG, which is worth
# recording: with no annotation to lean on, a pattern cannot tell a 0-residue linker from
# a 5-residue one, so `[A-Z]{0,5}H{6,10}$` trims five residues of native protein off a
# plain His6 tag (…ITVKVNAPY|HHHHHH became …ITVK). Linkers of arbitrary composition are
# exactly what the SEQADV / _struct_ref_seq_dif path above is for; a named list is the
# most a guess can honestly offer, and the prompt shows the residues so the user can see
# whether more should go.
_HIS_LINKER_BEFORE = r"(?:AAALE|ENLYFQ[GS]|SSGLVPRGS|LVPR[GS]{1,2}|(?:GGGGS)+|(?:GS)+|LE|[GSAL]{0,3})"
_HIS_LINKER_AFTER = r"(?:ENLYFQ[GS]|LVPRGS|(?:GGGGS)+|[GSAL]{0,4})"
_TAG_PATTERNS = [
    ("His6/His8", re.compile(_HIS_LINKER_BEFORE + r"H{5,10}$")),
    ("His6 (N-term)", re.compile(r"^M?" + _HIS_LINKER_BEFORE + r"H{5,10}" + _HIS_LINKER_AFTER)),
    ("Strep-II", re.compile(r"WSHPQFEK$")),
    ("FLAG", re.compile(r"DYKDDDDK$")),
    ("Myc", re.compile(r"EQKLISEEDL$")),
]


def _pdb_seqadv_construct(lines: list[str], chain_id: str) -> dict[tuple[str, str], str]:
    """(resSeq, iCode) -> resName for chain_id's SEQADV records annotated as construct.

    SEQADV is fixed-column (1-based): resName 13-15, chainID 17, seqNum 19-22, iCode 23,
    and the free-text conflict field 50-70, which is where "EXPRESSION TAG" lives.
    """
    flagged: dict[tuple[str, str], str] = {}
    for line in lines:
        if line[:6] != "SEQADV" or len(line) < 50:
            continue
        if line[16].strip().upper() != chain_id.upper():
            continue
        note = line[49:70].strip().upper()
        if not any(a in note for a in _CONSTRUCT_ANNOTATIONS):
            continue
        flagged[(line[18:22].strip(), line[22].strip())] = line[12:15].strip().upper()
    return flagged


def _cif_loop_rows(text: str, category: str) -> list[dict]:
    """Rows of the `loop_` whose columns belong to `category` (e.g. "_struct_ref_seq_dif").

    Only the loop_ form is read. A category with exactly one row is written as plain
    key-value pairs instead and returns []; one annotated residue is not a tag run worth
    trimming, and the pattern fallback still sees the sequence.
    """
    tokens = _cif_tokenize(text)
    prefix = category.lower() + "."
    i = 0
    while i < len(tokens):
        if tokens[i].lower() != "loop_":
            i += 1
            continue
        i += 1
        cols: list = []
        while i < len(tokens) and tokens[i].startswith("_"):
            cols.append(tokens[i].lower())
            i += 1
        if not cols or not cols[0].startswith(prefix):
            continue
        names = [c.split(".", 1)[1] for c in cols]
        n_cols = len(cols)
        rows: list[dict] = []
        while i + n_cols <= len(tokens):
            if tokens[i].lower() == "loop_" or (tokens[i].startswith("_") and "." in tokens[i]):
                break
            rows.append(dict(zip(names, tokens[i : i + n_cols], strict=False)))
            i += n_cols
        return rows
    return []


def _cif_seqdif_construct(text: str, chain_id: str) -> dict[int, str]:
    """label_seq_id -> mon_id for chain_id's _struct_ref_seq_dif rows annotated as construct.

    The mmCIF equivalent of SEQADV: `details` carries the same free text (lower-cased by
    convention — 'expression tag'), `seq_num` is the entity sequence index, which is the
    numbering _cif_chain_ca_residues orders by, and `pdbx_pdb_strand_id` names the chain.

    Caveat, and why the caller cross-checks residue names: pdbx_pdb_strand_id is the
    AUTHOR chain id while _atom_site.label_asym_id (what the sequence extractor filters
    on) is the label chain id, and those are not the same namespace in every entry.
    """
    flagged: dict[int, str] = {}
    for row in _cif_loop_rows(text, "_struct_ref_seq_dif"):
        if row.get("pdbx_pdb_strand_id", "").upper() != chain_id.upper():
            continue
        if not any(a in row.get("details", "").upper() for a in _CONSTRUCT_ANNOTATIONS):
            continue
        try:
            flagged[int(row["seq_num"])] = row.get("mon_id", "").upper()
        except (KeyError, ValueError):
            continue
    return flagged


def _cif_seqdif_construct_by_auth(text: str, chain_id: str) -> dict[tuple[str, str], str]:
    """(auth_seq_num, ins_code) -> mon_id for chain_id's construct-flagged seq-dif rows.

    The same rows as _cif_seqdif_construct, keyed the way a PDB file numbers residues
    instead of by entity index, so prepare_target_pdb can compare them against the
    residues it is about to keep. `_struct_ref_seq_dif` carries both numbers side by
    side (on 5O45: seq_num 119-129 against pdbx_auth_seq_num 135-145), so no mapping
    has to be reconstructed.

    This exists because the SEQADV backstop in prepare_target_pdb could only ever read
    a PDB header, and for mmCIF input it was handed a file this module had just written
    from _atom_site records -- which carries no SEQADV by construction. The backstop
    was therefore inert on the DEFAULT RCSB download format, i.e. on exactly the input
    where the sequence trim can be missed (a headless replay, a hand-written config, or
    a user who declines the prompt).
    """
    flagged: dict[tuple[str, str], str] = {}
    for row in _cif_loop_rows(text, "_struct_ref_seq_dif"):
        if row.get("pdbx_pdb_strand_id", "").upper() != chain_id.upper():
            continue
        if not any(a in row.get("details", "").upper() for a in _CONSTRUCT_ANNOTATIONS):
            continue
        num = row.get("pdbx_auth_seq_num", "").strip("'\"")
        if not num or num in (".", "?"):
            continue
        ins = row.get("pdbx_pdb_ins_code", "").strip("'\"")
        flagged[(num, "" if ins in ("", ".", "?") else ins[:1])] = row.get("mon_id", "").upper()
    return flagged


def _terminal_construct_span(flagged: set, n: int) -> tuple[int, int]:
    """[start, end) of an n-residue sequence to KEEP, given 0-based construct positions.

    ONLY a contiguous run at the N- and/or C-terminus is removed. An interior annotation
    is NOT a tag: it is a point mutation, an engineered variant or a numbering conflict —
    a real residue of the chain that was crystallised — and excising it would splice two
    distant stretches of the protein together, corrupting the sequence and putting it
    permanently out of step with the coordinates (and with every hotspot number the user
    typed). A purification tag sits at a terminus by construction, so restricting the
    trim to the termini costs nothing and makes the interior case impossible rather than
    merely unlikely.
    """
    start = 0
    while start < n and start in flagged:
        start += 1
    if start == n:  # every residue flagged: not a tag, and emptying the chain is never right
        return 0, n
    end = n
    while end > start and end - 1 in flagged:
        end -= 1
    return start, end


def _annotated_construct_span(seq: str, struct_path: str, chain_id: str) -> tuple[int, int, str, int] | None:
    """(start, end, evidence, n_interior) from the deposited file's own annotation.

    `seq[start:end]` is the biological target. None means this file carries no usable
    construct annotation for this chain and the caller should fall back to the pattern
    guess.
    """
    p = Path(struct_path).expanduser()
    try:
        text = p.read_text(errors="replace")
    except OSError:
        return None

    if p.suffix.lower() in (".cif", ".mmcif"):
        cif_ids, chain_seq = _cif_chain_ca_residues(text, chain_id)
        ids: list = list(cif_ids)
        flagged: dict = _cif_seqdif_construct(text, chain_id)
        source = "_struct_ref_seq_dif"
    else:
        lines = text.splitlines()
        ids, chain_seq = _pdb_chain_ca_residues(lines, chain_id)
        flagged = _pdb_seqadv_construct(lines, chain_id)
        source = "SEQADV"

    # The annotation is per RESIDUE, so it can only be applied to the exact residue list
    # the sequence was extracted from. If the two disagree, hand over rather than guess
    # at an offset.
    if not flagged or chain_seq != seq:
        return None

    positions = {i for i, rid in enumerate(ids) if rid in flagged}
    # The annotated residue NAME must agree with the residue about to be dropped. This is
    # what makes the mmCIF path safe despite the author/label chain-id namespaces above:
    # if the two ids denote different chains the names do not line up, and the annotation
    # is refused rather than applied to the wrong residues.
    for i in sorted(positions):
        if seq[i] != AA3TO1.get(flagged[ids[i]], "X"):
            rid = "".join(ids[i]) if isinstance(ids[i], tuple) else str(ids[i])
            print_warn(f"{p.name}: {source} residue {rid} does not match chain {chain_id} — annotation ignored.")
            return None

    start, end = _terminal_construct_span(positions, len(seq))
    if (start, end) == (0, len(seq)):
        return None
    interior = len(positions - set(range(start)) - set(range(end, len(seq))))
    return start, end, f"the depositor's own {source} records in {p.name}", interior


def _offer_tag_trim(
    seq: str, start: int, end: int, label: str, evidence: str, interior: int = 0, answer: bool | None = None
) -> str:
    """Report a detected construct region, say where the evidence came from, and ask.

    `answer` is the pre-decided reply for a headless replay (`trim_construct_tag`): None asks,
    as the wizard does; True trims without asking; False keeps the sequence.
    """
    n_dropped = start + (len(seq) - end)
    print()
    print_warn(f"{label} detected — {n_dropped} residue(s) of {len(seq)}:")
    if start:
        print(f"    N-terminal: {seq[:start]}…")
    if end < len(seq):
        print(f"    C-terminal: …{seq[end:]}")
    print(f"  Evidence: {evidence}")
    print("  Leaving it in makes the tag a designable epitope and is baked into the")
    print("  cached target MSA, so designs may bind something that does not exist.")
    if interior:
        print(f"  {interior} further annotated residue(s) are INTERIOR and are KEPT — an interior")
        print("  annotation is a point mutation or a conflict, not added sequence.")
    if answer is None:
        answer = ask_yn(f"  Trim {n_dropped} residues?", default=True)
    else:
        print(f"  Trim {n_dropped} residues? {'yes' if answer else 'no'} (decided by trim_construct_tag)")
    if not answer:
        print_warn("Keeping the tag — make sure that is what you want.")
        return seq
    trimmed = seq[start:end]
    print_ok(f"Trimmed to {len(trimmed)} aa")
    print("  The structure is trimmed to match when the run folder is generated")
    print("  (target/<name>.pdb); the untouched deposited file is kept beside it.")
    print("  Keep hotspots off the trimmed residues in Step 3.")
    return trimmed


def warn_expression_tags(
    seq: str, struct_path: str | None = None, chain_id: str = "", answer: bool | None = None
) -> str:
    """Offer to trim expression-tag residues from an extracted target sequence.

    Priority: the deposited file's own per-residue annotation (PDB SEQADV / mmCIF
    _struct_ref_seq_dif), then — only if the file carries none — a sequence pattern.
    Always asks, because a genuine poly-histidine stretch in a real protein would be a
    false positive, and always says WHICH of the two found it: one is the depositor's
    statement of fact about their own construct, the other is a guess.
    """
    if struct_path and chain_id:
        annotated = _annotated_construct_span(seq, struct_path, chain_id)
        if annotated:
            start, end, evidence, interior = annotated
            return _offer_tag_trim(seq, start, end, "Expression-tag residues", evidence, interior, answer)

    guess = "a sequence pattern — a GUESS; this file carries no per-residue tag annotation."
    for label, pat in _TAG_PATTERNS:
        m = pat.search(seq)
        if not m or not m.group(0):
            continue
        start, end = (m.end(), len(seq)) if m.start() == 0 else (0, m.start())
        if start >= end:
            continue  # a pattern that claims the whole chain is a false positive, not a tag
        trimmed = _offer_tag_trim(seq, start, end, f"Possible {label} expression tag", guess, answer=answer)
        if trimmed != seq:
            return trimmed
    return seq


def available_chains(path: str) -> list[str]:
    """Chain identifiers present in a PDB or mmCIF file, in first-seen order.

    Exists so a wrong chain letter can be answered with the chains that ARE
    there. The wizard previously printed nothing at all on a miss, which left
    target_sequence empty and fed the RFD3 mislabelling that write_run_rfd3 now
    refuses outright.

    CIF is routed through the existing converter rather than parsed twice, so
    both formats agree with extract_sequence_from_structure by construction.
    """
    p = Path(path).expanduser()
    if p.suffix.lower() in (".cif", ".mmcif"):
        import tempfile

        with tempfile.NamedTemporaryFile(suffix=".pdb", delete=False) as tmp:
            converted = Path(tmp.name)
        try:
            if not cif_to_pdb_atoms(str(p), str(converted)):
                return []
            return available_chains(str(converted))
        finally:
            converted.unlink(missing_ok=True)
    try:
        text = p.read_text(errors="replace")
    except OSError:
        return []
    seen: list[str] = []
    for line in text.splitlines():
        if line.startswith(("ATOM", "HETATM")) and len(line) > 21:
            c = line[21].strip()
            if c and c not in seen:
                seen.append(c)
    return seen


def _cif_int(row: list[str], col: dict[str, int], name: str) -> int | None:
    """An integer mmCIF column, or None when absent/unset ("." and "?" are both unset)."""
    if name not in col:
        return None
    try:
        return int(row[col[name]].strip("'\""))
    except (ValueError, IndexError):
        return None


def cif_to_pdb_atoms(cif_path: str, pdb_path: str) -> bool:
    """Convert mmCIF to a minimal PDB file using _atom_site records.

    Writes standard ATOM/HETATM records from parsed CIF data.
    Returns True on success, False if no atoms could be parsed.
    No external dependencies (no BioPython required).
    """
    try:
        text = Path(cif_path).expanduser().read_text(errors="replace")
    except OSError:
        return False

    tokens = _cif_tokenize(text)
    i = 0
    atom_lines: list = []
    while i < len(tokens):
        if tokens[i].lower() != "loop_":
            i += 1
            continue
        i += 1
        cols: list = []
        while i < len(tokens) and tokens[i].startswith("_"):
            cols.append(tokens[i].lower())
            i += 1
        if not any(c.startswith("_atom_site.") for c in cols):
            continue
        col = {c.split(".", 1)[1]: idx for idx, c in enumerate(cols)}
        needed = {
            "group_pdb",
            "label_atom_id",
            "label_comp_id",
            "label_asym_id",
            "label_seq_id",
            "cartn_x",
            "cartn_y",
            "cartn_z",
        }
        if not needed.issubset(col):
            continue
        n_cols = len(cols)
        serial = 1
        while i < len(tokens):
            if tokens[i].lower() == "loop_" or (tokens[i].startswith("_") and "." in tokens[i]):
                break
            if i + n_cols > len(tokens):
                break
            row = tokens[i : i + n_cols]
            group = row[col["group_pdb"]].strip("'\"")
            atom_name = row[col["label_atom_id"]].strip("'\"")
            comp_id = row[col["label_comp_id"]].strip("'\"")
            chain = row[col["label_asym_id"]].strip("'\"")
            try:
                # A row with no parseable label_seq_id is not a polymer residue
                # (ligands and waters carry "."), and this converter writes the
                # target's polymer only -- so that check stays the gate.
                int(row[col["label_seq_id"]])
                x = float(row[col["cartn_x"]])
                y = float(row[col["cartn_y"]])
                z = float(row[col["cartn_z"]])
            except (ValueError, IndexError):
                i += n_cols
                continue
            # NUMBER THE OUTPUT IN AUTHOR NUMBERING, falling back to label.
            #
            # This file is what prepare_target_pdb reads, what the hotspot resolver
            # reads through pdb_chain_residue_numbers, and what rfd3_target_contig
            # reads. A hotspot is a number the user copied off the PDB entry page,
            # i.e. AUTHOR numbering -- and on a stock RCSB entry the two schemes
            # differ routinely (5O45's chain A is auth 17-145 against label 1-129).
            # Writing label numbering here made every one of those resolve 16
            # residues off, pointing a hotspot at a different residue, and after the
            # altLoc fix it did so while LOOKING authoritative, because
            # pdb_chain_residue_numbers returned a non-empty list for the first time
            # instead of falling back to 1-based indexing.
            #
            # cif_chain_numbering() reads both schemes and _rfd4_preserved_segment
            # warns when they disagree -- but RFD4 resolves its contig against the
            # mmCIF's own label column and so keeps reading the UNCONVERTED file;
            # that gotcha is unaffected by what this converter writes.
            seq_id = _cif_int(row, col, "auth_seq_id")
            if seq_id is None:
                seq_id = int(row[col["label_seq_id"]])
            ins = ""
            if "pdbx_pdb_ins_code" in col:
                raw_ins = row[col["pdbx_pdb_ins_code"]].strip("'\"")
                if raw_ins not in ("", ".", "?"):
                    ins = raw_ins[:1]
            # Element symbol (optional)
            elem = col.get("type_symbol")
            elem_str = row[elem].strip("'\"").upper()[:2] if elem is not None else atom_name[0]
            # B-factor / occupancy (optional)
            occ = 1.0
            bfac = 0.0
            if "occupancy" in col:
                try:
                    occ = float(row[col["occupancy"]])
                except ValueError:
                    pass
            if "b_iso_or_equiv" in col:
                try:
                    bfac = float(row[col["b_iso_or_equiv"]])
                except ValueError:
                    pass
            # PDB ATOM format
            record = "HETATM" if group == "HETATM" else "ATOM  "
            # Atom name alignment: 4 chars, left-padded for 1-3 char names
            if len(atom_name) < 4:
                atom_field = f" {atom_name:<3s}"
            else:
                atom_field = f"{atom_name:<4s}"
            # Column 17 is altLoc, and it has to carry _atom_site.label_alt_id rather than
            # always a space. prepare_target_pdb keeps only `line[16].strip() in ("", "A")`,
            # so writing a blank here made every alternate conformer look like an ordinary
            # atom and the filter had nothing to drop: an alternate-conformation residue
            # came through as one residue with TWO of each atom. Nothing reports that --
            # residue count, sequence and viewers all look right -- and it breaks whatever
            # counts atoms and residues separately downstream. Measured 2026-12-17: a
            # target chain of 141 residues carried 150 CA atoms, and RFD3 (token axis
            # per residue, ref_pos gathered per atom) died on "size of tensor a (166) must
            # match the size of tensor b (175)" -- the offset being the extra conformers.
            # mmCIF writes "." or "?" for "no alternate conformation"; both mean blank.
            alt = row[col["label_alt_id"]].strip("'\"") if "label_alt_id" in col else "."
            alt_field = " " if alt in (".", "?", "") else alt[0]
            # (The space that used to be hardcoded here was itself a fix: without any
            # column 17 every field from resName on sat one column left, which made
            # extract_sequence_from_pdb return None and available_chains() return [] for
            # essentially every mmCIF, and ate the sign of a coordinate filling all eight
            # columns.)
            line = (
                f"{record}{serial:5d} {atom_field}{alt_field}{comp_id:>3s} {chain[0]:1s}{seq_id:4d}{ins:1s}   "
                f"{x:8.3f}{y:8.3f}{z:8.3f}{occ:6.2f}{bfac:6.2f}          {elem_str:>2s}  "
            )
            atom_lines.append(line)
            serial += 1
            i += n_cols
        break  # only process first _atom_site block

    if not atom_lines:
        return False

    out = Path(pdb_path).expanduser()
    out.parent.mkdir(parents=True, exist_ok=True)
    with open(out, "w") as f:
        for line in atom_lines:
            f.write(line + "\n")
        f.write("END\n")
    return True


# ─── Target structure preparation ────────────────────────────────────────────

# Header records copied through to the prepared file. Everything else is dropped,
# because every other record names an atom, residue or chain that preparation may
# have removed: SEQRES, LINK, SSBOND, CISPEP, HELIX, SHEET, SITE, HET/HETNAM/FORMUL,
# CONECT, ANISOU, MASTER, and COMPND (which lists the chains by name).
#
# SEQRES is DROPPED, not regenerated. With no SEQRES every parser we feed derives the
# sequence from the ATOM records, so header and coordinates cannot disagree; a
# regenerated SEQRES is a second, hand-rolled source of truth whose first off-by-one
# reintroduces the exact crash this preparation exists to avoid — BoltzGen builds its
# entities from SEQRES and then indexes `entity.subchains[0]`
# (BoltzGen/src/boltzgen/data/parse/pdb_parser.py:39), so a SEQRES declaring 129
# residues against 118 surviving ATOM records dies with `IndexError: list index out of
# range`. It also keeps a dropped His-tag from being recoverable out of the header
# after its atoms are gone. Targets that come in through the "provide a sequence" path
# already reach the tools without SEQRES, so this is not a new shape of input.
_PDB_HEADER_KEEP = ("HEADER", "TITLE ", "CRYST1")

_WATER_RESIDUES = ("HOH", "DOD", "WAT")


def _pdb_chain_ca_residues(lines: list[str], chain_id: str) -> tuple[list[tuple[str, str]], str]:
    """Ordered (resSeq, iCode) keys and the 1-letter sequence of chain_id's CA atoms.

    Mirrors extract_sequence_from_pdb: element i of the key list is residue i of the
    returned sequence, so selecting residues by these keys keeps the prepared structure
    and cfg["target_sequence"] in step.

    Takes already-read lines rather than a path, because prepare_target_pdb reads the
    source once and then rewrites it; extract_sequence_from_pdb and
    pdb_chain_residue_numbers stay as they are, since they are path-based and do not
    filter altLoc the way a structure being rewritten must.
    """
    keys: list[tuple[str, str]] = []
    seq: list[str] = []
    seen: set = set()
    for line in lines:
        if line[:4] != "ATOM" or len(line) < 27:
            continue
        if line[12:16].strip() != "CA":
            continue
        # EXACT chain match, not case-folded. PDB chain IDs are case-sensitive and
        # available_chains() offers both cases separately, so folding them here made a
        # file with chains "A" and "a" keep BOTH while the report said it dropped
        # nothing -- and where their residue numbers do not collide, chain `a`'s
        # residues entered chain A's key list as if they were chain A's. Deposits with
        # more than 26 chains routinely use lowercase ids.
        if line[21].strip() != chain_id:
            continue
        if line[16].strip() not in ("", "A"):
            continue
        key = (line[22:26].strip(), line[26].strip())
        if key in seen:
            continue
        seen.add(key)
        keys.append(key)
        seq.append(AA3TO1.get(line[17:20].strip().upper(), "X"))
    return keys, "".join(seq)


def _ter_record(serial: int, atom_line: str) -> str:
    """TER for the last kept atom of a chain, in fixed PDB columns."""
    return f"TER   {serial:>5}      {atom_line[17:20]} {atom_line[21]}{atom_line[22:27]}"


def prepare_target_pdb(
    src_pdb: Path, dest_pdb: Path, chains: str, target_sequence: str, annotation_src: Path | None = None
) -> dict | None:
    """Write dest_pdb holding only the target: selected chains, no ligands, no waters.

    A stock RCSB file is not a target. On 5O45 (PD-L1) the deposited coordinates carry
    chain A's His6 purification tag AND chain B, an 8-residue inhibitor peptide bound in
    the very epitope a binder has to reach — so BindCraft, RFD3's contigs and BoltzGen's
    `file:` entity were all designing against an occupied site. Trimming the tag out of
    the SEQUENCE (which the wizard offers in Step 3) does not touch the coordinates, and
    run_rfd3.sh recovers each binder as `best_full[len(target_sequence):]`, so sequence
    and coordinates disagreeing is not cosmetic: it glues the leftover tag onto every
    delivered binder with no error at any step.

    Residue numbering is deliberately NOT renumbered: hotspot residue numbers the user
    gave in Step 3 refer to the deposited numbering and must keep resolving.

    Returns a report dict for the caller to print, or None when nothing survived (a
    structure with no CA atoms in the selected chains) — dest_pdb is then not written
    and the caller falls back to copying the source verbatim.
    """
    try:
        raw = src_pdb.read_text(errors="replace").splitlines()
    except OSError:
        return None

    # First model only: an NMR ensemble would otherwise fold every model's atoms into
    # one chain, which is both wrong and a chain the sequence extractor cannot explain.
    lines: list[str] = []
    for line in raw:
        if line[:6] == "ENDMDL":
            break
        lines.append(line)

    # Chain ids keep the case the user chose from available_chains() -- see the note
    # in _pdb_chain_ca_residues about why folding them is not safe.
    wanted = [c.strip() for c in (chains or "A").split(",") if c.strip()] or ["A"]
    keep: set[tuple[str, tuple[str, str]]] = set()
    kept: dict[str, int] = {}
    construct_kept: dict[str, list[str]] = {}
    trim_failed = ""
    for idx, cid in enumerate(wanted):
        keys, seq = _pdb_chain_ca_residues(lines, cid)
        # The first chain is the one cfg["target_sequence"] was extracted from, so it is
        # the only one a sequence trim can speak about. warn_expression_tags only ever
        # removes a prefix or a suffix, so the trimmed sequence is a contiguous
        # substring and its offset identifies exactly which residues to drop.
        if idx == 0 and target_sequence and seq and target_sequence != seq:
            off = seq.find(target_sequence)
            if off >= 0:
                keys = keys[off : off + len(target_sequence)]
            else:
                trim_failed = cid
        # Backstop for the class of bug this whole path exists for: the deposited file
        # already names its construct residues, and we are reading those lines anyway.
        # If any residue we are about to KEEP is SEQADV-flagged as an expression tag /
        # cloning artifact / linker, the sequence trim missed it — say so rather than
        # ship it as designable surface.
        flagged = _pdb_seqadv_construct(lines, cid)
        # For mmCIF input, src_pdb is the file cif_to_pdb_atoms just wrote and has no
        # SEQADV at all, so the depositor's annotation has to come from the CIF itself.
        if not flagged and annotation_src is not None and annotation_src.suffix.lower() in (".cif", ".mmcif"):
            try:
                flagged = _cif_seqdif_construct_by_auth(annotation_src.read_text(errors="replace"), cid)
            except OSError:
                flagged = {}
        still = [f"{k[0]}{k[1]}" for k in keys if k in flagged]
        if still:
            construct_kept[cid] = still
        kept[cid] = len(keys)
        keep.update((cid, k) for k in keys)

    if not keep:
        return None

    dropped_chains: dict[str, int] = {}
    chain_gaps: dict[str, list[str]] = {}
    trimmed = 0
    waters = 0
    ligands: dict[str, int] = {}
    seen_res: set = set()
    for line in lines:
        if line[:4] not in ("ATOM", "HETA") or len(line) < 27:
            continue
        cid = line[21].strip()
        res = line[17:20].strip().upper()
        key = (line[22:26].strip(), line[26].strip())
        if (line[:4], cid, key, res) in seen_res:
            continue
        seen_res.add((line[:4], cid, key, res))
        if line[:4] == "HETA":
            if res in _WATER_RESIDUES:
                waters += 1
            else:
                ligands[res] = ligands.get(res, 0) + 1
                # A HETATM with a CA in a chain we are KEEPING is not a ligand: it is a
                # modified polymer residue (MSE above all -- selenomethionine, the
                # standard SAD-phasing substitution and present in a large share of
                # crystal structures; also MLY/SEP/CSO). Dropping it leaves a HOLE in
                # the kept backbone, and rfd3_target_contig then splits the contig into
                # one more range per hole. The sequence agrees with the structure either
                # way (extract_sequence_from_pdb is ATOM-only, so target_sequence omits
                # it too), which is why nothing downstream errors -- so say it here.
                if cid in wanted and line[12:16].strip() == "CA":
                    chain_gaps.setdefault(cid, []).append(f"{res} {key[0]}{key[1]}")
        elif (cid, key) not in keep:
            if cid in wanted:
                trimmed += 1
            else:
                dropped_chains[cid] = dropped_chains.get(cid, 0) + 1

    out: list[str] = [line.rstrip() for line in lines if line[:6] in _PDB_HEADER_KEEP]
    out.append("REMARK 999 PREPARED BY BINDERSCOUT CONFIGURATOR - THIS IS NOT THE DEPOSITED FILE")
    out.append("REMARK 999 KEPT CHAIN(S): " + ", ".join(f"{c} ({n} RESIDUES)" for c, n in kept.items()))
    if dropped_chains:
        out.append(
            "REMARK 999 DROPPED CHAIN(S): " + ", ".join(f"{c} ({n} RESIDUES)" for c, n in dropped_chains.items())
        )
    out.append(f"REMARK 999 DROPPED {trimmed} TRIMMED RESIDUE(S), {waters} WATER(S), {sum(ligands.values())} HETERO")
    out.append("REMARK 999 SEQRES/LINK/CONECT/ANISOU OMITTED - SEQUENCE DERIVES FROM THE ATOM RECORDS")
    out.append(f"REMARK 999 UNTOUCHED SOURCE KEPT ALONGSIDE AS {src_pdb.name.upper()}")

    serial = 0
    current_chain = None
    last_kept = None
    for line in lines:
        if line[:4] != "ATOM" or len(line) < 27:
            continue
        if line[16].strip() not in ("", "A"):
            continue
        cid = line[21].strip()
        if (cid, (line[22:26].strip(), line[26].strip())) not in keep:
            continue
        if current_chain is not None and cid != current_chain:
            serial += 1
            out.append(_ter_record(serial, last_kept))
        current_chain = cid
        serial += 1
        out.append(f"{line[:6]}{serial:>5}{line[11:].rstrip()}")
        last_kept = line
    if last_kept is not None:
        serial += 1
        out.append(_ter_record(serial, last_kept))
    out.append("END")

    dest_pdb.parent.mkdir(parents=True, exist_ok=True)
    dest_pdb.write_text("\n".join(out) + "\n")
    return {
        "kept": kept,
        "dropped_chains": dropped_chains,
        "trimmed": trimmed,
        "waters": waters,
        "ligands": ligands,
        "trim_failed": trim_failed,
        "construct_kept": construct_kept,
        "chain_gaps": chain_gaps,
    }


def report_target_preparation(report: dict, dest_pdb: Path) -> None:
    """Say out loud what preparation changed — silence here is how BUG-16 stayed hidden."""
    kept = ", ".join(f"{c} ({n} aa)" for c, n in report["kept"].items())
    print_ok(f"Prepared target structure {dest_pdb.name} — kept chain(s) {kept}")
    empty = [c for c, n in report["kept"].items() if not n]
    if empty:
        print_warn(f"  Selected chain(s) {', '.join(empty)} have no amino-acid residues in this file.")
    if report["dropped_chains"]:
        dropped = ", ".join(f"{c} ({n} res)" for c, n in report["dropped_chains"].items())
        print_warn(f"  Dropped unselected chain(s): {dropped}")
        print("    A chain left in the file is part of the target as far as every design tool")
        print("    is concerned — a bound inhibitor peptide or a second copy of the protein")
        print("    occupies the epitope the binder has to reach.")
    if report["trimmed"]:
        print_ok(f"  Dropped {report['trimmed']} residue(s) so the coordinates match target_sequence")
        print("    (the trimmed expression tag; hotspot numbering is unchanged).")
    if report["waters"] or report["ligands"]:
        ligands = ", ".join(f"{n}×{res}" for res, n in sorted(report["ligands"].items()))
        print_ok(f"  Dropped {report['waters']} water(s) and {sum(report['ligands'].values())} heteroatom residue(s)")
        if ligands:
            print(f"    ({ligands})")
    for cid, residues in (report.get("chain_gaps") or {}).items():
        shown = ", ".join(residues[:8]) + (", …" if len(residues) > 8 else "")
        print_warn(f"  Chain {cid} loses {len(residues)} MODIFIED residue(s) with the heteroatoms: {shown}")
        print("    These are polymer residues written as HETATM (MSE is selenomethionine), so the")
        print("    kept backbone now has a gap at each one and the RFD3 contig gains a range per")
        print("    gap. The sequence matches the structure either way. If the gap matters for this")
        print("    target, prepare the structure by hand and point the run at that file.")
    for cid, residues in (report.get("construct_kept") or {}).items():
        shown = ", ".join(residues[:12]) + (", …" if len(residues) > 12 else "")
        print_warn(f"  Chain {cid} KEEPS {len(residues)} residue(s) the depositor flagged as construct: {shown}")
        print("    SEQADV marks these as an expression tag / cloning artifact / linker — not part")
        print("    of the biological target. They stay designable surface and go into the shared")
        print('    target-MSA cache key. Set "trim_construct_tag": true in the --config file (or')
        print("    accept the tag trim in Step 3 of the wizard) and regenerate, or keep hotspots")
        print("    off them on purpose.")
    if report["trim_failed"]:
        print_warn(f"  cfg['target_sequence'] is not a contiguous part of chain {report['trim_failed']} as built.")
        print("    No residues were trimmed from it, so sequence and coordinates may disagree.")
    print(f"  The untouched source is kept alongside it in {dest_pdb.parent}")


def parse_hotspots(hotspot_str: str) -> list:
    """Parse '1-10,20' → [1, 2, ..., 10, 20]. Returns [] for blank."""
    if not hotspot_str:
        return []
    result = []
    for part in hotspot_str.replace(" ", "").split(","):
        if "-" in part:
            lo, hi = part.split("-", 1)
            result.extend(range(int(lo), int(hi) + 1))
        else:
            result.append(int(part))
    return result


def rfd3_lacks_hotspots(cfg: dict) -> bool:
    """True when RFD3 has no hotspot residue to aim at (the tool-specific value wins over the global one)."""
    return not (cfg.get("rfd3_hotspots") or cfg.get("hotspots") or "").strip()


def print_rfd3_needs_hotspots() -> None:
    """Say why a hotspot-less RFD3 run is refused, and both ways out.

    RFD3 REQUIRES hotspots; hotspots are optional for every other tool, and that is a fact about
    RFD3, not a gap in the wizard. `infer_ori_strategy: hotspots` is load-bearing in its input YAML
    and asserts inside RFD3 (after the model has loaded) when no hotspot exists. The tempting
    workaround, `infer_ori_strategy: com`, removes the crash and makes the output worse than
    useless: it centres the binder on the whole fixed motif's centre of mass, so it nucleates inside
    the target and grows as an extended coil that passes every downstream gate (measured: binder Rg
    23.1 A vs 10.9 A, DSSP helix 0.27 vs 0.85, n_chainbreaks 0 either way). A silent generator of
    unfoldable backbones is the worst of the three outcomes, so refuse, before any GPU is committed.
    """
    print_fail("RFD3 needs hotspot residues and none are configured.")
    print(
        "  Without them RFD3 centres the binder on the whole target's centre of\n"
        "  mass and silently produces extended coils that pass every quality gate\n"
        "  (measured: Rg 23.1 A vs 10.9 A, helix 0.27 vs 0.85). It is not safe to\n"
        "  guess a default, so this run is refused rather than wasted.\n"
        "\n"
        "  Fix either way:\n"
        '    * set hotspots for the campaign, e.g.  "hotspots": "56,115,123"\n'
        '      (or "rfd3_hotspots" to scope them to RFD3 alone), then re-run; or\n'
        '    * leave RFD3 out of this campaign:  "rfd3": false  in tools_enabled\n'
        "      (or untick it in the wizard) and use another tool.\n"
        "\n"
        "  The binderscout-target-analyst skill proposes hotspots for a target if\n"
        "  you do not have them yet."
    )


def hotspots_to_boltzgen_str(hotspot_str: str) -> str:
    """Expand '1-10,20' → '1,2,3,4,5,6,7,8,9,10,20' for BoltzGen YAML."""
    return ",".join(str(n) for n in parse_hotspots(hotspot_str))


# ─── Directory / preset helpers ───────────────────────────────────────────────


def list_presets(directory, suffix=".json"):
    """Return sorted list of preset stem names in a directory."""
    d = Path(directory)
    if not d.is_dir():
        return []
    return sorted(p.stem for p in d.glob(f"*{suffix}"))


def print_tree(run_dir: Path, tools_enabled: dict, cfg: dict | None = None):
    """Print a colored ASCII tree of what will be created."""
    name = run_dir.name
    is_cif = cfg and Path(cfg.get("target_pdb_src", "")).suffix.lower() in (".cif", ".mmcif")
    print(f"\n  {BOLD}{name}/{RESET}")
    print(f"  ├── {CYAN}target/{RESET}")
    if is_cif:
        print("  │   ├── <target>.cif  (untouched source)")
        print("  │   ├── <target>_original.pdb  (converted, untouched)")
    else:
        print("  │   ├── <target>_original.pdb  (untouched source)")
    print("  │   └── <target>.pdb  (prepared: selected chains only, no ligands/waters)")
    if tools_enabled.get("mosaic"):
        print(f"  ├── {CYAN}mosaic/{RESET}")
        print("  │   └── hallucinate.py")
    if tools_enabled.get("boltzgen"):
        nanobody = cfg and cfg.get("boltzgen_mode") == "nanobody"
        print(f"  ├── {CYAN}boltzgen/{RESET}")
        if nanobody:
            print("  │   ├── nanobody_scaffolds/  ← 4 × .yaml + .cif")
        print("  │   ├── config.yaml")
        print("  │   └── outputs/")
    if tools_enabled.get("bindcraft"):
        print(f"  ├── {CYAN}bindcraft/{RESET}")
        print("  │   ├── target_settings.json")
        print("  │   ├── filters.json")
        print("  │   ├── advanced.json")
        print("  │   └── outputs/")
    if tools_enabled.get("bindcraft2"):
        print(f"  ├── {CYAN}bindcraft2/{RESET}")
        print("  │   ├── campaign.json")
        print("  │   ├── 1_Trajectories/")
        print("  │   ├── 2_Refolded/")
        print("  │   └── 3_Ranked/")
    if tools_enabled.get("pxdesign_local"):
        print(f"  ├── {CYAN}pxdesign/{RESET}")
        print("  │   ├── input.yaml")
        print("  │   └── outputs/")
    if tools_enabled.get("evaluator"):
        print(f"  ├── {CYAN}evaluate/{RESET}")
        print("  │   └── evaluate_report/")
    scripts = [script for _key, script, _label, _subdir in enabled_tools(tools_enabled)]
    if tools_enabled.get("evaluator"):
        scripts.append("run_evaluate.sh")
    scripts.append("run_all.sh")
    for i, s in enumerate(scripts):
        prefix = "└──" if i == len(scripts) - 1 else "├──"
        print(f"  {prefix} {GREEN}{s}{RESET}")
    print()


# ─── Config writers ───────────────────────────────────────────────────────────


def write_bindcraft_target(path: Path, cfg: dict):
    settings = {
        "design_path": str(cfg["run_dir"] / "bindcraft" / "outputs") + "/",
        "binder_name": cfg["name"],
        "starting_pdb": str(cfg["target_pdb"]),
        "chains": cfg["chains"],
        "target_hotspot_residues": cfg["hotspots"] if cfg["hotspots"] else None,
        "lengths": [
            cfg.get("bindcraft_min_length", cfg["min_length"]),
            cfg.get("bindcraft_max_length", cfg["max_length"]),
        ],
        "number_of_final_designs": cfg.get("bindcraft_n_designs", cfg["n_designs"]),
    }
    path.write_text(json.dumps(settings, indent=4))


def copy_bindcraft_preset(src_dir: Path, stem: str, dest: Path):
    shutil.copy2(src_dir / f"{stem}.json", dest)


# BoltzGen over-generates and then filters down to --budget, so the intermediate pool
# is a real knob -- but it defaulted to a flat 10 000 and was never reconciled with the
# number of designs the user asked for. An `n_designs: 1` smoke test therefore carried
# `--num_designs 10000`: measured on an RTX 3090, 1000 dataloader steps at ~53 s/step,
# ETA 14 h 53 m, for ONE requested design, while every other tool honoured the count
# (BindCraft 1, Protein-Hunter 1, RFD3 1x10 backbones). A first run on new hardware is
# exactly where a smoke test belongs, and it waited overnight for one tool.
#
# Scale the pool with the request, with a floor so the filtering still has something to
# filter, and keep cfg["boltzgen_intermediate"] as the explicit override for anyone who
# knows they want a production-sized pool.
_BOLTZGEN_INTERMEDIATE_FLOOR = 50
_BOLTZGEN_INTERMEDIATE_PER_DESIGN = 100
# Same 3090 measurement: 10 000 designs in ~14 h 53 m == 5.35 s of GPU time each.
_BOLTZGEN_SECONDS_PER_DESIGN = 5.35
# The one other BoltzGen step cost measured in this repo: the final diversity filter, ~15 s
# whatever the pool size (see the BoltzGen tool notes under .claude/skills). The remaining
# steps -- inverse folding, Boltz-2 folding, monomer re-folding, analysis -- have NO measured
# cost here, which is why the estimate is stated as a floor.
_BOLTZGEN_FILTER_SECONDS = 15


def boltzgen_intermediate_default(n_designs: int) -> int:
    """Intermediate pool implied by a requested design count."""
    return max(_BOLTZGEN_INTERMEDIATE_FLOOR, _BOLTZGEN_INTERMEDIATE_PER_DESIGN * int(n_designs))


def boltzgen_budget(cfg: dict) -> int:
    """BoltzGen --budget: the per-tool override when set, else the global design count.

    One resolver, because there were three answers. `--budget` in the executed script
    and settings.json's "budget" both read cfg["n_designs"] directly and ignored
    cfg["boltzgen_budget"] -- the per-tool override the wizard explicitly prompts for --
    while the YAML header comment and the Step-8 summary did consult it. So a wizard run
    with budget 20 over a global n_designs of 10 showed the operator 20 before the run
    started and passed --budget 10 to BoltzGen.

    cfg["n_designs"] is indexed, not .get(): the fallback has to exist, and preflight
    naming a missing key beats silently designing one binder.
    """
    return int(cfg.get("boltzgen_budget") or cfg["n_designs"])


def boltzgen_intermediate(cfg: dict) -> int:
    """BoltzGen --num_designs: the explicit override when set, else derived from the count."""
    override = cfg.get("boltzgen_intermediate")
    if override:
        return int(override)
    return boltzgen_intermediate_default(boltzgen_budget(cfg))


def boltzgen_cost_note(n_intermediate: int) -> str:
    """ "10,000 intermediate designs (at least ~15 h on one 24 GB GPU ...)" -- a FLOOR, before it is paid.

    The intermediate pool IS the BoltzGen runtime, and it is the one number in the
    Step-8 summary that can turn a one-design smoke test into an overnight job.
    Evaluator/evaluate.sh already states its costs before spending them rather than
    reporting them afterwards; this is the same thing a prompt earlier.

    Only the design step (5.35 s per intermediate design) and the final filter (~15 s) have a
    measured cost in this repo. BoltzGen also runs inverse folding, Boltz-2 folding of the
    complex and of the binder alone, and analysis, none of which is costed here -- the earlier
    wording, "~N on one 24 GB GPU", priced only the first of them and understated a 1-design
    smoke run by about 3x in a live demo. So this is a lower bound, and says so.
    """
    seconds = n_intermediate * _BOLTZGEN_SECONDS_PER_DESIGN + _BOLTZGEN_FILTER_SECONDS
    hours = seconds / 3600
    span = f"~{round(hours * 60)} min" if hours < 1 else f"~{hours:.0f} h"
    return (
        f"{n_intermediate:,} intermediate designs (at least {span} on one 24 GB GPU: the design step and the "
        "filter only; inverse folding, Boltz-2 folding and analysis come on top)"
    )


def write_boltzgen_yaml(path: Path, cfg: dict):
    """
    Generate a BoltzGen design-specification YAML.

    protein mode  — designed protein chain with a length range (default)
    nanobody mode — four CDR-redesign scaffold YAMLs instead of a free chain
    """
    target_pdb = str(cfg["target_pdb"])
    chain_ids = [c.strip() for c in cfg["chains"].split(",") if c.strip()]
    nanobody = cfg.get("boltzgen_mode") == "nanobody"

    lines = [
        f"# BoltzGen design specification for {cfg['name']}",
        f"# Mode: {'nanobody scaffold CDR redesign' if nanobody else 'de-novo protein binder'}",
        "# Generated by BinderScout Configurator",
        "#",
        "# Run with:",
        "#   boltzgen run config.yaml \\",
        "#       --output outputs/ \\",
        "#       --protocol protein-anything \\",
        f"#       --num_designs {boltzgen_intermediate(cfg)} \\",
        f"#       --budget {boltzgen_budget(cfg)}",
        "",
        "entities:",
    ]

    if nanobody:
        lines += [
            "  # Nanobody scaffolds: CDR loops (H1/H2/H3) will be redesigned",
            "  - file:",
            "      path:",
        ]
        for n in NANOBODY_SCAFFOLD_NAMES:
            lines.append(f"        - nanobody_scaffolds/{n}.yaml")
    else:
        lines += [
            "  # Designed binder chain: uniform random length in the given range",
            "  - protein:",
            # NOT hardcoded "B": a multi-chain target (e.g. a pMHC: MHC heavy + b2m
            # + peptide) already occupies B, and two entities sharing a chain id is a
            # malformed spec. Take the first letter the target does not use.
            f"      id: {next(c for c in 'BCDEFGHIJKLMNOPQRSTUVWXYZ' if c not in chain_ids)}",
            f"      sequence: {cfg.get('boltzgen_min_length', cfg['min_length'])}..{cfg.get('boltzgen_max_length', cfg['max_length'])}",
        ]

    lines += [
        "",
        "  # Target protein loaded from the copied PDB",
        "  - file:",
        f'      path: "{target_pdb}"',
        "      include:",
    ]

    for c in chain_ids:
        lines.append("        - chain:")
        lines.append(f"            id: {c}")

    if cfg["hotspots"]:
        binding_str = hotspots_to_boltzgen_str(cfg["hotspots"])
        lines.append("      binding_types:")
        # ONLY the primary chain. The hotspot numbers are residue ids in the chain
        # the operator read them off -- chains[0]. Writing them against every chain
        # of a multi-chain target asks for residue 150 of a 10-residue peptide, and
        # BoltzGen refuses the whole run with "Specified end ... is higher than the
        # length of the chain" (measured on a pMHC target, 2026-10-29). The other
        # target chains are still included above; they simply carry no binding
        # constraint, which is what "the epitope is on chain A" means.
        lines.append("        - chain:")
        lines.append(f"            id: {chain_ids[0]}")
        lines.append(f"            binding: {binding_str}")

    lines.append('      structure_groups: "all"')
    lines.append("")

    path.write_text("\n".join(lines))


def copy_nanobody_scaffolds(dest_dir: Path):
    """
    Copy the four nanobody scaffold pairs (YAML + CIF) from the BoltzGen
    example directory into dest_dir.
    """
    dest_dir.mkdir(parents=True, exist_ok=True)
    for name in NANOBODY_SCAFFOLD_NAMES:
        for ext in (".yaml", ".cif"):
            src = NANOBODY_SCAFFOLDS_SRC / f"{name}{ext}"
            shutil.copy2(src, dest_dir / f"{name}{ext}")


def hotspots_to_epitope_idx(cfg: dict) -> list[int] | None:
    """Map configured hotspot residue numbers to 0-based indices into the Mosaic
    target sequence (what BinderTargetContact.epitope_idx expects).

    Prefers the target PDB residue order (His-tag/offset safe: the PDB-derived
    sequence is located within target_sequence to recover any N-terminal offset).
    Falls back to treating hotspots as 1-based positions in target_sequence when
    no PDB is available. Returns None when no hotspots are configured.
    """
    hotspots_str = cfg.get("mosaic_hotspots", "") or cfg.get("hotspots", "") or ""
    hotspot_list = parse_hotspots(hotspots_str) if hotspots_str.strip() else []
    if not hotspot_list:
        return None
    target_seq = cfg.get("target_sequence", "") or ""
    target_pdb = str(cfg.get("target_pdb", "") or "")
    # The wizard stores the chain selection in cfg["chains"] (Step 3). Neither "target_chain"
    # nor "chain" is ever assigned, so those lookups always fell through to "A" and hotspot
    # residue numbers were resolved against chain A no matter what the user picked.
    chain = (cfg.get("chains") or "A").split(",")[0].strip() or "A"
    resnums = pdb_chain_residue_numbers(target_pdb, chain) if target_pdb else []
    if resnums:
        pdb_seq = extract_sequence_from_pdb(target_pdb, chain) or ""
        offset = target_seq.find(pdb_seq) if (pdb_seq and pdb_seq in target_seq) else 0
        if offset < 0:
            offset = 0
        pos = {rn: i for i, rn in enumerate(resnums)}
        idx = sorted(offset + pos[r] for r in hotspot_list if r in pos)
    else:
        idx = sorted(r - 1 for r in hotspot_list if 0 < r <= len(target_seq)) if target_seq else []
    return idx or None


def write_mosaic_hallucinate(path: Path, cfg: dict):
    """
    Copy hallucinate_binderscout.py and inject run parameters into the
    BINDERSCOUT PARAMETERS block at the top of the file.
    """
    content = MOSAIC_HALLUCINATE_SRC.read_text()

    # The template hallucinates against ONE target sequence (TARGET_SEQUENCE feeds a
    # single TargetChain, the target-MSA cache key and the epitope indices alike), so a
    # multi-chain target would silently be reduced to its primary chain. Refuse instead.
    #
    # This is the configure-time half of campaign P-59: Protein-Hunter, the other
    # sequence-fed tool, shipped 400 designs against the bare HLA heavy chain of a
    # three-chain pMHC -- no peptide, no beta-2m -- and reported ipTM 0.82 about a
    # complex that was not the target. Nothing downstream can detect that, and the arm
    # cost ~9 h. Protein-Hunter's own CLI took the other chains once we passed them;
    # Mosaic's template genuinely cannot yet, so refusing is the honest answer. Give
    # Mosaic a single-chain target, or run a structure-fed tool for this target.
    chain_seqs = cfg_target_chain_sequences(cfg)
    if len(chain_seqs) > 1:
        named = ", ".join(f"{e['chain']} ({len(e['sequence'])} aa)" for e in chain_seqs)
        raise RuntimeError(
            "Mosaic takes a single target sequence, but "
            f"{len(chain_seqs)} chains are targeted: {named}. It would design against "
            f"chain {chain_seqs[0]['chain']} alone and the other chains would be absent "
            "from every predicted complex -- a silently wrong run. Target one chain with "
            "Mosaic, or use a structure-fed tool (RFD3, RFD4, BoltzGen, BindCraft, "
            "BindCraft 2, PXDesign, Proteina-Complexa) for a multi-chain target."
        )

    target_pdb_path = str(cfg.get("target_pdb", ""))
    epitope_idx = hotspots_to_epitope_idx(cfg)

    old_block = (
        'TARGET_SEQUENCE = "REPLACE_ME"  # target protein sequence\n'
        'TARGET_PDB = ""  # path to target PDB (used as structural template; blank = predict from sequence)\n'
        "N_DESIGNS = 100  # Stage 1: how many designs to generate per length\n"
        "TOP_K = 5  # Stage 2: how many top designs to refold and export PDB\n"
        "MIN_LENGTH = 65  # minimum binder length (aa)\n"
        "MAX_LENGTH = 100  # maximum binder length (aa)\n"
        "LENGTH_STEP = 5  # step between scanned lengths; set MIN=MAX for a single length\n"
        "EPITOPE_IDX = None  # 0-based target-residue indices the binder must contact (hotspots); None = whole surface"
    )
    # SS_BIAS is injected separately: it sits below a long comment block in the template,
    # so folding it into the verbatim-matched block above would make the drift guard
    # depend on that prose staying byte-identical.
    old_ss = 'SS_BIAS = "none"  # "none" | "helix" | "compact" | "helix+compact"'
    new_block = (
        f"TARGET_SEQUENCE = {cfg['target_sequence']!r}  # target protein sequence\n"
        f"TARGET_PDB = {target_pdb_path!r}  # path to target PDB (structural template)\n"
        f"N_DESIGNS = {cfg.get('mosaic_n_designs', 100)}  # Stage 1: how many designs to generate per length\n"
        f"TOP_K = {cfg.get('mosaic_top_k', min(5, cfg['n_designs']))}  # Stage 2: how many top designs to refold and export PDB\n"
        f"MIN_LENGTH = {cfg.get('mosaic_min_length', cfg['min_length'])}  # minimum binder length (aa)\n"
        f"MAX_LENGTH = {cfg.get('mosaic_max_length', cfg['max_length'])}  # maximum binder length (aa)\n"
        f"LENGTH_STEP = {cfg.get('mosaic_length_step', 5)}  # step between scanned lengths; set MIN=MAX for a single length\n"
        f"EPITOPE_IDX = {epitope_idx!r}  # 0-based target-residue indices the binder must contact (hotspots); None = whole surface"
    )

    if old_block not in content:
        # Fatal, not a warning. Writing the file anyway ships a hallucinate.py whose
        # TARGET_SEQUENCE is still the "REPLACE_ME" placeholder and whose EPITOPE_IDX
        # is still None — a script that looks runnable, runs, and designs against the
        # wrong target with no hotspots. A warning on stdout does not survive a
        # generate-now-launch-later workflow, and the placeholder has leaked far enough
        # downstream before that the evaluator carries a REPLACE_ME guard of its own.
        print_fail(f"Mosaic template has drifted: {MOSAIC_HALLUCINATE_SRC}")
        print_warn("  Its BINDERSCOUT PARAMETERS block does not match what the configurator injects.")
        print_warn("  Most likely the Mosaic checkout predates a template change — re-run")
        print_warn(f"  `{_INVOKE} install --tool mosaic`, or point MOSAIC_HALLUCINATE_SRC at the")
        print_warn("  repo copy in binderscout_examples/.")
        sys.exit(1)

    content = content.replace(old_block, new_block)

    # Geometry bias. Injected even at its default, so the generated script records what it
    # ran with rather than leaving the reader to infer it from the template's default.
    ss_bias = str(cfg.get("mosaic_ss_bias", "none"))
    valid = {"none", "helix", "compact", "helix+compact"}
    if ss_bias not in valid:
        print_fail(f"mosaic_ss_bias={ss_bias!r} is not one of {sorted(valid)}")
        sys.exit(1)
    if old_ss not in content:
        print_fail(f"Mosaic template has drifted: no SS_BIAS line in {MOSAIC_HALLUCINATE_SRC}")
        print_warn(f"  Re-run `{_INVOKE} install --tool mosaic`, or point")
        print_warn("  MOSAIC_HALLUCINATE_SRC at the repo copy in binderscout_examples/.")
        sys.exit(1)
    content = content.replace(old_ss, f'SS_BIAS = {ss_bias!r}  # "none" | "helix" | "compact" | "helix+compact"', 1)

    path.write_text(content)


def write_run_bindcraft(path: Path, cfg: dict):
    run_dir = cfg["run_dir"]
    name = cfg["name"]
    target_seq = cfg.get("target_sequence", "")
    chains_str = cfg.get("chains", "A")
    hotspots_str = cfg.get("hotspots", "") or ""

    settings_block = _settings_json_block(
        tool="bindcraft",
        settings_dir_var="SETTINGS_DIR",
        conda_env="BindCraft",
        version_dict_inner="""
    "binderscout_git_sha": "$GIT_SHA",
    "binderscout_git_branch": "$GIT_BRANCH",
    "bindcraft_repo_git_sha": "$BINDCRAFT_SHA\"""",
        target_dict_inner=f"""
    "name": "{name}",
    "pdb": "{_ref(cfg["target_pdb"], run_dir)}",
    "sequence": "{target_seq}",
    "length": {len(target_seq)},
    "chains": "{chains_str}",
    "hotspots": "{hotspots_str}\"""",
        design_params_inner=f"""
    "min_binder_length": {cfg.get("bindcraft_min_length", cfg["min_length"])},
    "max_binder_length": {cfg.get("bindcraft_max_length", cfg["max_length"])},
    "number_of_final_designs": {cfg.get("bindcraft_n_designs", cfg["n_designs"])},
    "filter_preset": "{cfg.get("filter_preset", "")}",
    "advanced_preset": "{cfg.get("advanced_preset", "")}",
    "settings_json": "$SETTINGS",
    "filters_json": "$FILTERS",
    "advanced_json": "$ADVANCED\"""",
        extra_env_inner=f'\nBINDCRAFT_SHA=$(git -C "{_ref(BINDCRAFT_DIR)}" rev-parse HEAD 2>/dev/null || echo "unknown")',
    )

    content = (
        f"""\
#!/usr/bin/env bash
# Run BindCraft for {cfg["name"]}
# Generated by BinderScout Configurator
set -euo pipefail

{_locate_block(tool_configs=True)}
BINDCRAFT_DIR="{_ref(BINDCRAFT_DIR)}"
SETTINGS_DIR="$RUN_DIR/bindcraft"
SETTINGS="$RUN_DIR/bindcraft/target_settings.json"
FILTERS="$RUN_DIR/bindcraft/filters.json"
ADVANCED="$RUN_DIR/bindcraft/advanced.json"

# Robust conda init — works in non-interactive shells (no conda on PATH by default)
# set +u: conda activate.d scripts (e.g. binutils) may reference unbound variables
set +u
_conda_found=false
for _conda_sh in \\
{_conda_head()}
    "${{HOME}}/miniforge3/etc/profile.d/conda.sh" \\
    "${{HOME}}/mambaforge/etc/profile.d/conda.sh" \\
    "${{HOME}}/miniconda3/etc/profile.d/conda.sh" \\
    "${{HOME}}/anaconda3/etc/profile.d/conda.sh" \\
    "/opt/conda/etc/profile.d/conda.sh" \\
    "/opt/miniforge3/etc/profile.d/conda.sh"; do
    # shellcheck disable=SC1090
    [[ -f "$_conda_sh" ]] && {{ source "$_conda_sh"; _conda_found=true; break; }}
done
[[ "$_conda_found" == true ]] || {{ echo "ERROR: conda not found — install Miniconda or Miniforge first." >&2; exit 1; }}
conda activate BindCraft
set -u

# aarch64 / GB10: run on the GPU, but cap it in ABSOLUTE terms.
# Two things are different here and both bite. (1) jax must be >= 0.6.2 -- 0.4.34's
# LLVM has no sm_121, so AF2 dies at compile with "Unsupported rounding mode for
# conversion". This script no longer forces JAX_PLATFORMS=cpu; that workaround cost
# ~10x (measured 5.40 -> 2.39 s/iter moving to 0.6.2, and CPU is far worse again).
# (2) The GPU pool IS system RAM, so XLA's default fraction of 0.75 reserves ~91 GiB
# of a 121.7 GiB machine and takes the box down.
# tools/gb10-env.sh owns the per-tool budget table (bindcraft = 24 GiB) and also
# joins the MPS server, so prefer it; the inline fallback only exists so a run
# script still caps itself on a checkout that does not have it.
if [[ "$(uname -m)" == "aarch64" ]]; then
    _gb10_env="$(dirname "$BINDCRAFT_DIR")/tools/gb10-env.sh"
    if [[ -r "$_gb10_env" ]]; then
        # shellcheck disable=SC1090
        source "$_gb10_env" && gb10_apply bindcraft
    else
        export XLA_PYTHON_CLIENT_PREALLOCATE=true
        _bc_pool_gib=$(awk '/MemTotal/{{printf "%d", $2/1048576}}' /proc/meminfo)
        _bc_target_gib=${{BINDCRAFT_GPU_GIB:-24}}
        XLA_PYTHON_CLIENT_MEM_FRACTION=$(awk -v t="$_bc_target_gib" -v p="$_bc_pool_gib" \
            'BEGIN{{ if (p <= 0) {{ print "0.200"; exit }} f = t/p; if (f > 0.5) f = 0.5; printf "%.3f", f }}')
        export XLA_PYTHON_CLIENT_MEM_FRACTION
    fi
    # First AF2 compile is ~500 s (Triton autotuning), ~177 s once cached. Key the
    # cache per card: a compiled executable is not portable between GPU models.
    JAX_COMPILATION_CACHE_DIR="${{HOME}}/.cache/jax_bindcraft_$(uname -m)"
    export JAX_COMPILATION_CACHE_DIR
    echo "  aarch64: XLA fraction ${{XLA_PYTHON_CLIENT_MEM_FRACTION:-unset}}, jax compile cache $JAX_COMPILATION_CACHE_DIR"
fi

mkdir -p "$SETTINGS_DIR"
"""
        + settings_block
        + f"""
cd "$BINDCRAFT_DIR"

echo "=== Running BindCraft for {cfg["name"]} ==="
echo "  Settings persisted: $SETTINGS_DIR/settings.json"
python -u ./bindcraft.py \\
    --settings "$SETTINGS" \\
    --filters  "$FILTERS" \\
    --advanced "$ADVANCED"
"""
    )
    path.write_text(content)
    path.chmod(0o755)


# Bash guard that runs one command in its own process group and cleans the group up.
# Kept as a constant so the generated script and its test share one text. It is a plain
# string (not an f-string), so its braces are bash's own.
BOLTZGEN_GROUP_GUARD_BEGIN = "# -- begin process-group guard --"
BOLTZGEN_GROUP_GUARD_END = "# -- end process-group guard --"
BOLTZGEN_GROUP_GUARD = f"""{BOLTZGEN_GROUP_GUARD_BEGIN}
_bg_pid=""
_bg_stop() {{
    trap - EXIT TERM INT HUP
    [[ -n "$_bg_pid" ]] || return 0
    kill -TERM -- "-$_bg_pid" 2>/dev/null || true
    for _bg_i in $(seq 25); do
        kill -0 -- "-$_bg_pid" 2>/dev/null || break
        sleep 0.2
    done
    kill -KILL -- "-$_bg_pid" 2>/dev/null || true
    _bg_pid=""
}}
trap _bg_stop EXIT
trap '_bg_stop; exit 143' TERM
trap '_bg_stop; exit 130' INT
trap '_bg_stop; exit 129' HUP
_bg_run() {{
    setsid "$@" &
    _bg_pid=$!
    wait "$_bg_pid"
}}
{BOLTZGEN_GROUP_GUARD_END}"""


def write_run_boltzgen(path: Path, cfg: dict):
    run_dir = cfg["run_dir"]
    name = cfg["name"]
    target_seq = cfg.get("target_sequence", "")
    chains_str = cfg.get("chains", "A")
    hotspots_str = cfg.get("hotspots", "") or ""

    settings_block = _settings_json_block(
        tool="boltzgen",
        settings_dir_var="SETTINGS_DIR",
        conda_env="BoltzGen",
        version_dict_inner="""
    "binderscout_git_sha": "$GIT_SHA",
    "binderscout_git_branch": "$GIT_BRANCH",
    "boltzgen_repo_git_sha": "$BOLTZGEN_SHA\"""",
        target_dict_inner=f"""
    "name": "{name}",
    "pdb": "{_ref(cfg["target_pdb"], run_dir)}",
    "sequence": "{target_seq}",
    "length": {len(target_seq)},
    "chains": "{chains_str}",
    "hotspots": "{hotspots_str}\"""",
        design_params_inner=f"""
    "mode": "{cfg.get("boltzgen_mode", "protein")}",
    "protocol": "protein-anything",
    "num_designs": {boltzgen_intermediate(cfg)},
    "budget": {boltzgen_budget(cfg)},
    "min_binder_length": {cfg.get("boltzgen_min_length", cfg["min_length"])},
    "max_binder_length": {cfg.get("boltzgen_max_length", cfg["max_length"])},
    "use_kernels": false,
    "config_yaml": "$CONFIG\"""",
        extra_env_inner=f'\nBOLTZGEN_SHA=$(git -C "{_ref(BOLTZGEN_DIR)}" rev-parse HEAD 2>/dev/null || echo "unknown")',
    )

    content = (
        f"""\
#!/usr/bin/env bash
# Run BoltzGen for {cfg["name"]}
# Generated by BinderScout Configurator
set -euo pipefail

{_locate_block(tool_configs=True)}
CONFIG="$RUN_DIR/boltzgen/config.yaml"
SETTINGS_DIR="$RUN_DIR/boltzgen"
OUTPUT_DIR="$RUN_DIR/boltzgen/outputs"

# Robust conda init — works in non-interactive shells (no conda on PATH by default)
# set +u: conda activate.d scripts may reference unbound variables
set +u
_conda_found=false
for _conda_sh in \\
{_conda_head()}
    "${{HOME}}/miniforge3/etc/profile.d/conda.sh" \\
    "${{HOME}}/mambaforge/etc/profile.d/conda.sh" \\
    "${{HOME}}/miniconda3/etc/profile.d/conda.sh" \\
    "${{HOME}}/anaconda3/etc/profile.d/conda.sh" \\
    "/opt/conda/etc/profile.d/conda.sh" \\
    "/opt/miniforge3/etc/profile.d/conda.sh"; do
    # shellcheck disable=SC1090
    [[ -f "$_conda_sh" ]] && {{ source "$_conda_sh"; _conda_found=true; break; }}
done
[[ "$_conda_found" == true ]] || {{ echo "ERROR: conda not found — install Miniconda or Miniforge first." >&2; exit 1; }}
conda activate BoltzGen
set -u

# aarch64/Blackwell: set CUDA arch for Triton JIT compilation
if [[ "$(uname -m)" == "aarch64" ]]; then
    export TORCH_CUDA_ARCH_LIST="12.0"
fi

mkdir -p "$SETTINGS_DIR"
"""
        + settings_block
        + f"""
echo "=== Running BoltzGen for {cfg["name"]} ==="
echo "  Settings persisted: $SETTINGS_DIR/settings.json"

# BoltzGen forks dataloader / worker processes that outlive it when this script is
# terminated, and they keep the GPU busy. Run it in its own session, so it and every
# child share one process group, and signal that whole group when the script exits or
# is told to stop.
{BOLTZGEN_GROUP_GUARD}
_bg_run "$CONDA_PREFIX/bin/boltzgen" run "$CONFIG" \\
    --output "$OUTPUT_DIR" \\
    --protocol protein-anything \\
    --num_designs {boltzgen_intermediate(cfg)} \\
    --budget {boltzgen_budget(cfg)} \\
    --use_kernels false
"""
    )
    path.write_text(content)
    path.chmod(0o755)


def write_run_mosaic(path: Path, cfg: dict):
    run_dir = cfg["run_dir"]
    mosaic_python = MOSAIC_VENV / "bin" / "python"
    name = cfg["name"]
    target_seq = cfg.get("target_sequence", "")
    hotspots_str = cfg.get("mosaic_hotspots", "") or cfg.get("hotspots", "") or ""

    settings_block = _settings_json_block(
        tool="mosaic",
        settings_dir_var="MOSAIC_DIR",
        conda_env="(uv venv: Mosaic/.venv)",
        version_dict_inner="""
    "binderscout_git_sha": "$GIT_SHA",
    "binderscout_git_branch": "$GIT_BRANCH",
    "mosaic_repo_git_sha": "$MOSAIC_SHA\"""",
        target_dict_inner=f"""
    "name": "{name}",
    "pdb": "{_ref(cfg.get("target_pdb", ""), run_dir)}",
    "sequence": "{target_seq}",
    "length": {len(target_seq)},
    "chains": "{cfg.get("chains", "A")}",
    "hotspots": "{hotspots_str}\"""",
        design_params_inner=f"""
    "n_designs_per_length": {cfg.get("mosaic_n_designs", 100)},
    "top_k": {cfg.get("mosaic_top_k", min(5, cfg["n_designs"]))},
    "min_binder_length": {cfg.get("mosaic_min_length", cfg["min_length"])},
    "max_binder_length": {cfg.get("mosaic_max_length", cfg["max_length"])},
    "length_step": {cfg.get("mosaic_length_step", 5)},
    "epitope_idx": {json.dumps(hotspots_to_epitope_idx(cfg))}""",
        # Mosaic runs from a uv venv, not conda: `python` may not be on PATH at all,
        # so resolve the interpreter version from the venv interpreter the script uses.
        extra_env_inner=(
            f'\nMOSAIC_SHA=$(git -C "{_ref(MOSAIC_DIR)}" rev-parse HEAD 2>/dev/null || echo "unknown")'
            '\nPY_VER=$("$MOSAIC_PYTHON" -c \'import sys;print(".".join(map(str,sys.version_info[:3])))\''
            ' 2>/dev/null || echo "unknown")'
        ),
    )

    content = (
        f"""\
#!/usr/bin/env bash
# Run Mosaic for {cfg["name"]}
# Generated by BinderScout Configurator
set -euo pipefail

{_locate_block(tool_configs=True)}
MOSAIC_PYTHON="{_ref(mosaic_python)}"
MOSAIC_DIR="$RUN_DIR/mosaic"

if [[ ! -x "$MOSAIC_PYTHON" ]]; then
    echo "ERROR: Mosaic uv venv not found at $MOSAIC_PYTHON" >&2
    echo "Run: binderscout install --tool mosaic  (or: bash $BINDERSCOUT_DIR/install/install.sh --tool mosaic)" >&2
    exit 1
fi

mkdir -p "$MOSAIC_DIR"
"""
        + settings_block
        + f"""
echo "=== Running Mosaic for {cfg["name"]} ==="
echo "  Settings persisted: $MOSAIC_DIR/settings.json"
cd "$MOSAIC_DIR"
# Extra arguments pass through: `run_mosaic.sh --resume` skips the lengths already in designs.csv.
"$MOSAIC_PYTHON" hallucinate.py "$@"
"""
    )
    path.write_text(content)
    path.chmod(0o755)


def write_pxdesign_yaml(path: Path, cfg: dict):
    """Write PXDesign input YAML for local run (stdlib-only, no PyYAML)."""
    chains_str = cfg.get("pxdesign_chains", cfg.get("chains", "A"))
    chain_ids = [c.strip() for c in chains_str.split(",")]
    hotspots_str = cfg.get("pxdesign_hotspots", "") or cfg.get("hotspots", "") or ""
    hotspot_list = parse_hotspots(hotspots_str) if hotspots_str.strip() else []

    lines = [
        f"binder_length: {cfg['pxdesign_binder_length']}",
        "target:",
        f"  file: {cfg['target_pdb']}",
        "  chains:",
    ]
    # Hotspots belong to the chain their numbers were read off -- chains[0] -- and
    # NOT to every chain of a multi-chain target. Writing them under each chain asks
    # PXDesign for residue 150 of a 99-residue beta-2-microglobulin, and it refuses
    # the whole run: `KeyError: Hotspot residue not found in atom_array: ('B', 150)`
    # (measured on an L40S, 2026-10-29). The other chains are still passed as `all`,
    # which is what "the epitope is on chain A" means. BoltzGen and
    # Proteina-Complexa had the identical defect.
    for cid in chain_ids:
        if hotspot_list and cid == chain_ids[0]:
            hs = ", ".join(str(h) for h in hotspot_list)
            lines.append(f"    {cid}:")
            lines.append(f"      hotspots: [{hs}]")
        else:
            lines.append(f"    {cid}: all")

    path.write_text("\n".join(lines) + "\n")


# ─── Self-locating run scripts ───────────────────────────────────────────────
#
# A generated script used to bake the generating machine's absolute run folder and
# checkout, so a moved or copied run folder silently kept operating on the OLD
# location. Scripts now find themselves (RUN_DIR) and take the checkout from the
# environment, falling back to the location recorded at generation time.

RUN_LOCATION_FILE = ".run_location"
# Last line of the generated locate block: the boundary a test (or a reader) can cut at.
LOCATE_BLOCK_END = "# -- end of locate block --"


def _dq(text: str) -> str:
    """Escape `text` for use inside a bash double-quoted string (nothing stays live)."""
    return re.sub(r'([\\"$`])', r"\\\1", text)


def _ref(path, run_dir=None) -> str:
    """`path` as text for use INSIDE bash double quotes.

    A path under the run folder becomes `$RUN_DIR/...`, one under the checkout becomes
    `$BINDERSCOUT_DIR/...`, and anything else is escaped literally. The run folder is
    tried first because it usually sits inside the checkout (runs/<name>).
    """
    p = Path(str(path))
    for var, root in (("RUN_DIR", run_dir), ("BINDERSCOUT_DIR", BINDERSCOUT_DIR)):
        if root is None:
            continue
        try:
            rel = p.relative_to(root)
        except ValueError:
            continue
        return f"${var}" + ("" if rel == Path(".") else "/" + _dq(rel.as_posix()))
    return _dq(str(p))


def _locate_block(*, checkout: bool = True, tool_configs: bool = False) -> str:
    """Bash that sets RUN_DIR from the script's own location, and BINDERSCOUT_DIR.

    RUN_DIR is where THIS script lives (symlinks resolved), so a moved or copied run
    folder operates on itself. BINDERSCOUT_DIR is the checkout that holds the installed
    tools: the environment wins, otherwise the location recorded at generation time, and
    the script refuses when neither is a checkout.

    `tool_configs`: this script reads a config file written at generation time with
    absolute paths inside it (campaign.json, target_settings.json, ...). Those cannot
    follow a move, so the script refuses -- and says how to regenerate in place --
    rather than silently operating on the old location.
    """
    out = (
        "# -- Locate this run folder and the BinderScout checkout --------------------\n"
        "# RUN_DIR is where THIS script lives (symlinks resolved), so a moved or copied run\n"
        "# folder operates on itself instead of on the folder it was generated in.\n"
        'RUN_DIR="$(cd -P -- "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")" && pwd -P)"\n'
    )
    if checkout:
        out += (
            "# BINDERSCOUT_DIR is the checkout that holds the installed tools: the environment\n"
            "# wins, otherwise the location recorded when this folder was generated.\n"
            f"_BS_RECORDED_DIR={shlex.quote(str(BINDERSCOUT_DIR))}\n"
            'BINDERSCOUT_DIR="${BINDERSCOUT_DIR:-$_BS_RECORDED_DIR}"\n'
            'if [[ ! -f "$BINDERSCOUT_DIR/binderscout.py" ]]; then\n'
            '    echo "ERROR: no BinderScout checkout at $BINDERSCOUT_DIR (the location recorded when this" >&2\n'
            '    echo "       run folder was generated). Set BINDERSCOUT_DIR to the checkout that holds" >&2\n'
            '    echo "       the installed tools, then re-run." >&2\n'
            "    exit 1\n"
            "fi\n"
            "export BINDERSCOUT_DIR\n"
        )
    if tool_configs:
        out += (
            "# The tool config files beside this script hold absolute paths written at\n"
            "# generation time. If this folder has moved they would keep pointing at the old\n"
            "# location, so refuse rather than operate on it.\n"
            f'_BS_GENERATED_AT="$(cat -- "$RUN_DIR/{RUN_LOCATION_FILE}" 2>/dev/null || true)"\n'
            'if [[ "$_BS_GENERATED_AT" != "$RUN_DIR" ]]; then\n'
            '    echo "ERROR: this run folder is not where its tool configs were generated." >&2\n'
            '    echo "       now:        $RUN_DIR" >&2\n'
            '    echo "       generated:  ${_BS_GENERATED_AT:-(unrecorded)}" >&2\n'
            '    echo "       Regenerate them in place:  binderscout configure --config \\"$RUN_DIR/config.json\\"" >&2\n'
            "    exit 1\n"
            "fi\n"
        )
    return out + LOCATE_BLOCK_END + "\n"


def _conda_head() -> str:
    """The first candidates of the generated `for _conda_sh in \\` loop (before the usual locations).

    Environment first, then the checkout's own conda, then whatever conda the caller has
    active (CONDA_EXE), and last the base recorded at generation time -- skipped when it
    is just the checkout's own, which is already listed relative to $BINDERSCOUT_DIR.
    """
    lines = [
        # ${VAR:+...} yields "" when VAR is unset or empty, and -f "" is false. The old
        # "${VAR:-}/etc/profile.d/conda.sh" spelling became /etc/profile.d/conda.sh, so a
        # system-wide conda hook could win over the checkout's own conda.
        '    "${BINDERSCOUT_CONDA:+$BINDERSCOUT_CONDA/etc/profile.d/conda.sh}" \\',
        '    "$BINDERSCOUT_DIR/conda/etc/profile.d/conda.sh" \\',
        '    "${CONDA_EXE:+${CONDA_EXE%/bin/*}/etc/profile.d/conda.sh}" \\',
    ]
    if CONDA_BASE and CONDA_BASE != BINDERSCOUT_DIR / "conda":
        lines.append(f'    "{_dq(str(CONDA_BASE))}/etc/profile.d/conda.sh" \\')
    return "\n".join(lines)


def _activate_env(canonical: str) -> str:
    """Shell lines that `conda activate` `canonical`, or its pre-rename twin when only that exists.

    The env name is RESOLVED, not hardcoded. A box whose env was created under a previous
    project name (`bindmaster_<tool>`) has no `binderscout_<tool>`: the installer reuses the old
    env in place, so a hardcoded name dies in 0 s with `EnvironmentNameNotFound` -- which in a
    scheduler's accounting is indistinguishable from a fast crash. The listing is read by awk
    without an early exit, so `set -o pipefail` cannot turn a match into a SIGPIPE failure.
    """
    legacy = canonical.replace("binderscout_", "bindmaster_", 1)
    return (
        f"_bs_env={canonical}\n"
        "_bs_has_env() { conda env list 2>/dev/null | awk -v n=\"$1\" '$1 == n { f = 1 } END { exit !f }'; }\n"
        f'if ! _bs_has_env "$_bs_env" && _bs_has_env {legacy}; then\n'
        f"    _bs_env={legacy}\n"
        '    echo "NOTE: using the environment created under a previous project name: $_bs_env" >&2\n'
        "fi\n"
        'conda activate "$_bs_env"'
    )


def _settings_json_block(
    *,
    tool: str,
    settings_dir_var: str,
    conda_env: str,
    version_dict_inner: str,
    target_dict_inner: str,
    design_params_inner: str,
    extra_env_inner: str = "",
    gpu_id_var: str = "0",
) -> str:
    """Return a bash snippet that writes a self-describing settings.json before the design step.

    Implements the convention from CLAUDE.md > Conventions > "Per-run settings.json".
    Caller must have already activated the conda env (so `python` is on PATH and
    `git -C "$BINDERSCOUT_DIR" rev-parse HEAD` works).

    Parameters are bash snippets (not full strings) because each tool's version /
    target / design_params dicts have tool-specific keys.  The block resolves
    GIT_SHA / GIT_BRANCH / GPU_NAME / GPU_MEM / PY_VER as bash variables which
    can be referenced inside the inner strings.

    Args:
        tool: Tool name to record under the "tool" key.
        settings_dir_var: Bash variable name (without $) holding the directory
            where settings.json should be written, e.g. "RUN_DIR" → "$RUN_DIR/settings.json".
        conda_env: Name of the conda env, recorded under env.conda_env.
        version_dict_inner: Inner JSON for the "version" object (no surrounding braces).
        target_dict_inner: Inner JSON for the "target" object.
        design_params_inner: Inner JSON for the "design_params" object.
        extra_env_inner: Optional extra bash setup before the heredoc (e.g. tool repo SHA).
        gpu_id_var: GPU index for nvidia-smi -i (default "0").
    """
    return f"""
# ── Persist exact run settings to ${settings_dir_var}/settings.json ─────────
# Convention (CLAUDE.md "Per-run settings.json"): every tool run writes a
# self-describing settings.json into its output subdir BEFORE launching the
# design step, so future sessions can audit `cat <tool>/settings.json` instead
# of grepping run.log.
GIT_SHA=$(git -C "$BINDERSCOUT_DIR" rev-parse HEAD 2>/dev/null || echo "unknown")
GIT_BRANCH=$(git -C "$BINDERSCOUT_DIR" symbolic-ref --short -q HEAD 2>/dev/null || git -C "$BINDERSCOUT_DIR" describe --tags --exact-match HEAD 2>/dev/null || echo "detached")
# `|| echo` is load-bearing: every generated script runs under `set -euo pipefail`, and
# with pipefail a failing nvidia-smi in a command substitution kills the script (exit 127)
# BEFORE the design step. GIT_SHA/GIT_BRANCH/PY_VER above are already guarded this way;
# these two were not, so any host without nvidia-smi on PATH — a CPU login node, a
# container without the NVIDIA runtime, or a wrong --gpu-id — died in the provenance
# block that exists to improve reproducibility.
GPU_NAME=$(nvidia-smi --query-gpu=name --format=csv,noheader -i {gpu_id_var} 2>/dev/null | head -1 || echo "unknown")
GPU_MEM=$(nvidia-smi --query-gpu=memory.total --format=csv,noheader,nounits -i {gpu_id_var} 2>/dev/null | head -1 || echo 0)
# GB10 (DGX Spark) answers this query SUCCESSFULLY and returns the string "[N/A]",
# so the `|| echo 0` above never fires. gpu_memory_mib is the one unquoted value in
# the JSON, so that string lands bare and settings.json stops parsing, on exactly the
# hardware this campaign is meant to run on. Keep the reading only when it is a number.
GPU_MEM=$(printf '%s' "$GPU_MEM" | grep -E '^[0-9]+$' || echo 0)
PY_VER=$(python -c 'import sys;print(".".join(map(str,sys.version_info[:3])))' 2>/dev/null || echo "unknown"){extra_env_inner}
cat > "${settings_dir_var}/settings.json" <<SETTINGS_JSON_EOF
{{
  "tool": "{tool}",
  "started_at": "$(date -u +"%Y-%m-%dT%H:%M:%SZ")",
  "version": {{{version_dict_inner}
  }},
  "target": {{{target_dict_inner}
  }},
  "design_params": {{{design_params_inner}
  }},
  "env": {{
    "conda_env": "{conda_env}",
    "python": "$PY_VER",
    "gpu_id": {gpu_id_var},
    "gpu_name": "$GPU_NAME",
    "gpu_memory_mib": $GPU_MEM
  }}
}}
SETTINGS_JSON_EOF
"""


def _pxdesign_conda_header(cfg: dict) -> str:
    """Return the common bash header for PXDesign run scripts (conda init + env vars)."""
    return f"""\
#!/usr/bin/env bash
# Run PXDesign for {cfg["name"]}
# Generated by BinderScout Configurator
set -euo pipefail

{_locate_block(tool_configs=True)}
PXDESIGN_DIR="{_ref(PXDESIGN_DIR)}"

# Robust conda init
set +u
_conda_found=false
for _conda_sh in \\
{_conda_head()}
    "${{HOME}}/miniforge3/etc/profile.d/conda.sh" \\
    "${{HOME}}/mambaforge/etc/profile.d/conda.sh" \\
    "${{HOME}}/miniconda3/etc/profile.d/conda.sh" \\
    "${{HOME}}/anaconda3/etc/profile.d/conda.sh" \\
    "/opt/conda/etc/profile.d/conda.sh" \\
    "/opt/miniforge3/etc/profile.d/conda.sh"; do
    # shellcheck disable=SC1090
    [[ -f "$_conda_sh" ]] && {{ source "$_conda_sh"; _conda_found=true; break; }}
done
[[ "$_conda_found" == true ]] || {{ echo "ERROR: conda not found." >&2; exit 1; }}
{_activate_env("binderscout_pxdesign")}
export CUDA_HOME="$CONDA_PREFIX"
# deepspeed (reached through protenix) asks for $CUDA_HOME/bin/nvcc at import. The x86_64 env carries one; the
# aarch64 env does not (CUDA is system-wide there), and the run then died in seconds with FileNotFoundError.
# Use the env's CUDA only if it has an nvcc, else the nvcc on PATH, else the system install.
if [[ ! -x "$CUDA_HOME/bin/nvcc" ]]; then
    _nvcc="$(command -v nvcc 2>/dev/null || true)"
    if [[ -n "$_nvcc" ]]; then
        CUDA_HOME="$(dirname "$(dirname "$(readlink -f "$_nvcc")")")"
    elif [[ -x /usr/local/cuda/bin/nvcc ]]; then
        CUDA_HOME=/usr/local/cuda
    fi
    export CUDA_HOME
fi
# conda-forge's cuda target dir is named for the platform: targets/x86_64-linux on x86_64, targets/sbsa-linux on aarch64.
CUDA_TARGET_DIR="$CONDA_PREFIX/targets/x86_64-linux"
for _t in "$CONDA_PREFIX"/targets/*-linux; do
    [[ -d "$_t" ]] && {{ CUDA_TARGET_DIR="$_t"; break; }}
done

# Surface CUDA dev headers + libs for PyTorch's JIT compiler.
# - cuda_runtime_api.h ships only under $CONDA_PREFIX/targets/<arch>-linux/include
#   (conda-forge cuda-cudart-dev layout), not under $CONDA_PREFIX/include.
# - cuBLAS / cuDNN / NCCL dev headers ship via the pip nvidia-*-cu12 wheels at
#   site-packages/nvidia/<lib>/include — needed by protenix's JIT layer-norm op.
# Without this, the first 'pxdesign pipeline' run dies with
#   "fatal error: cuda_runtime_api.h: No such file or directory"
# and "fatal error: cublas_v2.h: No such file or directory".
NVIDIA_DIR="$CONDA_PREFIX/lib/python3.11/site-packages/nvidia"
if [[ -d "$NVIDIA_DIR" ]]; then
    NVIDIA_INC=$(ls -d "$NVIDIA_DIR"/*/include 2>/dev/null | tr '\\n' ':' | sed 's/:$//')
    NVIDIA_LIB=$(ls -d "$NVIDIA_DIR"/*/lib 2>/dev/null | tr '\\n' ':' | sed 's/:$//')
    export CPATH="${{NVIDIA_INC}}:$CUDA_TARGET_DIR/include${{CPATH:+:$CPATH}}"
    export LIBRARY_PATH="${{NVIDIA_LIB}}:$CUDA_TARGET_DIR/lib${{LIBRARY_PATH:+:$LIBRARY_PATH}}"
    export LD_LIBRARY_PATH="${{NVIDIA_LIB}}${{LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}}"
fi
set -u

# aarch64/Blackwell: CUDA arch list and JAX CPU-only mode
if [[ "$(uname -m)" == "aarch64" ]]; then
    export TORCH_CUDA_ARCH_LIST="12.0"
    export JAX_PLATFORMS=cpu
fi

cd "$PXDESIGN_DIR"
"""


def _pxdesign_sequence_collector(top_per_length: int = 0) -> str:
    """Return shell snippet that extracts binder sequences from PXDesign pipeline outputs.

    Preferred input: summary.csv from each per-length pipeline run.  It is ranked
    by PXDesign's pre_filter_extended (or pre_filter_preview), which buckets on both
    AF2 (af2_opt_success / af2_easy_success) and Protenix (ptx_success /
    ptx_basic_success) signals, then breaks ties by Protenix ipTM (extended) or AF2
    unscaled_i_pAE (preview).  rank=1 is best.

    NOT filtered_summary.csv, which this used to read: PXDesign's own
    ``cleanup_outputs()`` unlinks it during the run, before this collector executes,
    so that glob never matched once and every run silently took the unranked
    fallback.  summary.csv holds the same rows and survives, because it is written
    two levels below the directory cleanup empties.  Note its AF2 metrics are
    RENAMED by ``trim_summary_df`` (i_pTM -> af2_iptm, and so on) and it carries no
    per-design ``name`` column, both of which this snippet handles.

    If top_per_length > 0, only the top K rows (by rank) per length are kept.

    Falls back to per-seed sample_level_output.csv (unranked) and finally to CIF
    parsing if no summary CSV is present.

    Reads the run folder from the script's `$RUN_DIR` (exported here for the python
    child), so it follows the folder when it moves.
    """
    return f"""
# ============================================================
# Collect binder sequences from PXDesign pipeline outputs
# ============================================================
echo ""
echo "=== Collecting binder sequences ==="
export RUN_DIR
python3 -c "
import csv, os, re, sys
from pathlib import Path

pxd_dir = Path(os.environ['RUN_DIR']) / 'pxdesign'
TOP_PER_LENGTH = {int(top_per_length)}
rows = []

def _to_float(v, default=float('-inf')):
    try:
        return float(str(v).strip('[]'))
    except (TypeError, ValueError):
        return default

def _row_from(r, slcsv, length_val):
    seq = r.get('sequence', '').strip()
    if not seq or set(seq) == {{'X'}}:
        return None
    rank = r.get('rank', '').strip()
    # summary.csv carries no per-design 'name', so without this every row would
    # get the id 'pxdesign_summary'. task_name is constant per file and rank is
    # unique within it; the pair is the same id PXDesignExtractor._make_id
    # builds, so the collector and a direct read agree on identity.
    ident = '_'.join(p for p in (r.get('task_name', '').strip(), rank) if p)
    name = r.get('name') or r.get('design_id') or ident or slcsv.stem
    return {{
        'design_id': f'pxdesign_{{name}}',
        'sequence': seq,
        'length': len(seq),
        'binder_length': length_val if str(length_val).isdigit() else len(seq),  # '?' when the dir is not outputs_len<N>
        'pxdesign_rank': rank,
        'pxdesign_bucket': r.get('bucket', '').strip(),
        # summary.csv RENAMES the AF2 metrics (trim_summary_df); the original
        # spellings are what sample_level_output.csv still uses, so both are
        # tried and this one function serves either strategy.
        'af2_iptm': (r.get('af2_iptm') or r.get('i_pTM') or r.get('af2_complex_ipTM') or '').strip('[]'),
        'af2_plddt': (r.get('af2_plddt') or r.get('pLDDT') or r.get('af2_complex_pLDDT_binder') or '').strip('[]'),
        'af2_ipae': (r.get('af2_ipAE') or r.get('unscaled_i_pAE') or '').strip('[]'),
        'ptx_iptm': (r.get('ptx_iptm') or r.get('ptx_mini_iptm') or '').strip('[]'),
        'source': 'pxdesign',
    }}

# --- Strategy 1: PXDesign's own ranked output (preferred) ---
# summary.csv, NOT filtered_summary.csv: PXDesign's cleanup_outputs() unlinks
# filtered_summary.csv during its own run, so globbing for it never matched and
# every run silently fell through to the unranked Strategy 2 below.
for slcsv in sorted(pxd_dir.rglob('summary.csv')):
    length_m = re.search(r'outputs_len(\\d+)', str(slcsv))
    length_val = length_m.group(1) if length_m else '?'
    per_length = []
    with open(slcsv) as f:
        reader = csv.DictReader(f)
        for r in reader:
            row = _row_from(r, slcsv, length_val)
            if row is not None:
                per_length.append(row)
    # rows are already sorted by rank ASC (best first); slice if asked.
    per_length.sort(key=lambda d: _to_float(d['pxdesign_rank'], default=float('inf')))
    if TOP_PER_LENGTH > 0 and len(per_length) > TOP_PER_LENGTH:
        kept = per_length[:TOP_PER_LENGTH]
        print(f'  length {{length_val}}: kept {{len(kept)}}/{{len(per_length)}} by pxdesign rank')
        rows.extend(kept)
    else:
        rows.extend(per_length)

# summary.csv is PXDesign's pre-filter SELECTION, capped at --max_success_return.
# The pxdesign CLI currently sets that cap to --N_sample, so the whole pool comes
# through. If that ever stops holding the pool would shrink silently — which is
# the same failure class this strategy exists to fix. So check it rather than
# assume it.
if rows:
    n_samples = 0
    for scsv in pxd_dir.rglob('sample_level_output.csv'):
        with open(scsv) as f:
            n_samples += sum(1 for _ in csv.DictReader(f))
    if n_samples and len(rows) * 2 <= n_samples:
        print(
            f'  WARNING: summary.csv yielded {{len(rows)}} designs but sample_level_output.csv '
            f'holds {{n_samples}}. PXDesign pre-filtered the pool — check --max_success_return.',
            file=sys.stderr,
        )

# --- Strategy 2: per-seed sample_level_output.csv (only if no summary.csv) ---
if not rows:
    print('  No summary.csv found — falling back to unranked sample CSVs')
    for slcsv in sorted(pxd_dir.rglob('sample_level_output.csv')):
        length_m = re.search(r'outputs_len(\\d+)', str(slcsv))
        length_val = length_m.group(1) if length_m else '?'
        per_length = []
        with open(slcsv) as f:
            reader = csv.DictReader(f)
            for r in reader:
                row = _row_from(r, slcsv, length_val)
                if row is not None:
                    per_length.append(row)
        if TOP_PER_LENGTH > 0 and len(per_length) > TOP_PER_LENGTH:
            # Fallback rank: by AF2 i_pTM only (proper composite needs ptx cols)
            per_length.sort(key=lambda d: _to_float(d['af2_iptm']), reverse=True)
            kept = per_length[:TOP_PER_LENGTH]
            print(f'  length {{length_val}}: kept {{len(kept)}}/{{len(per_length)}} by af2 i_pTM (fallback)')
            rows.extend(kept)
        else:
            rows.extend(per_length)

if rows:
    print(f'  Found {{len(rows)}} sequences from pipeline CSVs')
else:
    # --- Strategy 3: fall back to CIF entity_poly_seq parsing ---
    AA3TO1 = {{
        'ALA':'A','ARG':'R','ASN':'N','ASP':'D','CYS':'C','GLN':'Q','GLU':'E',
        'GLY':'G','HIS':'H','ILE':'I','LEU':'L','LYS':'K','MET':'M','PHE':'F',
        'PRO':'P','SER':'S','THR':'T','TRP':'W','TYR':'Y','VAL':'V','MSE':'M',
    }}
    def binder_seq_from_cif(cif_path):
        lines = Path(cif_path).read_text().splitlines()
        in_poly_seq = False
        residues = {{}}
        for line in lines:
            if line.startswith('_entity_poly_seq.'):
                in_poly_seq = True
                continue
            if in_poly_seq:
                if line.startswith('#') or line.startswith('_') or line.startswith('loop_'):
                    in_poly_seq = False
                    continue
                parts = line.split()
                if len(parts) >= 4:
                    eid, mon, num = parts[0], parts[2], int(parts[3])
                    residues.setdefault(eid, []).append((num, AA3TO1.get(mon, 'X')))
        if '2' in residues:
            seq = ''.join(aa for _, aa in sorted(residues['2']))
            if set(seq) != {{'X'}}:
                return seq
        return None
    for cif in sorted(pxd_dir.rglob('predictions/*.cif')):
        seq = binder_seq_from_cif(cif)
        if seq:
            length_m = re.search(r'outputs_len(\\d+)', str(cif))
            rows.append({{
                'design_id': f'pxdesign_{{cif.stem}}',
                'sequence': seq,
                'length': len(seq),
                'binder_length': length_m.group(1) if length_m else len(seq),
                'source': 'pxdesign',
            }})
    if rows:
        print(f'  Found {{len(rows)}} sequences from CIF files (fallback)')

if not rows:
    # Non-zero: a design step that yields no designs must not report success, or the
    # tool vanishes from the pool with nothing but a warning buried in the log.
    # run_all.sh carries on past a failed step and names it at the end.
    print('ERROR: No binder sequences extracted', file=sys.stderr)
    sys.exit(1)

out_csv = pxd_dir / 'sequences.csv'
with open(out_csv, 'w', newline='') as f:
    w = csv.DictWriter(f, fieldnames=list(rows[0].keys()))
    w.writeheader()
    w.writerows(rows)
print(f'  -> {{len(rows)}} binder sequences written to {{out_csv}}')
"
"""


def write_run_pxdesign(path: Path, cfg: dict):
    """Generate run_pxdesign.sh for local PXDesign execution."""
    run_dir = cfg["run_dir"]
    name = cfg["name"]
    target_seq = cfg.get("target_sequence", "")
    preset = cfg.get("pxdesign_preset", "preview")
    n_samples = cfg.get("pxdesign_n_samples", 1000)
    length_scan = cfg.get("pxdesign_length_scan", False)
    top_per_length = int(cfg.get("pxdesign_top_per_length", 0) or 0)

    header = _pxdesign_conda_header(cfg)

    # Build settings.json design_params (mode-specific).
    if length_scan:
        min_len = cfg.get("pxdesign_min_length", 40)
        max_len = cfg.get("pxdesign_max_length", 140)
        step = cfg.get("pxdesign_length_step", 20)
        chains_str = cfg.get("pxdesign_chains", cfg.get("chains", "A"))
        hotspots_str = cfg.get("pxdesign_hotspots", "") or cfg.get("hotspots", "") or ""
        params_inner = f"""
    "preset": "{preset}",
    "length_scan": true,
    "min_length": {min_len},
    "max_length": {max_len},
    "length_step": {step},
    "n_samples_per_length": {n_samples},
    "top_per_length": {top_per_length},
    "chains": "{chains_str}",
    "hotspots": "{hotspots_str}\""""
    else:
        params_inner = f"""
    "preset": "{preset}",
    "length_scan": false,
    "n_samples": {n_samples},
    "binder_length": {cfg.get("pxdesign_binder_length", "null")}"""

    settings_block = _settings_json_block(
        tool="pxdesign",
        settings_dir_var="SETTINGS_DIR",
        conda_env="$_bs_env",  # the env _activate_env actually activated, not the canonical name
        version_dict_inner="""
    "binderscout_git_sha": "$GIT_SHA",
    "binderscout_git_branch": "$GIT_BRANCH",
    "pxdesign_repo_git_sha": "$PXDESIGN_SHA\"""",
        target_dict_inner=f"""
    "name": "{name}",
    "sequence": "{target_seq}",
    "length": {len(target_seq)}""",
        design_params_inner=params_inner,
        extra_env_inner=f'\nPXDESIGN_SHA=$(git -C "{_ref(PXDESIGN_DIR)}" rev-parse HEAD 2>/dev/null || echo "unknown")',
    )

    if length_scan:
        target_pdb = cfg["target_pdb"]
        chain_ids = [c.strip() for c in chains_str.split(",")]
        hotspot_list = parse_hotspots(hotspots_str) if hotspots_str.strip() else []

        # Build YAML chain lines
        chain_lines = ""
        # Primary chain only -- see write_pxdesign_yaml for why.
        for cid in chain_ids:
            if hotspot_list and cid == chain_ids[0]:
                hs = ", ".join(str(h) for h in hotspot_list)
                chain_lines += f"    {cid}:\\n      hotspots: [{hs}]\\n"
            else:
                chain_lines += f"    {cid}: all\\n"

        body_setup = f"""
TARGET_PDB="{_ref(target_pdb, run_dir)}"
SETTINGS_DIR="$RUN_DIR/pxdesign"
mkdir -p "$SETTINGS_DIR"
"""
        body_workload = f"""
MIN_LENGTH={min_len}
MAX_LENGTH={max_len}
LENGTH_STEP={step}
N_SAMPLES={n_samples}

echo "=== PXDesign Length Scan for {name} ==="
echo "  Lengths: ${{MIN_LENGTH}} to ${{MAX_LENGTH}} (step ${{LENGTH_STEP}})"
echo "  Samples per length: ${{N_SAMPLES}}"
echo "  Settings persisted: $SETTINGS_DIR/settings.json"

TOTAL_DESIGNS=0

for LENGTH in $(seq "$MIN_LENGTH" "$LENGTH_STEP" "$MAX_LENGTH"); do
    echo ""
    echo "=================================================="
    echo "  Length: ${{LENGTH}} aa  |  ${{N_SAMPLES}} samples"
    echo "=================================================="

    OUTPUT_DIR="$RUN_DIR/pxdesign/outputs_len${{LENGTH}}"
    INPUT_YAML="$RUN_DIR/pxdesign/input_len${{LENGTH}}.yaml"

    # Generate per-length input YAML
    printf 'binder_length: %d\\ntarget:\\n  file: %s\\n  chains:\\n{chain_lines}' \\
        "$LENGTH" "$TARGET_PDB" > "$INPUT_YAML"

    # $CONDA_PREFIX/bin, never a bare name: a `bin/pxdesign` shortcut can be an
    # interactive-shell launcher (`exec mamba run -n <env> bash`), which DISCARDS its
    # arguments and exits 0 -- designing nothing and reporting no error. `which pxdesign`
    # actively misleads there, because the shortcut dir can precede the env on PATH.
    "$CONDA_PREFIX/bin/pxdesign" pipeline \\
        --preset {preset} \\
        --N_sample "$N_SAMPLES" \\
        --dtype bf16 \\
        -i "$INPUT_YAML" \\
        -o "$OUTPUT_DIR"

    N_DESIGNS=$(find "$OUTPUT_DIR" \\( -name "*.pdb" -o -name "*.cif" \\) 2>/dev/null | wc -l)
    TOTAL_DESIGNS=$((TOTAL_DESIGNS + N_DESIGNS))
    echo "  -> ${{N_DESIGNS}} designs at length ${{LENGTH}}"
done

echo ""
echo "=== Length Scan Complete ==="
echo "  Total designs: ${{TOTAL_DESIGNS}}"
"""
        content = header + body_setup + settings_block + body_workload
    else:
        body_setup = """
SETTINGS_DIR="$RUN_DIR/pxdesign"
INPUT_YAML="$RUN_DIR/pxdesign/input.yaml"
OUTPUT_DIR="$RUN_DIR/pxdesign/outputs"
mkdir -p "$SETTINGS_DIR"
"""
        body_workload = f"""
echo "=== Running PXDesign for {name} ==="
echo "  Settings persisted: $SETTINGS_DIR/settings.json"

# $CONDA_PREFIX/bin, never a bare name -- see the scan branch above.
"$CONDA_PREFIX/bin/pxdesign" pipeline \\
    --preset {preset} \\
    --N_sample {n_samples} \\
    --dtype bf16 \\
    -i "$INPUT_YAML" \\
    -o "$OUTPUT_DIR"
"""
        content = header + body_setup + settings_block + body_workload

    # Append sequence extraction step (common to both modes)
    content += _pxdesign_sequence_collector(top_per_length=top_per_length)

    path.write_text(content)
    path.chmod(0o755)


def _run_all_order(tools_enabled: dict) -> str:
    """The steps run_all.sh will actually execute, in order, for the header comment."""
    labels = [label for _key, _script, label, _subdir in enabled_tools(tools_enabled)]
    if tools_enabled.get("evaluator"):
        labels.append("Evaluator")
    return " → ".join(labels) if labels else "(nothing enabled)"


def write_run_all(path: Path, cfg: dict, tools_enabled: dict):
    lines = [
        "#!/usr/bin/env bash",
        # The order line used to name all seven tools regardless of what was enabled,
        # so a two-tool run advertised five tools it would never start.
        f"# Run all enabled tools for {cfg['name']} in order: {_run_all_order(tools_enabled)}",
        "# Generated by BinderScout Configurator",
        "#",
        "# Deliberately NOT `set -e`, and no `exit 1` per step. These tools run for hours",
        "# to days each and fail independently — a BoltzGen OOM at hour 2 used to abort the",
        "# script, so RFD3 and Protein-Hunter never started and the Evaluator never ran on",
        "# the designs that HAD finished. Each step is now isolated: a failure is recorded,",
        "# the rest continue, the Evaluator reports on whatever completed, and the script",
        "# exits non-zero at the end naming every step that failed.",
        "set -uo pipefail",
        "",
        _locate_block(checkout=False).rstrip("\n"),
        "FAILED=()",
        "",
        "run_tool() {",
        '    local label="$1" script="$2" output="$3"',
        '    echo "=== Step: $label ==="',
        '    if ! "$script"; then',
        '        echo "WARNING: $label exited non-zero — continuing with the remaining tools." >&2',
        '        FAILED+=("$label")',
        "        return",
        "    fi",
        "    # $output is a directory for some tools and a CSV for others. `ls -A` on a",
        "    # file prints its name, so a 0-byte CSV used to count as real output.",
        '    if [ -d "$output" ]; then',
        '        [ -n "$(ls -A "$output" 2>/dev/null)" ] && return',
        '    elif [ -s "$output" ]; then',
        "        return",
        "    fi",
        '    echo "WARNING: $label produced no output in $output — continuing." >&2',
        '    FAILED+=("$label")',
        "}",
        "",
    ]

    if tools_enabled.get("mosaic"):
        lines += [
            "# Mosaic runs unattended like every other tool. This block used to SKIP it with a",
            '# "needs interactive input" warning, so `bash runs/<name>/run_all.sh` -- the one',
            "# command the README presents as running the whole pipeline -- quietly ran 8 of 9",
            "# tools, in exactly the context where nobody is watching. An overnight campaign",
            "# came back with Mosaic missing from the report, and the remedy the warning",
            "# offered (run it separately, then re-run this script) means re-running every",
            "# other tool too.",
            "#",
            "# The claim was stale, not a trade-off: run_mosaic.sh runs mosaic/hallucinate.py,",
            "# every parameter of which (target sequence and PDB, N_DESIGNS, TOP_K, MIN/MAX",
            "# length, LENGTH_STEP, EPITOPE_IDX) is injected by write_mosaic_hallucinate at",
            "# generation time. Neither it nor the template it comes from contains an input()",
            "# or reads stdin anywhere. Mosaic now counts into FAILED like the rest.",
            "#",
            "# Re-running this script stays cheap for Mosaic: a finished designs.csv is reused",
            "# rather than regenerated. The banner lives in the skip branch only, because",
            '# run_tool echoes "=== Step: $label ===" itself and echoing it here too printed',
            "# the Mosaic header twice in an unattended log while the other eight printed once.",
            'if [[ -f "$RUN_DIR/mosaic/designs.csv" ]]; then',
            '    echo "=== Step: Mosaic ==="',
            '    echo "  Mosaic designs.csv found — already done, skipping."',
            "else",
            '    run_tool "Mosaic" "$RUN_DIR/run_mosaic.sh" "$RUN_DIR/mosaic/designs.csv"',
            "fi",
            "",
        ]

    if tools_enabled.get("boltzgen"):
        lines += [
            'run_tool "BoltzGen" "$RUN_DIR/run_boltzgen.sh" "$RUN_DIR/boltzgen/outputs"',
            "",
        ]

    if tools_enabled.get("bindcraft"):
        lines += [
            'run_tool "BindCraft" "$RUN_DIR/run_bindcraft.sh" "$RUN_DIR/bindcraft/outputs"',
            "",
        ]

    if tools_enabled.get("bindcraft2"):
        lines += [
            # The ranked table only exists once a design has been accepted, which
            # is the honest completion check for a tool whose budget is a quota
            # of accepted designs rather than a number of attempts.
            'run_tool "BindCraft 2" "$RUN_DIR/run_bindcraft2.sh" "$RUN_DIR/bindcraft2/3_Ranked/!_Ranked.csv"',
            "",
        ]

    if tools_enabled.get("pxdesign_local"):
        lines += [
            # In length-scan mode the script writes per-length outputs_lenN/ dirs
            # and aggregates into sequences.csv — pxdesign/outputs/ never exists.
            # Check the unified CSV like the other tools do.
            'run_tool "PXDesign" "$RUN_DIR/run_pxdesign.sh" "$RUN_DIR/pxdesign/sequences.csv"',
            "",
        ]

    if tools_enabled.get("proteina_complexa"):
        lines += [
            'run_tool "Proteina-Complexa" "$RUN_DIR/run_proteina_complexa.sh" '
            '"$RUN_DIR/proteina_complexa/sequences.csv"',
            "",
        ]

    if tools_enabled.get("rfd3"):
        lines += [
            'run_tool "RFD3" "$RUN_DIR/run_rfd3.sh" "$RUN_DIR/rfd3/sequences.csv"',
            "",
        ]

    if tools_enabled.get("protein_hunter"):
        lines += [
            'run_tool "Protein-Hunter" "$RUN_DIR/run_protein_hunter.sh" "$RUN_DIR/protein_hunter/sequences.csv"',
            "",
        ]

    if tools_enabled.get("rfd4"):
        lines += [
            'run_tool "RFD4-Proteina" "$RUN_DIR/run_rfd4.sh" "$RUN_DIR/rfd4/sequences.csv"',
            "",
        ]

    if tools_enabled.get("evaluator"):
        lines += [
            'echo "=== Step: Evaluator ==="',
            "# A tool that failed leaves an empty output dir, and `binder-compare extract`",
            "# treats that as an error so a mistyped path cannot silently shrink the pool.",
            "# That is right when run_evaluate.sh is invoked by hand; here we already know",
            "# which tool died and want the report on the ones that finished. An entirely",
            "# empty pool still errors out inside extract.",
            "if [ ${#FAILED[@]} -gt 0 ]; then",
            "    export BINDERSCOUT_ALLOW_EMPTY=1",
            "fi",
            'if ! "$RUN_DIR/run_evaluate.sh"; then',
            '    FAILED+=("Evaluator")',
            "fi",
            "",
        ]

    lines += [
        'echo ""',
        "if [ ${#FAILED[@]} -gt 0 ]; then",
        '    echo "=== Pipeline finished, ${#FAILED[@]} step(s) FAILED: ${FAILED[*]} ===" >&2',
        "    exit 1",
        "fi",
        'echo "=== Pipeline complete! ==="',
    ]

    path.write_text("\n".join(lines) + "\n")
    path.chmod(0o755)


def write_run_proteina_complexa(path: Path, cfg: dict):
    """Generate run_proteina_complexa.sh for Proteina-Complexa binder design."""
    run_dir = cfg["run_dir"]
    search_algo = cfg.get("complexa_search_algorithm", "best-of-n")
    replicas = cfg.get("complexa_replicas", 2)
    n_designs = cfg.get("complexa_n_designs", 100)
    min_len = cfg.get("complexa_min_length", cfg.get("min_length", 65))
    max_len = cfg.get("complexa_max_length", cfg.get("max_length", 150))
    chains_str = cfg.get("complexa_chains", cfg.get("chains", "A"))
    hotspots_str = cfg.get("complexa_hotspots", "") or cfg.get("hotspots", "") or ""
    # Path(), not the raw value: `--config <json>` replay hands this in as a str, and
    # the per-chain CA count below calls .read_text() on it. Every other writer that
    # reads the file coerces the same way (see write_run_rfd3 / write_rfd4_input_yaml).
    target_pdb = Path(cfg["target_pdb"])
    # Optional quality knobs (None = let Complexa default apply, no Hydra override)
    mcts_n_simulations = cfg.get("complexa_mcts_n_simulations")
    nres_nsamples = cfg.get("complexa_nres_nsamples")
    refinement = cfg.get("complexa_refinement")  # e.g. "sequence_hallucination" or None

    # Build the target YAML entry for Complexa
    chain_ids = [c.strip() for c in chains_str.split(",")]
    hotspot_list = parse_hotspots(hotspots_str) if hotspots_str.strip() else []

    # Complexa's own schema, read from configs/targets/targets_dict.yaml and from
    # binder_eval_utils.py:272 (`target_pdb_chain = sorted(set(x[0] for x in
    # target_cfg["target_input"].split(",")))`): target_input is a STRING of
    # comma-separated "<chain><lo>-<hi>" ranges -- so multi-chain IS expressible
    # even though every shipped example is single-chain -- and hotspot_residues is
    # a flat list of CHAIN-PREFIXED ids at the entry's top level.
    #
    # This replaced a nested mapping of {chain: {hotspot_residues: [...]}} that
    # matched nothing in Complexa, and that repeated the primary chain's hotspot
    # NUMBERS under every chain: against a pMHC that asked for residue 150 of a
    # 10-residue peptide. Hotspots belong to the chain they were read off, which
    # is chains[0].
    def _pc_chain_ca_count(_ch: str) -> int:
        try:
            _keys, _ = _pdb_chain_ca_residues(target_pdb.read_text(errors="replace").splitlines(), _ch)
            return len(_keys)
        except OSError:
            return 0

    target_input = ",".join(rfd3_target_contig(target_pdb, cid, _pc_chain_ca_count(cid)) for cid in chain_ids)
    hotspot_residues = [f"{chain_ids[0]}{h}" for h in hotspot_list]
    hotspot_flag = " \\\n        --hotspot-residues " + " ".join(hotspot_residues) if hotspot_residues else ""

    # Optional Hydra overrides (each ends with ` \\` so it sits on its own
    # continuation line in the heredoc).  Built outside the f-string to stay
    # py310-compatible (PEP 701 nested f-string escapes are 3.12+).
    extra_overrides = ""
    if mcts_n_simulations is not None:
        extra_overrides += f" \\\n    ++generation.search.mcts.n_simulations={mcts_n_simulations}"
    if nres_nsamples is not None:
        extra_overrides += f" \\\n    ++generation.dataloader.dataset.nres.nsamples={nres_nsamples}"
    if refinement:
        extra_overrides += f" \\\n    ++generation.refinement.algorithm={refinement}"

    name = cfg["name"]
    target_seq = cfg.get("target_sequence", "")

    settings_block = _settings_json_block(
        tool="proteina-complexa",
        settings_dir_var="SETTINGS_DIR",
        conda_env="(uv venv: Proteina-Complexa/.venv)",
        version_dict_inner="""
    "binderscout_git_sha": "$GIT_SHA",
    "binderscout_git_branch": "$GIT_BRANCH",
    "complexa_repo_git_sha": "$COMPLEXA_SHA\"""",
        target_dict_inner=f"""
    "name": "{name}",
    "pdb": "{_ref(target_pdb, run_dir)}",
    "sequence": "{target_seq}",
    "length": {len(target_seq)},
    "chains": "{chains_str}",
    "hotspots": "{hotspots_str}\"""",
        design_params_inner=f"""
    "search_algorithm": "{search_algo}",
    "replicas": {replicas},
    "min_binder_length": {min_len},
    "max_binder_length": {max_len},
    "filter_samples_limit": {n_designs},
    "mcts_n_simulations": {mcts_n_simulations if mcts_n_simulations is not None else "null"},
    "nres_nsamples": {nres_nsamples if nres_nsamples is not None else "null"},
    "refinement": {f'"{refinement}"' if refinement else "null"}""",
        extra_env_inner=f'\nCOMPLEXA_SHA=$(git -C "{_ref(PROTEINA_COMPLEXA_DIR)}" rev-parse HEAD 2>/dev/null || echo "unknown")',
    )

    content = (
        f"""\
#!/usr/bin/env bash
# Run Proteina-Complexa for {name}
# Generated by BinderScout Configurator
set -euo pipefail

{_locate_block()}
PROTEINA_COMPLEXA_DIR="{_ref(PROTEINA_COMPLEXA_DIR)}"
SETTINGS_DIR="$RUN_DIR/proteina_complexa"
mkdir -p "$SETTINGS_DIR"

# Activate Proteina-Complexa uv venv + initialize env.sh.
# Without `complexa init uv` + `source env.sh`, every CLI call dies on
# "Environment not initialized. Run: complexa init <uv|docker>; source env.sh".
# `complexa init` is idempotent (`--force` regenerates env.sh from .env).
source "${{PROTEINA_COMPLEXA_DIR}}/.venv/bin/activate"
cd "${{PROTEINA_COMPLEXA_DIR}}"
if [[ ! -f env.sh ]]; then
    complexa init uv --force
fi
# env.sh reads ${{SC_EXEC}} unguarded when the install's .env does not define it; this script is set -u.
set +u
# shellcheck disable=SC1091
source env.sh
set -u
"""
        + settings_block
        + f"""
echo "=== Running Proteina-Complexa for {name} ==="
echo "  Settings persisted: $SETTINGS_DIR/settings.json"

# Register the target the way Complexa actually LOADS it.
#
# `++targets_dict=<path>` does nothing: target_dict_cfg is a hydra CONFIG GROUP,
# pulled in by configs/pipeline/binder/binder_generate.yaml:8
# (`- /targets/targets_dict@_here_`). Setting a top-level `targets_dict` key to a
# file path leaves that group untouched, so the run died with
#   omegaconf.errors.InterpolationKeyError:
#     Interpolation key 'target_dict_cfg.binderscout_<name>.source' not found
# even though the file we wrote DID contain `source`. Measured 2026-10-29.
#
# So use Complexa's own target CLI, which appends into the dict that group reads.
# Guarded by `target show` because there is no `target remove`: re-running is a
# no-op rather than a duplicate entry.
#
# `target add` WRITES INTO THE CHECKOUT (configs/targets/targets_dict.yaml), and a checkout can be
# shared, symlinked or read-only. So: refuse up front, by name, when the file cannot be written
# (rather than a traceback from inside complexa), and if the design step then fails, put the file
# back as it was -- a failed run must not leave its target registered in someone else's checkout.
# A run that succeeds keeps the entry, which is what makes a re-run reuse it.
_TD="${{PROTEINA_COMPLEXA_DIR}}/configs/targets/targets_dict.yaml"
_TD_BACKUP=""
_pc_unregister() {{
    local rc=$?
    if [[ $rc -ne 0 && -n "$_TD_BACKUP" && -f "$_TD_BACKUP" ]]; then
        cp -p "$_TD_BACKUP" "$_TD" && echo "  Run failed (exit $rc): removed the target this run registered from $_TD."
    fi
    [[ -n "$_TD_BACKUP" ]] && rm -f "$_TD_BACKUP"
    return $rc
}}
if "${{PROTEINA_COMPLEXA_DIR}}/.venv/bin/complexa" target show "binderscout_{cfg["name"]}" >/dev/null 2>&1; then
    echo "  Target binderscout_{cfg["name"]} already registered with Complexa — reusing it."
else
    if [[ ! -w "$_TD" ]]; then
        echo "ERROR: $_TD is not writable. Complexa registers each target by appending to it, so" >&2
        echo "       this checkout cannot be used as it is (read-only, or a symlink to a shared one)." >&2
        exit 1
    fi
    _TD_BACKUP="$(mktemp)"
    cp -p "$_TD" "$_TD_BACKUP"
    trap _pc_unregister EXIT
    "${{PROTEINA_COMPLEXA_DIR}}/.venv/bin/complexa" target add "binderscout_{cfg["name"]}" \\
        --source binderscout \\
        --target-filename "{cfg["name"]}" \\
        --target-path "{_ref(target_pdb, run_dir)}" \\
        --target-input "{target_input}" \\
        --binder-length {min_len} {max_len}{hotspot_flag}
    echo "  Registered target binderscout_{cfg["name"]} with Complexa."
fi

echo "  Target: {_ref(target_pdb, run_dir)}"
echo "  Chains: {chains_str}"
echo "  Binder length: {min_len}-{max_len}"
echo "  Search algorithm: {search_algo}"
echo "  Replicas: {replicas}"
echo "  Max designs: {n_designs}"
echo "  MCTS n_simulations: {mcts_n_simulations if mcts_n_simulations is not None else "(default)"}"
echo "  Length samples (nres.nsamples): {nres_nsamples if nres_nsamples is not None else "(default)"}"
echo "  Refinement: {refinement or "(none)"}"
echo ""

# Run Proteina-Complexa design pipeline
"${{PROTEINA_COMPLEXA_DIR}}/.venv/bin/complexa" design configs/search_binder_local_pipeline.yaml \\
    ++run_name="{cfg["name"]}" \\
    ++generation.task_name="binderscout_{cfg["name"]}" \\
    ++generation.dataloader.dataset.nres.low={min_len} \\
    ++generation.dataloader.dataset.nres.high={max_len} \\
    ++generation.search.algorithm={search_algo} \\
    ++generation.search.best_of_n.replicas={replicas} \\
    ++generation.filter.filter_samples_limit={n_designs}{extra_overrides}

# The design ran to the end: the registered target stays, so a re-run reuses it.
trap - EXIT
[[ -n "$_TD_BACKUP" ]] && rm -f "$_TD_BACKUP"

echo ""
echo "=== Proteina-Complexa design complete ==="

# Collect binder sequences from outputs
echo "=== Collecting binder sequences ==="
# The harvest goes through a QUOTED heredoc, never an inline `-c "..."` string. Inside a
# double-quoted shell word a quote character ends the string and a backquoted word runs
# as a command, and this program's comments are full of both -- one stray pair makes the
# generated script fail `bash -n`, or hands python3 a truncated program, AFTER the design
# step has run. Quoting the delimiter makes bash pass the body through untouched, so no
# future comment can break it. $RUN_DIR is the one value that needs expanding, and it is
# read from the environment rather than pasted into the Python source (an apostrophe in
# the run folder would otherwise end a string literal).
RUN_DIR="$RUN_DIR" python3 - <<'PY'
import csv, filecmp, glob, os, shutil, sys
from pathlib import Path

pc_dir = Path(os.environ['RUN_DIR']) / 'proteina_complexa'
run_name = '{cfg["name"]}'

# Find every directory Complexa wrote designs or metrics into, and scan ALL of them.
#
# Complexa writes two trees, RELATIVE TO ITS OWN CWD (we cd into PROTEINA_COMPLEXA_DIR
# above), and they hold different things:
#   inference/<config>_<task>_<run>/           one subdirectory per design with its .pdb,
#                                              and no sequence-bearing CSV
#   evaluation_results/<config>_<task>/        the metrics CSVs
# The run name sits in the CHILD directory, never in `evaluation_results` itself, so a
# `run_name in str(p)` test on the parent can never match. Committing to the first
# directory that existed reached the PDBs and never the metrics, so the harvest always
# fell through to the chain-B fallback below and shipped designs with no iPTM, pLDDT or
# scRMSD -- a tool with 2 populated native metric columns where the others had 4-9.
rows = []
search_dirs = []
for base in (Path('inference'), Path('outputs')):
    if base.is_dir():
        search_dirs += [p for p in sorted(base.iterdir()) if p.is_dir() and run_name in p.name]
for _ev in sorted(Path('.').rglob('evaluation_results')):
    if not _ev.is_dir():
        continue
    _subs = [p for p in sorted(_ev.iterdir()) if p.is_dir() and run_name in p.name]
    search_dirs += _subs or [_ev]
if (Path('outputs') / run_name).is_dir():
    search_dirs.append(Path('outputs') / run_name)
_seen_dirs = set()
search_dirs = [p for p in search_dirs if p.resolve() not in _seen_dirs and not _seen_dirs.add(p.resolve())]
for p in search_dirs:
    print('  Reading Complexa outputs from ' + str(p))

AA3TO1 = {{
    'ALA':'A','ARG':'R','ASN':'N','ASP':'D','CYS':'C','GLN':'Q','GLU':'E',
    'GLY':'G','HIS':'H','ILE':'I','LEU':'L','LYS':'K','MET':'M','PHE':'F',
    'PRO':'P','SER':'S','THR':'T','TRP':'W','TYR':'Y','VAL':'V','MSE':'M',
}}

def chain_b_seq(pdb_path):
    seen = {{}}
    with open(pdb_path) as f:
        for line in f:
            if line[:4] != 'ATOM' or line[12:16].strip() != 'CA':
                continue
            if line[21].strip().upper() != 'B':
                continue
            key = (line[22:26].strip(), line[26].strip())
            if key not in seen:
                seen[key] = AA3TO1.get(line[17:20].strip().upper(), 'X')
    return ''.join(seen.values())

# Binder sequence -> the PDB holding it. The metrics CSVs carry no design name, so
# without this every row of a CSV would get the same id (its file name).
pdb_by_seq = {{}}
for _d in search_dirs:
    for _p in sorted(_d.rglob('*.pdb')):
        try:
            _s = chain_b_seq(_p)
        except Exception:
            continue
        if _s and set(_s) != {{'X'}} and _s not in pdb_by_seq:
            pdb_by_seq[_s] = _p

# Strategy 1: the metrics CSVs. Complexa names the binder column `binder_sequence`;
# `self_sequence` and `sequence` are what other revisions and hand-made tables use.
SEQ_COLS = ('binder_sequence', 'self_sequence', 'sequence')
_seen_seqs = set()
for _d in search_dirs:
    for csv_path in sorted(_d.rglob('*.csv')):
        try:
            with open(csv_path) as f:
                reader = csv.DictReader(f)
                col = next((c for c in SEQ_COLS if reader.fieldnames and c in reader.fieldnames), None)
                if not col:
                    continue
                for i, r in enumerate(reader):
                    seq = (r.get(col) or '').strip()
                    if not seq or set(seq) == {{'X'}}:
                        continue
                    # The same design is listed in several of Complexa's CSVs (a combined
                    # file and an all-successes file); keep the first.
                    if seq in _seen_seqs:
                        continue
                    _seen_seqs.add(seq)
                    _hit = pdb_by_seq.get(seq)
                    name = r.get('name') or r.get('sample_name') or r.get('sample_id') \
                        or (_hit.stem if _hit is not None else csv_path.stem + '_' + str(i))
                    rows.append({{
                        'design_id': f'complexa_{{name}}',
                        'sequence': seq,
                        'length': len(seq),
                        'iptm': r.get('self_complex_i_pTM', ''),
                        'plddt_binder_mean': r.get('self_complex_pLDDT', ''),
                        'pae_bt_mean': r.get('self_complex_i_pAE', ''),
                        'scrmsd_binder': r.get('self_binder_scRMSD', ''),
                        'structure': _hit,
                        'source': 'proteina_complexa',
                    }})
        except Exception as e:
            print(f'  Warning: could not parse {{csv_path}}: {{e}}', file=sys.stderr)
if rows:
    print(f'  Found {{len(rows)}} sequences with metrics from Complexa CSVs')

# Strategy 2: fall back to the binder chain in the PDBs (no metrics)
if not rows:
    for _s, _p in sorted(pdb_by_seq.items(), key=lambda kv: str(kv[1])):
        rows.append({{
            'design_id': f'complexa_{{_p.stem}}',
            'sequence': _s,
            'length': len(_s),
            'structure': _p,
            'source': 'proteina_complexa',
        }})
    if rows:
        print(f'  Found {{len(rows)}} sequences from PDB files (fallback)')

if not rows:
    # Exit NON-ZERO. A run that generated backbones but harvested nothing used to print
    # one warning and report success: run_all.sh counted the step as passed, the
    # Evaluator logged "no CSV found" and dropped the tool, and the report simply had no
    # Proteina-Complexa column. A design step that produces no designs is a failure.
    print('ERROR: No binder sequences extracted from Proteina-Complexa', file=sys.stderr)
    probed = ', '.join(str(d) for d in search_dirs) or '[none]'
    print('  looked in: ' + (probed if search_dirs else 'outputs/' + run_name) + ' [cwd ' + str(Path.cwd()) + ']', file=sys.stderr)
    print('  candidates probed: ' + probed, file=sys.stderr)
    sys.exit(1)

# Copy the raw outputs into the run directory. Complexa writes its PDBs and metrics CSVs
# inside its own clone (inference/, evaluation_results/), which is gitignored and deleted
# by `install --uninstall`. Every other tool keeps its structures under
# runs/<name>/<tool>/; without this the run held sequences.csv and nothing else, so an
# archived run could not be re-reported or inspected. Structures go to structures/, the
# metrics CSVs to raw/, and the `structure` column of sequences.csv names the copy.
struct_dir = pc_dir / 'structures'
raw_dir = pc_dir / 'raw'
struct_dir.mkdir(parents=True, exist_ok=True)
raw_dir.mkdir(parents=True, exist_ok=True)

def copy_structure(src):
    # Copy one PDB into structures/ and return the name it now has there. Two designs
    # from different replicate directories can share a file name; the column must name
    # the file that holds THIS design, so a name taken by different bytes gets its
    # parent directory as a prefix instead of being skipped.
    # A third (or later) design with the same file name AND parent directory name gets a numbered
    # name; it must never overwrite a copy that already holds another design's binder.
    n = 1
    while True:
        name = (src.name if n == 1 else
                src.parent.name + '__' + src.name if n == 2 else
                src.parent.name + '__' + str(n - 1) + '__' + src.name)
        dest = struct_dir / name
        if not dest.exists():
            shutil.copy2(src, dest)
            return name, True
        if filecmp.cmp(src, dest, shallow=False):
            return name, False
        n += 1

n_pdb = n_csv = 0
copied_as = {{}}
for _d in search_dirs:
    for src in sorted(_d.rglob('*.pdb')):
        if src not in copied_as:
            copied_as[src], _new = copy_structure(src)
            n_pdb += _new
    for src in sorted(_d.rglob('*.csv')):
        dest = raw_dir / (_d.name + '__' + '__'.join(src.relative_to(_d).parts))
        if not dest.exists():
            shutil.copy2(src, dest)
            n_csv += 1
for r in rows:
    r['structure'] = copied_as.get(r['structure'], '') if r['structure'] is not None else ''
print(f'  -> copied {{n_pdb}} structure(s) and {{n_csv}} raw CSV(s) into {{pc_dir}}')
print(f'  {{sum(1 for r in rows if r["structure"])}} of {{len(rows)}} designs linked to a structure')

out_csv = pc_dir / 'sequences.csv'
with open(out_csv, 'w', newline='') as f:
    w = csv.DictWriter(f, fieldnames=list(rows[0].keys()))
    w.writeheader()
    w.writerows(rows)
print(f'  -> {{len(rows)}} binder sequences written to {{out_csv}}')
PY
"""
    )

    path.write_text(content)
    path.chmod(0o755)


def write_bindcraft2_campaign(path: Path, cfg: dict):
    """Write the BindCraft 2 campaign JSON — its single layered input file.

    BindCraft 2 layers settings core → modality → property → target → this file,
    each overriding the one above, so everything written here wins. We emit our
    own campaign rather than copying one of the shipped examples: those are
    PD-L1/PD-1/IL-7Ra demos whose tuned values are not ours to redistribute, and
    their targets are not ours.

    Every path is absolute. Only `targets[].target_path` and `binder_scaffold`
    are re-based against the JSON's own directory by BindCraft 2; `project_folder`
    is taken verbatim and resolves against the caller's cwd, so a relative value
    would nest the results inside themselves.
    """
    run_dir = Path(cfg["run_dir"])
    name = cfg["name"]
    modality = cfg.get("bindcraft2_modality", "binder")
    target_pdb = Path(cfg["target_pdb"]).resolve()
    chains = cfg.get("chains", "A")
    hotspots = (cfg.get("bindcraft2_hotspots") or cfg.get("hotspots", "") or "").strip()

    target_entry: dict = {"name": name, "target_path": str(target_pdb), "chains": chains}
    if hotspots:
        # Same syntax as every other tool here: input residue numbers, comma
        # separated, chain-prefixed when the target has several chains.
        target_entry["hotspots"] = hotspots

    campaign: dict = {
        "targets": [target_entry],
        # Always explicit. With no modality named, BindCraft 2 applies no modality
        # layer at all -- the CLI help's "(default: binder)" is misleading -- and
        # the resulting null binder_lengths surfaces as a bare TypeError traceback
        # rather than a refusal, because TypeError is not in the CLI's except clause.
        "modality": modality,
        "campaign_name": name,
        "number_of_final_designs": int(cfg.get("bindcraft2_n_designs", cfg.get("n_designs", 10))),
        "project_folder": str((run_dir / "bindcraft2").resolve()),
    }

    # A scaffold sets its own length; naming binder_lengths alongside one is
    # meaningless and BindCraft 2 ignores it.
    if modality not in _BINDCRAFT2_SCAFFOLDED:
        campaign["binder_lengths"] = [
            int(cfg.get("bindcraft2_min_length", cfg.get("min_length", 60))),
            int(cfg.get("bindcraft2_max_length", cfg.get("max_length", 150))),
        ]

    # The only cap BindCraft 2 has. number_of_final_designs is a quota of ACCEPTED
    # designs and there is no wall-clock setting anywhere in the package, so an
    # unset budget means the campaign runs until it fills the quota, however long
    # that takes. Left unset only when the operator said so deliberately.
    max_traj = cfg.get("bindcraft2_max_trajectories")
    if max_traj:
        campaign["max_trajectories"] = int(max_traj)

    for prop in _BINDCRAFT2_ALL_PROPERTIES:
        if cfg.get(f"bindcraft2_{prop}"):
            campaign[prop] = True

    if cfg.get("bindcraft2_benchmark_core", True):
        # Fixes the seed and disables both autotuning and the desperation ladder.
        # The ladder silently loosens validation after 750 fruitless trajectories
        # and stamps an `autotuned` column when it does, which is precisely what
        # makes an A/B comparison meaningless without this.
        campaign["core"] = "benchmark"

    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(campaign, indent=2) + "\n")


def write_run_bindcraft2(path: Path, cfg: dict):
    """Generate run_bindcraft2.sh.

    Mirrors binderscout_examples/run_bindcraft2.sh.template. BindCraft 2 differs
    from every other tool here in three ways that shape this script:

      - It lives in a uv venv beside its own checkout, not a conda env, because
        it installs editable. There is nothing to `conda activate`.
      - Its budget is a quota of ACCEPTED designs and the package has no
        wall-clock setting, so an unset max_trajectories runs until the quota is
        met. The campaign JSON carries the budget; this script additionally
        honours an optional wall clock via timeout(1).
      - On aarch64 it reads card memory through nvidia-smi and calls float() on
        the answer. GB10 replies "[N/A]" and the exception handler does not catch
        ValueError, so every campaign dies just after preflight. Two documented
        settings avoid it, and they are injected HERE rather than written into
        campaign.json, because configs are generated on one machine and run on
        another: baking them in would disable multi-GPU packing on x86_64 whenever
        an aarch64 box generated the config, and omitting them would still crash on
        Spark whenever an x86_64 box did.
    """
    run_dir = cfg["run_dir"]
    name = cfg["name"]
    target_pdb = Path(cfg["target_pdb"]).resolve()
    target_seq = cfg.get("target_sequence", "")
    modality = cfg.get("bindcraft2_modality", "binder")
    n_designs = int(cfg.get("bindcraft2_n_designs", cfg.get("n_designs", 10)))
    max_traj = cfg.get("bindcraft2_max_trajectories")
    wall_clock = str(cfg.get("bindcraft2_timeout", "") or "").strip()
    min_len = int(cfg.get("bindcraft2_min_length", cfg.get("min_length", 60)))
    max_len = int(cfg.get("bindcraft2_max_length", cfg.get("max_length", 150)))
    lengths_json = "null" if modality in _BINDCRAFT2_SCAFFOLDED else f"[{min_len}, {max_len}]"

    settings_block = _settings_json_block(
        tool="bindcraft2",
        settings_dir_var="BC2_OUT",
        conda_env="(uv venv: BindCraft2/.venv)",
        version_dict_inner="""
    "binderscout_git_sha": "$GIT_SHA",
    "binderscout_git_branch": "$GIT_BRANCH",
    "bindcraft2_version": "$BC2_VER",
    "bindcraft2_source_sha256": "$BC2_SRC\"""",
        target_dict_inner=f"""
    "name": "{name}",
    "pdb": "{_ref(target_pdb, run_dir)}",
    "sequence": "{target_seq}",
    "length": {len(target_seq)},
    "chains": "{cfg.get("chains", "A")}\"""",
        design_params_inner=f"""
    "campaign_json": "$CAMPAIGN",
    "modality": "{modality}",
    "binder_lengths": {lengths_json},
    "number_of_final_designs": {n_designs},
    "max_trajectories": {int(max_traj) if max_traj else "null"},
    "wall_clock": "{wall_clock}",
    "arch_guard_applied": $GUARD_APPLIED""",
        extra_env_inner=(
            '\nBC2_VER=$("$BC2_PY" -c \'import importlib.metadata as m;print(m.version("bindcraft"))\''
            ' 2>/dev/null || echo "unknown")'
            # BindCraft 2 is not a git checkout here (it is staged from an archive),
            # so there is no SHA to record. Hash the campaign-relevant source instead,
            # which is what actually has to match for a rerun to mean anything.
            # `... | cut -c1-16 || echo unknown` appends instead of replacing: under
            # `set -o pipefail` a failing find fails the whole pipeline, but cut has
            # already printed the empty-input hash, so the substitution captures BOTH
            # and the newline between them makes settings.json invalid JSON. Validate
            # the shape instead and substitute only when it does not hold.
            '\nBC2_SRC=$([ -d "$BC2_DIR/bindcraft" ]'
            ' && find "$BC2_DIR/bindcraft" -name "*.py" -type f -print0 2>/dev/null'
            " | sort -z | xargs -0 cat 2>/dev/null | sha256sum 2>/dev/null | cut -c1-16"
            " || printf unknown)"
        ),
    )

    content = (
        f"""\
#!/usr/bin/env bash
# Run BindCraft 2 for {name}
# Generated by BinderScout Configurator (mirrors binderscout_examples/run_bindcraft2.sh.template).
#
# BindCraft 2 reads ONE layered campaign file; everything in it wins over the
# presets beneath. The campaign is written beside this script, not inline, so it
# can be edited and rerun without regenerating anything.
set -euo pipefail

{_locate_block(tool_configs=True)}
BC2_DIR="{_ref(BINDCRAFT2_DIR)}"
BC2_PY="$BC2_DIR/.venv/bin/python"
BC2_BIN="$BC2_DIR/.venv/bin/bindcraft"
BC2_OUT="$RUN_DIR/bindcraft2"
CAMPAIGN="$BC2_OUT/campaign.json"

mkdir -p "$BC2_OUT"

if [[ ! -x "$BC2_BIN" ]]; then
    echo "ERROR: BindCraft 2 is not installed at $BC2_DIR" >&2
    echo "       binderscout install --tool bindcraft2 --bc2-source /path/to/BindCraft2.zip" >&2
    exit 1
fi

# The venv's bin first, so `python` in the provenance block below is the
# interpreter that will actually run the campaign.
export PATH="$BC2_DIR/.venv/bin:$PATH"

# Reuse the AlphaFold 2 parameters already on this machine rather than letting
# BindCraft 2 download another 5.3 GB. Exported ONLY when a directory was found:
# an exported-but-empty BINDCRAFT_* variable counts as a value and fails, rather
# than falling back. The Documents/OLD archive was never renamed on disk, so the
# pre-rename spelling stays in the search order.
for _af2 in \\
    "${{BINDCRAFT2_AF2_PARAMS:-}}" \\
    "$BINDERSCOUT_DIR/BindCraft/params" \\
    "${{HOME}}/Documents/OLD/BinderScout/bindcraft-tools/af2_params" \\
    "${{HOME}}/Documents/OLD/BindMaster/bindcraft-tools/af2_params"; do
    if [[ -n "$_af2" && -d "$_af2" ]]; then
        export BINDCRAFT_AF2_PARAMS="$_af2"
        break
    fi
done

# Compiled graphs are cached per CAMPAIGN by default, under the project folder,
# so every new campaign re-pays ~60 s per prediction shape from cold. Point it at
# a per-machine cache instead. The card name is appended BY US: an operator-set
# JAX_COMPILATION_CACHE_DIR is used verbatim and BindCraft 2's own per-card keying
# is skipped, and a compiled executable is not portable between GPU models.
_card=$(nvidia-smi --query-gpu=name --format=csv,noheader -i 0 2>/dev/null | head -1 || echo "")
if [[ -n "$_card" ]]; then
    _card=$(printf '%s' "$_card" | sed 's/[^A-Za-z0-9]\\+/_/g; s/^_//; s/_$//')
    export JAX_COMPILATION_CACHE_DIR="${{HOME}}/.cache/binderscout/bc2_xla/$_card"
    mkdir -p "$JAX_COMPILATION_CACHE_DIR"
fi
# BindCraft 2 sets its own XLA_PYTHON_CLIENT_PREALLOCATE and appends its own
# XLA_FLAGS; upstream says to leave both alone. Use BC2_XLA_EXTRA if ever needed.

# aarch64 guard, decided on the machine that is RUNNING, not the one that
# generated this script. design_gpu_memory_gb() calls float() on nvidia-smi's
# memory reading behind an `except (OSError, CalledProcessError)`; GB10 answers
# "[N/A]", which is a ValueError, so the campaign is refused immediately after
# preflight. auto_multi_gpu alone is NOT enough -- the campaign reaches the same
# call again through campaign_subbatch_size while subbatch_size is "auto".
GUARD_APPLIED=false
BC2_ARGS=()
if [[ "$(uname -m)" == "aarch64" ]]; then
    BC2_ARGS+=(--set 'auto_multi_gpu=false' --set 'subbatch_size=null')
    GUARD_APPLIED=true
    echo "  aarch64: pinning auto_multi_gpu=false subbatch_size=null (GB10 nvidia-smi returns [N/A])"
fi
"""
        + settings_block
        + f"""
echo "=== BindCraft 2 campaign: {name} ==="
echo "  Campaign:  $CAMPAIGN"
echo "  Modality:  {modality}"
echo "  Requested: {n_designs} ACCEPTED design(s)"
echo "  Budget:    {("max_trajectories=" + str(int(max_traj))) if max_traj else "UNBOUNDED — no attempt limit is set, so this runs until it reaches the quota"}"
echo "  Output:    $BC2_OUT"
echo "  Settings persisted: $BC2_OUT/settings.json"
echo ""

{("timeout " + wall_clock + " ") if wall_clock else ""}"$BC2_BIN" design "$CAMPAIGN" "${{BC2_ARGS[@]}}"

# The ranked table is rewritten on every acceptance and reconciled at campaign
# close, so it is only final now. Anything that snapshots it for a report must
# run after this point, not during the campaign.
if [[ -s "$BC2_OUT/3_Ranked/!_Ranked.csv" ]]; then
    echo ""
    echo "=== BindCraft 2 finished: $(( $(wc -l < "$BC2_OUT/3_Ranked/!_Ranked.csv") - 1 )) accepted design(s) ==="
    echo "    Ranked table: $BC2_OUT/3_Ranked/!_Ranked.csv  (ordered by i_pDAE, best first)"
else
    echo ""
    echo "=== BindCraft 2 finished with NO accepted designs ==="
    echo "    Per-attempt detail: $BC2_OUT/1_Trajectories/!_Trajectories.csv"
    # 2_Refolded only exists once at least one trajectory got past the screen; naming a file
    # that was never written sent the reader to look for something that is not there.
    if [[ -f "$BC2_OUT/2_Refolded/!_Refolded.csv" ]]; then
        echo "    Rejected candidates and the filters they failed: $BC2_OUT/2_Refolded/!_Refolded.csv"
    else
        echo "    No candidate got past the screen (no 2_Refolded/ was written); see the worker logs in $BC2_OUT"
    fi
fi
"""
    )
    path.write_text(content)
    path.chmod(0o755)


def rfd3_target_contig(target_pdb: Path, chain_id: str, target_len: int) -> str:
    """The preserved-target half of an RFD3 contig, in the structure's OWN numbering.

    RFD3 resolves contig components against the atom array's author numbering, so a
    hardcoded "A1-<len>" only works when the file happens to start at residue 1. It
    usually does not: the prepared PDL1 target runs A17-A134, and `A1-118` aborted the
    whole run with `[component=A1] Residue A1 not found in atom array.` — a hard
    ValidationError raised in prevalidation, before the first diffusion step, so there
    is no partial output to salvage either.

    Numbering gaps (unmodelled loops) get their own range, because a single span across
    a gap names residues that are equally absent from the atom array.

    Reads the chain's CA records with _pdb_chain_ca_residues — the same reader
    prepare_target_pdb selects residues with, so the contig and the prepared structure
    cannot disagree about which residues chain_id has.

    Falls back to "<chain>1-<target_len>" only when the file cannot be read at all;
    that is the historical behaviour and is right for a 1-based file.
    """
    try:
        lines = target_pdb.read_text(errors="replace").splitlines()
    except OSError as exc:
        print_warn(f"  Could not read {target_pdb} for the RFD3 contig ({exc}) — assuming 1-based numbering.")
        return f"{chain_id}1-{target_len}"

    keys, _seq = _pdb_chain_ca_residues(lines, chain_id)
    if not keys:
        print_warn(f"  No CA atoms for chain {chain_id} in {target_pdb.name} — assuming 1-based numbering.")
        return f"{chain_id}1-{target_len}"

    if any(icode for _resseq, icode in keys):
        # A numeric range cannot address 52 vs 52A, and RFD3's contig grammar has no
        # syntax for insertion codes. Say so rather than emit a range that silently
        # covers the wrong residue count.
        print_warn(f"  Chain {chain_id} has insertion codes — the RFD3 contig ignores them; check its residue count.")

    nums = sorted({int(resseq) for resseq, _icode in keys if resseq.lstrip("-").isdigit()})
    if not nums:
        return f"{chain_id}1-{target_len}"

    spans: list[tuple[int, int]] = [(nums[0], nums[0])]
    for n in nums[1:]:
        if n == spans[-1][1] + 1:
            spans[-1] = (spans[-1][0], n)
        else:
            spans.append((n, n))
    if len(spans) > 1:
        print_warn(f"  Chain {chain_id} numbering has {len(spans) - 1} gap(s) — contig emitted as {len(spans)} ranges.")
    return ",".join(f"{chain_id}{lo}-{hi}" for lo, hi in spans)


def write_run_rfd3(path: Path, cfg: dict):
    """Generate run_rfd3.sh — two-stage RFD3 (backbone diffusion) + ProteinMPNN (sequences).

    Mirrors binderscout_examples/run_rfd3.sh.template (the canonical CALCA-validated
    pattern).  See CLAUDE.md "RFD3 / foundry runtime gotchas" for non-obvious bits:
      - rfd3 design writes .cif.gz with UNK residues (no real sequence)
      - chain IDs in output are A=target, B=binder (matches contig order)
      - sequence design CLI is `mpnn`, not `foundry mpnn`; needs --is_legacy_weights True
      - --designed_chains wants JSON, e.g. '["B"]'
      - FOUNDRY_CHECKPOINT_DIRS env var is plural
      - ProteinMPNN weights need `foundry install proteinmpnn` separately
      - mpnn writes N sequences per backbone in one .fa with sequence_recovery= header
        tags; best-of-N selection is post-processed (highest recovery, strip target prefix)
    """
    run_dir = cfg["run_dir"]
    target_pdb = Path(cfg["target_pdb"])
    primary_chain = cfg.get("chains", "A").split(",")[0].strip()
    target_seq = cfg.get("target_sequence") or ""
    target_len = len(target_seq)
    if target_len == 0:
        # Fallback: count CA atoms on the primary chain.
        try:
            target_len = sum(
                1
                for line in target_pdb.read_text().splitlines()
                if line.startswith("ATOM") and line[12:16].strip() == "CA" and line[21] == primary_chain
            )
        except OSError:
            target_len = 0

    # Refuse rather than generate a campaign whose output is mislabelled.
    #
    # run_rfd3.sh recovers the binder by stripping the first `target_len`
    # characters of each MPNN sequence, because RFD3's MPNN designs the whole
    # complex. At 0 nothing is stripped and every "binder" delivered is the full
    # target+binder concatenation -- after hours of GPU, and silently: the
    # campaign exits 0, `extract --rfd3` ingests it, and even `validate` passes,
    # because `binder_shorter_than_target` is true of a concatenation.
    #
    # Reaching 0 means the CA-atom fallback found nothing either, so the usual
    # cause is a chain letter that matches no atoms -- which the wizard does not
    # validate -- or an unreadable structure. Both are worth naming here, since
    # the human is several steps downstream of the mistake by now.
    if target_len == 0:
        raise RuntimeError(
            f"RFD3: cannot determine the target length for {target_pdb} chain {primary_chain!r}. "
            f"cfg['target_sequence'] is empty and no CA atoms were found for that chain. "
            f"run_rfd3.sh strips len(target) characters to recover each binder, so generating "
            f"now would deliver the full target+binder chain as the binder, with no error at "
            f"any later step. Set cfg['target_sequence'], or correct cfg['chains'] "
            f"(currently {cfg.get('chains', 'A')!r})."
        )

    min_len = cfg.get("rfd3_min_length", cfg.get("min_length", 60))
    max_len = cfg.get("rfd3_max_length", cfg.get("max_length", 150))
    n_designs = cfg.get("rfd3_n_designs", cfg.get("n_designs", 50))
    batch_size = cfg.get("rfd3_batch_size", 10)
    # Round n_batches up so at least n_designs samples are produced.
    n_batches = max(1, -(-n_designs // batch_size))
    diffusion_steps = cfg.get("rfd3_diffusion_steps", 200)
    step_scale = cfg.get("rfd3_step_scale", 1.5)
    mpnn_samples = cfg.get("rfd3_mpnn_samples", 5)
    # ProteinMPNN's field-default T=0.1 with no bias collapses RFD3 backbones to
    # ~50% alanine — sequences that gate and tier normally (no engine in the stack
    # penalises low-complexity sequence) but are not viable protein. Measured on the
    # ApoE4-isoform pool; the fix below brings alanine 0.50 -> 0.102 and composition
    # entropy H to 2.59, matching the pool that produced real selectives.
    # NOTE the pair moves together: raising T without the bias does not fix it, and
    # biasing off ALA alone on *helical-bundle* backbones can relocate the collapse to
    # poly-Glu (seen on PXDesign, where GLU/ARG also need -0.6). Tune per backbone
    # source, and check composition entropy afterwards, not alanine alone.
    mpnn_temperature = cfg.get("rfd3_mpnn_temperature", 0.25)
    mpnn_bias = cfg.get("rfd3_mpnn_bias", {"ALA": -1.5})
    if isinstance(mpnn_bias, str):
        try:
            mpnn_bias = json.loads(mpnn_bias) if mpnn_bias.strip() else {}
        except ValueError:
            print_fail(f"rfd3_mpnn_bias is not valid JSON: {mpnn_bias!r}")
            sys.exit(1)
    if mpnn_bias and not isinstance(mpnn_bias, dict):
        print_fail(f"rfd3_mpnn_bias must be a JSON object of three-letter codes, got {mpnn_bias!r}")
        sys.exit(1)
    # mpnn takes the bias as a JSON object argument; empty dict = pass no flag.
    mpnn_bias_flag = f"--bias '{json.dumps(mpnn_bias)}' \\\n        " if mpnn_bias else ""
    # Recorded in settings.json so a future session can tell a biased run from an
    # unbiased one without re-reading the script (CLAUDE.md per-run settings.json).
    mpnn_bias_json = json.dumps(mpnn_bias or {})

    hotspots_str = cfg.get("rfd3_hotspots") or cfg.get("hotspots", "") or ""
    hotspot_list = parse_hotspots(hotspots_str) if hotspots_str.strip() else []
    # Build select_hotspots as a comma-separated component string ("A15,A18,...")
    # rfd3's parsing.canonicalize_() will treat each as a token-level hotspot.
    select_hotspots_str = ",".join(f"{primary_chain}{r}" for r in hotspot_list) if hotspot_list else ""

    # `infer_ori_strategy: hotspots` below needs hotspots to aim at, and there is no safe
    # fallback (see print_rfd3_needs_hotspots). preflight() refuses first on every normal path;
    # this keeps a direct call to the writer from emitting a script that cannot work.
    if not select_hotspots_str:
        print_rfd3_needs_hotspots()
        sys.exit(1)

    # Author numbering, read from the file RFD3 will actually load — not 1..N. One value
    # feeds all three emission sites below (settings.json, the inputs YAML, the banner),
    # which previously carried three copies of the same format string.
    # EVERY selected chain, joined by chain breaks — not just the primary. A pMHC
    # target is three chains (MHC heavy + beta-2-microglobulin + presented peptide);
    # preserving only chains[0] hands RFD3 the bare heavy chain and the binder is
    # designed against an empty groove. That is a silently wrong run for any
    # peptide-specific campaign, and nothing downstream can detect it.
    _chain_list = [c.strip() for c in cfg.get("chains", primary_chain).split(",") if c.strip()] or [primary_chain]

    def _chain_ca_count(_ch: str) -> int:
        try:
            _keys, _ = _pdb_chain_ca_residues(target_pdb.read_text(errors="replace").splitlines(), _ch)
            return len(_keys)
        except OSError:
            return 0

    target_contig = ",/0,".join(
        rfd3_target_contig(target_pdb, _ch, target_len if _ch == primary_chain else _chain_ca_count(_ch))
        for _ch in _chain_list
    )

    name = cfg["name"]

    settings_block = _settings_json_block(
        tool="rfd3",
        settings_dir_var="RFD3_DIR",
        conda_env="$_bs_env",  # the env _activate_env actually activated, not the canonical name
        version_dict_inner="""
    "binderscout_git_sha": "$GIT_SHA",
    "binderscout_git_branch": "$GIT_BRANCH",
    "rfd3_pkg_version": "$RFD3_VER\"""",
        target_dict_inner=f"""
    "name": "{name}",
    "pdb": "{_ref(target_pdb, run_dir)}",
    "sequence": "{target_seq}",
    "length": {target_len},
    "primary_chain": "{primary_chain}\"""",
        design_params_inner=f"""
    "contig": "{target_contig},/0,{min_len}-{max_len}",
    "binder_min_length": {min_len},
    "binder_max_length": {max_len},
    "n_designs": {n_designs},
    "n_batches": {n_batches},
    "diffusion_batch_size": {batch_size},
    "num_timesteps": {diffusion_steps},
    "step_scale": {step_scale},
    "low_memory_mode": true,
    "mpnn_samples": {mpnn_samples},
    "mpnn_temperature": {mpnn_temperature},
    "mpnn_bias": {mpnn_bias_json},
    "select_hotspots": "{select_hotspots_str}\"""",
        extra_env_inner='\nRFD3_VER=$(python -c \'import importlib.metadata as m;print(m.version("rc-foundry"))\' 2>/dev/null || echo "unknown")',
    )

    content = (
        f"""\
#!/usr/bin/env bash
# Run RFdiffusion3 (foundry) + ProteinMPNN for {name}
# Generated by BinderScout Configurator (mirrors binderscout_examples/run_rfd3.sh.template).
#
# Two-stage flow:
#   1. rfd3 design  → .cif.gz backbones (chain A=target, chain B=binder, UNK residues)
#   2. mpnn         → N=mpnn_samples ProteinMPNN sequences per backbone (best-of-N)
#
# See CLAUDE.md "RFD3 / foundry runtime gotchas" for the non-obvious pitfalls.
set -euo pipefail

{_locate_block()}
RFD3_DIR="$RUN_DIR/rfd3"
TARGET_PDB="{_ref(target_pdb, run_dir)}"
TARGET_SEQ="{target_seq}"
DIFF_DIR="$RFD3_DIR/diffusion"
MPNN_DIR="$RFD3_DIR/mpnn"
INPUTS_YAML="$RFD3_DIR/binder_spec.yaml"
WEIGHTS_DIR="{_ref(FOUNDRY_WEIGHTS_DIR)}"

mkdir -p "$DIFF_DIR" "$MPNN_DIR"

# Robust conda init
set +u
_conda_found=false
for _conda_sh in \\
{_conda_head()}
    "${{HOME}}/miniforge3/etc/profile.d/conda.sh" \\
    "${{HOME}}/mambaforge/etc/profile.d/conda.sh" \\
    "${{HOME}}/miniconda3/etc/profile.d/conda.sh" \\
    "${{HOME}}/anaconda3/etc/profile.d/conda.sh" \\
    "/opt/conda/etc/profile.d/conda.sh" \\
    "/opt/miniforge3/etc/profile.d/conda.sh"; do
    # shellcheck disable=SC1090
    [[ -f "$_conda_sh" ]] && {{ source "$_conda_sh"; _conda_found=true; break; }}
done
[[ "$_conda_found" == true ]] || {{ echo "ERROR: conda not found." >&2; exit 1; }}
{_activate_env("binderscout_rfd3")}

# foundry's checkpoint registry reads FOUNDRY_CHECKPOINT_DIRS / FOUNDRY_CHECKPOINTS_DIR.
# Singular FOUNDRY_CHECKPOINT_DIR is silently ignored (rfd3 design then aborts with
# "Invalid checkpoint: rfd3" even with the .ckpt sitting in the weights dir).
export FOUNDRY_CHECKPOINT_DIRS="$WEIGHTS_DIR"
# Avoid VRAM fragmentation on 24 GB cards: with diffusion_batch_size=10 and
# low_memory_mode=true, peak live allocation is ~15 GiB but PyTorch reserves
# another ~6 GiB unallocated, pushing the next 3 GiB allocation over the cliff
# mid-run (an RTX 3090 OOMed on its 7th batch of a 2VDY run).
# expandable_segments lets the allocator hand back reserved-but-unallocated
# memory instead of fragmenting forever.
export PYTORCH_CUDA_ALLOC_CONF=expandable_segments:True
set -u
"""
        + settings_block
        + f"""
# ── Stage 1: backbone diffusion ─────────────────────────────────────────────
# Contig: target first (preserved residues), then chain break (/0), then binder
# length range. RFD3 labels the preserved chain as A and the designed chain as B.
cat > "$INPUTS_YAML" <<INPUTSEOF
{name}:
  input: $TARGET_PDB
  contig: "{target_contig},/0,{min_len}-{max_len}"
  infer_ori_strategy: hotspots
  select_hotspots: "{select_hotspots_str}"
INPUTSEOF

echo "=== RFD3 backbone diffusion for {name} ==="
echo "  Target:        $TARGET_PDB"
echo "  Contig:        {target_contig},/0,{min_len}-{max_len}"
echo "  Hotspots:      {select_hotspots_str}"
echo "  Designs:       {n_designs}  (batch_size={batch_size} x n_batches={n_batches} = {batch_size * n_batches})"
echo "  Diffusion:     T={diffusion_steps}, step_scale={step_scale}"
echo "  Checkpoint:    $WEIGHTS_DIR/rfd3_latest.ckpt"
echo ""

"$CONDA_PREFIX/bin/rfd3" design \\
    out_dir="$DIFF_DIR" \\
    inputs="$INPUTS_YAML" \\
    n_batches={n_batches} \\
    diffusion_batch_size={batch_size} \\
    inference_sampler.num_timesteps={diffusion_steps} \\
    inference_sampler.step_scale={step_scale} \\
    low_memory_mode=true \\
    prevalidate_inputs=true

# Output: <design>.cif.gz (compressed mmCIF, chain A=target, chain B=binder, UNK)
#         <design>.json   (sidecar metrics: helix_fraction, n_clashing, ...)

# ── Geometry gate: run BEFORE MPNN, on what diffusion just wrote ───────────
# Round 3 shipped 304 backbones that were extended coils because
# `infer_ori_strategy: hotspots` was missing, and nothing caught it -- the
# structures still report n_chainbreaks=0, so every downstream guard passed. It
# cost a full MPNN + refold cycle and a wrong epitope conclusion, and the ApoE4
# RFD3 run shipped a gene order with the same defect.
#
# This is a CONFIG-CORRECTNESS check, not a design-quality filter -- it says
# "this run is broken", not "these designs are weak" -- so it stops rather than
# annotates. Set RFD3_IGNORE_GATE=1 to proceed anyway.
GATE="{_ref(RFD3_GATE)}"
if [[ -f "$GATE" ]]; then
    echo ""
    echo "=== Geometry gate (before MPNN) ==="
    GATE_FAIL=0
    GATE_UNVERIFIED=0
    # Quoted: rfd3_gate.py globs the pattern itself.
    # Exit 2 means the check could NOT RUN (a renamed metric, a binder chain
    # that is not B) -- which is not the same as the backbones being bad, and
    # must not abort a campaign with a confident wrong diagnosis.
    # `|| rc=$?` is load-bearing: under `set -e` a bare non-zero exit kills the script
    # before the `case` below can read it, so exit 2 would never reach the warn branch.
    rc=0
    python3 "$GATE" origin   "$DIFF_DIR/*.json" || rc=$?
    case $rc in 0) ;; 2) GATE_UNVERIFIED=1 ;; *) GATE_FAIL=1 ;; esac
    rc=0
    python3 "$GATE" geometry "$DIFF_DIR/*.cif.gz" || rc=$?
    case $rc in 0) ;; 2) GATE_UNVERIFIED=1 ;; *) GATE_FAIL=1 ;; esac
    if [[ $GATE_FAIL -eq 0 && $GATE_UNVERIFIED -ne 0 ]]; then
        echo ""
        echo "  [warn] The geometry gate could not verify these backbones -- it found no"
        echo "  fixed_com in the sidecars, no chain-B CA atoms, or only binders under 20 residues."
        echo "  The first two usually mean rfd3 changed a metric name or the binder chain id, NOT that the designs are bad."
        echo "  Continuing; check a sidecar .json by hand if this is a new rfd3 version."
    fi
    if [[ $GATE_FAIL -ne 0 ]]; then
        echo ""
        echo "  These backbones look like coils, not binders. Running ProteinMPNN on"
        echo "  them wastes the MPNN pass and every refold after it."
        echo "  Check 'infer_ori_strategy: hotspots' is in the input YAML above."
        echo "  Set RFD3_IGNORE_GATE=1 to continue anyway."
        [[ -n "${{RFD3_IGNORE_GATE:-}}" ]] || exit 1
        echo "  RFD3_IGNORE_GATE set -- continuing against the gate's advice."
    fi
else
    echo "[warn] $GATE not found -- skipping the pre-MPNN geometry gate."
fi

# ── Stage 2: ensure ProteinMPNN weights are installed ──────────────────────
# rfd3's `foundry install rfd3` only fetches rfd3_latest.ckpt — proteinmpnn is separate.
PROTEINMPNN_CKPT="$WEIGHTS_DIR/proteinmpnn_v_48_020.pt"
if [[ ! -f "$PROTEINMPNN_CKPT" ]]; then
    echo ""
    echo "Installing ProteinMPNN weights..."
    "$CONDA_PREFIX/bin/foundry" install proteinmpnn --checkpoint-dir "$WEIGHTS_DIR"
fi

# ── Stage 3: ProteinMPNN sequence design (best-of-{mpnn_samples} per backbone) ──
# Gotchas:
#   - The CLI is `mpnn`, NOT `foundry mpnn` (foundry only has install / list-* / clean).
#   - --is_legacy_weights True is required when calling mpnn directly.
#   - --designed_chains wants a JSON list of letter strings (e.g. '["B"]').
#     Bare `B` or bare `1` get rejected with `chain-id strings, got <int>`.
echo ""
echo "=== ProteinMPNN sequence design ({mpnn_samples} per backbone, T={mpnn_temperature}) ==="

CIFS=("$DIFF_DIR"/*.cif.gz)
if [[ ! -e "${{CIFS[0]}}" ]]; then
    echo "ERROR: no .cif.gz backbones produced by rfd3 design" >&2
    exit 1
fi
N=${{#CIFS[@]}}
DONE=0
for CIF in "${{CIFS[@]}}"; do
    NAME=$(basename "$CIF" .cif.gz)
    OUT_FA="$MPNN_DIR/${{NAME}}.fa"
    if [[ -f "$OUT_FA" ]]; then
        DONE=$((DONE + 1))
        continue
    fi
    "$CONDA_PREFIX/bin/mpnn" \\
        --structure_path "$CIF" \\
        --checkpoint_path "$PROTEINMPNN_CKPT" \\
        --model_type protein_mpnn \\
        --is_legacy_weights True \\
        --out_directory "$MPNN_DIR" \\
        --name "$NAME" \\
        --designed_chains '["B"]' \\
        {mpnn_bias_flag}--temperature {mpnn_temperature} \\
        --number_of_batches {mpnn_samples} \\
        --batch_size 1 \\
        --write_fasta True \\
        --write_structures False \\
        --seed 42 \\
        > "$MPNN_DIR/${{NAME}}.log" 2>&1 || {{ echo "  WARN: mpnn failed for $NAME (see $MPNN_DIR/${{NAME}}.log)"; continue; }}
    DONE=$((DONE + 1))
    if (( DONE % 50 == 0 )); then
        echo "  $DONE/$N MPNN passes done"
    fi
done

# ── Stage 4: aggregate best-of-N per backbone, strip target prefix ─────────
# mpnn writes one .fa per backbone with N sequences (target+binder concatenated).
# Pick the highest-recovery one per file; the binder sequence is the suffix
# after the first len(target_seq) chars.
echo ""
echo "=== Aggregating best-of-{mpnn_samples} sequences ==="
python3 - "$MPNN_DIR" "$RFD3_DIR" "$TARGET_SEQ" <<'PYEOF'
import csv, re, sys
from pathlib import Path

mpnn_dir = Path(sys.argv[1])
out_dir = Path(sys.argv[2])
target_seq = sys.argv[3]
target_len = len(target_seq)

rows = []
for fa in sorted(mpnn_dir.glob("*.fa")):
    candidates = []
    with fa.open() as f:
        hdr = None
        for line in f:
            line = line.rstrip()
            if not line:
                continue
            if line.startswith(">"):
                hdr = line[1:]
            elif hdr is not None:
                m = re.search(r"sequence_recovery=([0-9.]+)", hdr)
                rec = float(m.group(1)) if m else 0.0
                seq = line.strip().upper()
                if seq:
                    candidates.append((rec, seq, hdr))
                hdr = None
    if not candidates:
        continue
    candidates.sort(key=lambda x: x[0], reverse=True)
    best_rec, best_full, _ = candidates[0]
    binder_seq = best_full[target_len:]
    if not binder_seq or set(binder_seq) == {{"X"}}:
        continue
    rows.append({{
        "design_id": f"rfd3_{{fa.stem}}",
        "sequence": binder_seq,
        "length": len(binder_seq),
        "backbone": fa.stem,
        "source": "rfd3",
        "mpnn_sequence_recovery": f"{{best_rec:.4f}}",
        "n_mpnn_samples": len(candidates),
    }})

if not rows:
    sys.exit("ERROR: no RFD3 binder sequence was extracted, so nothing was designed. "
             "Read the per-backbone ProteinMPNN logs in " + str(mpnn_dir) + "/*.log.")

with (out_dir / "sequences.csv").open("w", newline="") as fh:
    w = csv.DictWriter(fh, fieldnames=list(rows[0].keys()))
    w.writeheader()
    w.writerows(rows)
with (out_dir / "sequences.fasta").open("w") as fh:
    for r in rows:
        fh.write(f">{{r['design_id']}}  length={{r['length']}}  source=rfd3  rec={{r['mpnn_sequence_recovery']}}\\n")
        fh.write(f"{{r['sequence']}}\\n")
print(f"  -> {{len(rows)}} best-per-backbone sequences -> {{out_dir}}/sequences.csv")
PYEOF

echo ""
echo "=== RFD3 + MPNN design complete ==="
echo "  Backbones (cif.gz):  $DIFF_DIR"
echo "  MPNN .fa per design: $MPNN_DIR"
echo "  Aggregated CSV:      $RFD3_DIR/sequences.csv"
echo "  Aggregated FASTA:    $RFD3_DIR/sequences.fasta"
"""
    )
    path.write_text(content)
    path.chmod(0o755)


def write_run_protein_hunter(path: Path, cfg: dict):
    """Generate run_protein_hunter.sh — Boltz-2 protein binder design (Protein-Hunter).

    Mirrors binderscout_examples/run_protein_hunter.sh.template (the canonical
    CALCA-validated pattern). See CLAUDE.md "Protein-Hunter / boltz_ph runtime
    gotchas" for the non-obvious bits:
      - --msa_mode accepts only "single" / "mmseqs" (NOT "single_sequence").
      - Boltz-2 cache must live at ~/.boltz with mols/ALA.pkl present;
        bootstrap with download_boltz2(cache=Path.home()/'.boltz').
      - Some boltz_ph builds create a {name}/ subdirectory under save_dir and some
        write the summaries straight into save_dir; the generated script looks at
        both levels and says which one it found.
    """
    name = cfg["name"]
    target_seq = cfg.get("target_sequence", "")
    if not target_seq:
        raise RuntimeError("Protein-Hunter needs cfg['target_sequence'] (target chain amino-acid sequence).")

    # EVERY targeted chain, not just the primary one. boltz_ph splits --protein_seqs with
    # model_utils.smart_split (comma, else colon, else whitespace) and assigns chain ids
    # B, C, D..., so a multi-chain target has always been expressible -- we were simply
    # passing one sequence. Passing one against a pMHC designed 400 binders against the
    # bare HLA heavy chain, with no peptide in the complex at all (campaign P-59).
    #
    # --contact_residues stays a SINGLE group: pipeline.py:209-215 splits it on "|" and
    # maps group i to protein_chain_ids[i], so one group lands on chain B, which is the
    # first sequence below. Hotspots read off the primary chain therefore stay on it.
    chain_seqs = cfg_target_chain_sequences(cfg)
    target_seqs_arg = ",".join(e["sequence"] for e in chain_seqs) or target_seq
    chain_summary = ", ".join(f"{e['chain']}:{len(e['sequence'])}aa" for e in chain_seqs)

    n_designs = cfg.get("protein_hunter_n_designs", cfg.get("n_designs", 50))
    min_len = cfg.get("protein_hunter_min_length", cfg.get("min_length", 60))
    max_len = cfg.get("protein_hunter_max_length", cfg.get("max_length", 150))
    num_cycles = cfg.get("protein_hunter_num_cycles", 7)
    msa_mode = cfg.get("protein_hunter_msa_mode", "single")
    iptm_thr = cfg.get("protein_hunter_iptm_threshold", 0.7)
    plddt_thr = cfg.get("protein_hunter_plddt_threshold", 0.7)
    percent_x = cfg.get("protein_hunter_percent_X", 80)
    gpu_id = cfg.get("protein_hunter_gpu_id", 0)
    # --contact_residues are SEQUENCE POSITIONS, 1-based, not author numbering.
    # Protein-Hunter never sees a structure: pipeline.py turns each value into a Boltz-2
    # pocket constraint verbatim ([[chain_id, int(res)]]), and Boltz-2 indexes a chain
    # supplied as a sequence from 1. cfg["hotspots"] is author numbering, because every
    # other tool here IS fed a structure, so passing it through was wrong for any target
    # whose numbering does not start at 1 -- and wrong in the silent direction: a hotspot
    # past the chain length is a residue that does not exist, not an error. Measured on
    # Found 2026-12-17: on a target chain of 141 residues numbered 24-164, four of six
    # author-numbered hotspots landed past the end of the chain.
    # hotspots_to_epitope_idx is the converter Mosaic already uses (0-based, and
    # offset-safe for an N-terminal tag); +1 makes it 1-based. An explicit
    # protein_hunter_contact_residues is taken as already converted and left alone.
    # boltz_ph/design.py has had --cyclic ("Enable cyclic peptide design") all along; we
    # simply never wrote it, so a cyclic arm meant hand-editing a generated script, which
    # then disagrees with its own settings.json. Opt-in: it changes what is designed.
    cyclic = bool(cfg.get("protein_hunter_cyclic", False))
    cyclic_arg = " --cyclic" if cyclic else ""

    explicit = (cfg.get("protein_hunter_contact_residues") or "").strip()
    if explicit:
        contact_residues = explicit
    else:
        contact_residues = ",".join(str(i + 1) for i in (hotspots_to_epitope_idx(cfg) or []))

    contact_arg = f' --contact_residues "{contact_residues}"' if contact_residues else ""

    settings_block = _settings_json_block(
        tool="protein-hunter",
        settings_dir_var="PH_DIR_OUT",
        conda_env="$_bs_env",  # the env _activate_env actually activated, not the canonical name
        version_dict_inner="""
    "binderscout_git_sha": "$GIT_SHA",
    "binderscout_git_branch": "$GIT_BRANCH",
    "tool_repo_git_sha": "$PH_SHA\"""",
        target_dict_inner=f"""
    "name": "{name}",
    "sequence": "{target_seq}",
    "length": {len(target_seq)},
    "chains": {json.dumps([e["chain"] for e in chain_seqs])},
    "chain_sequences": {json.dumps({e["chain"]: e["sequence"] for e in chain_seqs})}""",
        design_params_inner=f"""
    "num_designs": {n_designs},
    "num_cycles": {num_cycles},
    "min_protein_length": {min_len},
    "max_protein_length": {max_len},
    "msa_mode": "{msa_mode}",
    "high_iptm_threshold": {iptm_thr},
    "high_plddt_threshold": {plddt_thr},
    "percent_X": {percent_x},
    "cyclic": {json.dumps(cyclic)},
    "contact_residues": "{contact_residues}\"""",
        extra_env_inner=f'\nPH_SHA=$(git -C "{_ref(PROTEIN_HUNTER_DIR)}" rev-parse HEAD 2>/dev/null || echo "unknown")',
        gpu_id_var=str(gpu_id),
    )

    content = (
        f"""\
#!/usr/bin/env bash
# Run Protein-Hunter (Boltz-2 binder design with cycle optimization) for {name}
# Generated by BinderScout Configurator (mirrors binderscout_examples/run_protein_hunter.sh.template).
set -euo pipefail

{_locate_block()}
PH_DIR="{_ref(PROTEIN_HUNTER_DIR)}"
PH_DIR_OUT="$RUN_DIR/protein_hunter"
mkdir -p "$PH_DIR_OUT"

# Robust conda init
set +u
_conda_found=false
for _conda_sh in \\
{_conda_head()}
    "${{HOME}}/miniforge3/etc/profile.d/conda.sh" \\
    "${{HOME}}/mambaforge/etc/profile.d/conda.sh" \\
    "${{HOME}}/miniconda3/etc/profile.d/conda.sh" \\
    "${{HOME}}/anaconda3/etc/profile.d/conda.sh" \\
    "/opt/conda/etc/profile.d/conda.sh" \\
    "/opt/miniforge3/etc/profile.d/conda.sh"; do
    # shellcheck disable=SC1090
    [[ -f "$_conda_sh" ]] && {{ source "$_conda_sh"; _conda_found=true; break; }}
done
[[ "$_conda_found" == true ]] || {{ echo "ERROR: conda not found." >&2; exit 1; }}
{_activate_env("binderscout_protein_hunter")}
set -u

# Gotcha: boltz_ph reads Boltz-2 weights + CCD library from ~/.boltz. The
# directory must contain boltz2_conf.ckpt, boltz2_aff.ckpt, AND a fully
# populated mols/ subdirectory (45 k .pkl files including ALA.pkl). If any
# canonical residue .pkl is missing, design.py aborts on startup with
# "ValueError: CCD component ALA not found!".  download_boltz2 requires the
# `cache` argument as a positional pathlib.Path — passing a str silently
# no-ops on some versions.
if [[ ! -f "$HOME/.boltz/mols/ALA.pkl" ]]; then
    echo "Bootstrapping Boltz-2 cache to ~/.boltz/ ..."
    python -c "from boltz.main import download_boltz2; from pathlib import Path; download_boltz2(cache=Path.home()/'.boltz')"
fi

cd "$PH_DIR"
"""
        + settings_block
        + f"""
echo "=== Protein-Hunter design for {name} ==="
echo "  Target chains: {chain_summary} ({len(chain_seqs)} chain(s), {len(target_seqs_arg) - target_seqs_arg.count(",")} aa total)"
echo "  Primary seq:   {target_seq[:50]}{"..." if len(target_seq) > 50 else ""} ({len(target_seq)} aa)"
echo "  Binder length: {min_len}-{max_len}"
echo "  Designs:       {n_designs}"
echo "  Cycles:        {num_cycles}"
echo "  MSA mode:      {msa_mode}"
echo "  Contacts:      {contact_residues or "(none)"}"
echo "  iPTM thr:      {iptm_thr}"
echo "  Output:        $PH_DIR_OUT"
echo "  Settings:      $PH_DIR_OUT/settings.json"
echo ""

# Gotcha: --msa_mode accepts ONLY "single" or "mmseqs". The literal string
# "single_sequence" is NOT a valid choice and will raise argparse error
# "invalid choice: 'single_sequence' (choose from 'single', 'mmseqs')".
python boltz_ph/design.py \\
    --gpu_id {gpu_id} \\
    --name "{name}" \\
    --num_designs {n_designs} \\
    --num_cycles {num_cycles} \\
    --min_protein_length {min_len} \\
    --max_protein_length {max_len} \\
    --protein_seqs "{target_seqs_arg}" \\
    --msa_mode {msa_mode} \\
    --high_iptm_threshold {iptm_thr} \\
    --high_plddt_threshold {plddt_thr} \\
    --percent_X {percent_x} \\
    --save_dir "$PH_DIR_OUT"{cyclic_arg}{contact_arg}

# Output layout differs between boltz_ph builds: some create a {{name}}/ subdir
# under --save_dir, some write the summaries straight into --save_dir. Look at
# both levels (the {{name}}/ child first) and say which one held them:
#   summary_high_iptm.csv  — best-of-cycle rows passing the iPTM threshold
#                            (often > num_designs because every passing cycle
#                            gets a row)
#   summary_all_runs.csv   — one row per design
PH_SUMMARY_DIR=""
for _ph_d in "$PH_DIR_OUT/{name}" "$PH_DIR_OUT"; do
    if [[ -f "$_ph_d/summary_high_iptm.csv" || -f "$_ph_d/summary_all_runs.csv" ]]; then
        PH_SUMMARY_DIR="$_ph_d"
        break
    fi
done
if [[ -n "$PH_SUMMARY_DIR" ]]; then
    echo "  Protein-Hunter summaries found in: $PH_SUMMARY_DIR"
else
    echo "WARNING: no summary_high_iptm.csv / summary_all_runs.csv in $PH_DIR_OUT/{name} or $PH_DIR_OUT;" >&2
    echo "         native metrics (ipTM, pLDDT) will be missing from the pool." >&2
fi

echo ""
echo "=== Collecting Protein-Hunter binder sequences ==="
python3 - "$PH_DIR_OUT" "$RUN_DIR/protein_hunter/sequences.csv" "{name}" <<'PYEOF'
import csv, sys
from pathlib import Path

out_dir, csv_path, run_name = Path(sys.argv[1]), Path(sys.argv[2]), sys.argv[3]
AA3TO1 = {{
    "ALA":"A","ARG":"R","ASN":"N","ASP":"D","CYS":"C","GLN":"Q","GLU":"E",
    "GLY":"G","HIS":"H","ILE":"I","LEU":"L","LYS":"K","MET":"M","PHE":"F",
    "PRO":"P","SER":"S","THR":"T","TRP":"W","TYR":"Y","VAL":"V","MSE":"M",
}}

rows = []

def _row(design_id, seq, **extras):
    if not seq:
        return None
    if all(c == "X" for c in seq):
        return None
    # The cycle is part of the id: summary_high_iptm.csv carries one row per passing CYCLE,
    # so several different sequences share a run_id and an id built from it alone collided.
    # Same shape as the Evaluator extractor's own id (protein_hunter_<run>_c<cycle>).
    cycle = str(extras.get("cycle", "")).strip()
    if cycle and cycle.lower() != "nan":
        try:
            cycle = str(int(float(cycle)))
        except ValueError:
            pass
        design_id = f"{{design_id}}_c{{cycle}}"
    return {{
        "design_id": f"ph_{{design_id}}",
        "sequence": seq,
        "length": len(seq),
        "source": "protein_hunter",
        **extras,
    }}

# Strategy 1: prefer summary_high_iptm.csv (canonical PH "best-of-cycle" filter). boltz_ph
# builds differ on whether the summaries sit in a {{name}}/ child of --save_dir or in
# --save_dir itself, so both levels are searched, child first.
_summary_files = [d / n for d in (out_dir / run_name, out_dir) for n in ("summary_high_iptm.csv", "summary_all_runs.csv")]
for csv_file in _summary_files:
    if csv_file.exists():
        with csv_file.open() as f:
            reader = csv.DictReader(f)
            for r in reader:
                seq_field = (r.get("best_seq") or r.get("sequence") or r.get("designed_seq") or "").strip().upper()
                if not seq_field or seq_field.lower() == "nan":
                    continue
                design_id = r.get("design_id") or r.get("name") or r.get("run_id") or f"{{csv_file.stem}}_{{len(rows)}}"
                cycle = r.get("cycle", "")
                iptm = r.get("iptm") or r.get("i_ptm") or r.get("high_iptm") or ""
                plddt = r.get("plddt") or r.get("pLDDT") or r.get("high_plddt") or ""
                row = _row(
                    design_id,
                    seq_field,
                    cycle=cycle,
                    iptm=iptm,
                    plddt=plddt,
                    csv_source=csv_file.name,
                )
                if row is not None:
                    rows.append(row)
        if rows:
            print(f"  Found {{len(rows)}} sequences in {{csv_file}}")
            break

# Strategy 2: fall back to FASTA glob (older boltz_ph layouts).
if not rows:
    print(
        f"WARNING: no usable summary_high_iptm.csv / summary_all_runs.csv under {{out_dir / run_name}} or {{out_dir}}; "
        "falling back to FASTA/PDB files, so the native metrics (iptm, plddt) will be missing.",
        file=sys.stderr,
    )
    for fasta in sorted(out_dir.rglob("*.fasta")):
        try:
            text = fasta.read_text().splitlines()
            seq_lines, header = [], None
            for line in text:
                if line.startswith(">"):
                    if seq_lines:
                        row = _row(header or fasta.stem, "".join(seq_lines))
                        if row is not None:
                            rows.append(row)
                    header = line[1:].split()[0] if len(line) > 1 else fasta.stem
                    seq_lines = []
                elif line.strip():
                    seq_lines.append(line.strip())
            if seq_lines:
                row = _row(header or fasta.stem, "".join(seq_lines))
                if row is not None:
                    rows.append(row)
        except Exception:
            pass

# Strategy 3: fall back to extracting binder sequences from PDB outputs.
if not rows:
    for pdb in sorted(out_dir.rglob("*.pdb")):
        seen = {{}}
        chain_seen = None
        with open(pdb) as f:
            for line in f:
                if line[:4] != "ATOM" or line[12:16].strip() != "CA":
                    continue
                ch = line[21]
                if chain_seen is None:
                    chain_seen = ch
                if ch != chain_seen:
                    continue
                key = (line[22:26].strip(), line[26].strip())
                if key not in seen:
                    seen[key] = AA3TO1.get(line[17:20].strip().upper(), "X")
        row = _row(pdb.stem, "".join(seen.values()))
        if row is not None:
            rows.append(row)

if not rows:
    print("WARNING: no Protein-Hunter binder sequences found", file=sys.stderr)
    sys.exit(0)

# De-duplicate by sequence (PH summary CSVs may include the same sequence
# across multiple cycles).
seen_seq = set()
seen_id = {{}}
unique = []
for r in rows:
    if r["sequence"] in seen_seq:
        continue
    seen_seq.add(r["sequence"])
    # Belt and braces: a design_id must name ONE design. A source with no cycle column (the
    # FASTA / PDB fallbacks) can still repeat an id; number the repeats rather than reuse it.
    n = seen_id.get(r["design_id"], 0) + 1
    seen_id[r["design_id"]] = n
    if n > 1:
        r["design_id"] = f"{{r['design_id']}}__{{n}}"
    unique.append(r)

with open(csv_path, "w", newline="") as f:
    w = csv.DictWriter(f, fieldnames=list(unique[0].keys()))
    w.writeheader()
    w.writerows(unique)
print(f"  -> {{len(unique)}} unique sequences written to {{csv_path}}")
PYEOF
"""
    )
    path.write_text(content)
    path.chmod(0o755)


# Reads the generated structures and writes the design pool. Kept out of the
# f-string in write_run_rfd4 so its braces need no doubling; it takes everything
# it needs from argv.
_RFD4_EXTRACT_PY = """
python3 - "$GEN_DIR" "$RFD4_OUT" "$TARGET_CHAIN" <<'PYEOF'
import csv
import sys
from pathlib import Path

gen_dir, out_dir, target_chain = Path(sys.argv[1]), Path(sys.argv[2]), sys.argv[3]
Q = "'" + chr(34)  # mmCIF values may be quoted either way

AA3TO1 = {
    'ALA': 'A', 'ARG': 'R', 'ASN': 'N', 'ASP': 'D', 'CYS': 'C', 'GLN': 'Q', 'GLU': 'E',
    'GLY': 'G', 'HIS': 'H', 'ILE': 'I', 'LEU': 'L', 'LYS': 'K', 'MET': 'M', 'PHE': 'F',
    'PRO': 'P', 'SER': 'S', 'THR': 'T', 'TRP': 'W', 'TYR': 'Y', 'VAL': 'V', 'MSE': 'M',
}


def ca_chains(path):
    # {chain: sequence} from the mmCIF _atom_site CA records, in file order.
    cols, chains, seen_rows = [], {}, False
    with path.open(errors='replace') as fh:
        for raw in fh:
            line = raw.strip()
            if line.startswith('_atom_site.'):
                cols.append(line.split('.', 1)[1].split()[0].lower())
                continue
            if not cols:
                continue
            if not line or line.startswith(('#', '_', 'loop_', 'data_')):
                if seen_rows:
                    break
                continue
            row = line.split()
            if len(row) != len(cols):
                continue
            seen_rows = True
            rec = dict(zip(cols, row))
            if rec.get('label_atom_id', '').strip(Q) != 'CA':
                continue
            chain = (rec.get('label_asym_id') or rec.get('auth_asym_id') or '').strip(Q)
            res = rec.get('label_comp_id', '').strip(Q).upper()
            chains.setdefault(chain, []).append(AA3TO1.get(res, 'X'))
    return {c: ''.join(v) for c, v in chains.items()}


rows, problems = [], []
for cif in sorted(gen_dir.rglob('*_generated.cif')):
    chains = ca_chains(cif)
    present = ','.join(sorted(chains)) or 'none'
    if target_chain not in chains:
        problems.append((cif.name, 'preserved target chain %s absent; chains present: %s'
                         % (target_chain, present)))
        continue
    binders = [(c, s) for c, s in chains.items() if c != target_chain and s]
    if len(binders) != 1:
        problems.append((cif.name, '%d designed chains besides %s; chains present: %s'
                         % (len(binders), target_chain, present)))
        continue
    chain, seq = binders[0]
    if set(seq) <= {'X'}:
        problems.append((cif.name, 'chain %s holds no canonical residues' % chain))
        continue
    rows.append({
        'design_id': 'rfd4_' + cif.name[: -len('_generated.cif')],
        'sequence': seq,
        'length': len(seq),
        'binder_chain': chain,
        'structure': str(cif),
        'source': 'rfd4',
    })

for cif_name, why in problems:
    print('  WARN: %s: %s' % (cif_name, why), file=sys.stderr)

if not rows:
    print('ERROR: no binder sequences could be read from %s' % gen_dir, file=sys.stderr)
    sys.exit(1)

with (out_dir / 'sequences.csv').open('w', newline='') as fh:
    w = csv.DictWriter(fh, fieldnames=list(rows[0].keys()))
    w.writeheader()
    w.writerows(rows)
with (out_dir / 'sequences.fasta').open('w') as fh:
    for r in rows:
        fh.write('>%s  length=%d  source=rfd4\\n%s\\n' % (r['design_id'], r['length'], r['sequence']))

lengths = sorted(r['length'] for r in rows)
print('  -> %d binder sequences (length %d-%d) -> %s/sequences.csv'
      % (len(rows), lengths[0], lengths[-1], out_dir))
if problems:
    print('  %d of %d structures skipped (see the WARN lines above)'
          % (len(problems), len(rows) + len(problems)))
PYEOF
"""


def _rfd4_construct_span(cif: Path, chain: str, target_sequence: str) -> tuple[int, int] | None:
    """(label_lo, label_hi) of the residues of `chain` to PRESERVE, trimmed to `target_sequence`.

    A stock RCSB entry is the crystallised CONSTRUCT: on 5O45 chain A's label_seq_id 1-129
    ends in AAALE + His6 (119-129, the depositor's own `_struct_ref_seq_dif` expression-tag
    rows). The contig used to be the chain's whole label range, so RFD4 preserved the tag as
    part of the target, and designed against a cloning linker that does not exist in vivo.

    `target_sequence` is where the user's decision lives: the wizard's tag-trim offer, and
    `"trim_construct_tag": true` in a headless replay, both trim it. When it is a proper
    contiguous part of the chain's sequence the contig follows it, exactly as
    prepare_target_pdb does for the PDB path. label_seq_id numbering is kept, since that is
    what RFD4 resolves. Prints what was trimmed, and warns about construct residues the
    contig still keeps. None means "no opinion": the caller keeps the chain's full range.
    """
    try:
        text = cif.expanduser().read_text(errors="replace")
    except OSError:
        return None
    ids, seq = _cif_chain_ca_residues(text, chain)
    if not ids:
        return None
    kept = ids
    if target_sequence and target_sequence != seq:
        off = seq.find(target_sequence)
        if off < 0:
            print_warn(
                f"RFD4: cfg['target_sequence'] is not a contiguous part of chain {chain} in {cif.name}; "
                f"the contig keeps the whole chain, so sequence and coordinates may disagree."
            )
        else:
            kept = ids[off : off + len(target_sequence)]
            dropped = [(ids[:off], seq[:off]), (ids[off + len(target_sequence) :], seq[off + len(target_sequence) :])]
            for d_ids, d_seq in dropped:
                if d_ids:
                    print_ok(
                        f"RFD4: trimmed {len(d_ids)} residue(s) {d_seq} (label_seq_id {d_ids[0]}-{d_ids[-1]}) "
                        f"from the preserved segment of chain {chain} (construct tag; target_sequence has "
                        f"no room for them)."
                    )
    # Backstop: the depositor's own records name construct residues; any still inside the
    # contig means the trim was not applied (declined, or a replay without the switch).
    flagged = _cif_seqdif_construct(text, chain)
    pos = {rid: i for i, rid in enumerate(ids)}
    still = [
        rid
        for rid in kept
        if rid in flagged and AA3TO1.get(flagged[rid], "X") == seq[pos[rid]]  # name must agree: author/label ids
    ]
    if still:
        print_warn(
            f"RFD4: the preserved segment of chain {chain} KEEPS {len(still)} residue(s) the depositor flagged "
            f"as construct (expression tag / linker), label_seq_id {still[0]}-{still[-1]}. They stay part of "
            f'the target RFD4 designs against. Set "trim_construct_tag": true in the --config file (or accept '
            f"the tag trim in Step 3 of the wizard) and regenerate, or keep it on purpose."
        )
    return kept[0], kept[-1]


def _rfd4_preserved_segment(cfg: dict) -> tuple[Path, list[tuple[str, int, int]]]:
    """(mmCIF, chain, lo, hi) for the contig's preserved target segment, in label_seq_id.

    RFD4 resolves a contig's residue ids against the mmCIF `label_seq_id`. This
    returns the range read from that column, and says so when the chain's author
    numbering differs: a user who typed "18-132" off the PDB entry page needs to
    know why the generated contig reads `A2-116` for the same residues.
    """
    # EVERY selected chain, not just the first. A pMHC target is three chains
    # (MHC heavy + beta-2-microglobulin + the presented peptide) and preserving
    # only chains[0] hands RFD4 the bare heavy chain: the binder is then designed
    # against a target with no peptide in the groove, which for a peptide-specific
    # campaign is a silently wrong run, not a degraded one.
    chains = [c.strip() for c in cfg.get("chains", "A").split(",") if c.strip()] or ["A"]
    chain = chains[0]
    cif = cfg.get("target_cif")
    if not cif:
        raise RuntimeError(
            "RFD4: no mmCIF target. Upstream accepts .cif, .cif.gz and .bcif only, and the "
            "contig resolves against the mmCIF label_seq_id, which a .pdb does not carry. "
            "Re-run `binderscout configure` with the .cif/.mmcif for this structure, or "
            "disable RFD4 for this run."
        )
    info = cif_chain_numbering(str(cif), chain)
    if info is None:
        raise RuntimeError(
            f"RFD4: chain {chain!r} has no CA records in {Path(cif).name}. The contig's "
            f"preserved segment names its chain by the mmCIF label_asym_id; correct "
            f"cfg['chains'] (currently {cfg.get('chains', 'A')!r})."
        )
    segments: list[tuple[str, int, int]] = []
    for idx, ch in enumerate(chains):
        ch_info = cif_chain_numbering(str(cif), ch) if ch != chain else info
        if ch_info is None:
            raise RuntimeError(
                f"RFD4: chain {ch!r} has no CA records in {Path(cif).name}, but cfg['chains'] "
                f"({cfg.get('chains')!r}) names it. Correct cfg['chains']."
            )
        full_lo, full_hi = ch_info["label_lo"], ch_info["label_hi"]
        # target_sequence belongs to the FIRST chain only (it is what the wizard / the
        # headless trim_construct_tag switch trimmed), so only that chain can be trimmed
        # to it. The other chains still get the "KEEPS construct residues" warning.
        span = _rfd4_construct_span(Path(cif), ch, (cfg.get("target_sequence") or "") if idx == 0 else "")
        c_lo, c_hi = span or (full_lo, full_hi)
        if ch_info["auth_lo"] is not None and (ch_info["auth_lo"], ch_info["auth_hi"]) != (full_lo, full_hi):
            print_warn(
                f"Chain {ch} is numbered {ch_info['auth_lo']}-{ch_info['auth_hi']} by the author "
                f"(auth_seq_id) but {full_lo}-{full_hi} in label_seq_id. RFD4 resolves the contig against "
                f"label_seq_id, so the generated contig preserves {ch}{c_lo}-{c_hi} — "
                + (
                    "the target residues without the construct tag, named the way RFD4 reads them."
                    if (c_lo, c_hi) != (full_lo, full_hi)
                    else f"the same {ch_info['n_residues']} residues, named the way RFD4 reads them."
                )
            )
        segments.append((ch, c_lo, c_hi))
    return Path(cif).resolve(), segments


def write_rfd4_input_yaml(path: Path, cfg: dict) -> None:
    """Write the RFD4 condition spec (one design task) for this run.

    Mirrors the two specs that produced the PD-L1 / TrkA pool (690 designs,
    2026-10-23): a binder length range, a chain break, then the preserved target
    segment, plus the conditions that hold the target's backbone rigid
    (`C_CRDGRP`) and give the model its sequence (`C_SEQ`).

    No hotspot conditioning is written. RFD4 does support it (`C_HOT`, upstream
    `docs/reference/yaml-json.md`), but nothing in this project has run it, so
    the wizard's hotspot answer is not used by this tool.
    """
    target_cif, segments = _rfd4_preserved_segment(cfg)
    # One preserved span per chain, separated by chain breaks, so a multi-chain
    # target (e.g. a pMHC) reaches RFD4 whole.
    preserved = ", /0, ".join(f"{ch}{lo}-{hi}" for ch, lo, hi in segments)
    sel_chains = ",".join(ch for ch, _lo, _hi in segments)
    chain, lo, hi = segments[0]
    min_len = int(cfg.get("rfd4_min_length", cfg.get("min_length", 60)))
    max_len = int(cfg.get("rfd4_max_length", cfg.get("max_length", 100)))
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(
        f"""\
# RFD4-Proteina condition spec — generated by BinderScout Configurator.
# Run it with: rfd4-generate inputs=<this file> num_replicates=N out_dir=DIR '~metrics'
{cfg["name"]}:
  input: {target_cif}
  # The binder segment goes LAST, and that ordering is load-bearing. RFD4's
  # deferred binder sentinel re-derives molecule ids over the partially assembled
  # array, and the build fails when a preserved chain placed after the first
  # carries a pre-derived molecule_iid equal to the id the inserted binder is
  # handed. Measured 2026-10-29 on this pMHC target (A=MHC, B=b2m, C=peptide):
  #   "60-150, /0, A1-276, /0, B2-100, /0, C1-10"  -> FAILS, index_group_molecule_must_be_connected
  #   "A1-276, /0, B2-100, /0, C1-10, /0, 60-150"  -> PASSES
  # It is NOT "binder-first always fails": "60-150, /0, A1-276, /0, C1-10"
  # passes, while "60-150, /0, C1-10, /0, A1-276" fails. Binder-last avoids the
  # collision for every ordering, so it is what we emit.
  # "<lo>-<hi>" = designed binder length range, "/0" = chain break,
  # "{chain}{lo}-{hi}" = preserved target segment.
  # Those residue ids are label_seq_id, which is what RFD4 resolves a contig
  # against (NOT auth_seq_id). A range in author numbering is rejected outright:
  # "Preserved segment 'A18-132' runs outside chain A, whose residues are 2-116".
  contig: "{preserved}, /0, {min_len}-{max_len}"
  conditions:
    C_CRDGRP:
      1:
        - select: "sel('{sel_chains}/*/*/[N,CA,C,O]') and not has_nan_coord()"
    C_SEQ:
      true:
        - select: "sel('{sel_chains}')"
"""
    )


def write_run_rfd4(path: Path, cfg: dict):
    """Generate run_rfd4.sh — RFD4-Proteina flow-matching binder generation.

    Mirrors binderscout_examples/run_rfd4.sh.template. Three things shape it:

      - RFD4 lives in a uv venv beside its own checkout (editable install), so
        there is nothing to `conda activate`.
      - `'~metrics'` is REQUIRED, not an optimisation: it removes RFD4's native
        metrics block, which runs AF2/AF3 oracles out of environments this
        install does not create. Every logged run passed it.
      - Sequence and structure are designed together, so there is no MPNN pass —
        the design pool is read back out of the generated mmCIFs.

    The contig and the input structure are read back out of the spec file at run
    time rather than restated here: the spec is editable after generation, and
    settings.json has to record the run that actually ran.
    """
    name = cfg["name"]
    primary_chain = cfg.get("chains", "A").split(",")[0].strip()
    target_seq = cfg.get("target_sequence", "")
    target_structure = cfg.get("target_pdb")
    if not target_seq and target_structure:
        # A headless replay may carry no sequence; settings.json should still record
        # the one the design actually ran against, so read it from the structure.
        target_seq = extract_sequence_from_structure(str(target_structure), primary_chain) or ""
    n_designs = int(cfg.get("rfd4_n_designs", cfg.get("n_designs", 50)))
    seed = int(cfg.get("rfd4_seed", 1))

    settings_block = _settings_json_block(
        tool="rfd4-proteina",
        settings_dir_var="RFD4_OUT",
        conda_env="(uv venv: RFD4-Proteina/.venv)",
        version_dict_inner="""
    "binderscout_git_sha": "$GIT_SHA",
    "binderscout_git_branch": "$GIT_BRANCH",
    "rfd4_repo_git_sha": "$RFD4_SHA",
    "rfd4_pkg_version": "$RFD4_VER\"""",
        target_dict_inner=f"""
    "name": "{name}",
    "cif": "${{INPUT_CIF:-unknown}}",
    "sequence": "{target_seq}",
    "length": {len(target_seq)},
    "preserved_chain": "{primary_chain}\"""",
        design_params_inner=f"""
    "input_spec": "$INPUT_YAML",
    "contig": "${{CONTIG:-unknown}}",
    "num_replicates": {n_designs},
    "batch_size": 1,
    "seed": {seed},
    "native_metrics": "removed (~metrics)\"""",
        extra_env_inner=(
            # PY_VER above ran the bare `python`, which is not RFD4's interpreter (uv venv).
            '\nPY_VER=$("$RFD4_PY" -c \'import sys;print(".".join(map(str,sys.version_info[:3])))\''
            ' 2>/dev/null || echo "unknown")'
            f'\nRFD4_SHA=$(git -C "{_ref(RFD4_DIR)}" rev-parse HEAD 2>/dev/null || echo "unknown")'
            '\nRFD4_VER=$("$RFD4_PY" -c'
            " 'import importlib.metadata;print(importlib.metadata.version(\"rfd4-proteina\"))'"
            ' 2>/dev/null || echo "unknown")'
        ),
    )

    content = (
        f"""\
#!/usr/bin/env bash
# Run RFD4-Proteina for {name}
# Generated by BinderScout Configurator (mirrors binderscout_examples/run_rfd4.sh.template).
#
# One stage: rfd4-generate reads the condition spec written beside this script
# and writes one mmCIF per design, holding the preserved target plus the designed
# binder on its own chain. Sequence and structure are designed together, so there
# is no separate sequence-design pass.
set -euo pipefail

{_locate_block(tool_configs=True)}
RFD4_REPO="{_ref(RFD4_DIR)}"
RFD4_BIN="$RFD4_REPO/.venv/bin/rfd4-generate"
RFD4_PY="$RFD4_REPO/.venv/bin/python"
RFD4_OUT="$RUN_DIR/rfd4"
INPUT_YAML="$RFD4_OUT/input.yaml"
GEN_DIR="$RFD4_OUT/generate"
TARGET_CHAIN="{primary_chain}"

mkdir -p "$GEN_DIR"

if [[ ! -x "$RFD4_BIN" ]]; then
    echo "ERROR: RFD4-Proteina is not installed at $RFD4_REPO" >&2
    echo "       binderscout install --tool rfd4" >&2
    exit 1
fi
if [[ ! -f "$INPUT_YAML" ]]; then
    echo "ERROR: $INPUT_YAML is missing -- regenerate this run with 'binderscout configure'." >&2
    exit 1
fi

# Triton JIT-compiles triton/backends/nvidia/driver.c on the FIRST generate call
# and that C file includes Python.h. If RFD4's venv was built on the system
# interpreter, those headers come from a distro -dev package -- and requiring one
# would break the zero-sudo promise of standalone mode. A uv-managed CPython
# ships its own headers, so point the compiler at those instead.
#
# Without this the arm dies ~8 s in with
#   fatal error: Python.h: No such file or directory
#   torch._inductor.exc.InductorError: CalledProcessError ... driver.c
# which reads like a CUDA fault but is not: libcuda.so.1 resolves fine.
# Measured 2026-10-30 on x86_64 boxes, none of which carried python3.12-dev.
_py_inc="$("$RFD4_PY" -c 'import sysconfig; print(sysconfig.get_paths()["include"])' 2>/dev/null || true)"
if [[ -n "${{_py_inc}}" && ! -f "${{_py_inc}}/Python.h" ]]; then
    _py_tag="$(basename "${{_py_inc}}")"
    for _cand in "${{HOME}}"/.local/share/uv/python/cpython-*/include/"${{_py_tag}}"; do
        if [[ -f "${{_cand}}/Python.h" ]]; then
            export CPATH="${{_cand}}${{CPATH:+:${{CPATH}}}}"
            echo "  NOTE: no ${{_py_tag}}/Python.h on this host; using uv-managed headers"
            echo "        ${{_cand}}  (Triton needs them to build its CUDA shim)"
            break
        fi
    done
    if [[ -z "${{CPATH:-}}" ]]; then
        echo "ERROR: Triton needs Python.h and none was found." >&2
        echo "       Looked in ${{_py_inc}} and ~/.local/share/uv/python/cpython-*/include/${{_py_tag}}." >&2
        echo "       Install a uv-managed interpreter (no sudo): uv python install ${{_py_tag#python}}" >&2
        exit 1
    fi
fi

# Triton also needs a C COMPILER for that same shim. Without one the run dies ~45 s in
# with `InductorError: Failed to find C compiler`, after the model has loaded. Triton
# honours $CC, then looks for cc / gcc / clang. A conda toolchain under this checkout's
# own conda/ (standalone mode) is a zero-sudo substitute, so use one if it is there.
if [[ -z "${{CC:-}}" ]] && ! command -v cc >/dev/null 2>&1 && ! command -v gcc >/dev/null 2>&1 \\
        && ! command -v clang >/dev/null 2>&1; then
    for _cand in "$(dirname "$RFD4_REPO")"/conda/envs/*/bin/*-conda-linux-gnu-gcc; do
        if [[ -x "${{_cand}}" ]]; then
            export CC="${{_cand}}"
            echo "  NOTE: no C compiler on PATH; using ${{_cand}} (Triton needs one)"
            break
        fi
    done
    if [[ -z "${{CC:-}}" ]]; then
        echo "ERROR: Triton needs a C compiler and none was found (no \\$CC, cc, gcc or clang)." >&2
        echo "       Install one, or point CC at one: export CC=/path/to/gcc" >&2
        exit 1
    fi
fi

# Read the spec back instead of restating it: it is editable after generation.
# awk rather than `grep | head`, so nothing can trip `set -o pipefail`.
CONTIG=$(awk -F'"' '/^  contig: /{{print $2; exit}}' "$INPUT_YAML")
INPUT_CIF=$(awk '/^  input: /{{sub(/^  input: /, ""); print; exit}}' "$INPUT_YAML")
if [[ -z "$CONTIG" || -z "$INPUT_CIF" ]]; then
    echo "ERROR: $INPUT_YAML carries no contig / input line." >&2
    exit 1
fi
if [[ ! -f "$INPUT_CIF" ]]; then
    echo "ERROR: input structure $INPUT_CIF (named in $INPUT_YAML) does not exist." >&2
    exit 1
fi
"""
        + settings_block
        + f"""
echo "=== RFD4-Proteina generation for {name} ==="
echo "  Spec:        $INPUT_YAML"
echo "  Input mmCIF: $INPUT_CIF"
echo "  Contig:      $CONTIG"
echo "  Designs:     {n_designs} (num_replicates, batch_size=1, seed={seed})"
echo "  Hotspots:    not applied (the conditions written are C_CRDGRP + C_SEQ only)"
# Measured on one L40S, 2026-10-23: 330 designs in 1652 s -- 5.0 s/design including
# ~24 s of startup -- GPU peak 3119 MiB for a 101 aa target and 60-100 aa binders.
echo "  Cost:        ~5 s/design, ~3.1 GiB GPU peak measured on an L40S"
echo ""

# '~metrics' is LOAD-BEARING and is quoted. It removes RFD4's native metrics
# block, which runs AF2/AF3 oracles out of environments this install does not
# create; the run fails without it. The quotes stop the shell touching the '~'.
# num_workers=0 is LOAD-BEARING too: upstream's default of 4 DataLoader workers
# deadlocked on aarch64 (GB10) -- 10 min, GPU idle, no output, no error -- while the
# same command with 0 produced 10/10 designs. Generation is one task per replicate,
# so parallel loading buys nothing.
#
# Started from inside $GEN_DIR: Hydra writes hydra_outputs/ (and a runs/ cache dir) into
# the CURRENT directory, so launched from wherever the operator happened to be it left
# debris there. Every path rfd4-generate is handed is absolute, so the move is free.
(
    cd "$GEN_DIR"
    "$RFD4_BIN" \\
        inputs="$INPUT_YAML" \\
        num_replicates={n_designs} \\
        batch_size=1 \\
        seed={seed} \\
        num_workers=0 \\
        out_dir="$GEN_DIR" \\
        '~metrics'
)

# RFD4 writes one <id>_generated.cif per design, inside a run-named directory of
# its own choosing under out_dir (".../inference_samples/<id>/"). Found rather
# than spelled out, because that middle component is RFD4's to pick.
echo ""
echo "=== Reading binder sequences out of the generated structures ==="
mapfile -t GENERATED < <(find "$GEN_DIR" -name '*_generated.cif' -size +0c | sort)
if (( ${{#GENERATED[@]}} == 0 )); then
    echo "ERROR: rfd4-generate exited 0 but wrote no non-empty *_generated.cif under" >&2
    echo "       $GEN_DIR -- nothing was designed. Check the output above." >&2
    exit 1
fi
echo "  found ${{#GENERATED[@]}} structures"
"""
        + _RFD4_EXTRACT_PY
        + """
echo ""
echo "=== RFD4-Proteina design complete ==="
echo "  Structures:       $GEN_DIR"
echo "  Aggregated CSV:   $RFD4_OUT/sequences.csv"
echo "  Aggregated FASTA: $RFD4_OUT/sequences.fasta"
"""
    )
    path.write_text(content)
    path.chmod(0o755)


SECOND_ENGINES = ("af3", "protenix")
SECOND_ENGINE_LABELS = {"af3": "AF3", "protenix": "Protenix"}


def second_slot(cfg: dict) -> tuple[str, bool]:
    """(engine, enabled) for the panel's second refold slot.

    `second_engine` is `"af3"` (the default, and what every config written before it
    existed means) or `"protenix"`. `use_af3` keeps meaning "AF3 is the second engine and
    is on"; `use_protenix` is its twin, and an absent one means ON, because a config that
    names Protenix as the slot is asking for it. A panel has exactly one second engine, so
    naming both is refused rather than resolved.
    """
    engine = cfg.get("second_engine", "af3")
    if engine not in SECOND_ENGINES:
        print_fail(f"second_engine must be one of {', '.join(SECOND_ENGINES)}, not {engine!r}.")
        sys.exit(1)
    if engine == "protenix":
        if cfg.get("use_af3"):
            print_fail("use_af3 is true but second_engine is 'protenix': a panel has exactly one second engine.")
            sys.exit(1)
        return engine, bool(cfg.get("use_protenix", True))
    if cfg.get("use_protenix"):
        print_fail("use_protenix is true but second_engine is 'af3': set second_engine to 'protenix'.")
        sys.exit(1)
    return engine, bool(cfg.get("use_af3", False))


def check_panel(cfg: dict) -> None:
    """Refuse an incoherent panel: bad second_engine, both second engines, or a primary outside the panel.

    The panel has one second slot; naming the engine the slot does not hold would be refused by
    evaluate.sh after the extract step, so refuse it while it costs nothing. cmd_from_config calls
    this before any file is written; write_run_evaluate calls it again as a second guard.
    """
    second_engine, _on = second_slot(cfg)
    primary = cfg.get("primary_engine", "boltz")
    if (primary == "af3" and second_engine == "protenix") or (primary == "protenix" and second_engine == "af3"):
        print_fail(f"primary_engine {primary!r} is not in this panel: second_engine is {second_engine!r}.")
        sys.exit(1)


def write_run_evaluate(path: Path, cfg: dict, tools_enabled: dict):
    """Generate run_evaluate.sh — calls Evaluator/evaluate.sh with the right paths."""
    run_dir = cfg["run_dir"]
    target_seq = cfg.get("target_sequence", "")

    # Collect design output directories the evaluator should scan
    design_dirs = []
    if tools_enabled.get("mosaic"):
        design_dirs.append(("--mosaic", str(run_dir / "mosaic")))
    if tools_enabled.get("boltzgen"):
        design_dirs.append(("--boltzgen", str(run_dir / "boltzgen" / "outputs")))
    if tools_enabled.get("bindcraft2"):
        # The CAMPAIGN folder, not a subdirectory of it: the extractor resolves
        # 3_Ranked/!_Ranked.csv beneath whatever it is given, and run_bindcraft2.sh
        # sets project_folder to exactly this path. Pointing one level too deep is
        # the mistake that cost RFD3 a whole 23 h campaign (see the note below).
        design_dirs.append(("--bindcraft2", str(run_dir / "bindcraft2")))
    if tools_enabled.get("bindcraft"):
        design_dirs.append(("--bindcraft", str(run_dir / "bindcraft" / "outputs")))
    if tools_enabled.get("pxdesign_local"):
        # Length-scan merges CSVs to pxdesign/summary.csv; fixed-length has outputs/...summary.csv
        # Point extractor at pxdesign/ — it rglobs for summary.csv in either layout
        design_dirs.append(("--pxdesign", str(run_dir / "pxdesign")))
    elif tools_enabled.get("pxdesign") and cfg.get("pxdesign_output_dir"):
        design_dirs.append(("--pxdesign", cfg["pxdesign_output_dir"]))
    if tools_enabled.get("proteina_complexa"):
        design_dirs.append(("--proteina-complexa", str(run_dir / "proteina_complexa")))
    if tools_enabled.get("protein_hunter"):
        design_dirs.append(("--protein-hunter", str(run_dir / "protein_hunter")))
    if tools_enabled.get("rfd3"):
        # run_rfd3.sh writes RFD3_DIR="$RUN_DIR/rfd3" (sequences.csv + sequences.fasta), and
        # write_run_all already checks "$RUN_DIR/rfd3/sequences.csv". Pointing the extractor at
        # rfd3/outputs/ handed it an empty directory, so a completed RFD3 run (23 h GPU on the
        # documented 2VDY campaign) contributed zero designs to the report, silently.
        design_dirs.append(("--rfd3", str(run_dir / "rfd3")))
    if tools_enabled.get("rfd4"):
        # run_rfd4.sh writes rfd4/sequences.csv + sequences.fasta next to the generated
        # mmCIFs; the extractor reads the structures, so point it at rfd4/ and let it
        # rglob *_generated.cif. Same lesson as the RFD3 comment above.
        design_dirs.append(("--rfd4", str(run_dir / "rfd4")))

    # Build the evaluate.sh invocation
    eval_sh = EVALUATOR_DIR / "evaluate.sh"
    lines = [
        "#!/usr/bin/env bash",
        f"# Run Evaluator for {cfg['name']}",
        "# Generated by BinderScout Configurator",
        "set -euo pipefail",
        "",
        _locate_block().rstrip("\n"),
        "",
        "# Robust conda init — works in non-interactive shells (no conda on PATH by default)",
        "set +u",
        "_conda_found=false",
        "for _conda_sh in \\",
        *_conda_head().split("\n"),
        '    "${HOME}/miniforge3/etc/profile.d/conda.sh" \\',
        '    "${HOME}/mambaforge/etc/profile.d/conda.sh" \\',
        '    "${HOME}/miniconda3/etc/profile.d/conda.sh" \\',
        '    "${HOME}/anaconda3/etc/profile.d/conda.sh" \\',
        '    "/opt/conda/etc/profile.d/conda.sh" \\',
        '    "/opt/miniforge3/etc/profile.d/conda.sh"; do',
        "    # shellcheck disable=SC1090",
        '    [[ -f "$_conda_sh" ]] && { source "$_conda_sh"; _conda_found=true; break; }',
        "done",
        '[[ "$_conda_found" == true ]] || { echo "ERROR: conda not found — install Miniconda or Miniforge first." >&2; exit 1; }',
        "set -u",
        "",
        f'EVAL_SCRIPT="{_ref(eval_sh)}"',
        f'OUTPUT_DIR="{_ref(run_dir / "evaluate", run_dir)}"',
        # The tool outputs themselves, so evaluate.sh can discover each tool's
        # OWN native CSV (metrics + sequence + rank) and pass it to the report.
        "",
        'if [[ ! -f "$EVAL_SCRIPT" ]]; then',
        '    echo "ERROR: Evaluator not found at $EVAL_SCRIPT" >&2',
        '    echo "Run: binderscout install --tool evaluator" >&2',
        "    exit 1",
        "fi",
        "",
        "# Step 1: Extract sequences from design tool outputs into FASTA",
        'SEQUENCES="$OUTPUT_DIR/sequences.fasta"',
    ]

    if design_dirs:
        lines += [
            "",
            "# Collect design sequences from enabled tools",
            'if [[ ! -f "$SEQUENCES" ]]; then',
            '    echo "  Extracting sequences from design outputs..."',
            "    conda run -n binder-eval binder-compare extract \\",
        ]
        for flag, dir_path in design_dirs:
            lines.append(f'        {flag} "{_ref(dir_path, run_dir)}" \\')
        lines += [
            # Proteina-Complexa's native aatype column encodes target + binder +
            # padding, so the extractor needs the same target evaluate.sh gets below.
            f'        --target-seq "{target_seq}" \\',
            '        --output "$SEQUENCES" \\',
            # Each design's ORIGINAL structure, as its tool produced it. Without
            # this the run keeps only refolded structures, so there is nothing to
            # compare a refold against.
            '        --collect-structures "$OUTPUT_DIR/design_structures" \\',
            # Set by run_all.sh when a design tool failed, so the tools that DID finish
            # still get evaluated. Unset (the standalone case) keeps extract strict: a
            # requested directory that yields nothing is an error, not a shrug.
            "        ${BINDERSCOUT_ALLOW_EMPTY:+--allow-empty}",
            "fi",
            "",
        ]

    lines += [
        "# Step 2: Run evaluation pipeline",
        f'echo "=== Running Evaluator for {cfg["name"]} ==="',
        'bash "$EVAL_SCRIPT" \\',
        '    --sequences "$SEQUENCES" \\',
        f'    --target-seq "{target_seq}" \\',
        '    --output "$OUTPUT_DIR" \\',
        # Discover each tool's own native CSV under here and hand it to the
        # report as --tool-csv, so the report shows what the tool said about its
        # own designs next to the cross-engine refold numbers.
        '    --tool-root "$RUN_DIR" \\',
    ]

    # Engine selection flags (skip flags omit engines NOT selected)
    if not cfg.get("use_boltz", True):
        lines.append("    --skip-boltz2 \\")
    second_engine, second_on = second_slot(cfg)
    if second_engine == "protenix":
        # evaluate.sh puts the AF3 slot off by itself when Protenix holds it, so no --skip-af3.
        lines.append("    --second-engine protenix \\")
        if not second_on:
            lines.append("    --skip-second \\")
    elif not second_on:
        lines.append("    --skip-af3 \\")
    elif "second_engine" in cfg:
        # A config that NAMES the AF3 slot pins it: with no flag evaluate.sh auto-selects and, on a
        # box where AF3 is unusable but Protenix is installed, would silently switch panels. An
        # explicit --second-engine af3 skips AF3 by name instead. A config without the key (an old
        # one) keeps the pre-Part-2 script byte for byte.
        lines.append("    --second-engine af3 \\")
    if not cfg.get("use_esmfold2", False):
        lines.append("    --skip-esmfold2 \\")

    # SoluProt is a label, not an engine. When enabled it runs before the refold
    # steps and scores every design; it never removes one.
    if not cfg.get("use_soluprot", False):
        lines.append("    --skip-soluprot \\")
    else:
        threshold = cfg.get("soluprot_threshold", 0.5)
        lines.append(f"    --soluprot-threshold {threshold} \\")
        # --soluprot-filter is refused by evaluate.sh and never emitted: SoluProt is a
        # label. An old config.json carrying soluprot_filter=true is ignored rather than
        # honoured, so replaying it cannot resurrect a run that deletes top binders.

    # TmProt: advisory ONLY -- it has no filter mode, deliberately. Tm predictors
    # are out of domain on hyperstable de novo miniproteins, so the column must
    # never drop a design. evaluate.sh defaults it ON when the env exists, which
    # is right; what belongs here is the ability to turn it OFF and to move the
    # threshold, since "advisory and out of domain" is exactly when an operator
    # wants a different number.
    if not cfg.get("use_tmprot", False):
        lines.append("    --skip-tmprot \\")
    else:
        lines.append(f"    --tmprot-threshold {cfg.get('tmprot_threshold', 60.0)} \\")

    primary = cfg.get("primary_engine", "boltz")
    check_panel(cfg)
    lines.append(f"    --primary-engine {primary} \\")

    # Emitted ONLY when the operator chose it -- the wizard prompt below, or by hand in
    # config.json. Absent means evaluate.sh keeps its default gate of 3, because the
    # gate is NEVER derived from the engines this host happens to have: deriving it
    # would make two operators with the same designs produce different rankings
    # (CLAUDE.md, Part U). But running fewer engines than the gate means NO design can
    # clear it and the shortlist comes back empty -- which is what the documented
    # one-command path does on any host without the gated AF3 weights, i.e. most of
    # them. So the answer is recorded, once, as an explicit and auditable decision.
    min_engines = cfg.get("min_engines")
    if min_engines:
        lines.append(f"    --min-engines {min_engines} \\")

    lines += [
        "    --resume",
        "",
    ]

    path.write_text("\n".join(lines) + "\n")
    path.chmod(0o755)


# ─── Generation ───────────────────────────────────────────────────────────────


# ─── Run config persistence (headless replay) ─────────────────────────────────

CONFIG_FILENAME = "config.json"


def _jsonable(value):
    """Path -> str; everything else passes through."""
    return str(value) if isinstance(value, Path) else value


def _verbatim_target_copy(cfg: dict) -> Path | None:
    """The untouched copy of the source structure that generate() keeps inside the run folder."""
    if not (cfg.get("name") and cfg.get("run_dir") and cfg.get("target_pdb_src")):
        return None
    src = Path(str(cfg["target_pdb_src"])).expanduser()
    is_cif = src.suffix.lower() in (".cif", ".mmcif")
    name = f"{cfg['name']}{src.suffix.lower()}" if is_cif else f"{cfg['name']}_original.pdb"
    copy = Path(cfg["run_dir"]) / "target" / name
    return copy if copy.is_file() else None


def _config_path_value(key: str, value, cfg: dict, base: Path) -> str:
    """A path-typed cfg value as written to a config file that lives in `base`.

    Paths under `base` are stored relative to it (the file says `path_base: "config"`),
    so a config.json inside a run folder follows the folder when it moves. Anything
    else stays absolute. `target_pdb_src` is first pointed at the verbatim copy inside
    the run folder (when generate() has made one), so replaying a moved folder does not
    depend on the original download still being where it was.
    """
    p = Path(str(value)).expanduser()
    if key == "target_pdb_src":
        p = _verbatim_target_copy(cfg) or p
    p = p.resolve()
    try:
        rel = p.relative_to(base.resolve())
    except ValueError:
        return str(p)
    return "." if rel == Path(".") else rel.as_posix()


def write_run_config(path: Path, cfg: dict, tools_enabled: dict) -> None:
    """Persist the exact answers that produced this run directory.

    The wizard's ~80 answers were previously discarded the moment the scripts were
    written, so reproducing a campaign meant re-typing every one of them and there was
    no machine-readable record of what a run was configured with. `cfg` already IS the
    complete description — it just was never saved.

    Together with `--config`, this closes CLAUDE.md's deferred item F2 ("--headless
    mode for configurator") and gives any future front-end (GUI, cron, another script)
    something to read and write instead of re-implementing the interview.
    """
    payload = {
        "_comment": (
            "Written by `binderscout configure`. Replay with: "
            "`python configurator/configurator.py --config <this file>`. "
            "Edit freely — every key maps to one wizard answer. Relative paths resolve "
            "against this file's directory (path_base: config)."
        ),
        "config_version": 1,
        "generated_at": _dt.datetime.now(_dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        # Paths under this file's directory are stored relative to it (see load_run_config).
        "path_base": "config",
        "tools_enabled": dict(sorted(tools_enabled.items())),
        "cfg": {
            k: _config_path_value(k, v, cfg, Path(path).parent) if k in PATH_CFG_KEYS and v else _jsonable(v)
            for k, v in sorted(cfg.items())
        },
    }
    path.write_text(json.dumps(payload, indent=2, ensure_ascii=False) + "\n")


def known_cfg_keys() -> frozenset[str]:
    """Every cfg key this module actually reads, recovered from its own source.

    Derived rather than hand-listed so it cannot drift: a hand list is how
    `pxdesign_n_samples` and `bindcraft_n_designs` came to be siblings with
    different suffixes in the first place, which is the confusion that produced the
    bug below.
    """
    keys: set[str] = set()
    try:
        tree = ast.parse(Path(__file__).read_text())
    except (OSError, SyntaxError):
        return frozenset()

    for node in ast.walk(tree):
        # cfg["key"]
        if isinstance(node, ast.Subscript) and isinstance(node.value, ast.Name) and node.value.id == "cfg":
            if isinstance(node.slice, ast.Constant) and isinstance(node.slice.value, str):
                keys.add(node.slice.value)
        # cfg.get("key")
        elif (
            isinstance(node, ast.Call)
            and isinstance(node.func, ast.Attribute)
            and node.func.attr == "get"
            and isinstance(node.func.value, ast.Name)
            and node.func.value.id == "cfg"
            and node.args
            and isinstance(node.args[0], ast.Constant)
            and isinstance(node.args[0].value, str)
        ):
            keys.add(node.args[0].value)

    # Keys this module reads through an f-string are invisible to the walk above, so the
    # guard would refuse a config that sets one. BindCraft 2's design properties are the
    # only such family: write_bindcraft2_campaign reads cfg[f"bindcraft2_{prop}"]. Their
    # names are a constant in this file, so deriving from it cannot drift either -- and
    # without this, none of the nine was settable, including the three the wizard prompts
    # for, which is how "the other six are --config only" came to be false twice over.
    keys.update(f"bindcraft2_{prop}" for prop in _BINDCRAFT2_ALL_PROPERTIES)
    return frozenset(keys)


def check_cfg_keys(cfg: dict, path: Path) -> None:
    """Refuse a config carrying a key this version does not read.

    A silently ignored key is the worst outcome available here, because the value the
    operator wrote is replaced by a default that appears nowhere in their config. The
    PD-L1 campaign config carried `pxdesign_n_designs: 1` -- entirely plausible, since
    `bindcraft_n_designs` is real -- but the writer reads `pxdesign_n_samples`, so the
    key was dropped and PXDesign ran its 1000-sample default. That is ~1000x the
    requested GPU work, and the only symptom was 1000 of 1003 sequences arriving at
    the evaluator, hours later.

    Worse on this branch than a wasted run: write_run_config writes cfg back out
    WHOLESALE, so the typo becomes a permanent property of the run folder and is
    carried into every replay of it.

    Fatal rather than a warning, because this path is `--config`, i.e. unattended by
    design -- a warning scrolls past into a log nobody reads until the GPU bill
    arrives. Keys starting with `_` are exempt: `_comment` is written by this very
    module and is meant to be inert.
    """
    known = known_cfg_keys()
    if not known:  # AST parse of our own source failed; nothing to check against
        return

    unknown = sorted(k for k in cfg if k not in known and not k.startswith("_"))
    if not unknown:
        return

    print_fail(f"{path.name} has {len(unknown)} key(s) this version does not read:")
    for key in unknown:
        # Three candidates, not one: edit distance ranks `pxdesign_chains` above
        # `pxdesign_n_samples` for `pxdesign_n_designs`, so the single best guess is
        # not reliably the right one. Let the reader pick.
        close = difflib.get_close_matches(key, sorted(known), n=3, cutoff=0.5)
        hint = f"  — did you mean {', '.join(repr(c) for c in close)}?" if close else ""
        print(f"    {key!r} = {cfg[key]!r}{hint}")
    print_warn("  An unread key is not a no-op: the built-in default is used instead.")
    print_warn("  Fix the spelling, or delete the key to accept the default deliberately.")
    sys.exit(1)


def _default_pxdesign_mode(tools_enabled: dict, cfg: dict | None = None) -> None:
    """`pxdesign: True` with no mode key: INFER the mode from the evidence, then default.

    PXDesign is the one tool with a MODE on top of its switch -- run it locally, or
    import someone else's finished results -- and each half is gated on a different
    key: the generator on "pxdesign_local" (TOOL_SEQUENCE, generate()), the import
    branch of write_run_evaluate on "pxdesign" plus cfg["pxdesign_output_dir"]. Only
    the wizard's mode prompt sets those keys, so a headless --config that enabled the
    tool the obvious way got NO run_pxdesign.sh and no warning -- the tool simply was
    not there. Nothing in the output mentions PXDesign at all, so the operator's only
    clue is its absence from a list they would have to already know the length of.

    Defaulting unconditionally to local breaks the other hand-written shape, though:
    `{pxdesign: true}` plus cfg["pxdesign_output_dir"] is unambiguously an IMPORT, and
    forcing local mode then hard-fails preflight on local mode's required keys
    (pxdesign_binder_length) -- a config that used to work. So read cfg first:
    pxdesign_output_dir is read only by the import path and local mode never sets it.
    An explicit mode key still wins, and the wizard always sets all three, so this is
    a no-op there.
    """
    if not tools_enabled.get("pxdesign"):
        return
    if tools_enabled.get("pxdesign_local") or tools_enabled.get("pxdesign_import"):
        return
    if cfg and cfg.get("pxdesign_output_dir"):
        tools_enabled["pxdesign_import"] = True
        print_warn("pxdesign enabled without a mode — inferring IMPORT (pxdesign_import).")
        print("  Evidence: cfg['pxdesign_output_dir'] is set, and only import mode reads it.")
        return
    tools_enabled["pxdesign_local"] = True
    print_warn("pxdesign enabled without a mode — inferring a LOCAL run (pxdesign_local).")
    print("  Evidence: no cfg['pxdesign_output_dir'] to import from, and a local run is")
    print("  what the other eight tools mean by 'enabled'. Set pxdesign_output_dir to import.")


# cfg keys that hold a filesystem path (restored to Path on load, written run-relative on save).
PATH_CFG_KEYS = ("run_dir", "target_pdb", "target_pdb_src", "target_cif", "pxdesign_output_dir")


def load_run_config(path: Path) -> tuple[dict, dict]:
    """Read a config.json back into (cfg, tools_enabled).

    Path-typed keys are restored, and `run_dir` is re-resolved so a config can be
    copied to another machine (or edited to point at a new run directory) and replayed.
    """
    try:
        payload = json.loads(Path(path).expanduser().read_text())
    except (OSError, ValueError) as exc:
        print_fail(f"Could not read config {path}: {exc}")
        sys.exit(1)

    if not isinstance(payload, dict) or "cfg" not in payload or "tools_enabled" not in payload:
        print_fail(f"{path} is not a BinderScout run config (expected 'cfg' and 'tools_enabled' keys).")
        sys.exit(1)

    version = payload.get("config_version")
    if version != 1:
        print_warn(f"config_version {version!r} is not 1 — attempting to load anyway.")

    cfg = dict(payload["cfg"])
    tools_enabled = dict(payload["tools_enabled"])
    check_cfg_keys(cfg, Path(path))
    _default_pxdesign_mode(tools_enabled, cfg)

    # Configs written before 2026-09-28 can carry soluprot_filter=true. The flag was
    # removed (SoluProt is a label; the drop discarded several of the tightest measured
    # binders), so replaying such a config produces a DIFFERENT pool than it first ran
    # with -- larger, because nothing is dropped. Say so; a silent difference between a
    # config and its replay is the thing a config file exists to prevent.
    if cfg.get("soluprot_filter") or tools_enabled.get("soluprot_filter"):
        print_warn(
            "this config sets soluprot_filter=true, which no longer does anything. "
            "SoluProt is a label now: every design is refolded and scored. The replayed "
            "pool will be LARGER than the original run's."
        )
    # Dropped, not merely warned about. Leaving it in cfg meant the regenerated
    # config.json carried it straight back out, so the key was never retired and the
    # warning fired on every subsequent replay forever.
    cfg.pop("soluprot_filter", None)
    tools_enabled.pop("soluprot_filter", None)

    # Relative paths never resolve against the cwd: the same file must mean the same
    # thing from any working directory. The file says what they are relative to:
    # `path_base` "repo" (the default, and what the config-builder page documents) is
    # the BinderScout checkout; "config" is this file's own directory, which is what a
    # config.json written into a run folder uses so that it follows the folder when it
    # is moved.
    path_base = payload.get("path_base", "repo")
    if path_base not in ("repo", "config"):
        print_fail(f"{path}: path_base must be 'repo' or 'config', not {path_base!r}.")
        sys.exit(1)
    base = BINDERSCOUT_DIR if path_base == "repo" else Path(path).expanduser().resolve().parent
    for key in PATH_CFG_KEYS:
        if cfg.get(key):
            # .resolve() as well as .expanduser(): generated run scripts bake
            # absolute paths derived from run_dir, so a relative value produced
            # a run folder the configurator reported ready and that could not
            # execute from anywhere else. A config downloaded from a front-end
            # is exactly the thing most likely to carry one.
            given = Path(str(cfg[key])).expanduser()
            cfg[key] = (given if given.is_absolute() else base / given).resolve()

    missing = [k for k in ("name", "run_dir", "target_pdb_src") if not cfg.get(k)]
    if missing:
        print_fail(f"{path} is missing required keys: {', '.join(missing)}")
        sys.exit(1)

    if not Path(cfg["target_pdb_src"]).exists():
        print_fail(f"Target structure not found: {cfg['target_pdb_src']}")
        print_warn("  Edit target_pdb_src in the config, or copy the structure to that path.")
        sys.exit(1)

    return cfg, tools_enabled


def refuse_run_dir_that_is_a_file(run_dir: Path) -> None:
    """Refuse a run folder that already exists and is not a directory.

    Shared by the wizard's Step 1 and the headless `--config` path, because both
    reached the same crash from different directions: the wizard's bare .exists()
    check accepted a file and died in generate() with NotADirectoryError after ~80
    answers, and load_run_config never checked at all, so cmd_from_config's
    `run_dir.mkdir(parents=True, exist_ok=True)` raised FileExistsError as a bare
    traceback -- exist_ok suppresses the error only when the existing path IS a
    directory. One helper so neither half can be fixed alone again.
    """
    if run_dir.exists() and not run_dir.is_dir():
        print()
        print_fail(f"Not a directory: {run_dir}")
        print("  The run folder must be a directory (or a new path).")
        print("  Did you paste the target structure path by mistake?")
        sys.exit(1)


def apply_headless_tag_trim(cfg: dict) -> None:
    """Honour `trim_construct_tag` in a headless replay: the wizard's tag-trim offer, pre-answered.

    The wizard (Step 3) offers to trim a purification tag / linker from the target, using the
    deposited file's own SEQADV / _struct_ref_seq_dif records first and a sequence pattern only
    as a fallback. A `--config` replay never asked, so a public target kept its His6 tag as
    designable surface. `"trim_construct_tag": true` in the config answers that offer "yes";
    `false` or absent keeps the sequence exactly as written (the behaviour before this key
    existed). The trim is applied to `target_sequence`, and generate() then trims the coordinates
    to match, exactly as after the wizard. With no `target_sequence` in the config it is
    extracted from `target_pdb_src` first, as the wizard does.
    """
    flag = cfg.get("trim_construct_tag", False)
    if not isinstance(flag, bool):
        print_fail(f"trim_construct_tag must be true or false, not {flag!r}.")
        sys.exit(1)
    if not flag:
        return
    chain = str(cfg.get("chains") or "A").split(",")[0].strip()
    struct = str(cfg["target_pdb_src"])
    seq = cfg.get("target_sequence") or extract_sequence_from_structure(struct, chain) or ""
    if not seq:
        print_warn(f"trim_construct_tag is true but no sequence could be read for chain {chain} of {struct}.")
        return
    trimmed = warn_expression_tags(seq, struct, chain, answer=True)
    if trimmed == seq:
        print_ok(f"trim_construct_tag is true: no expression tag detected on chain {chain}; nothing trimmed.")
    cfg["target_sequence"] = trimmed


def derive_run_dir_from_name(cfg: dict, config_path: Path) -> None:
    """Make a replayed config's run directory follow its `name`.

    Copying `examples/CALCA/smoke.json` and changing only `name` used to write the new
    campaign into the example's directory (`run_dir` still said `runs/CALCA_smoke`), so
    two differently named campaigns collided on one folder and overwrote each other. When
    the last component of `run_dir` is not `name`, the directory is derived from `name`
    instead -- same parent, new leaf -- and one note says so.

    Left alone: a `run_dir` that IS the config's own folder (what `config.json` inside a
    generated run folder says, `.`, so a renamed or moved run folder replays onto itself),
    and a `name` that is not a single path component (it cannot be a directory name).
    The wizard derives the folder from the name itself and never comes through here.
    """
    name = str(cfg["name"])
    run_dir = Path(cfg["run_dir"])
    if run_dir.name == name or Path(name).name != name or name in (".", ".."):
        return
    if run_dir == Path(config_path).expanduser().resolve().parent:
        return
    derived = run_dir.parent / name
    # Not a warning and not an error: this is the intended behaviour, and the usual cause is a
    # copied config whose only change is `name`. Say what happens and why, in that order.
    print_ok(f"Run folder is {derived} -- derived from the name {name!r}, not taken from run_dir.")
    print(f"  (the copied config's run_dir said {run_dir}; a campaign's folder follows its name,")
    print("   so two differently named campaigns never share one and nothing is overwritten.")
    print("   Nothing is wrong with the config. To use the old folder instead, set name to")
    print(f"   {run_dir.name!r}.)")
    cfg["run_dir"] = derived


def cmd_from_config(config_path: str, run_now: bool) -> None:
    """Non-interactive path: generate a run directory straight from a saved config."""
    cfg, tools_enabled = load_run_config(Path(config_path))
    # BEFORE the name-derived relocation: a structure file pasted as the run folder must be
    # refused as such, not silently turned into a sibling folder of the user's .pdb.
    refuse_run_dir_that_is_a_file(Path(cfg["run_dir"]))
    derive_run_dir_from_name(cfg, Path(config_path))
    apply_headless_tag_trim(cfg)
    run_dir = Path(cfg["run_dir"])
    refuse_run_dir_that_is_a_file(run_dir)

    # Before the summary, not just before generate(): the summary below resolves the
    # BoltzGen budget out of cfg, so an incomplete config has to be a preflight message
    # here rather than a KeyError traceback. generate() calls preflight again; it only
    # prints on failure, so the repeat is free.
    preflight(cfg, tools_enabled)
    # Before the run folder exists: an incoherent panel must not leave a half-generated one.
    if tools_enabled.get("evaluator"):
        check_panel(cfg)

    print_step(f"Generating run folder from {config_path}")
    print(f"  Run folder: {run_dir}")
    enabled = [label for _k, _s, label, _d in enabled_tools(tools_enabled)]
    print(f"  Tools:      {', '.join(enabled) if enabled else '(none)'}")
    if tools_enabled.get("boltzgen"):
        # The same pre-GPU cost line the wizard's Step-8 summary prints. This path had
        # no summary at all, and it is the path where `n_designs: 1` met a flat
        # --num_designs 10000 and ran for fifteen hours.
        print(f"  BoltzGen:   {boltzgen_cost_note(boltzgen_intermediate(cfg))}")
    if tools_enabled.get("evaluator"):
        print("  Evaluator:  enabled")
        if cfg.get("min_engines"):
            print(f"              cross-engine gate: --min-engines {cfg['min_engines']}")
        if cfg.get("second_engine", "af3") == "protenix":
            print(
                "              second engine: Protenix (panel Boltz-2 + Protenix + ESMFold2; not comparable with AF3 panels)"
            )

    if not enabled and not tools_enabled.get("evaluator"):
        print_fail("No tools enabled in this config — nothing to generate.")
        sys.exit(1)

    run_dir.mkdir(parents=True, exist_ok=True)
    generate(cfg, tools_enabled)
    print_ok(f"Run folder ready: {run_dir}")

    if run_now:
        run_pipeline(cfg, tools_enabled)
    else:
        print()
        print_warn("To run:")
        step = 1
        for _key, script, _label, _subdir in enabled_tools(tools_enabled):
            print(f"  {step}. bash {run_dir}/{script}")
            step += 1
        if tools_enabled.get("evaluator"):
            print(f"  {step}. bash {run_dir}/run_evaluate.sh")
        if len(enabled) > 1:
            print(f"  Or the whole pipeline:  bash {run_dir}/run_all.sh")
        print()
    print_evaluator_hint(tools_enabled, run_dir)


# Files each tool's generator reads out of that tool's cloned repo. Absent means the
# tool is not installed. The generators used to discover this halfway through writing
# the run directory, as a bare FileNotFoundError traceback — and since config.json is
# written at the END of generate(), the wizard's ~80 answers went with it.
def _missing_tool_assets(cfg: dict, tools_enabled: dict) -> list[tuple[str, Path, str]]:
    """(tool label, missing path, how to get it) for every enabled tool that cannot generate."""
    missing: list[tuple[str, Path, str]] = []

    if tools_enabled.get("bindcraft"):
        for src_dir, stem in ((FILTERS_DIR, cfg.get("filter_preset")), (ADVANCED_DIR, cfg.get("advanced_preset"))):
            if stem and not (src_dir / f"{stem}.json").is_file():
                missing.append(("BindCraft", src_dir / f"{stem}.json", f"{_INVOKE} install --tool bindcraft"))

    # Ask the venv, NOT MOSAIC_HALLUCINATE_SRC. That constant now prefers the template
    # in binderscout_examples/, which is tracked in this repo and therefore ALWAYS exists —
    # checking it here made "is Mosaic installed" unfalsifiable and silently deleted this
    # guard. Two different questions were riding one constant: which template to inject
    # from (the repo's, always present) versus whether the tool can actually run (the uv
    # venv, which only the installer creates, and which run_mosaic.sh requires).
    if tools_enabled.get("mosaic") and not MOSAIC_VENV.is_dir():
        missing.append(("Mosaic", MOSAIC_VENV, f"{_INVOKE} install --tool mosaic"))

    if tools_enabled.get("boltzgen") and cfg.get("boltzgen_mode") == "nanobody":
        for name in NANOBODY_SCAFFOLD_NAMES:
            for ext in (".yaml", ".cif"):
                src = NANOBODY_SCAFFOLDS_SRC / f"{name}{ext}"
                if not src.is_file():
                    missing.append(("BoltzGen (nanobody mode)", src, f"{_INVOKE} install --tool boltzgen"))

    return missing


# Keys each tool's generator reads as cfg["..."] — absent is a KeyError, not a default.
# The wizard always sets them; a hand-written or hand-edited --config need not, and
# `configurator --config` validates only name / run_dir / target_pdb_src. Kept in sync
# with the writers by tests/configurator/test_configurator_writers.py, which re-derives
# this map from the writer sources.
REQUIRED_CFG_KEYS: dict[str, tuple[str, ...]] = {
    # advanced_preset and filter_preset are read unconditionally by generate()
    # (cfg['filter_preset'], cfg['advanced_preset']), so omitting them let
    # preflight pass and the writer then raise KeyError on a hand-written config.
    "bindcraft": (
        "advanced_preset",
        "chains",
        "filter_preset",
        "hotspots",
        "max_length",
        "min_length",
        "n_designs",
        "target_pdb",
    ),
    # No "boltzgen_intermediate": it is DERIVED from the requested count when absent
    # (boltzgen_intermediate()), so a config that omits it gets a pool sized to the
    # request instead of a flat 10 000 -- and requiring it would force every headless
    # config to restate the value the derivation exists to supply.
    "boltzgen": (
        "chains",
        "hotspots",
        "max_length",
        "min_length",
        "n_designs",
        "target_pdb",
    ),
    "mosaic": ("max_length", "min_length", "n_designs", "target_sequence"),
    "pxdesign_local": ("pxdesign_binder_length", "target_pdb"),
    "proteina_complexa": ("target_pdb",),
    "rfd3": ("target_pdb",),
    # Nothing here: RFD4's one requirement is that the target is an mmCIF, and
    # that is a property of target_pdb_src rather than a missing key, so
    # preflight() checks it separately and can say what to do about it.
    "rfd4": (),
    # Only what write_run_bindcraft2 reads as cfg["literal"]; everything else is
    # cfg.get() with a default, so a headless --config need not carry it.
    "bindcraft2": ("target_pdb",),
    "protein_hunter": (),
    "evaluator": (),
}


def _missing_cfg_keys(cfg: dict, tools_enabled: dict) -> list[tuple[str, str]]:
    """(tool key, missing cfg key) pairs, deduplicated across tools that share a key."""
    seen: set[str] = set()
    missing: list[tuple[str, str]] = []
    for tool, keys in REQUIRED_CFG_KEYS.items():
        if not tools_enabled.get(tool):
            continue
        for key in keys:
            # `target_pdb` is derived by generate() from target_pdb_src, so it counts as
            # present whenever the source structure was given (load_run_config checks it).
            if key == "target_pdb" and cfg.get("target_pdb_src"):
                continue
            if key not in cfg and key not in seen:
                seen.add(key)
                missing.append((tool, key))
    return missing


def _rfd4_target_format_problem(cfg: dict, tools_enabled: dict) -> str | None:
    """Why RFD4 cannot use this target, or None.

    RFD4 reads the target as mmCIF and resolves its contig against the mmCIF
    `label_seq_id` — a column a PDB file does not have. Said here rather than at
    write time so the run is refused before any of it is generated.
    """
    if not tools_enabled.get("rfd4"):
        return None
    src = Path(cfg.get("target_pdb_src", ""))
    if src.suffix.lower() in (".cif", ".mmcif"):
        return None
    return (
        f"RFD4-Proteina reads the target as mmCIF (upstream accepts .cif, .cif.gz and "
        f".bcif only) and resolves its contig against the mmCIF label_seq_id, which a "
        f".pdb does not carry. This run's target is {src.name or '(none set)'}. Supply the "
        f".cif/.mmcif for this structure, or disable RFD4 for this run."
    )


# The tools_enabled keys generate() gates a run-script writer on. Identical to
# TOOL_SEQUENCE's keys today, and the pair exists precisely so that a DRIFT between
# the list the UI calls "enabled" and the key the generator actually branches on is
# reportable BEFORE a single file is written. PXDesign shipped for a while with the
# generator on "pxdesign_local" while a headless config could enable it as "pxdesign",
# so `pxdesign: true` generated nothing and said nothing. _default_pxdesign_mode above
# closes that instance; this closes the class. Kept honest by
# tests/configurator/test_configurator_writers.py, which re-derives the keys generate()
# branches on from generate()'s own source -- so adding a tenth tool to TOOL_SEQUENCE
# without a generator fails the test rather than shipping a silent no-op.
_SCRIPT_WRITER_KEYS = frozenset(
    {
        "mosaic",
        "boltzgen",
        "bindcraft",
        "bindcraft2",
        "pxdesign_local",
        "proteina_complexa",
        "rfd3",
        "protein_hunter",
        "rfd4",
    }
)


def _tools_without_a_generator(tools_enabled: dict) -> list[tuple[str, str, str]]:
    """(label, tools_enabled key, script) for enabled tools generate() would not write.

    Knowable before any file exists, which is the point: the post-write check below
    can only report the same fact once both config.json writes have happened, leaving
    a half-built run directory for the operator to clean up.
    """
    return [
        (label, key, script)
        for key, script, label, _subdir in enabled_tools(tools_enabled)
        if key not in _SCRIPT_WRITER_KEYS
    ]


def verify_enabled_tools_generated(run_dir: Path, tools_enabled: dict) -> None:
    """Every tool reported as enabled must have left its run script behind.

    Defence in depth behind preflight's _tools_without_a_generator(), which asks the
    same question up front from the key registry. This one asks the FILESYSTEM after
    the fact, so a generator branch that exists but silently writes nothing -- a writer
    that returns early, a path built wrong -- is still caught rather than discovered
    hours later by run_all.sh skipping a step it has no script for.
    """
    missing = [
        (label, script)
        for _key, script, label, _subdir in enabled_tools(tools_enabled)
        if not (run_dir / script).is_file()
    ]
    if not missing:
        return

    print()
    print_fail("This run is incomplete — tools are reported as enabled but have no run script:")
    for label, script in missing:
        print(f"    {RED}✗{RESET} {label}    (expected: {run_dir / script})")
    print()
    print("    That is a configurator bug, not a problem with your config: the generator")
    print("    gates this tool on a different key than the enabled-tools list does.")
    print()
    sys.exit(1)


def preflight(cfg: dict, tools_enabled: dict) -> None:
    """Refuse to start generating unless every enabled tool can be generated.

    Reports EVERYTHING that is wrong at once and exits 1 before a single file is
    written, instead of raising a traceback partway through and leaving a half-built
    run directory behind.
    """
    assets = _missing_tool_assets(cfg, tools_enabled)
    keys = _missing_cfg_keys(cfg, tools_enabled)
    rfd4_format = _rfd4_target_format_problem(cfg, tools_enabled)
    ungenerated = _tools_without_a_generator(tools_enabled)
    rfd3_hotspots = bool(tools_enabled.get("rfd3")) and rfd3_lacks_hotspots(cfg)
    if not assets and not keys and not rfd4_format and not ungenerated and not rfd3_hotspots:
        return

    print()
    print_fail("Cannot generate this run — fix the following first:")
    if ungenerated:
        print()
        print(f"  {BOLD}Tools reported as enabled that the generator has no writer for:{RESET}")
        for label, key, script in ungenerated:
            print(f"    {RED}✗{RESET} {label}    (key {key!r}, would never write {script})")
        print()
        print("    That is a configurator bug, not a problem with your config: the generator")
        print("    gates this tool on a different key than the enabled-tools list does.")
    if assets:
        print()
        print(f"  {BOLD}Enabled tools that are not installed:{RESET}")
        for label, path, how in assets:
            print(f"    {RED}✗{RESET} {label}: missing {path}")
            print(f"       install it:  {how}   (or disable {label} for this run)")
    if keys:
        print()
        print(f"  {BOLD}Config keys the enabled tools need but this config does not set:{RESET}")
        for tool, key in keys:
            print(f"    {RED}✗{RESET} {key}    (required by: {tool})")
        print()
        print("    Every wizard run writes a complete config to runs/<name>/config.json —")
        print("    copy that and edit values rather than writing one from scratch.")
    if rfd4_format:
        print()
        print(f"  {BOLD}Target structure format:{RESET}")
        print(f"    {RED}✗{RESET} {rfd4_format}")
    if rfd3_hotspots:
        print()
        print_rfd3_needs_hotspots()
    print()
    sys.exit(1)


def _copy_unless_same(src: Path, dst: Path) -> None:
    """copy2, except when `src` already IS `dst` (replaying the config.json of a run folder)."""
    if dst.exists() and src.resolve() == dst.resolve():
        return
    shutil.copy2(src, dst)


def generate(cfg: dict, tools_enabled: dict):
    # Resolved, so the location recorded below equals what a script computes for itself
    # with `pwd -P`.
    run_dir: Path = Path(cfg["run_dir"]).expanduser().resolve()
    cfg["run_dir"] = run_dir

    # Everything below writes files. Validate first so a missing tool or a missing
    # config key is a message, not a traceback over a half-written run directory.
    preflight(cfg, tools_enabled)

    (run_dir / "target").mkdir(parents=True, exist_ok=True)
    # Where the tool config files written below (campaign.json, target_settings.json, ...)
    # were made. They hold absolute paths, so a script that finds itself elsewhere refuses
    # instead of operating on the old location.
    (run_dir / RUN_LOCATION_FILE).write_text(f"{run_dir}\n")
    # Persist the answers BEFORE generating anything. This used to be the last line of
    # the function, so any failure in between cost the operator the entire wizard
    # session — ~80 answers with nothing to replay. Written again at the end to capture
    # the paths generate() derives (target_pdb, target_cif).
    write_run_config(run_dir / CONFIG_FILENAME, cfg, tools_enabled)
    if tools_enabled.get("mosaic"):
        (run_dir / "mosaic").mkdir(parents=True, exist_ok=True)
    if tools_enabled.get("boltzgen"):
        (run_dir / "boltzgen" / "outputs").mkdir(parents=True, exist_ok=True)
    if tools_enabled.get("bindcraft"):
        (run_dir / "bindcraft" / "outputs").mkdir(parents=True, exist_ok=True)
    if tools_enabled.get("evaluator"):
        (run_dir / "evaluate" / "evaluate_report").mkdir(parents=True, exist_ok=True)

    src_struct = Path(cfg["target_pdb_src"]).expanduser().resolve()
    src_ext = src_struct.suffix.lower()
    # <name>.pdb is the PREPARED target every tool reads; the verbatim source is kept
    # beside it as <name>_original.pdb (and, for CIF input, the untouched .cif) so
    # preparation never destroys the only copy of the deposited coordinates.
    dest_pdb = run_dir / "target" / f"{cfg['name']}.pdb"
    raw_pdb: Path | None = run_dir / "target" / f"{cfg['name']}_original.pdb"
    if src_ext in (".cif", ".mmcif"):
        # Copy the original CIF
        dest_cif = run_dir / "target" / f"{cfg['name']}{src_ext}"
        _copy_unless_same(src_struct, dest_cif)
        # Convert to PDB for tools that need it
        if cif_to_pdb_atoms(str(src_struct), str(raw_pdb)):
            print_ok(f"Converted CIF → PDB: {raw_pdb.name}")
        else:
            print_warn("CIF→PDB conversion failed — some tools may not work with CIF input.")
            raw_pdb = None
            dest_pdb = dest_cif  # fallback: point at CIF
        # NOTE: cfg["target_cif"] is the UNPREPARED source, and write_rfd4_input_yaml
        # reads it (RFD4 resolves its contig against the mmCIF label_seq_id, which a
        # .pdb does not carry). So RFD4 still sees any bound ligand or tag in the
        # coordinates; preparing an mmCIF needs an mmCIF writer this stdlib-only file
        # does not have. Out of scope here, and worth fixing separately.
        cfg["target_cif"] = dest_cif
    else:
        _copy_unless_same(src_struct, raw_pdb)

    if raw_pdb is not None:
        # annotation_src is the ORIGINAL download: for a CIF target, raw_pdb is a file
        # this module wrote from _atom_site records and the depositor's construct
        # annotation survives only in the CIF.
        report = prepare_target_pdb(
            raw_pdb,
            dest_pdb,
            cfg.get("chains", "A"),
            cfg.get("target_sequence", "") or "",
            annotation_src=src_struct,
        )
        if report is None:
            print_warn(f"Could not prepare {raw_pdb.name} — no amino-acid residues found in the selected chain(s).")
            print("  Copying the structure through unchanged: bound ligands, waters and any")
            print("  purification tag in the coordinates will be visible to every design tool.")
            shutil.copy2(raw_pdb, dest_pdb)
        else:
            report_target_preparation(report, dest_pdb)
    cfg["target_pdb"] = dest_pdb

    if tools_enabled.get("bindcraft"):
        write_bindcraft_target(run_dir / "bindcraft" / "target_settings.json", cfg)
        copy_bindcraft_preset(FILTERS_DIR, cfg["filter_preset"], run_dir / "bindcraft" / "filters.json")
        copy_bindcraft_preset(ADVANCED_DIR, cfg["advanced_preset"], run_dir / "bindcraft" / "advanced.json")
        write_run_bindcraft(run_dir / "run_bindcraft.sh", cfg)

    if tools_enabled.get("bindcraft2"):
        (run_dir / "bindcraft2").mkdir(parents=True, exist_ok=True)
        write_bindcraft2_campaign(run_dir / "bindcraft2" / "campaign.json", cfg)
        write_run_bindcraft2(run_dir / "run_bindcraft2.sh", cfg)

    if tools_enabled.get("boltzgen"):
        if cfg.get("boltzgen_mode") == "nanobody":
            copy_nanobody_scaffolds(run_dir / "boltzgen" / "nanobody_scaffolds")
        write_boltzgen_yaml(run_dir / "boltzgen" / "config.yaml", cfg)
        write_run_boltzgen(run_dir / "run_boltzgen.sh", cfg)

    if tools_enabled.get("mosaic"):
        write_mosaic_hallucinate(run_dir / "mosaic" / "hallucinate.py", cfg)
        write_run_mosaic(run_dir / "run_mosaic.sh", cfg)

    if tools_enabled.get("pxdesign_local"):
        (run_dir / "pxdesign" / "outputs").mkdir(parents=True, exist_ok=True)
        # In length-scan mode the per-length YAMLs are written by the bash script
        # itself; only emit a static input.yaml when scanning is disabled.
        if not cfg.get("pxdesign_length_scan"):
            write_pxdesign_yaml(run_dir / "pxdesign" / "input.yaml", cfg)
        write_run_pxdesign(run_dir / "run_pxdesign.sh", cfg)

    if tools_enabled.get("proteina_complexa"):
        (run_dir / "proteina_complexa").mkdir(parents=True, exist_ok=True)
        write_run_proteina_complexa(run_dir / "run_proteina_complexa.sh", cfg)

    if tools_enabled.get("rfd3"):
        # Matches every other tool: create the output dir the run script writes into
        # (rfd3/sequences.csv), which is also the dir run_evaluate.sh hands the extractor.
        (run_dir / "rfd3").mkdir(parents=True, exist_ok=True)
        write_run_rfd3(run_dir / "run_rfd3.sh", cfg)

    if tools_enabled.get("protein_hunter"):
        (run_dir / "protein_hunter").mkdir(parents=True, exist_ok=True)
        write_run_protein_hunter(run_dir / "run_protein_hunter.sh", cfg)

    if tools_enabled.get("rfd4"):
        (run_dir / "rfd4").mkdir(parents=True, exist_ok=True)
        write_rfd4_input_yaml(run_dir / "rfd4" / "input.yaml", cfg)
        write_run_rfd4(run_dir / "run_rfd4.sh", cfg)

    if tools_enabled.get("evaluator"):
        write_run_evaluate(run_dir / "run_evaluate.sh", cfg, tools_enabled)

    write_run_all(run_dir / "run_all.sh", cfg, tools_enabled)

    # Save the answers that produced this directory, so the run is replayable with
    # `configurator.py --config` and machine-readable without re-running the wizard.
    write_run_config(run_dir / CONFIG_FILENAME, cfg, tools_enabled)

    verify_enabled_tools_generated(run_dir, tools_enabled)


# ─── Pipeline runner ──────────────────────────────────────────────────────────


def run_pipeline(cfg: dict, tools_enabled: dict):
    """Run the enabled tools in sequence with live terminal output."""
    run_dir = cfg["run_dir"]
    failed = []

    # Driven by TOOL_SEQUENCE, so a newly added tool is dispatched automatically.
    # The previous hand-written if-chain covered 5 of the 7 tools: answering "y" to
    # "Run the pipeline now?" silently ran nothing for RFD3 or Protein-Hunter, and
    # the Evaluator then reported on an empty pool.
    for _key, script, label, _subdir in enabled_tools(tools_enabled):
        print_step(f"Running {label}")
        rc = subprocess.run(["bash", str(run_dir / script)]).returncode
        if rc == 0:
            print_ok(f"{label} completed")
        else:
            print_fail(f"{label} failed (exit code {rc})")
            failed.append(label)

    if tools_enabled.get("evaluator"):
        print_step("Running Evaluator  (Boltz-2 refolding + ranked report — this may take a while)")
        rc = subprocess.run(["bash", str(run_dir / "run_evaluate.sh")]).returncode
        if rc == 0:
            print_ok("Evaluator completed")
        else:
            print_fail(f"Evaluator failed (exit code {rc})")
            failed.append("Evaluator")

    print()
    if not failed:
        print_ok("Pipeline complete!")
    else:
        print_fail(f"Pipeline finished with failures: {', '.join(failed)}")


# ─── Shortcut installer ───────────────────────────────────────────────────────


def install_shortcut():
    """
    Write ~/.local/bin/binderscout-config pointing at this script.
    Silent no-op if the shortcut already exists and is up to date -- and also when
    HOME cannot be written (a read-only container, a locked-down login node): the
    shortcut is a convenience, and failing to write it used to kill the wizard with
    a PermissionError before its first prompt.
    """
    try:
        shortcuts_dir = Path.home() / ".local" / "bin"
        shortcut = shortcuts_dir / "binderscout-config"
        script = Path(__file__).resolve()
        target_line = f'exec python3 "{script}" "$@"\n'

        if shortcut.exists() and shortcut.read_text().endswith(target_line):
            return

        shortcuts_dir.mkdir(parents=True, exist_ok=True)
        shortcut.write_text(f"#!/usr/bin/env bash\n# BinderScout Configurator shortcut — auto-generated\n{target_line}")
        shortcut.chmod(0o755)
    except (OSError, RuntimeError):  # RuntimeError: no resolvable home directory
        return
    print_ok(f"Shortcut installed: {shortcut}")


# ─── Sequence → Structure prediction ─────────────────────────────────────────

PREDICT_SCRIPT = Path(__file__).resolve().parent / "predict_structure.py"


def _handle_sequence_input(run_dir: Path) -> str:
    """
    Handle the 'amino acid sequence' target input path.

    Offers local Boltz-2 prediction (if Mosaic is installed) or directs the
    user to the AlphaFold Server. Returns the path to the predicted PDB.
    """
    mosaic_python = MOSAIC_VENV / "bin" / "python"
    has_boltz2 = mosaic_python.exists()

    print()
    if has_boltz2:
        _, method = ask_choice(
            "How would you like to predict the structure?",
            [
                "Predict locally with Boltz-2 (GPU recommended, ~2-5 min)",
                "Use AlphaFold 3 Server (external, paste result path after)",
            ],
            default_index=0,
        )
    else:
        method = "alphafold"
        print_warn("Mosaic not installed — local Boltz-2 prediction unavailable.")
        print(f"  Install with: {CYAN}{_INVOKE} install --tool mosaic{RESET}")
        print()

    if "boltz" in method.lower():
        return _predict_boltz2(run_dir, mosaic_python)

    # AF3 server path
    print()
    print(f"  {BOLD}AlphaFold 3 Server:{RESET}")
    print(f"    1. Go to {CYAN}https://alphafoldserver.com{RESET}")
    print("    2. Paste your sequence and submit a prediction job")
    print("    3. Download the best-ranked .cif/.pdb file")
    print("    4. Provide the path below")
    print()
    return ask("  Path to predicted structure file (.pdb / .cif)", validator=validate_structure_path)


def _predict_boltz2(run_dir: Path, mosaic_python: Path) -> str:
    """Run Boltz-2 structure prediction from a user-provided sequence."""
    sequence = ask("  Target amino acid sequence", validator=validate_sequence)
    sequence = sequence.upper().strip()

    target_dir = run_dir / "target"
    target_dir.mkdir(parents=True, exist_ok=True)
    output_pdb = target_dir / "predicted_boltz2.pdb"

    print()
    print_step(f"Predicting structure with Boltz-2 ({len(sequence)} residues)...")
    print(f"  Sequence: {sequence[:60]}{'...' if len(sequence) > 60 else ''}")
    print(f"  Output:   {output_pdb}")
    print()

    proc = subprocess.run(
        [str(mosaic_python), str(PREDICT_SCRIPT), sequence, str(output_pdb)],
        capture_output=False,
    )

    if proc.returncode != 0:
        print()
        print_fail("Boltz-2 prediction failed.")
        print(f"  You can try the AlphaFold 3 Server instead: {CYAN}https://alphafoldserver.com{RESET}")
        print()
        fallback = ask_yn("  Provide a structure file manually?", default=True)
        if fallback:
            return ask("  Path to target structure file (.pdb / .cif)", validator=validate_structure_path)
        sys.exit(1)

    if not output_pdb.exists():
        print_fail(f"Expected output not found: {output_pdb}")
        sys.exit(1)

    print()
    print_ok(f"Structure predicted → {output_pdb}")
    return str(output_pdb)


# ─── Wizard ───────────────────────────────────────────────────────────────────


def ask_refold_engines(installed: dict) -> dict:
    """The wizard's refold-engine questions (Boltz-2, ONE second engine, ESMFold2, primary, gate).

    The second slot holds AF3 (the default) or, opt-in, Protenix -- never both, because a panel
    is exactly three engines. Only AF3 installed: the prompts are exactly what they were before
    Protenix existed. Only Protenix installed: it is offered (default yes) with one line saying
    the panel then differs from the AF3 one. Both installed: ask which (default AF3).
    `use_af3` / `use_protenix` mean "that engine IS the second engine and is on".
    """
    use_boltz = use_af3 = use_protenix = use_esmfold2 = False
    second_engine = "af3"
    primary_engine = "boltz"
    min_engines = None
    use_evaluator = True

    print(f"  {BOLD}Refolding engines for evaluation{RESET}")
    engines_available = []
    if installed.get("mosaic"):
        engines_available.append(("boltz", "Boltz-2 (Mosaic venv)", True))
    else:
        print(f"    Boltz-2: {RED}requires Mosaic install{RESET} — skipped")
    have_af3 = bool(installed.get("af3"))
    have_protenix = bool(installed.get("protenix"))
    if have_af3 and have_protenix:
        engines_available.append(("second_choice", "", True))
    elif have_protenix:
        second_engine = "protenix"
        print_warn(
            "AF3 is not installed, so the second engine is Protenix: the panel will be "
            "Boltz-2 + Protenix + ESMFold2 (its scores are not comparable with AF3-panel scores)."
        )
        engines_available.append(("protenix", "Protenix (binder-eval-protenix env)", True))
    elif have_af3:
        engines_available.append(("af3", "AlphaFold 3 v3.0.2 (binder-eval-af3 env)", True))
    else:
        print(f"    AF3: {RED}requires binder-eval-af3 env{RESET} — skipped")
    if installed.get("esmfold2"):
        # Default ON. The ranking gates on >=3 independent engines
        # (--min-engines, default 3), so an all-defaults run that offers
        # only Boltz-2 produces a report where EVERY design fails the gate
        # and is ranked last. These entries are already inside an
        # `if installed.get(...)` guard, so the engine is only offered when
        # its env exists.
        engines_available.append(("esmfold2", "ESMFold2 (binder-eval-esmfold2 env)", True))
    else:
        print(f"    ESMFold2: {RED}requires binder-eval-esmfold2 env{RESET} — skipped")
    for key, label, default_on in engines_available:
        if key == "second_choice":
            idx, _ = ask_choice(
                "    Second refold engine (one slot, never both)",
                [
                    "AlphaFold 3 v3.0.2 (binder-eval-af3 env)",
                    "Protenix (binder-eval-protenix env; panel scores are not comparable with the AF3 panel)",
                    "Neither",
                ],
                default_index=0,
            )
            if idx == 0:
                use_af3 = True
            elif idx == 1:
                second_engine = "protenix"
                use_protenix = True
            continue
        ans = ask_yn(f"    Use {label}?", default=default_on)
        if key == "boltz":
            use_boltz = ans
        elif key == "af3":
            use_af3 = ans
        elif key == "protenix":
            use_protenix = ans
        elif key == "esmfold2":
            use_esmfold2 = ans
    use_second = use_protenix if second_engine == "protenix" else use_af3
    second_label = SECOND_ENGINE_LABELS[second_engine]
    # Require at least one engine
    if not (use_boltz or use_second or use_esmfold2):
        print_warn("No refolding engine selected — Evaluator disabled.")
        use_evaluator = False
    else:
        # If >1 engine, pick primary. The second slot's own name is offered, never the other
        # candidate's: evaluate.sh refuses `--primary-engine af3` on a Protenix panel and back.
        selected = [
            k for k, on in (("boltz", use_boltz), (second_engine, use_second), ("esmfold2", use_esmfold2)) if on
        ]
        if len(selected) > 1:
            default_idx = selected.index("boltz") if "boltz" in selected else 0
            idx, _ = ask_choice("    Primary engine for ranking", selected, default_index=default_idx)
            primary_engine = selected[idx]
        else:
            primary_engine = selected[0]

        # The gate defaults to 3 and is never lowered automatically (see
        # write_run_evaluate). Ask here, while the engine answers are still on
        # screen, so the shortfall is a decision rather than an empty report
        # discovered hours later.
        if len(selected) == 2:
            panel_labels = {"boltz": "Boltz-2", second_engine: second_label, "esmfold2": "ESMFold2"}
            missing = [lbl for k, lbl in panel_labels.items() if k not in selected]
            print()
            print_warn("Only 2 refold engines selected, but the cross-engine gate defaults to 3.")
            print(f"  Not selected: {', '.join(missing)}.")
            print("  With the default, every design fails the gate and you get no ranked shortlist.")
            print("  Lowering it ranks on the engines you have — but rankings are then only")
            print("  comparable to other runs using the same number of engines.")
            if ask_yn("    Set --min-engines 2 in run_evaluate.sh?", default=True):
                min_engines = 2
        elif len(selected) == 1:
            print()
            print_warn("Only 1 refold engine selected — a cross-engine consensus needs at least 2.")
            print("  The gate cannot be met at all, so the ranked shortlist will be empty.")
            print(f"  Enable {second_label} or ESMFold2 as a second engine to get a ranked report.")

    return {
        "use_evaluator": use_evaluator,
        "use_boltz": use_boltz,
        "use_af3": use_af3,
        "use_protenix": use_protenix,
        "use_esmfold2": use_esmfold2,
        "second_engine": second_engine,
        "primary_engine": primary_engine,
        "min_engines": min_engines,
    }


def wizard():
    install_shortcut()
    banner()

    # ── Step 1: Project name ──────────────────────────────────────────────────
    print_step("Step 1 — Project name")
    print("  Used as binder name. Run folder path can be customised below.")
    name = ask("  Target name", validator=validate_name)
    run_dir = Path(
        ask(
            "  Run folder",
            default=str(RUNS_DIR / name),
        )
    ).expanduser()

    # A bare .exists() is true for FILES too, and the prompt above asked for a path --
    # tab-completion in a targets/ directory lands on a .pdb, and the prompt immediately
    # before this one asked for exactly such a path. Pasting one here used to be
    # accepted, warned about as a "folder", offered a meaningless "Overwrite?" (nothing
    # was overwritten -- verified byte-identical afterwards), and then crash generate()
    # with NotADirectoryError AFTER all ~80 answers had been given. config.json is
    # written by generate(), so there was nothing to replay and the whole interview was
    # lost. Catch it here, where the user can still fix it for free.
    refuse_run_dir_that_is_a_file(run_dir)

    # And only warn when there is something to lose: this fired on an empty directory
    # the user had just made for the purpose, and "Overwrite?" did not describe what
    # happens either -- files of the same name are replaced, everything else is left.
    if run_dir.is_dir() and any(run_dir.iterdir()):
        print()
        print_warn(f"Run folder already exists and is not empty: {run_dir}")
        print("  Existing files with the same names will be replaced; others are left alone.")
        if not ask_yn("  Continue?", default=False):
            print("  Aborted.")
            sys.exit(0)

    # ── Step 2: Target structure ──────────────────────────────────────────────
    print_step("Step 2 — Target structure")
    _, input_type = ask_choice(
        "How will you provide the target structure?",
        ["PDB or mmCIF file path", "Amino acid sequence (predict structure with Boltz-2 or AF3)"],
        default_index=0,
    )

    if "sequence" in input_type.lower():
        target_pdb_src = _handle_sequence_input(run_dir)
    else:
        target_pdb_src = ask("  Path to target structure file (.pdb / .cif)", validator=validate_structure_path)

    # ── Step 3: Target details ────────────────────────────────────────────────
    print_step("Step 3 — Target details")
    chains = ask("  Chain(s) to target (e.g. A or A,B)", default="A", validator=validate_chains)
    hotspots = ask(
        "  Hotspot residues (e.g. 56 or 1-10,20, blank=auto)",
        default="",
        validator=validate_hotspots,
    )

    primary_chain = chains.split(",")[0].strip()
    target_sequence = extract_sequence_from_structure(target_pdb_src, primary_chain)
    if target_sequence:
        # The file and chain go with the sequence: the depositor's own SEQADV /
        # _struct_ref_seq_dif records name the construct residues exactly, and a pattern
        # over the sequence alone cannot (5O45's AAALE linker defeats any character class).
        target_sequence = warn_expression_tags(target_sequence, target_pdb_src, primary_chain)
        preview = target_sequence[:50] + ("..." if len(target_sequence) > 50 else "")
        print_ok(f"Auto-extracted sequence for chain {primary_chain}: {preview} ({len(target_sequence)} aa)")
    else:
        # Previously silent. A wrong chain letter produced no output at all, and
        # the wizard carried on with target_sequence empty -- which is what fed
        # the RFD3 mislabelling. Name the chains that ARE present so the mistake
        # is fixable without leaving the wizard.
        present = available_chains(target_pdb_src)
        print_warn(f"No residues found for chain {primary_chain!r} in {Path(target_pdb_src).name}.")
        if present:
            print(f"  Chains present: {', '.join(present)}")
        else:
            print("  No chains could be parsed from that file.")
        print("  Tools that need the target sequence will refuse to generate until this is fixed.")

    # ── Step 4: Binder settings ───────────────────────────────────────────────
    print_step("Step 4 — Binder settings (global defaults)")
    print("  These apply to all tools — you can override per-tool in Step 6.")
    min_length = int(ask("  Minimum binder length", default=65, validator=validate_int(min_val=10, max_val=500)))
    max_length = int(ask("  Maximum binder length", default=150, validator=validate_int(min_val=10, max_val=500)))
    if max_length < min_length:
        print_warn("max length < min length — swapping values.")
        min_length, max_length = max_length, min_length
    n_designs = int(ask("  Number of top/final designs", default=10, validator=validate_int(min_val=1)))

    # ── Step 5: Tool selection ────────────────────────────────────────────────
    print_step("Step 5 — Tool selection")
    installed = detect_installs()

    def _tag(key):
        if installed.get(key):
            return f"{GREEN}installed{RESET}"
        return f"{RED}NOT installed — run: {_INVOKE} install{RESET}"

    print(f"  {BOLD}Mosaic{RESET}    [{_tag('mosaic')}]")
    use_mosaic = ask_yn("  Enable Mosaic?", default=False)
    print(f"  {BOLD}BoltzGen{RESET}  [{_tag('boltzgen')}]")
    use_boltzgen = ask_yn("  Enable BoltzGen?", default=False)
    print(f"  {BOLD}BindCraft{RESET} [{_tag('bindcraft')}]")
    use_bindcraft = ask_yn("  Enable BindCraft?", default=True)
    print(f"  {BOLD}BindCraft 2{RESET} [{_tag('bindcraft2')}]")
    use_bindcraft2 = ask_yn("  Enable BindCraft 2?", default=False)
    print(f"  {BOLD}PXDesign{RESET}  [{_tag('pxdesign_local')}] / [external import]")
    pxdesign_mode, _ = ask_choice(
        "  PXDesign mode",
        ["Skip", "Run locally (requires install)", "Import external results"],
        default_index=0,
    )
    use_pxdesign = pxdesign_mode > 0
    use_pxdesign_local = pxdesign_mode == 1
    use_pxdesign_import = pxdesign_mode == 2
    print(f"  {BOLD}Proteina-Complexa{RESET} [{_tag('proteina_complexa')}]")
    use_proteina_complexa = ask_yn("  Enable Proteina-Complexa (NVIDIA flow matching)?", default=False)
    print(f"  {BOLD}Protein-Hunter{RESET} [{_tag('protein_hunter')}]")
    use_protein_hunter = ask_yn("  Enable Protein-Hunter (Boltz-2 / Chai-1 hallucination)?", default=False)
    print(f"  {BOLD}RFD3{RESET} [{_tag('rfd3')}]")
    use_rfd3 = ask_yn("  Enable RFD3 (RosettaCommons foundry diffusion + ProteinMPNN)?", default=False)
    print(f"  {BOLD}RFD4-Proteina{RESET} [{_tag('rfd4')}]")
    use_rfd4 = ask_yn("  Enable RFD4-Proteina (flow matching, sequence + structure, mmCIF target)?", default=False)
    print(f"  {BOLD}Evaluator{RESET} [{_tag('evaluator')}]")
    use_evaluator = ask_yn("  Enable cross-evaluation (refolding + ranked report)?", default=False)

    # ── Refolding engine selection ──
    use_boltz = use_af3 = use_protenix = use_esmfold2 = False
    second_engine = "af3"
    primary_engine = "boltz"
    # None = leave the cross-engine gate at evaluate.sh's default of 3. Set only by the
    # explicit prompt in ask_refold_engines, or by hand in config.json -- never derived
    # from what happens to be installed on this box.
    min_engines = None
    if use_evaluator:
        picked = ask_refold_engines(installed)
        use_evaluator = picked["use_evaluator"]
        use_boltz = picked["use_boltz"]
        use_af3 = picked["use_af3"]
        use_protenix = picked["use_protenix"]
        use_esmfold2 = picked["use_esmfold2"]
        second_engine = picked["second_engine"]
        primary_engine = picked["primary_engine"]
        min_engines = picked["min_engines"]

    # ── SoluProt solubility screen (label, not engine, not filter) ──
    # Sits before the refold engines because it is cheap and CPU-only, so the column
    # is on every design by the time the report is written. It NEVER drops a design
    # and does NOT participate in ranking.
    use_soluprot = False
    soluprot_threshold = 0.5
    if use_evaluator and installed.get("soluprot"):
        print(f"  {BOLD}SoluProt solubility screen{RESET} (sequence-only label, no GPU — never drops a design)")
        use_soluprot = ask_yn("    Use SoluProt to score solubility?", default=True)
        if use_soluprot:
            soluprot_threshold = float(
                ask(
                    "    Pass threshold (paper default 0.5; lower for short binders)",
                    default=0.5,
                    validator=lambda v: True if 0.0 <= float(v) <= 1.0 else "must be 0.0–1.0",
                )
            )

    # ── TmProt melting-temperature screen (advisory, never filters) ──
    use_tmprot = False
    tmprot_threshold = 60.0
    if use_evaluator and installed.get("tmprot"):
        print(f"  {BOLD}TmProt melting-temperature screen{RESET} (sequence-only, no GPU, advisory)")
        print("    Unlike SoluProt this NEVER drops a design: Tm predictors are out of")
        print("    domain on hyperstable de novo miniproteins, so the column is advisory.")
        use_tmprot = ask_yn("    Score predicted Tm?", default=True)
        if use_tmprot:
            tmprot_threshold = float(
                ask(
                    "    Flag designs below this Tm (°C)",
                    default=60.0,
                    validator=lambda v: True if 0.0 <= float(v) <= 150.0 else "must be 0-150",
                )
            )

    tools_enabled = {
        "mosaic": use_mosaic,
        "boltzgen": use_boltzgen,
        "bindcraft": use_bindcraft,
        "bindcraft2": use_bindcraft2,
        "pxdesign": use_pxdesign,
        "pxdesign_local": use_pxdesign_local,
        "pxdesign_import": use_pxdesign_import,
        "proteina_complexa": use_proteina_complexa,
        "protein_hunter": use_protein_hunter,
        "rfd3": use_rfd3,
        "rfd4": use_rfd4,
        "evaluator": use_evaluator,
        "use_boltz": use_boltz,
        "use_af3": use_af3,
        "use_protenix": use_protenix,
        "second_engine": second_engine,
        "use_esmfold2": use_esmfold2,
        "primary_engine": primary_engine,
        "use_soluprot": use_soluprot,
        "soluprot_threshold": soluprot_threshold,
        "use_tmprot": use_tmprot,
        "tmprot_threshold": tmprot_threshold,
    }

    # Evaluator is post-processing — don't count it as the sole tool
    _meta_keys = {
        "evaluator",
        "use_boltz",
        "use_af3",
        "use_protenix",
        "second_engine",
        "use_esmfold2",
        "primary_engine",
        "use_soluprot",
        "soluprot_threshold",
        "use_tmprot",
        "tmprot_threshold",
    }
    design_tools = {k: v for k, v in tools_enabled.items() if k not in _meta_keys}
    if not any(design_tools.values()) and not use_evaluator:
        print_warn("No tools enabled — nothing to generate. Exiting.")
        sys.exit(0)

    # ── Step 6: Per-tool settings ─────────────────────────────────────────────
    cfg: dict = {
        "name": name,
        "run_dir": run_dir,
        "target_pdb_src": target_pdb_src,
        "target_pdb": None,
        "target_sequence": target_sequence or "",
        # Every targeted chain, for the tools that take a SEQUENCE rather than a
        # structure (Protein-Hunter, Mosaic). See target_chain_sequences().
        "target_chain_sequences": target_chain_sequences(target_pdb_src, chains, target_sequence),
        "chains": chains,
        "hotspots": hotspots.strip() if hotspots.strip() else None,
        "min_length": min_length,
        "max_length": max_length,
        "n_designs": n_designs,
        "filter_preset": "default_filters",
        "advanced_preset": "default_4stage_multimer",
        "boltzgen_mode": "protein",
        "boltzgen_intermediate": boltzgen_intermediate_default(n_designs),
        "use_boltz": use_boltz,
        "use_af3": use_af3,
        "use_protenix": use_protenix,
        "second_engine": second_engine,
        "use_esmfold2": use_esmfold2,
        "primary_engine": primary_engine,
        # None = leave the cross-engine gate at its default of 3. Set only by the
        # explicit prompt in Step 5, never derived from what is installed.
        "min_engines": min_engines,
        "use_soluprot": use_soluprot,
        "soluprot_threshold": soluprot_threshold,
        # write_run_evaluate reads these off cfg, not off tools_enabled. They were only
        # ever written to tools_enabled, so cfg.get("use_tmprot", False) was always
        # False and EVERY generated run_evaluate.sh carried --skip-tmprot -- TmProt
        # never ran, however the wizard was answered.
        "use_tmprot": use_tmprot,
        "tmprot_threshold": tmprot_threshold,
    }

    if use_bindcraft:
        print_step("Step 6a — BindCraft settings")
        filter_presets = list_presets(FILTERS_DIR)
        if filter_presets:
            default_fi = filter_presets.index("default_filters") if "default_filters" in filter_presets else 0
            _, cfg["filter_preset"] = ask_choice("Filter preset:", filter_presets, default_index=default_fi)
        else:
            print_warn(f"No filter presets found in {FILTERS_DIR}")

        advanced_presets = list_presets(ADVANCED_DIR)
        if advanced_presets:
            default_ai = (
                advanced_presets.index("default_4stage_multimer")
                if "default_4stage_multimer" in advanced_presets
                else 0
            )
            _, cfg["advanced_preset"] = ask_choice("Advanced preset:", advanced_presets, default_index=default_ai)
        else:
            print_warn(f"No advanced presets found in {ADVANCED_DIR}")

        print(f"  {YELLOW}Per-tool overrides (Enter = keep global default):{RESET}")
        cfg["bindcraft_min_length"] = int(
            ask("  Min binder length", default=min_length, validator=validate_int(min_val=1, max_val=500))
        )
        cfg["bindcraft_max_length"] = int(
            ask("  Max binder length", default=max_length, validator=validate_int(min_val=1, max_val=500))
        )
        cfg["bindcraft_n_designs"] = int(
            ask("  Number of final designs", default=n_designs, validator=validate_int(min_val=1))
        )

    if use_boltzgen:
        print_step("Step 6b — BoltzGen settings")
        _, mode_choice = ask_choice(
            "Binder type:",
            ["protein-anything — de-novo protein binder", "nanobody — redesign CDR loops of four scaffold nanobodies"],
            default_index=0,
        )
        cfg["boltzgen_mode"] = "nanobody" if "nanobody" in mode_choice else "protein"
        if cfg["boltzgen_mode"] == "nanobody":
            print(f"  Scaffolds: {CYAN}{', '.join(NANOBODY_SCAFFOLD_NAMES)}{RESET}")
            print("  (will be copied to boltzgen/nanobody_scaffolds/)")
        print(f"  {YELLOW}Per-tool overrides (Enter = keep global default):{RESET}")
        cfg["boltzgen_budget"] = int(
            ask("  Final designs (--budget)", default=n_designs, validator=validate_int(min_val=1))
        )
        cfg["boltzgen_min_length"] = int(
            ask("  Min binder length", default=min_length, validator=validate_int(min_val=1, max_val=500))
        )
        cfg["boltzgen_max_length"] = int(
            ask("  Max binder length", default=max_length, validator=validate_int(min_val=1, max_val=500))
        )
        # Default scaled to the budget just entered, not a flat 10 000 -- see
        # boltzgen_intermediate(). The cost is stated BEFORE the prompt, because this
        # one answer is the whole GPU bill for the tool.
        bg_intermediate_default = boltzgen_intermediate_default(cfg["boltzgen_budget"])
        print("  BoltzGen over-generates, then filters down to the budget above.")
        print(f"  Default pool for a budget of {cfg['boltzgen_budget']}: {boltzgen_cost_note(bg_intermediate_default)}")
        cfg["boltzgen_intermediate"] = int(
            ask(
                "  Intermediate designs (--num_designs)",
                default=bg_intermediate_default,
                validator=validate_int(min_val=1),
            )
        )

    if use_mosaic:
        print_step("Step 6c — Mosaic settings")
        print(f"  {YELLOW}Per-tool overrides (Enter = keep global default):{RESET}")
        cfg["mosaic_n_designs"] = int(
            ask("  Designs to generate (Stage 1)", default=100, validator=validate_int(min_val=1))
        )
        cfg["mosaic_top_k"] = int(
            ask(
                "  Top designs to refold (best-of-N for Stage 2)",
                default=min(5, n_designs),
                validator=validate_int(min_val=0),
            )
        )
        cfg["mosaic_min_length"] = int(
            ask("  Min binder length", default=min_length, validator=validate_int(min_val=1, max_val=500))
        )
        cfg["mosaic_max_length"] = int(
            ask("  Max binder length", default=max_length, validator=validate_int(min_val=1, max_val=500))
        )
        cfg["mosaic_length_step"] = int(
            ask(
                "  Length scan step (1 = every aa, set min=max to skip scan)",
                default=5,
                validator=validate_int(min_val=1),
            )
        )
        if not target_sequence:
            print_warn("Could not auto-extract target sequence from PDB.")
            cfg["target_sequence"] = ask(
                f"  Target amino-acid sequence (chain {primary_chain})", validator=validate_sequence
            )
        else:
            seq_preview = target_sequence[:60] + ("..." if len(target_sequence) > 60 else "")
            print(f"  Sequence ({len(target_sequence)} aa): {CYAN}{seq_preview}{RESET}")
            if not ask_yn("  Use this sequence?", default=True):
                cfg["target_sequence"] = ask("  Enter target sequence", validator=validate_sequence)

    if use_pxdesign_local:
        print_step("Step 6d — PXDesign settings (local run)")
        pxd_length_mode, _ = ask_choice(
            "  Length mode",
            [
                "Length scan (range with step, like Mosaic)",
                "Fixed length (single binder length)",
            ],
            default_index=0,
        )
        cfg["pxdesign_length_scan"] = pxd_length_mode == 0
        if cfg["pxdesign_length_scan"]:
            cfg["pxdesign_min_length"] = int(
                ask("  Min binder length", default=min_length, validator=validate_int(min_val=30, max_val=300))
            )
            cfg["pxdesign_max_length"] = int(
                ask("  Max binder length", default=max_length, validator=validate_int(min_val=30, max_val=300))
            )
            cfg["pxdesign_length_step"] = int(
                ask("  Length step", default=20, validator=validate_int(min_val=5, max_val=100))
            )
            cfg["pxdesign_n_samples"] = int(
                ask("  Samples per length", default=10, validator=validate_int(min_val=1, max_val=1000))
            )
            # Compute total for user info
            n_lengths = len(
                range(cfg["pxdesign_min_length"], cfg["pxdesign_max_length"] + 1, cfg["pxdesign_length_step"])
            )
            total = n_lengths * cfg["pxdesign_n_samples"]
            print_ok(f"  {n_lengths} lengths x {cfg['pxdesign_n_samples']} samples = {total} total designs")
            # Set binder_length to min for the base YAML (overridden per-length in run script)
            cfg["pxdesign_binder_length"] = cfg["pxdesign_min_length"]
        else:
            cfg["pxdesign_binder_length"] = int(
                ask("  Binder length (amino acids)", default=80, validator=validate_int(min_val=30, max_val=300))
            )
            cfg["pxdesign_n_samples"] = int(
                ask("  Number of design samples", default=1000, validator=validate_int(min_val=1, max_val=10000))
            )
        preset_idx, _ = ask_choice(
            "  PXDesign preset",
            ["preview (fast, ~5 min/length)", "extended (production, ~2 hrs/length)"],
            default_index=0,
        )
        cfg["pxdesign_preset"] = ["preview", "extended"][preset_idx]
        if cfg["pxdesign_preset"] == "extended":
            print_warn("  Extended preset requires MSA computation (~10-20 min extra).")
        if cfg.get("hotspots"):
            print_ok(f"  Using hotspots from Step 3: {cfg['hotspots']}")
            cfg["pxdesign_hotspots"] = cfg["hotspots"]
        else:
            cfg["pxdesign_hotspots"] = ask(
                "  PXDesign hotspot residues (blank=none)",
                default="",
                validator=validate_hotspots,
            )
        cfg["pxdesign_chains"] = ask(
            "  Target chains to include (e.g. 'A' or 'A,B')",
            default=cfg.get("chains", "A"),
            validator=validate_chains,
        )

    elif use_pxdesign_import:
        print_step("Step 6d — PXDesign settings (import)")
        print("  PXDesign results are imported from a local directory containing")
        print("  summary.csv (downloaded from protenix-server.com).")
        cfg["pxdesign_output_dir"] = ask(
            "  PXDesign output directory",
            default="",
            validator=lambda x: True if x.strip() else "path required",
        )

    if use_proteina_complexa:
        print_step("Step 6e — Proteina-Complexa settings")
        _, pc_algo = ask_choice(
            "  Search algorithm",
            [
                "single-pass — fastest, one forward pass per sample",
                "best-of-n — generate N candidates, keep best (recommended)",
                "beam-search — iterative refinement with beam width",
                "mcts — Monte Carlo Tree Search (most expensive, best quality)",
            ],
            default_index=1,
        )
        cfg["complexa_search_algorithm"] = pc_algo.split(" — ")[0].strip()
        cfg["complexa_replicas"] = int(
            ask(
                "  Number of replicas (best-of-n) or beam width",
                default=2,
                validator=validate_int(min_val=1, max_val=64),
            )
        )
        cfg["complexa_n_designs"] = int(
            ask("  Max designs to keep after filtering", default=100, validator=validate_int(min_val=1, max_val=10000))
        )
        print(f"  {YELLOW}Per-tool overrides (Enter = keep global default):{RESET}")
        cfg["complexa_min_length"] = int(
            ask("  Min binder length", default=min_length, validator=validate_int(min_val=10, max_val=500))
        )
        cfg["complexa_max_length"] = int(
            ask("  Max binder length", default=max_length, validator=validate_int(min_val=10, max_val=500))
        )
        if cfg.get("hotspots"):
            print_ok(f"  Using hotspots from Step 3: {cfg['hotspots']}")
            cfg["complexa_hotspots"] = cfg["hotspots"]
        else:
            cfg["complexa_hotspots"] = ask(
                "  Hotspot residues (blank=auto)",
                default="",
                validator=validate_hotspots,
            )
        cfg["complexa_chains"] = ask(
            "  Target chains to include (e.g. 'A' or 'A,B')",
            default=cfg.get("chains", "A"),
            validator=validate_chains,
        )

    if use_rfd3:
        print_step("Step 6f — RFD3 settings")
        if cfg.get("hotspots"):
            print_ok(f"  Using hotspots from Step 3: {cfg['hotspots']}")
        else:
            # RFD3 is the one tool that cannot run without them (see print_rfd3_needs_hotspots),
            # so ask here, now, rather than refuse after the rest of the wizard.
            cfg["rfd3_hotspots"] = ask(
                "  RFD3 hotspot residues (required, e.g. 56 or 1-10,20)",
                default="",
                validator=validate_hotspots_required,
            )
        cfg["rfd3_batch_size"] = int(
            ask(
                "  Diffusion batch size (10 fits 24 GB; drop to 4 for longer binders)",
                default=10,
                validator=validate_int(min_val=1, max_val=64),
            )
        )
        cfg["rfd3_mpnn_samples"] = int(
            ask(
                "  ProteinMPNN sequences per backbone (best-of-N)",
                default=5,
                validator=validate_int(min_val=1, max_val=64),
            )
        )
        print(f"  {YELLOW}Per-tool overrides (Enter = keep global default):{RESET}")
        cfg["rfd3_min_length"] = int(
            ask("  Min binder length", default=min_length, validator=validate_int(min_val=10, max_val=500))
        )
        cfg["rfd3_max_length"] = int(
            ask("  Max binder length", default=max_length, validator=validate_int(min_val=10, max_val=500))
        )
        cfg["rfd3_n_designs"] = int(
            ask("  Number of backbone designs", default=n_designs, validator=validate_int(min_val=1, max_val=10000))
        )

    if use_rfd4:
        print_step("Step 6i — RFD4-Proteina settings")
        print(f"  {YELLOW}Per-tool overrides (Enter = keep global default):{RESET}")
        cfg["rfd4_min_length"] = int(
            ask("  Min binder length", default=min_length, validator=validate_int(min_val=10, max_val=500))
        )
        cfg["rfd4_max_length"] = int(
            ask("  Max binder length", default=max_length, validator=validate_int(min_val=10, max_val=500))
        )
        # One design per replicate, measured at ~5 s and ~3.1 GiB on an L40S.
        cfg["rfd4_n_designs"] = int(
            ask(
                "  Number of designs (num_replicates; ~5 s each on an L40S)",
                default=n_designs,
                validator=validate_int(min_val=1, max_val=10000),
            )
        )
        cfg["rfd4_seed"] = int(ask("  Random seed", default=1, validator=validate_int(min_val=0, max_val=2**31 - 1)))

    if use_bindcraft2:
        print_step("Step 6h — BindCraft 2 settings")
        bc2_modality_idx, _ = ask_choice(
            "  Binder format",
            [
                "binder — de novo miniprotein (default)",
                "large_binder — over ~300 aa; set the lengths below",
                "peptide — short, may fold only when bound",
            ],
            default_index=0,
        )
        cfg["bindcraft2_modality"] = _BINDCRAFT2_WIZARD_MODALITIES[bc2_modality_idx]
        # The other eight modalities and six properties stay reachable through
        # `binderscout configure --config`; this prompts for what we actually run.
        cfg["bindcraft2_n_designs"] = int(
            ask(
                "  Number of ACCEPTED designs to reach (a quota, not an attempt count)",
                default=min(n_designs, 20),
                validator=validate_int(min_val=1, max_val=1000),
            )
        )
        # BindCraft 2 has no wall-clock setting of any kind, and this is its only
        # cap. Unset means the campaign runs until it reaches the quota, however
        # many attempts that takes; upstream warns a hard target can need
        # thousands per design. Measured here: ~7.4 min/trajectory on a GB10.
        print(f"  {YELLOW}BindCraft 2 counts ACCEPTED designs, not attempts, and has no timeout.{RESET}")
        print(f"  {YELLOW}Without an attempt budget a campaign runs until it reaches the quota.{RESET}")
        # Asked as a yes/no first so that "unbounded" is a deliberate answer and
        # never the result of pressing Enter past a prompt.
        if ask_yn("  Set an attempt budget (max_trajectories)?", default=True):
            cfg["bindcraft2_max_trajectories"] = int(
                ask(
                    "  Max trajectories",
                    default=cfg["bindcraft2_n_designs"] * 50,
                    validator=validate_int(min_val=1, max_val=1000000),
                )
            )
        else:
            cfg["bindcraft2_max_trajectories"] = None
            print(f"  {YELLOW}⚠ No attempt budget — this campaign runs until it reaches the quota.{RESET}")
        if ask_yn("  Set a wall-clock limit (timeout)?", default=False):
            cfg["bindcraft2_timeout"] = ask("  Wall clock, e.g. 24h or 90m", default="24h")
        else:
            cfg["bindcraft2_timeout"] = ""
        cfg["bindcraft2_benchmark_core"] = ask_yn(
            "  Reproducible run (fixes the seed, disables autotuning and the desperation ladder)?",
            default=True,
        )
        for _prop, _label in (
            ("forced_targeting", "Force contacts onto the named hotspots"),
            ("humanize", "Humanize the binder sequence"),
            ("termini_accessible", "Keep the termini solvent-accessible (for fusions/tags)"),
        ):
            cfg[f"bindcraft2_{_prop}"] = ask_yn(f"  {_label}?", default=False)
        # Every modality the wizard offers is a de novo format, so a length range
        # always applies. A scaffolded format reached through --config takes its
        # length from the scaffold instead; write_bindcraft2_campaign handles that.
        print(f"  {YELLOW}Per-tool overrides (Enter = keep global default):{RESET}")
        cfg["bindcraft2_min_length"] = int(
            ask("  Min binder length", default=min_length, validator=validate_int(min_val=10, max_val=500))
        )
        cfg["bindcraft2_max_length"] = int(
            ask("  Max binder length", default=max_length, validator=validate_int(min_val=10, max_val=500))
        )

    if use_protein_hunter:
        print_step("Step 6g — Protein-Hunter settings")
        cfg["protein_hunter_num_cycles"] = int(
            ask(
                "  Boltz-2 hallucination cycles per design (7 = CALCA-validated)",
                default=7,
                validator=validate_int(min_val=1, max_val=20),
            )
        )
        _, ph_msa = ask_choice(
            "  MSA mode",
            [
                "single — no MSA, fastest (recommended for de-novo binders)",
                "mmseqs — fetch MSA from ColabFold server (slower)",
            ],
            default_index=0,
        )
        cfg["protein_hunter_msa_mode"] = ph_msa.split(" — ")[0].strip()
        print(f"  {YELLOW}Per-tool overrides (Enter = keep global default):{RESET}")
        cfg["protein_hunter_min_length"] = int(
            ask("  Min binder length", default=min_length, validator=validate_int(min_val=10, max_val=500))
        )
        cfg["protein_hunter_max_length"] = int(
            ask("  Max binder length", default=max_length, validator=validate_int(min_val=10, max_val=500))
        )
        cfg["protein_hunter_n_designs"] = int(
            ask("  Number of designs", default=n_designs, validator=validate_int(min_val=1, max_val=10000))
        )

    # ── Step 7: Preview ───────────────────────────────────────────────────────
    print_step("Step 7 — Preview")
    print(f"  {CYAN}Run folder{RESET}:    {run_dir}")
    print(f"  {CYAN}Target file{RESET}:   {target_pdb_src}")
    print(f"  {CYAN}Chains{RESET}:        {chains}  |  {CYAN}Hotspots{RESET}: {hotspots or '(auto)'}")
    print(f"  {CYAN}Binder length{RESET}: {min_length}–{max_length}  |  {CYAN}Top designs{RESET}: {n_designs}")
    # Via enabled_tools(), not the raw dict: tools_enabled also carries
    # use_boltz / use_af3 / second_engine / primary_engine / soluprot_* , so iterating it listed
    # engine settings as if they were design tools on the last screen before a
    # campaign is generated.
    enabled_list = [label for _k, _s, label, _d in enabled_tools(tools_enabled)]
    if tools_enabled.get("pxdesign_import"):
        enabled_list.append("PXDesign (import)")
    print(f"  {CYAN}Tools{RESET}:         {', '.join(enabled_list) if enabled_list else '(none)'}")
    if use_bindcraft:
        bc_min = cfg.get("bindcraft_min_length", min_length)
        bc_max = cfg.get("bindcraft_max_length", max_length)
        bc_n = cfg.get("bindcraft_n_designs", n_designs)
        print(f"  {CYAN}BindCraft{RESET}:     filters={cfg['filter_preset']}  advanced={cfg['advanced_preset']}")
        print(f"             length={bc_min}–{bc_max}  final_designs={bc_n}")
    if use_boltzgen:
        bg_min = cfg.get("boltzgen_min_length", min_length)
        bg_max = cfg.get("boltzgen_max_length", max_length)
        bg_n = boltzgen_budget(cfg)
        mode_label = "nanobody CDR redesign" if cfg["boltzgen_mode"] == "nanobody" else "de-novo protein"
        print(
            f"  {CYAN}BoltzGen{RESET}:      {mode_label}  |  "
            f"length={bg_min}–{bg_max}  budget={bg_n}  "
            f"intermediate={boltzgen_intermediate(cfg):,}"
        )
        print(f"  {CYAN}BoltzGen cost{RESET}: {boltzgen_cost_note(boltzgen_intermediate(cfg))}")
    if use_mosaic:
        mo_min = cfg.get("mosaic_min_length", min_length)
        mo_max = cfg.get("mosaic_max_length", max_length)
        mo_n = cfg.get("mosaic_n_designs", 100)
        mo_k = cfg.get("mosaic_top_k", n_designs)
        seq = cfg["target_sequence"]
        print(f"  {CYAN}Mosaic{RESET}:        length={mo_min}–{mo_max}  generate={mo_n}  refold(TOP_K)={mo_k}")
        print(f"  {CYAN}Mosaic seq{RESET}:    {seq[:50]}{'...' if len(seq) > 50 else ''} ({len(seq)} aa)")
    if use_pxdesign_local:
        print(
            f"  {CYAN}PXDesign{RESET}:      preset={cfg.get('pxdesign_preset')}  "
            f"samples={cfg.get('pxdesign_n_samples')}  "
            f"binder_len={cfg.get('pxdesign_binder_length')}"
        )
    elif use_pxdesign_import:
        print(f"  {CYAN}PXDesign{RESET}:      import from {cfg.get('pxdesign_output_dir')}")
    if use_proteina_complexa:
        pc_min = cfg.get("complexa_min_length", min_length)
        pc_max = cfg.get("complexa_max_length", max_length)
        print(
            f"  {CYAN}Proteina-Complexa{RESET}: algo={cfg.get('complexa_search_algorithm')}  "
            f"replicas={cfg.get('complexa_replicas')}  "
            f"length={pc_min}–{pc_max}  "
            f"max_designs={cfg.get('complexa_n_designs')}"
        )
    if use_bindcraft2:
        bc2_budget = cfg.get("bindcraft2_max_trajectories")
        bc2_mod = cfg.get("bindcraft2_modality", "binder")
        bc2_len = (
            "scaffold"
            if bc2_mod in _BINDCRAFT2_SCAFFOLDED
            else f"{cfg.get('bindcraft2_min_length', min_length)}–{cfg.get('bindcraft2_max_length', max_length)}"
        )
        print(
            f"  {CYAN}BindCraft 2{RESET}:   modality={bc2_mod}  length={bc2_len}  "
            f"accepted_target={cfg.get('bindcraft2_n_designs', n_designs)}  "
            f"budget={bc2_budget if bc2_budget else f'{YELLOW}UNBOUNDED{RESET}'}"
        )
    if use_rfd3:
        r_min = cfg.get("rfd3_min_length", min_length)
        r_max = cfg.get("rfd3_max_length", max_length)
        r_n = cfg.get("rfd3_n_designs", n_designs)
        print(
            f"  {CYAN}RFD3{RESET}:          length={r_min}–{r_max}  "
            f"designs={r_n}  batch={cfg.get('rfd3_batch_size', 10)}  "
            f"mpnn_samples={cfg.get('rfd3_mpnn_samples', 5)}"
        )
    if use_rfd4:
        print(
            f"  {CYAN}RFD4-Proteina{RESET}: "
            f"length={cfg.get('rfd4_min_length', min_length)}–{cfg.get('rfd4_max_length', max_length)}  "
            f"designs={cfg.get('rfd4_n_designs', n_designs)}  seed={cfg.get('rfd4_seed', 1)}  "
            f"contig numbering=label_seq_id"
        )
    if use_protein_hunter:
        ph_min = cfg.get("protein_hunter_min_length", min_length)
        ph_max = cfg.get("protein_hunter_max_length", max_length)
        ph_n = cfg.get("protein_hunter_n_designs", n_designs)
        print(
            f"  {CYAN}Protein-Hunter{RESET}: length={ph_min}–{ph_max}  designs={ph_n}  "
            f"cycles={cfg.get('protein_hunter_num_cycles', 7)}  "
            f"msa={cfg.get('protein_hunter_msa_mode', 'single')}"
        )
    if use_evaluator:
        engines = []
        if cfg.get("use_boltz"):
            engines.append("Boltz-2")
        second_engine, second_on = second_slot(cfg)
        if second_on:
            engines.append(SECOND_ENGINE_LABELS[second_engine])
        if cfg.get("use_esmfold2"):
            engines.append("ESMFold2")
        engines_str = " + ".join(engines) if engines else "Boltz-2"
        primary = cfg.get("primary_engine", "boltz")
        print(f"  {CYAN}Evaluator{RESET}:     {engines_str}  |  primary={primary}  → ranked report")

    print_tree(run_dir, tools_enabled, cfg)

    if not ask_yn("Generate configs and scripts now?", default=True):
        print("  Aborted. No files were written.")
        sys.exit(0)

    # ── Step 8: Generate ──────────────────────────────────────────────────────
    print_step("Generating run folder")
    generate(cfg, tools_enabled)
    print_ok(f"Run folder ready: {run_dir}")

    # ── Step 9: Run now? ──────────────────────────────────────────────────────
    print()
    if use_boltzgen:
        print_warn("BoltzGen downloads ~6 GB of weights on first run.")
    if use_evaluator:
        print_warn("Evaluator runs Boltz-2 refolding (GPU recommended, ~30 min per design).")

    # Default NO. A blank Enter used to launch a real GPU design campaign with no
    # cost warning; falling through instead prints the "To run later" list, which
    # already names the exact `bash runs/<name>/run_<tool>.sh` commands.
    if ask_yn("Run the pipeline now?", default=False):
        run_pipeline(cfg, tools_enabled)
    else:
        print()
        print_warn("To run later:")
        # Driven by TOOL_SEQUENCE so every generated script is listed. The old
        # hand-written chain omitted RFD3 and Protein-Hunter, so a user who enabled
        # them was never told their run scripts existed.
        step = 1
        for _key, script, _label, _subdir in enabled_tools(tools_enabled):
            print(f"  {step}. bash {run_dir}/{script}")
            step += 1
        if use_evaluator:
            print(f"  {step}. bash {run_dir}/run_evaluate.sh")
            step += 1
        if len(enabled_list) > 1:
            print(f"  Or run the full pipeline:  bash {run_dir}/run_all.sh")
        print()
    print_evaluator_hint(tools_enabled, run_dir)


# ─── CLI commands ─────────────────────────────────────────────────────────────


def cmd_archive(run_name: str):
    """Archive a run folder to a .tar.gz file."""
    run_dir = RUNS_DIR / run_name
    if not run_dir.is_dir():
        print_fail(f"Run folder not found: {run_dir}")
        sys.exit(1)

    archive_path = RUNS_DIR / f"{run_name}.tar.gz"
    file_count = sum(1 for _ in run_dir.rglob("*") if _.is_file())
    print(f"  Archiving {BOLD}{run_name}/{RESET}  ({file_count} files)")

    with tarfile.open(archive_path, "w:gz") as tar:
        tar.add(str(run_dir), arcname=run_name)

    size_mb = archive_path.stat().st_size / (1024 * 1024)
    print_ok(f"Created {archive_path.name}  ({size_mb:.1f} MB, {file_count} files)")

    if ask_yn(f"  Delete original folder {run_dir}?", default=False):
        shutil.rmtree(run_dir)
        print_ok(f"Deleted {run_dir}")


def cmd_status():
    """Show all runs and their completion state."""
    if not RUNS_DIR.is_dir():
        print(f"  No runs directory found at {RUNS_DIR}")
        return

    runs = sorted(d for d in RUNS_DIR.iterdir() if d.is_dir())
    if not runs:
        print(f"  No run folders in {RUNS_DIR}")
        return

    # Table header
    print()
    print(f"  {BOLD}{'Run Name':<25s}  {'Tools':<30s}  {'Status':<20s}{RESET}")
    print(f"  {'─' * 78}")

    for run_dir in runs:
        # Detect configured tools
        tools = []
        if (run_dir / "run_mosaic.sh").exists():
            tools.append("Mosaic")
        if (run_dir / "run_boltzgen.sh").exists():
            tools.append("BoltzGen")
        if (run_dir / "run_bindcraft.sh").exists():
            tools.append("BindCraft")
        if (run_dir / "run_bindcraft2.sh").exists():
            tools.append("BindCraft 2")
        if (run_dir / "run_pxdesign.sh").exists():
            tools.append("PXDesign")
        if (run_dir / "run_proteina_complexa.sh").exists():
            tools.append("Proteina-Complexa")
        if (run_dir / "run_rfd3.sh").exists():
            tools.append("RFD3")
        if (run_dir / "run_protein_hunter.sh").exists():
            tools.append("Protein-Hunter")
        if (run_dir / "run_rfd4.sh").exists():
            tools.append("RFD4-Proteina")
        if (run_dir / "run_evaluate.sh").exists():
            tools.append("Evaluator")
        if not tools:
            tools.append("(unknown)")

        # Detect status
        statuses = []
        if (run_dir / "mosaic" / "designs.csv").exists():
            statuses.append("Mosaic: done")
        elif "Mosaic" in tools:
            statuses.append("Mosaic: pending")

        bg_outputs = (
            list((run_dir / "boltzgen" / "outputs").glob("*.pdb"))
            if (run_dir / "boltzgen" / "outputs").is_dir()
            else []
        )
        if bg_outputs:
            statuses.append(f"BoltzGen: {len(bg_outputs)} PDBs")
        elif "BoltzGen" in tools:
            statuses.append("BoltzGen: pending")

        bc_outputs = (
            list((run_dir / "bindcraft" / "outputs").glob("*.pdb"))
            if (run_dir / "bindcraft" / "outputs").is_dir()
            else []
        )
        if bc_outputs:
            statuses.append(f"BindCraft: {len(bc_outputs)} PDBs")
        elif "BindCraft" in tools:
            statuses.append("BindCraft: pending")

        # Count accepted designs, not files on disk: BindCraft 2's budget is a
        # quota of accepted designs, and it writes structures for rejected
        # candidates too (2_Refolded/), so a directory count would overstate it.
        bc2_ranked = run_dir / "bindcraft2" / "3_Ranked" / "!_Ranked.csv"
        if bc2_ranked.is_file():
            try:
                accepted = max(0, sum(1 for _ in bc2_ranked.open()) - 1)
            except OSError:
                accepted = 0
            statuses.append(f"BindCraft 2: {accepted} accepted")
        elif "BindCraft 2" in tools:
            statuses.append("BindCraft 2: pending")

        report_html = run_dir / "evaluate" / "evaluate_report" / "report.html"
        if report_html.exists():
            statuses.append("Eval: done")
        elif "Evaluator" in tools:
            statuses.append("Eval: pending")

        tools_str = ",".join(tools)
        if not statuses:
            status_str = "configured"
        elif all("done" in s or "PDBs" in s for s in statuses):
            status_str = f"{GREEN}complete{RESET}"
        else:
            status_str = "; ".join(statuses)

        # Truncate for display
        if len(status_str) > 40:
            status_str = status_str[:37] + "..."

        print(f"  {run_dir.name:<25s}  {tools_str:<30s}  {status_str}")

    print()


# ─── Entry point ──────────────────────────────────────────────────────────────


def main():
    parser = argparse.ArgumentParser(
        description="BinderScout Configurator — setup wizard for protein binder design runs",
    )
    parser.add_argument(
        "--archive",
        metavar="RUN",
        help="Archive a run folder to tar.gz",
    )
    parser.add_argument(
        "--status",
        action="store_true",
        help="Show all runs and their completion state",
    )
    parser.add_argument(
        "--config",
        metavar="JSON",
        help=(
            "Generate a run folder non-interactively from a saved config, skipping all "
            f"prompts. Every wizard run writes one to runs/<name>/{CONFIG_FILENAME} — copy "
            "it, edit it, and replay. Closes the headless gap for cron / scripts / a GUI."
        ),
    )
    parser.add_argument(
        "--run",
        action="store_true",
        help="With --config: run the pipeline immediately after generating the scripts.",
    )
    args = parser.parse_args()

    if args.archive:
        cmd_archive(args.archive)
    elif args.status:
        cmd_status()
    elif args.config:
        cmd_from_config(args.config, run_now=args.run)
    else:
        wizard()


if __name__ == "__main__":
    try:
        main()
    except EOFError:
        # Piped or redirected stdin, or a Ctrl-D at a prompt -- i.e. someone running
        # the wizard from a script or over ssh inside one. "Interrupted." was shared
        # with Ctrl-C and told that user nothing: they did not interrupt anything, and
        # the thing they need to know is that this path has a non-interactive
        # equivalent. Exit code stays 1 either way.
        print(f"\n\n  {YELLOW}No more input.{RESET} The wizard needs an interactive terminal.")
        print(f"  For scripted use see:  {CYAN}{_INVOKE} configure --config <config.json>{RESET}")
        sys.exit(1)
    except KeyboardInterrupt:
        print(f"\n\n  {YELLOW}Interrupted.{RESET} Some files may have been partially written.")
        sys.exit(1)
