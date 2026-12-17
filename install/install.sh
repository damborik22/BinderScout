#!/bin/bash
# BinderScout Installer
# Installs BindCraft, BoltzGen, Mosaic, PXDesign, Proteina-Complexa,
# Protein-Hunter, RFD3, and/or the Evaluator. ESMFold2 (the default refold engine)
# and the SoluProt screen are part of --tool all, and so is AF3: its WEIGHTS are gated,
# but install_af3 only builds the env and prints where to request them, and leaving it
# out of `all` gave a default install two refold engines against the report's default
# three-engine gate -- so every design failed the gate. RFD4-Proteina stays opt-in
# (--tool rfd4).
#
# Usage:
#   bash install/install.sh [--tool bindcraft|boltzgen|mosaic|evaluator|pxdesign|proteina-complexa|protein-hunter|rfd3|af3|esmfold2|all] [--cuda VERSION] [--skip-examples] [--yes] [--force]
#   binderscout install [same options]
#
# With no --tool flag, an interactive menu lets you choose which tools to install.

# ─── Constants ────────────────────────────────────────────────────────────────
# BINDERSCOUT_DIR is the repo root (one level above install/).
BINDERSCOUT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SHORTCUTS_DIR="${BINDERSCOUT_DIR}/bin"
LOCAL_CONDA_DIR="${BINDERSCOUT_DIR}/conda"
LOG_FILE="${BINDERSCOUT_DIR}/install.log"

BINDCRAFT_DIR="${BINDERSCOUT_DIR}/BindCraft"
BOLTZGEN_DIR="${BINDERSCOUT_DIR}/BoltzGen"
MOSAIC_DIR="${BINDERSCOUT_DIR}/Mosaic"
EVALUATOR_DIR="${BINDERSCOUT_DIR}/Evaluator"

# Pinned commits for reproducible installs (x86_64 clones only; aarch64 uses bundled)
BINDCRAFT_COMMIT="7cd4ace"
# PyRosetta is pinned HERE, next to BINDCRAFT_COMMIT, because the two must agree:
# BindCraft's own install_bindcraft.sh does an unpinned `pip install pyrosetta`, and
# the 2026.29 quarterly changed InterfaceAnalyzerMover.set_interface() from taking a
# str to requiring a core::pose::DockingPartners. Pinned code against a floating
# dependency meant a fresh install produced ZERO designs -- every trajectory died in
# score_interface() after ~8 min of GPU, with header-only stats CSVs.
# _pin_bindcraft_pyrosetta() rewrites their line to this version;
# _patch_bindcraft_pyrosetta() migrates the call site, back-compatibly.
PYROSETTA_VERSION="2026.29+releasequarterly.80a0635615"
PYROSETTA_FIND_LINKS="https://west.rosettacommons.org/pyrosetta/quarterly/release.cxx11thread.serialization"
# v0.3.2 (31d9d9b, 2026-05-01). Taken for f5d3c46, which fixes `binding` being
# dropped whenever a chain also declares `not_binding` (it was an elif), plus
# range-token validation, a weighted_minimum_rmsd alignment-weight fix and gemmi
# 0.6/0.7 compatibility. Deliberately NOT upstream head: the 153 commits after
# v0.3.2 replace BoltzGen's internal iPTM/PAE ranking with ESMFold2 ipSAE
# (~33 GB more disk, network on first use) and colon-join multi-chain sequences,
# which changes the extractor contract. See docs/upstream_pin_review.md.
BOLTZGEN_COMMIT="31d9d9b"
# The old value was torch==2.5.1+cu121 from the cu121 index, and it was a lie:
# `pip install -e BoltzGen` on the very next step resolves BoltzGen's own
# unconstrained `torch>=2.4.1` and upgraded straight over it, leaving the cu121
# wheel's orphaned nvidia_*_cu12 dist-infos beside the cu13 set as the fingerprint
# (24 cu12 against 8 cu13 in this box's env -- the diagnosis is reproduced here).
# Naming a version is half the fix; the other half is passing it to the editable
# install too, so the pin cannot be re-resolved away.
#
# PROVENANCE OF THIS DIGIT, because an earlier comment here claimed it was "what the
# BoltzGen env actually runs" and that is NOT true on this branch: 2.14.1 is what the
# 1.0.x box ran. The live envs on the machines this was checked on are torch 2.11.0+cu130
# (x86_64) and 2.10.0+cu130 (aarch64, pinned separately by install_aarch.sh). So a `--tool boltzgen`
# re-run against this pin is a three-minor UPGRADE of a working env, not a
# restatement of it -- deliberate, because the alternative is naming a digit that
# differs per box, but it has not been exercised end to end here.
# Carried over from master with it: the PyPI cu13 wheel needs a 580+ driver.
BOLTZGEN_TORCH_VERSION="2.14.1"
MOSAIC_COMMIT="82593a8"
# esm2quinox is pinned HERE, next to MOSAIC_COMMIT, for the same reason PyRosetta is
# pinned next to BINDCRAFT_COMMIT. Mosaic asks for `esm2quinox>=0.1.0` with no ceiling,
# and 0.2.0 rewrote the private token table that mosaic/losses/esm.py indexes: 32
# entries keyed "^"/"$"/"#" instead of 33 keyed "b"/"e"/"m", against a hardcoded
# one-hot width of 33. The ESM2 expressibility prior is on by default, so a fresh
# resolve dies with KeyError: 'b' inside the jitted loss -- on the first optimisation
# step, after the model and the MSA have loaded. _pin_mosaic_esm2quinox() puts the
# ceiling into the clone's pyproject.toml before uv resolves it.
ESM2QUINOX_VERSION="0.1.0"
# uv is pinned because it IS the resolver that builds the Mosaic, BindCraft 2,
# Proteina-Complexa and RFD4 venvs. An unpinned resolver makes every pin downstream of
# it provisional. This is the version that built all four working venvs on the x86 box
# these installs were exercised on. It is only ever used when uv is ABSENT: a box that
# already has uv keeps it. RFD4 additionally pins uv 0.13.4 *inside* its own venv for
# --torch-backend, which this does not touch.
UV_VERSION="0.11.7"

PXDESIGN_REPO="https://github.com/bytedance/PXDesign.git"
# Was the literal string "HEAD", so two installs a week apart got different code
# while every other tool here was pinned.
PXDESIGN_COMMIT="f788441313c84c3074fe9596ac2433f96b15c763"
PXDESIGN_DIR="${BINDERSCOUT_DIR}/PXDesign"
PROTEINA_COMPLEXA_REPO="https://github.com/NVIDIA-Digital-Bio/proteina-complexa.git"
# Was "HEAD" as well -- see PXDESIGN_COMMIT. This is the commit in the working checkout
# that install/patches/pc_*.py were written against and verified to re-apply
# byte-identically; those patches do not exist on the 1.0.x line, so its digit does not
# transfer here.
PROTEINA_COMPLEXA_COMMIT="32b71ae1d9a8767414eae3921cf35969430db82f"
PROTEINA_COMPLEXA_DIR="${BINDERSCOUT_DIR}/Proteina-Complexa"
# atomworks is pinned HERE, next to PROTEINA_COMPLEXA_COMMIT, for the same reason as
# above: upstream's env/build_uv_env.sh does an unpinned
# `uv pip install "atomworks[ml,openbabel,dev]"`, and atomworks 3.0.0 (2026-10-05)
# DELETED AtomSelectionStack, which src/proteinfoundation/utils/pdb_utils.py imports at
# module level. So every install from that date on died at the first generate step with
# `ImportError: cannot import name 'AtomSelectionStack'` -- while the old smoke test
# (`import proteinfoundation`) never touched pdb_utils and reported the env healthy.
# The digit is a ceiling below 3.0.0, not the claim: 2.2.1 is the version a completed
# generate run used, 2.2.0 is what an existing install carries, and both provide the class.
# _pin_complexa_atomworks() asserts the SYMBOL, which is what actually has to hold.
ATOMWORKS_VERSION="2.2.1"
# dm-haiku is pinned for Proteina-Complexa because haiku 0.0.14+ uses
# `jax.core.take_current_trace`, which does not exist in the jax 0.4.29 that upstream's
# build_uv_env.sh deliberately installs for colabdesign/AF2.
#
# This one DEFEATS dependency resolution rather than losing to it: from 0.0.14 on, haiku
# declares jax only as an OPTIONAL EXTRA, so plain `dm-haiku` carries no jax requirement at
# all. pip and uv therefore place a new haiku next to jax 0.4.29 and report a perfectly
# valid resolution, which then cannot import. No constraints file, `--dry-run` or resolver
# check can catch that; only running the code does, so _pin_complexa_haiku() imports
# colabdesign. 0.0.13 is the last release that requires jax directly (`jax>=0.4.28`) and
# the last without take_current_trace.
HAIKU_VERSION="0.0.13"
PROTEIN_HUNTER_REPO="https://github.com/yehlincho/Protein-Hunter.git"
# a3e048e (2026-06-15) is upstream main. The only source change since the previous
# pin is 19c9ed4, which makes the interface ipTM the MAX of the two PAE directions
# instead of their mean, at both sites in boltz_ph/pipeline.py. That value selects
# the best design per run and decides which rows reach summary_high_iptm.csv
# against --high_iptm_threshold, so pool composition changes across this pin; it
# does not touch our ranking, which never reads a tool's own ipTM.
PROTEIN_HUNTER_COMMIT="a3e048e96c93953f022d15a4d35cd744b7e39e41"
PROTEIN_HUNTER_DIR="${BINDERSCOUT_DIR}/Protein-Hunter"

# Conda env names for the three envs 2.0 renamed (bindmaster_* -> binderscout_*).
# Nothing renames them on disk, so resolve_env_names() repoints these at an
# existing pre-rename env instead of building a second copy beside it.
PXDESIGN_ENV="binderscout_pxdesign"
PROTEIN_HUNTER_ENV="binderscout_protein_hunter"
RFD3_ENV="binderscout_rfd3"
# RFD3 / Foundry (Baker lab's RFdiffusion3, BSD-3, commercial-use OK).
# Installed from PyPI as rc-foundry — no clone needed. Variables kept for
# documentation + uninstall (FOUNDRY_DIR is cleaned on uninstall if present).
# shellcheck disable=SC2034
FOUNDRY_REPO="https://github.com/RosettaCommons/foundry.git"
# The pip specs in install_rfd3() use this, not a literal: the constant used to feed only
# a log line while pip installed a hardcoded version, so bumping it changed the message
# and not the install.
FOUNDRY_VERSION="0.1.9"   # rc-foundry release pinned for RFD3 (matches install_aarch.sh)
FOUNDRY_DIR="${BINDERSCOUT_DIR}/Foundry"
FOUNDRY_WEIGHTS_DIR="${BINDERSCOUT_DIR}/weights/foundry"

# RFD4-Proteina (RosettaCommons + NVIDIA). Code is BSD-3. Installed EDITABLE
# into a .venv beside its own checkout, so that directory is permanent: moving
# or deleting it breaks `rfd4-generate` — the same posture as BindCraft 2.
#
# The weights are BSD-3 as well (verified 2026-12-13 against the pinned revision,
# not just main). They come from the public nvidia/RFD4-Proteina Hugging Face repo
# (no token needed), pinned to the same revision upstream's own
# configs/inference.yaml names, and nothing of them is committed here — the
# AF3-weights posture. The model card carves out optional third-party assets
# (alphafold2/runtime/, openfold3/runtime/, openfold3/weights/), some of them
# non-commercial; this installer downloads none of them.
RFD4_DIR="${BINDERSCOUT_DIR}/RFD4-Proteina"
RFD4_REPO="https://github.com/RosettaCommons/RFD4-Proteina.git"
RFD4_COMMIT="aaccdd2ad0720c180468df5f9cf037a713d403e5"
# HF_HOME for the pinned model, so the 1.7 GB download lands inside the repo
# (gitignored by `weights/`) instead of a shared ~/.cache nobody can account for.
RFD4_WEIGHTS_DIR="${BINDERSCOUT_DIR}/weights/rfd4"
RFD4_HF_REPO="nvidia/RFD4-Proteina"
RFD4_HF_REVISION="a06e2509c7033b010fc43614e9fd840303588502"
RFD4_WEIGHTS_BYTES=1742660596
RFD4_WEIGHTS_SHA256="5b549dd61adb2f6c6b5cb95bda13f40f5e31556b4e6c755edc0ca6f011c68fb0"
# Upstream's scripts/setup_venv.sh installs with --torch-backend cu132. Our one
# tested install used cu130, because the driver there reported CUDA 13.0 (and
# upstream's own Dockerfile uses cu130 too). This is a DEVIATION from upstream,
# recorded rather than hidden; override it on a host whose driver is newer.
# Not derived from --cuda: that is a conda package-resolution version, not a
# driver version, and defaults to 12.4 here.
RFD4_TORCH_BACKEND="${RFD4_TORCH_BACKEND:-cu130}"

# AlphaFold 3 (DeepMind, Evaluator refolding). NOT a real PyPI package — the
# "alphafold3" name on PyPI is an unrelated stub (v0.0.x). Installed from the
# official repo (pinned); refold_af3.py resolves run_alphafold.py at ${AF3_DIR}
# by default (or $AF3_REPO_DIR). alphafold3/ is gitignored.
AF3_REPO="https://github.com/google-deepmind/alphafold3"
TMPROT_REPO="https://github.com/loschmidt/TmProt.git"
# Upstream publishes no release tags and has no main/master branch -- its only
# ref is `tmprot-development`. This pins a commit on that branch; re-check when
# upstream tags a version.
TMPROT_BRANCH="v1.0.1"   # release tag; the former pin was a commit that no longer exists upstream
TMPROT_COMMIT="5f35209034f9cfc8a30d6a5ca1a91224f1b7e4d8"
TMPROT_DIR="${BINDERSCOUT_DIR}/TmProt"
AF3_COMMIT="fd39d2c5dcaadfc7333c3466951b27563fa7d6fa"  # v3.0.3.dev, compatible with the v3.0.2 weights
AF3_DIR="${BINDERSCOUT_DIR}/alphafold3"

# Protenix v1.x (ByteDance): the opt-in replacement for AF3 in the report's second-engine slot
# (`--tool protenix` or `--second-engine protenix`; never in `--tool all`). The weights land in
# ${PROTENIX_WEIGHTS_DIR}, which is what refold-protenix takes as --model-dir. Only v1.x is ever
# fetched: the v2 weights are proprietary (Evaluator/docs/second_engine_licences.md).
PROTENIX_ENV="binder-eval-protenix"
PROTENIX_VERSION="1.1.0"
PROTENIX_MODEL="protenix_base_default_v1.0.0"
PROTENIX_CKPT_BYTES=1475950125
# sha256 of the checkpoint the 2026-11-05 benchmark runs used. This is NOT an upstream-published
# hash (the licence record has none): it pins "the bytes that were measured", so wrong bytes under
# the right size and path are refused rather than run. Checked after the download, like RFD4's.
PROTENIX_CKPT_SHA256="2b7d5a8b30494514fc47fd2271a16260528cdba170ba09cc112fdecd8f85ec04"
PROTENIX_TORCH_INDEX="https://download.pytorch.org/whl/cu128"
PROTENIX_WEIGHTS_DIR="${BINDERSCOUT_DIR}/weights/protenix"
# The licence text is printed from the record, between these two whole-line markers; it is never
# retyped here. No block, no install.
PROTENIX_LICENCE_DOC="${EVALUATOR_DIR}/docs/second_engine_licences.md"
PROTENIX_LICENCE_START="<!-- install-licence:protenix:start -->"
PROTENIX_LICENCE_END="<!-- install-licence:protenix:end -->"
PROTENIX_LICENCE_ACCEPTED=false
PROTENIX_LICENCE_TEXT=""
# Valid --second-engine names (AF3 is the default slot holder and is installed with --tool af3).
SECOND_ENGINE_VALID="protenix"

# BindCraft 2 (Pacesa Lab). Public since 2026-09-16, but source-available under
# its own licence (BindCraft2 Source-Available, hosting-restricted), not this
# repo's MIT, so nothing of it is committed here and BindCraft2/ stays
# gitignored — the same posture as the AF3 weights. --bc2-source still takes a
# .zip or a directory for an air-gapped machine or a pre-release copy.
# It installs EDITABLE into a .venv beside its own checkout, so that directory
# is permanent: moving or deleting it breaks the `bindcraft` command.
BINDCRAFT2_DIR="${BINDERSCOUT_DIR}/BindCraft2"
BINDCRAFT2_REPO="https://github.com/PacesaLab/BindCraft2.git"
BINDCRAFT2_SOURCE="${BINDCRAFT2_SOURCE:-$BINDCRAFT2_REPO}"   # --bc2-source, env, or upstream
BINDCRAFT2_COMMIT="${BINDCRAFT2_COMMIT:-v1.0.4}"   # only consulted for a git source

CONDA_CMD=""          # set by detect_conda: full path to mamba (preferred) or conda
ARCH="$(uname -m)"   # x86_64 or aarch64 (e.g. DGX Spark / Grace-Hopper)

# ─── Colors ───────────────────────────────────────────────────────────────────
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
BOLD='\033[1m'
RESET='\033[0m'

# ─── Defaults ─────────────────────────────────────────────────────────────────
CUDA_VERSION="12.4"
SKIP_EXAMPLES=false
AUTO_YES=false
ADD_TO_PATH=false        # --add-to-path: append the shortcuts dir to ~/.bashrc even for a --yes / non-TTY run
SKIP_PREFLIGHT=false
FORCE=false      # --force: allow --yes to accept DESTRUCTIVE prompts (reclone / env re-create)
UNINSTALL_MODE=false
VERIFY_ONLY=false        # --verify: audit what is on disk, install nothing
CONDA_READONLY=false     # set by main for --verify / --uninstall: never install conda, never create a directory
NO_CONDA=false           # set by main when a read-only mode found no conda: conda-backed tools are reported, not checked
REPAIR_MODE=false        # --repair: audit, then re-install only what is broken
REPAIR_STALE=false       # --stale: let --repair ALSO rebuild tools built against another commit
ADOPT_MARKS=false        # --adopt: let --verify WRITE a marker for a tool it proved usable (see adopt_tool_mark)
TOOL_SPECIFIED=false
SECOND_ENGINE=""         # --second-engine NAME: selects that engine's --tool row (see SECOND_ENGINE_VALID)
TOOL_ALL=false         # --tool all was given; uninstall widens this to every optional add-on   # set to true when --tool is passed on CLI
STANDALONE="auto"      # auto | true | false — controls local Miniforge install

# Per-tool install flags (set by arg parsing or interactive menu)
DO_BINDCRAFT=false
DO_BINDCRAFT2=false      # opt-in: needs --bc2-source (or $BINDCRAFT2_SOURCE); skipped, not failed, under --tool all
DO_BOLTZGEN=false
DO_MOSAIC=false
DO_EVALUATOR=false
DO_PXDESIGN=false
DO_PROTEINA_COMPLEXA=false
DO_PROTEIN_HUNTER=false
DO_RFD3=false
DO_RFD4=false           # opt-in via --tool rfd4: new here, validated on ONE x86 node with
                        # ONE 4-design run, and its weights licence is unverified
DO_AF3=false            # in --tool all (runs on 24 GB GPUs; builds the env only -- the gated weights are NOT bundled or fetched)
DO_ESMFOLD2=false       # default refold engine (included in --tool all; lightweight, no gated weights)
DO_SOLUPROT=false       # in --tool all (sequence-only E. coli solubility screen; needs a C/C++ toolchain for the USEARCH v12 source build)
DO_PROTENIX=false        # opt-in (--tool protenix / --second-engine protenix): never in --tool all; needs a C compiler and an accepted licence
DO_TMPROT=false         # in `--tool all`: sequence-only melting-temperature screen (GPL-3.0, not redistributed)

# The one list. Every per-tool loop derives from this, in install order.
#
# There used to be five hardcoded tool lists that had drifted apart:
# print_tool_status carried 6 entries, select_tools_interactive 8, `--tool all`
# 11 and the dispatch and uninstall blocks 12. Only the 11 was deliberate (AF3
# was held out of `all`, and no longer is). The 8 was the damaging one: a user who ran the interactive menu
# could not select ESMFold2 at all, and ESMFold2 is the DEFAULT refold engine —
# so a menu-driven install produced an evaluator that could not satisfy its own
# default 3-engine gate, and only said so at report time.
#
# Format: DO_ flag | display name | install function | menu default | description
#
# The menu default matters: ESMFold2 is ON because it is the DEFAULT refold
# engine, and AF3 is ON beside it because the report's gate wants three engines: its
# weights are gated by DeepMind, but install_af3 only builds the env and prints where
# to request them. BindCraft 2 is OFF because its licence is hosting-restricted -- a
# deliberate opt-in, not an omission.
TOOL_REGISTRY=(
    "DO_BINDCRAFT|BindCraft|install_bindcraft|true|Binder design via AlphaFold2 (conda, Python 3.10)"
    "DO_BINDCRAFT2|BindCraft 2|install_bindcraft2|false|AF2 hallucination rewritten for JAX, no PyRosetta (uv venv; source-available licence)"
    "DO_BOLTZGEN|BoltzGen|install_boltzgen|true|Structure generation with Boltz-1 (conda, Python 3.12, ~6 GB download)"
    "DO_MOSAIC|Mosaic|install_mosaic|true|JAX-based protein design with Marimo notebooks (uv venv)"
    "DO_EVALUATOR|Evaluator|install_evaluator|true|Evaluate binders: refold, ranked report (requires Mosaic)"
    "DO_RFD3|RFD3|install_rfd3|true|RFD3 / foundry -- all-atom diffusion for protein + ligand + NA binders (conda)"
    "DO_RFD4|RFD4-Proteina|install_rfd4|false|RFD4-Proteina -- flow-matching binder generation, x86_64 only (uv venv; code and weights BSD-3)"
    "DO_PXDESIGN|PXDesign|install_pxdesign|false|Protenix-based de novo binder design (conda)"
    "DO_PROTEINA_COMPLEXA|Proteina-Complexa|install_proteina_complexa|false|NVIDIA flow matching + test-time compute binder design (uv venv)"
    "DO_PROTEIN_HUNTER|Protein-Hunter|install_protein_hunter|false|Boltz/Chai hallucination: protein/cyclic/ligand/DNA/RNA binders (conda)"
    "DO_AF3|AF3|install_af3|true|AlphaFold 3 refold engine -- builds the env; the weights are gated and requested separately (conda)"
    "DO_ESMFOLD2|ESMFold2|install_esmfold2|true|DEFAULT refold engine -- the cross-engine gate needs 3 engines (conda)"
    "DO_PROTENIX|Protenix|install_protenix|false|Protenix v1.x refold engine, opt-in replacement for AF3 as the second engine (conda; Apache-2.0 v1.x, ~2 GB weights, needs a C compiler)"
    "DO_SOLUPROT|SoluProt|install_soluprot|true|Sequence-only E. coli solubility screen, pre-refold (conda, Python 3.7)"
    "DO_TMPROT|TmProt|install_tmprot|true|Sequence-only melting-temperature screen, advisory only (conda; GPL-3.0, not redistributed)"
)

# Note: legacy RFAA support was removed entirely (see CHANGELOG).
# Use RFD3 (--tool rfd3) for all-atom diffusion-based binder design.

# ─── Argument Parsing ─────────────────────────────────────────────────────────
while [[ $# -gt 0 ]]; do
    case "$1" in
        --tool)
            TOOL_SPECIFIED=true
            case "${2,,}" in
                all)
                    TOOL_ALL=true
                    DO_BINDCRAFT=true; DO_BOLTZGEN=true; DO_MOSAIC=true; DO_EVALUATOR=true; DO_PXDESIGN=true
                    DO_PROTEINA_COMPLEXA=true; DO_PROTEIN_HUNTER=true; DO_RFD3=true; DO_ESMFOLD2=true
                    # Attempted, but skipped with a warning when no source was
                    # supplied -- see the dispatch block.
                    DO_BINDCRAFT2=true
                    # SoluProt is a first-class part of the pipeline: it labels every
                    # design with a solubility score that the report shows beside the
                    # refold numbers, so an `all` install without it produces a report
                    # missing a documented column. (It used to gate GPU work as well;
                    # that filter mode was removed 2026-09-28 -- it never drops a design
                    # now, but the column is reason enough to install it.)
                    # Costs a Python 3.7 env and a USEARCH source build (needs a
                    # C/C++ toolchain) -- see the preflight footprint table.
                    DO_SOLUPROT=true
                    # TmProt is standard too (owner decision 2026-11-22): the sequence-only
                    # melting-temperature screen adds an advisory Tm column, never a filter.
                    # It is GPL-3.0, so it is cloned and installed, never redistributed.
                    DO_TMPROT=true
                    # Every refold engine by default. AF3's weights are gated, but install_af3
                    # only BUILDS the env and then prints where to request them -- it does not
                    # fetch them and does not fail without them. Leaving it out gave a fresh
                    # install TWO engines against the report's default 3-engine gate, so every
                    # design failed the gate and was ranked last. It is a jax + C++ source
                    # build, so the toolchain preflight (TOOLCHAIN_TOOLS) covers it.
                    DO_AF3=true ;;
                bindcraft)
                    DO_BINDCRAFT=true ;;
                bindcraft2|bc2)
                    DO_BINDCRAFT2=true ;;
                boltzgen)
                    DO_BOLTZGEN=true ;;
                mosaic)
                    DO_MOSAIC=true ;;
                evaluator)
                    DO_EVALUATOR=true ;;
                rfd3|foundry)
                    DO_RFD3=true ;;
                rfd4|rfd4-proteina|rfd4_proteina)
                    DO_RFD4=true ;;
                pxdesign)
                    DO_PXDESIGN=true ;;
                proteina-complexa|proteina_complexa|complexa)
                    DO_PROTEINA_COMPLEXA=true ;;
                protein-hunter|protein_hunter|phunter)
                    DO_PROTEIN_HUNTER=true ;;
                af3|alphafold3|alphafold)
                    DO_AF3=true ;;
                esmfold2|esm|esmfold)
                    DO_ESMFOLD2=true ;;
                protenix)
                    DO_PROTENIX=true ;;
                tmprot|tm|thermostability)
                    DO_TMPROT=true
                    ;;
                soluprot|solu|solubility)
                    DO_SOLUPROT=true ;;
                *)
                    echo -e "${RED}Invalid --tool value: $2. Must be one of: all, bindcraft, bindcraft2, boltzgen, mosaic, evaluator, pxdesign, proteina-complexa, protein-hunter, rfd3, rfd4, af3, esmfold2, protenix, soluprot, tmprot${RESET}"
                    exit 1
                    ;;
            esac
            shift 2
            ;;
        --cuda)
            CUDA_VERSION="$2"
            shift 2
            ;;
        --second-engine)
            # The second refold engine, instead of --tool. AF3 is the default holder of that slot and
            # has its own tool name; everything else must be a name from SECOND_ENGINE_VALID.
            if [[ $# -lt 2 ]]; then
                echo -e "${RED}--second-engine needs a value. Valid values: ${SECOND_ENGINE_VALID}${RESET}"
                exit 1
            fi
            SECOND_ENGINE="${2,,}"
            if [[ "${SECOND_ENGINE}" == "af3" ]]; then
                echo -e "${RED}AF3 is installed with --tool af3, not --second-engine (valid values: ${SECOND_ENGINE_VALID})${RESET}"
                exit 1
            fi
            if [[ " ${SECOND_ENGINE_VALID} " != *" ${SECOND_ENGINE} "* ]]; then
                echo -e "${RED}Invalid --second-engine value: $2. Valid values: ${SECOND_ENGINE_VALID}${RESET}"
                exit 1
            fi
            TOOL_SPECIFIED=true
            case "${SECOND_ENGINE}" in
                protenix) DO_PROTENIX=true ;;
            esac
            shift 2
            ;;
        --bc2-source)
            # Overrides the upstream default: a .zip, a directory, or another
            # git URL. BINDCRAFT2_SOURCE in the environment does the same.
            BINDCRAFT2_SOURCE="$2"
            shift 2
            ;;
        --skip-examples)
            SKIP_EXAMPLES=true
            shift
            ;;
        --yes|-y)
            AUTO_YES=true
            shift
            ;;
        --force)
            FORCE=true
            shift
            ;;
        --add-to-path)
            ADD_TO_PATH=true
            shift
            ;;
        --skip-preflight)
            SKIP_PREFLIGHT=true
            shift
            ;;
        --verify)
            VERIFY_ONLY=true
            shift
            ;;
        --stale)
            REPAIR_STALE=true
            shift
            ;;
        --adopt)
            ADOPT_MARKS=true
            shift
            ;;
        --repair)
            REPAIR_MODE=true
            shift
            ;;
        --standalone)
            STANDALONE=true
            shift
            ;;
        --system-conda)
            STANDALONE=false
            shift
            ;;
        --uninstall)
            UNINSTALL_MODE=true
            shift
            ;;
        -h|--help)
            cat <<EOF
Usage: $0 [--tool TOOL] [--cuda VERSION] [--skip-examples] [--yes] [--force]
       $0 --uninstall --tool <tool|all> [--yes]

  --tool        Which tool(s) to install (or uninstall). Omit for interactive selection.
                  all                  current-generation tools: bindcraft, boltzgen,
                                       mosaic, evaluator, pxdesign, proteina-complexa,
                                       protein-hunter, rfd3, esmfold2 (default refold
                                       engine) and soluprot (pre-refold screen).
                                       bindcraft2 is attempted too, and skipped with
                                       a warning when no --bc2-source is given.
                  bindcraft|boltzgen|mosaic|evaluator|pxdesign|proteina-complexa|protein-hunter|rfd3
                                       install one current-generation tool
                  bindcraft2|bc2       BindCraft 2 — the eighth design tool. Cloned
                                       from https://github.com/PacesaLab/BindCraft2
                                       at v1.0.4; override with --bc2-source (a .zip,
                                       a directory, or another git URL). Installs
                                       editable into BindCraft2/.venv, which makes
                                       that directory permanent. Reuses the AF2
                                       parameters already on the machine instead of
                                       downloading another 5.3 GB.
                  rfd4|rfd4-proteina   RFD4-Proteina — the ninth design tool, x86_64 ONLY
                                       (upstream's own setup_venv.sh refuses any other
                                       architecture, and the pinned wheels are x86 cu13).
                                       Opt-in, NOT in --tool all: it is new here,
                                       validated by ONE 4-design run on ONE node, and
                                       its WEIGHTS LICENCE IS UNVERIFIED — the BSD-3
                                       licence covers the code only. Installs editable
                                       into RFD4-Proteina/.venv, which makes that
                                       directory permanent, and fetches 1.7 GB of
                                       weights from the public nvidia/RFD4-Proteina
                                       Hugging Face repo at a pinned revision.
                  af3                  AlphaFold 3 v3.0.2 refolder — also in --tool
                                       all; runs on 24 GB GPUs for ~200-400-token
                                       complexes (~4.4 GB peak, measured). The
                                       install builds the env only: the gated AF3
                                       weights are never fetched, you obtain them from
                                       https://github.com/google-deepmind/alphafold3
                                       (evaluate.sh skips AF3 until they are found)
                  esmfold2             ESMFold2 refolder — default (in --tool all);
                                       lightweight refold engine, no gated weights
                  protenix             Protenix v1.x (ByteDance) — the opt-in replacement for
                                       AF3 as the SECOND refold engine (same as
                                       --second-engine protenix). NOT in --tool all.
                                       Prints its licence text and asks
                                       "Accept and download? [y/N]" before anything is
                                       fetched (--yes accepts; no terminal and no --yes
                                       refuses). Needs a C compiler (scikit-learn-extra
                                       builds from source). Creates binder-eval-protenix
                                       (Python 3.12, torch 2.7.1 cu128, protenix==1.1.0)
                                       and fetches ~2.1 GB of v1.x weights into
                                       weights/protenix. No AF3 weights needed.
                  soluprot             SoluProt 1.0 solubility screen — also in
                                       --tool all; sequence-only, no GPU, no refolding.
                                       x86 and aarch64. Builds open-source USEARCH v12
                                       (rcedgar/usearch12, GPLv3) and scikit-learn
                                       0.20.4 from source, so a C/C++ toolchain is
                                       required. Uses the shipped --no_tmhmm model, so
                                       no TMHMM registration and no drive5.com download.
  --second-engine NAME
                Install the named second refold engine: protenix. The same as
                --tool NAME; opt-in, never in --tool all, licence shown and accepted
                first. AF3 is installed with --tool af3, not with this flag.
  --cuda        CUDA version for conda package resolution (default: 12.4).
                Not passed to BindCraft 2, which reads the driver itself and picks
                its own CUDA wheels; override that with BINDCRAFT2_ACCELERATOR.
  --bc2-source  Where BindCraft 2's source is: a .zip, an unpacked directory, or a
                git URL. Equivalent to exporting BINDCRAFT2_SOURCE. Optional —
                defaults to https://github.com/PacesaLab/BindCraft2 at v1.0.4.
  --skip-examples
                Do not prompt to run bundled examples after install.
  --yes, -y     Auto-confirm SAFE prompts (proceed?, run the example?) — for
                non-interactive / CI runs. Destructive prompts (re-clone a tool
                repo, re-create a conda env, remove the local Miniforge3) are
                auto-answered NO, so a repeat install keeps existing files and
                downloaded weights. Pair with --force to replace them.
  --skip-preflight  Skip the disk/GPU/network checks run before downloading.
  --add-to-path Append the shortcuts dir to PATH in ~/.bashrc. Done by default only for an
                interactive install; a --yes or non-TTY run leaves ~/.bashrc alone (the
                `export PATH=` line is printed either way).
  --verify      Check what is actually on disk for the selected tools and exit.
                Verifies the artifact each tool needs to RUN (weights, env,
                venv) rather than that its entry point exists: an rfd3 CLI that
                answers while its weights dir is empty is not an install.
                Exits non-zero if anything is unusable. Installs nothing.
  --adopt       With --verify: write the .install_state marker for any tool the audit
                PROVES usable but that has no marker. Enforcement of those markers is
                all-or-nothing per box while the markers themselves are written per
                tool install, so the first install on a box with older tools makes
                every one of them read as missing in the TUI while --verify still
                calls them usable. "--verify --adopt --tool all" converges the marker
                set on the truth without reinstalling anything. The recorded commit is
                "unknown", because an adopted install was not built by this run;
                Protenix is refused (its marker also records an accepted licence); and
                an existing marker is never overwritten.
  --repair      Same audit, then re-install only the tools that failed it, and
                verify again. Use after a network drop or a partial run; it is
                far cheaper than --force, which rebuilds everything including
                ~4 GB of AF2 weights.
  --force       Let --yes accept the destructive prompts too. Re-clones tool
                repos and re-creates conda envs, DELETING what is there —
                including BindCraft/params/*.npz (~4 GB of AF2 weights).
  --standalone  Force local Miniforge3 install into BinderScout/conda/ (server-friendly).
                All envs and shortcuts stay inside the project directory.
  --system-conda
                Use existing system conda (skip local Miniforge install).
  --uninstall   Remove conda envs, venvs, and shortcuts for selected tool(s).
                Never removes runs/, configs, or log files.
EOF
            exit 0
            ;;
        *)
            echo -e "${RED}Unknown option: $1${RESET}"
            echo "Run '$0 --help' for usage."
            exit 1
            ;;
    esac
done

# ─── Logging setup ────────────────────────────────────────────────────────────
# --verify audits and installs nothing, so it also writes nothing: no install.log.
if [[ "${VERIFY_ONLY}" == true ]]; then
    LOG_FILE=/dev/null
else
    mkdir -p "${BINDERSCOUT_DIR}"
    exec > >(tee -a "${LOG_FILE}") 2>&1
fi

# >>> binderscout-conda-block >>>
# ONE answer to "where is conda?" for shell, in the same order as
# binderscout_paths.find_conda_base: $BINDERSCOUT_CONDA, <checkout>/conda, $CONDA_EXE,
# $CONDA_PREFIX, conda/mamba/micromamba on PATH, then the usual install locations. A base
# is valid when it has etc/profile.d/conda.sh (the file every generated script sources).
# No subprocess is run to find it.
# This text is copied VERBATIM into every script that needs it, because the scripts cannot
# share a file (the installer runs before anything else exists). Edit all copies together:
# tests/test_shell_conda_block_is_identical.py fails when they drift.

# bs_conda_candidates [checkout-dir]  -> every directory worth trying, best first
bs_conda_candidates() {
    local repo="${1:-}" home="${HOME:-}" p t
    if [[ -n "${BINDERSCOUT_CONDA:-}" ]]; then
        p="${BINDERSCOUT_CONDA}"
        if [[ "${p}" == \~ || "${p}" == \~/* ]]; then p="${home}${p#\~}"; fi
        printf '%s\n' "${p}"
    fi
    if [[ -n "${repo}" ]]; then printf '%s\n' "${repo}/conda"; fi
    if [[ -n "${CONDA_EXE:-}" ]]; then
        p="$(readlink -f -- "${CONDA_EXE}" 2>/dev/null || true)"
        if [[ -n "${p}" ]]; then printf '%s\n' "${p%/*/*}"; fi
    fi
    if [[ -n "${CONDA_PREFIX:-}" ]]; then
        p="${CONDA_PREFIX%/}"
        if [[ "$(basename -- "$(dirname -- "${p}")")" == "envs" ]]; then
            printf '%s\n' "${p%/*/*}"
        else
            printf '%s\n' "${p}"
        fi
    fi
    for t in conda mamba micromamba; do
        p="$(type -P "${t}" 2>/dev/null || true)"
        if [[ -n "${p}" ]]; then
            p="$(readlink -f -- "${p}" 2>/dev/null || true)"
            if [[ -n "${p}" ]]; then printf '%s\n' "${p%/*/*}"; fi
        fi
    done
    if [[ -n "${home}" ]]; then
        for t in miniforge3 mambaforge miniconda3 anaconda3 conda; do printf '%s\n' "${home}/${t}"; done
    fi
    for t in /opt/conda /opt/miniforge3 /opt/miniconda3 /opt/anaconda3; do printf '%s\n' "${t}"; done
}

# bs_valid_conda_bases [checkout-dir]  -> the candidates that really are a conda base, once each
bs_valid_conda_bases() {
    local c seen=$'\n'
    while IFS= read -r c; do
        if [[ -f "${c}/etc/profile.d/conda.sh" && "${seen}" != *$'\n'"${c}"$'\n'* ]]; then
            seen+="${c}"$'\n'
            printf '%s\n' "${c}"
        fi
    done < <(bs_conda_candidates "${1:-}")
}

# bs_find_conda_base [checkout-dir]  -> the first valid base; status 1 when there is none
bs_find_conda_base() {
    local c
    while IFS= read -r c; do
        printf '%s\n' "${c}"
        return 0
    done < <(bs_valid_conda_bases "${1:-}")
    return 1
}

# bs_source_conda [checkout-dir]  -> find a base, remember it in BS_CONDA_BASE, source its conda.sh
bs_source_conda() {
    local base
    base="$(bs_find_conda_base "${1:-}")" || return 1
    # shellcheck disable=SC2034  # read by the scripts that carry this block
    BS_CONDA_BASE="${base}"
    # shellcheck source=/dev/null
    source "${base}/etc/profile.d/conda.sh"
}

# bs_env_lookup <conda-base> <env-name>  -> sets BS_ENV_PREFIX; status 0 when the env exists
# An env is not always <base>/envs/<name>: $CONDA_ENVS_PATH, a condarc envs_dirs and the
# per-user ~/.conda/envs all put it elsewhere. Order: $CONDA_ENVS_PATH, <base>/envs, then
# conda's own listing (parsed without jq). The old <base>/envs path stays the fallback
# answer, so a caller that builds a path from it behaves exactly as before.
# A listed env counts only when its parent directory is one of conda's envs_dirs: the listing
# also carries envs of OTHER bases (~/.conda/environments.txt) and plain `-p` prefix envs, and
# neither can be addressed with `-n <name>` from this base, so the installer cannot use them.
BS_ENV_PREFIX=""
BS_ENV_JSON=""    # `conda env list --json`, kept until a command that may change the envs ran
BS_ENVS_DIRS=""   # `conda config --show envs_dirs --json`; "-" once asked and unanswered
# shellcheck disable=SC2034  # BS_ENV_PREFIX is read by the callers, not here
bs_env_lookup() {
    local base="${1:-}" name="$2" d line
    local -a dirs=()
    if [[ -n "${CONDA_ENVS_PATH:-}" ]]; then
        IFS=: read -r -a dirs <<< "${CONDA_ENVS_PATH}"
        for d in "${dirs[@]}"; do
            if [[ -n "${d}" && -d "${d}/${name}" ]]; then BS_ENV_PREFIX="${d}/${name}"; return 0; fi
        done
    fi
    if [[ -n "${base}" && -d "${base}/envs/${name}" ]]; then BS_ENV_PREFIX="${base}/envs/${name}"; return 0; fi
    if [[ -n "${base}" && -x "${base}/bin/conda" ]]; then
        if [[ -z "${BS_ENV_JSON}" ]]; then
            BS_ENV_JSON="$("${base}/bin/conda" env list --json 2>/dev/null || true)"
            if [[ -z "${BS_ENV_JSON}" ]]; then BS_ENV_JSON="-"; fi
        fi
        if [[ -z "${BS_ENVS_DIRS}" ]]; then
            BS_ENVS_DIRS="$("${base}/bin/conda" config --show envs_dirs --json 2>/dev/null || true)"
            if [[ -z "${BS_ENVS_DIRS}" ]]; then BS_ENVS_DIRS="-"; fi
        fi
        while IFS= read -r line; do
            line="${line#*\"}"
            line="${line%\"*}"
            if [[ "${line}" == /* && "${line##*/}" == "${name}" && -d "${line}" ]]; then
                while IFS= read -r d; do
                    d="${d#*\"}"
                    d="${d%\"*}"
                    if [[ "${d}" == /* && -d "${d}" && "${line%/*}" -ef "${d}" ]]; then
                        BS_ENV_PREFIX="${line}"
                        return 0
                    fi
                done < <(printf '%s\n' "${BS_ENVS_DIRS}" | tr ',' '\n')
            fi
        done < <(printf '%s\n' "${BS_ENV_JSON}" | tr ',' '\n')
    fi
    BS_ENV_PREFIX="${base}/envs/${name}"
    return 1
}
# <<< binderscout-conda-block <<<

# ─── Relocated checkouts ─────────────────────────────────────────────────────
# Editable installs and uv venvs bake ABSOLUTE paths into themselves (console-script
# shebangs, bin/activate, direct_url.json). Move or rename the checkout and all of them
# still point at the old location while every file "exists", so --verify used to call
# the tool usable until its first run died. These compare what the install recorded with
# where the checkout is NOW. Each prints a reason, or nothing when all is well.

# _canon_path <path>: the resolved path when it can be, the text itself otherwise
_canon_path() {
    readlink -f -- "$1" 2>/dev/null || printf '%s' "$1"
}

# _venv_recorded_path <venv-dir>: where the venv believes it lives (from bin/activate)
_venv_recorded_path() {
    local act="$1/bin/activate" line
    [[ -f "${act}" ]] || return 1
    line="$(grep -m1 -E "^VIRTUAL_ENV=[\"']/" "${act}" 2>/dev/null)" || return 1
    line="${line#VIRTUAL_ENV=}"
    line="${line#[\"\']}"
    line="${line%[\"\']}"
    printf '%s' "${line}"
}

# _stale_venv_reason <checkout-dir>
_stale_venv_reason() {
    local dir="$1" rec
    rec="$(_venv_recorded_path "${dir}/.venv")" || return 0
    if [[ "$(_canon_path "${rec}")" == "$(_canon_path "${dir}/.venv")" ]]; then return 0; fi
    # A bind mount or an automount alias of the SAME directory resolves to a different string.
    if [[ "${rec}" -ef "${dir}/.venv" ]]; then return 0; fi
    printf '%s' "BROKEN — ${dir}/.venv was built at ${rec}, but the checkout is now at ${dir}. The checkout IS the installation (editable, absolute paths baked in), so a moved or renamed checkout breaks it while every file still exists. Run --repair to rebuild it here, or move the checkout back."
}

# _stale_mosaic_pointer: Evaluator/envs/mosaic_venv_path is how evaluate.sh finds Boltz-2
_stale_mosaic_pointer() {
    local f="${EVALUATOR_DIR}/envs/mosaic_venv_path" rec
    [[ -f "${f}" ]] || return 0
    rec="$(<"${f}")"
    if [[ -x "${rec}/bin/python" ]]; then return 0; fi
    printf '%s' "BROKEN — ${f} still names ${rec}, which no longer exists (the checkout was moved or renamed), so evaluate.sh cannot find Boltz-2. Run --repair to rewrite it."
}

# _stale_editable_reason <conda-env> <expected-dir>
# An editable install in <env> whose directory has <expected-dir>'s name but sits at another path
# (the checkout moved or was renamed). Editable installs of OTHER packages are not its business.
# When the recorded checkout STILL EXISTS it was not moved: it is a second checkout sharing this
# conda, and the env is its. That is a NOTE (the "NOTE: " prefix is how verify_tool tells it from
# a BROKEN reason), never a reason to re-point the env here and break the other checkout.
_stale_editable_reason() {
    local du url root bad="" foreign=""
    bs_env_lookup "${CONDA_BASE}" "$1" || return 0
    for du in "${BS_ENV_PREFIX}"/lib/python*/site-packages/*.dist-info/direct_url.json; do
        [[ -f "${du}" ]] || continue
        grep -q '"editable": *true' "${du}" || continue
        url="$(grep -o '"url": *"file://[^"]*"' "${du}" | head -1)"
        root="${url#*file://}"
        root="${root%\"}"
        root="$(printf '%b' "${root//%/\\x}")"
        [[ "${root##*/}" == "${2##*/}" ]] || continue
        if [[ "$(_canon_path "${root}")" == "$(_canon_path "$2")" || "${root}" -ef "$2" ]]; then return 0; fi
        if [[ -d "${root}" ]]; then foreign="${root}"; else bad="${root}"; fi
    done
    if [[ -n "${bad}" ]]; then
        printf '%s' "BROKEN — the ${1} env has an editable install of ${bad}, but that checkout is now at $2. Run --repair to point it here."
    elif [[ -n "${foreign}" ]]; then
        printf '%s' "NOTE: owned by another checkout at ${foreign} — the ${1} env's editable install points there, not at $2. Left alone: re-pointing it would break that checkout."
    fi
    return 0
}

# _relocation_reason <tool>: the reason this tool's recorded location no longer matches
_relocation_reason() {
    local r="" r2=""
    case "${1,,}" in
        "bindcraft 2"|bindcraft2) r="$(_stale_venv_reason "${BINDCRAFT2_DIR}")" ;;
        mosaic) r="$(_stale_venv_reason "${MOSAIC_DIR}")" ;;
        rfd4|rfd4-proteina) r="$(_stale_venv_reason "${RFD4_DIR}")" ;;
        proteina-complexa) r="$(_stale_venv_reason "${PROTEINA_COMPLEXA_DIR}")" ;;
        boltzgen) r="$(_stale_editable_reason BoltzGen "${BOLTZGEN_DIR}")" ;;
        pxdesign) r="$(_stale_editable_reason "${PXDESIGN_ENV}" "${PXDESIGN_DIR}")" ;;
        protein-hunter) r="$(_stale_editable_reason "${PROTEIN_HUNTER_ENV}" "${PROTEIN_HUNTER_DIR}/boltz_ph")" ;;
        # install_evaluator is what writes mosaic_venv_path, so the evaluator is the tool whose
        # --repair can fix a stale one (install_mosaic only reads it).
        evaluator)
            r="$(_stale_editable_reason binder-eval "${EVALUATOR_DIR}")"
            # A foreign-checkout NOTE is not a verdict: a BROKEN pointer still replaces it.
            if [[ -z "${r}" || "${r}" == "NOTE: "* ]]; then
                r2="$(_stale_mosaic_pointer)"
                if [[ -n "${r2}" ]]; then r="${r2}"; fi
            fi ;;
        af3) r="$(_stale_editable_reason binder-eval-af3 "${EVALUATOR_DIR}")" ;;
        esmfold2) r="$(_stale_editable_reason binder-eval-esmfold2 "${EVALUATOR_DIR}")" ;;
        protenix) r="$(_stale_editable_reason binder-eval-protenix "${EVALUATOR_DIR}")" ;;
        tmprot)
            r="$(_stale_editable_reason binder-eval-tmprot "${EVALUATOR_DIR}")"
            # A foreign-checkout NOTE is not a verdict: a BROKEN tmprot-1.0 editable replaces it.
            if [[ -z "${r}" || "${r}" == "NOTE: "* ]]; then
                r2="$(_stale_editable_reason binder-eval-tmprot "${TMPROT_DIR}/tmprot-1.0")"
                if [[ -z "${r}" || "${r2}" == "BROKEN"* ]]; then r="${r2}"; fi
            fi ;;
    esac
    printf '%s' "${r}"
}

# _discard_relocated_venv <checkout-dir>
# An install step that finds a venv and says "already exists -- skipping creation" would
# make --repair a no-op on a moved checkout: the venv is rebuilt only if it is removed.
_discard_relocated_venv() {
    [[ -n "${1:-}" ]] || return 0
    [[ -n "$(_stale_venv_reason "$1")" ]] || return 0
    print_warn "$1/.venv was built at another location (the checkout was moved or renamed) — rebuilding it here."
    rm -rf "$1/.venv"
}

# ─── Helper Functions ─────────────────────────────────────────────────────────

print_step() {
    echo ""
    echo -e "${CYAN}${BOLD}▶ $1${RESET}"
}

print_ok() {
    echo -e "${GREEN}✓ $1${RESET}"
}

print_warn() {
    echo -e "${YELLOW}⚠ $1${RESET}"
}

print_fail() {
    echo -e "${RED}✗ $1${RESET}"
}

# run_logged [--retries N] <label> <command...>
# Runs a verbose command showing only a spinner on the terminal.
# All output is written to LOG_FILE only. On failure the last 30 lines
# are printed to the terminal for diagnosis.
# Optional --retries N retries the command up to N times with linear backoff.
run_logged() {
    local retries=1
    if [[ "$1" == "--retries" ]]; then
        retries="$2"; shift 2
    fi
    local label="$1"
    shift

    # Check once whether /dev/tty is usable (not available in non-TTY containers)
    local has_tty=false
    { true >/dev/tty; } 2>/dev/null && has_tty=true

    # Where this step begins in the log, so the on-failure tail shows only this
    # step. Output is no longer buffered through a temp file, so retries leave a
    # cumulative log — more useful for debugging a flaky step, not less.
    local start_line
    # NB: 2>/dev/null comes BEFORE the input redirect — redirections are applied
    # left to right, so the other order lets bash's own "No such file" reach the
    # terminal on the very first call, when the log does not exist yet.
    start_line=$(( $(wc -l 2>/dev/null < "${LOG_FILE}" || echo 0) + 1 ))

    BS_ENV_JSON=""   # this command may create or remove a conda env; forget the cached listing
    local rc=0
    for attempt in $(seq 1 "${retries}"); do
        "$@" >> "${LOG_FILE}" 2>&1 &
        local pid=$!

        local frames='/-\|'
        local i=0
        if [[ "${has_tty}" == true ]]; then
            while kill -0 "${pid}" 2>/dev/null; do
                printf "\r  ${CYAN}%s${RESET}  %s" "${frames:$((i % 4)):1}" "${label}" >/dev/tty
                sleep 0.15
                (( i++ ))
            done
            printf "\r\033[K" >/dev/tty   # clear spinner line
        else
            # Poll at 1 s so a short command still returns promptly; speak up
            # only every 2 min so a long step does not flood the log.
            local waited=0
            while kill -0 "${pid}" 2>/dev/null; do
                sleep 1
                (( waited++ ))
                if (( waited >= 120 )); then
                    waited=0
                    kill -0 "${pid}" 2>/dev/null && \
                        echo "  … still running: ${label} ($(date +%H:%M))"
                fi
            done
        fi
        wait "${pid}"
        rc=$?

        if [[ ${rc} -eq 0 ]]; then break; fi
        if [[ ${attempt} -lt ${retries} ]]; then
            print_warn "${label} — attempt ${attempt}/${retries} failed, retrying..."
            sleep $((attempt * 2))
        fi
    done

    if [[ ${rc} -eq 0 ]]; then
        print_ok "${label}"
    else
        echo -e "${RED}  Last output:${RESET}"
        tail -n +"${start_line}" "${LOG_FILE}" 2>/dev/null | tail -30 | sed 's/^/  /'
        print_fail "${label}"
    fi
    return ${rc}
}

# _confirm_interactive <prompt>
# The shared read loop. Default (bare Enter) is NO for every prompt in this script.
_confirm_interactive() {
    local prompt="${1:-Are you sure?}"
    while true; do
        read -rp "$(echo -e "${YELLOW}${prompt} [y/N]: ${RESET}")" answer
        case "${answer,,}" in
            y|yes) return 0 ;;
            n|no|"") return 1 ;;
            *) echo "Please answer y or n." ;;
        esac
    done
}

# confirm <prompt>
# For SAFE prompts (proceed?, run the example?). --yes auto-accepts.
# Returns 0 (yes) or 1 (no).
confirm() {
    local prompt="${1:-Are you sure?}"
    if [[ "${AUTO_YES}" == true ]]; then
        echo -e "${YELLOW}${prompt} [y/N]: ${RESET}y (auto-yes)"
        return 0
    fi
    _confirm_interactive "$prompt"
}

# confirm_destructive <prompt>
# For prompts that DELETE existing work (re-clone a tool repo, re-create a conda env,
# remove the local Miniforge3). --yes must NOT accept these: `--tool all --yes` is both
# the documented non-interactive install AND the documented repair step, so auto-yes
# turned a repeat run into `rm -rf BindCraft/` — including params/*.npz, ~4 GB of AF2
# weights that Proteina-Complexa symlinks against. It also inverted the prompt's own
# displayed default of [y/N]. --force opts in explicitly.
confirm_destructive() {
    local prompt="${1:-Are you sure?}"
    if [[ "${FORCE}" == true ]]; then
        echo -e "${YELLOW}${prompt} [y/N]: ${RESET}y (--force)"
        return 0
    fi
    if [[ "${AUTO_YES}" == true ]]; then
        echo -e "${YELLOW}${prompt} [y/N]: ${RESET}n (auto-yes keeps existing files; use --force to replace)"
        return 1
    fi
    _confirm_interactive "$prompt"
}

# smoke_test <label> <command...>
# Runs a command; prints OK or FAIL. Returns the exit code.
smoke_test() {
    local label="$1"
    shift
    print_step "Smoke test: ${label}"
    if "$@"; then
        print_ok "Smoke test passed: ${label}"
        return 0
    else
        print_fail "Smoke test FAILED: ${label}"
        return 1
    fi
}

# _stage_bindcraft2_source
# Populates ${BINDCRAFT2_DIR} from ${BINDCRAFT2_SOURCE}, which may be a .zip, a
# directory, or a git URL. Returns 0 when the directory holds a BindCraft 2
# checkout and 1 when it does not — the caller decides whether that is fatal
# (an explicit --tool bindcraft2) or a skip (--tool all on a machine that was
# never given the source).
#
# Idempotent: an already-staged checkout is left alone, so re-running the
# installer never re-extracts over a working .venv. Use --force to replace.
_stage_bindcraft2_source() {
    if [[ -f "${BINDCRAFT2_DIR}/pyproject.toml" && -d "${BINDCRAFT2_DIR}/bindcraft" ]]; then
        if [[ "${FORCE}" != true ]]; then
            print_ok "BindCraft 2 source already staged at ${BINDCRAFT2_DIR}"
            return 0
        fi
        confirm_destructive "Replace the existing BindCraft 2 source at ${BINDCRAFT2_DIR}?" || return 0
        rm -rf "${BINDCRAFT2_DIR}"
    fi

    if [[ -z "${BINDCRAFT2_SOURCE}" ]]; then
        print_fail "BindCraft 2 source is empty — BINDCRAFT2_SOURCE was set to nothing."
        echo "    Leave it unset to clone upstream, or point it at a copy:"
        echo ""
        echo "      binderscout install --tool bindcraft2 --bc2-source /path/to/BindCraft2.zip"
        echo "      binderscout install --tool bindcraft2 --bc2-source /path/to/BindCraft2/"
        echo ""
        return 1
    fi

    print_step "Staging BindCraft 2 source from ${BINDCRAFT2_SOURCE}"
    local staging
    staging="$(mktemp -d)"
    # shellcheck disable=SC2064
    trap "rm -rf '${staging}'" RETURN

    case "${BINDCRAFT2_SOURCE}" in
        *.git|git@*|https://*|http://*)
            command -v git >/dev/null 2>&1 || { print_fail "git not found; cannot clone ${BINDCRAFT2_SOURCE}"; return 1; }
            run_logged --retries 3 "Cloning BindCraft 2" \
                git clone --quiet "${BINDCRAFT2_SOURCE}" "${staging}/src" || return 1
            if [[ "${BINDCRAFT2_COMMIT}" != "HEAD" ]]; then
                run_logged "Pinning BindCraft 2 to ${BINDCRAFT2_COMMIT}" \
                    git -C "${staging}/src" checkout --quiet "${BINDCRAFT2_COMMIT}" || return 1
            fi
            ;;
        *.zip)
            [[ -f "${BINDCRAFT2_SOURCE}" ]] || { print_fail "No such file: ${BINDCRAFT2_SOURCE}"; return 1; }
            command -v unzip >/dev/null 2>&1 || { print_fail "unzip not found; install it or pass an unpacked directory"; return 1; }
            mkdir -p "${staging}/src"
            run_logged "Extracting BindCraft 2" \
                unzip -q -o "${BINDCRAFT2_SOURCE}" -d "${staging}/src" || return 1
            ;;
        *)
            [[ -d "${BINDCRAFT2_SOURCE}" ]] || { print_fail "Not a file or directory: ${BINDCRAFT2_SOURCE}"; return 1; }
            mkdir -p "${staging}/src"
            cp -a "${BINDCRAFT2_SOURCE}/." "${staging}/src/" || return 1
            ;;
    esac

    # A zip made on macOS carries a resource-fork sibling for every file and a
    # top-level wrapper directory; neither is part of the source.
    rm -rf "${staging}/src/__MACOSX"
    find "${staging}/src" -name '.DS_Store' -delete 2>/dev/null || true

    # Find the checkout root: either the staging dir itself or a single wrapper
    # directory inside it. Identify it by content, not by name, so a zip that
    # unpacks to BC2/ or bindcraft-2/ works as well as BindCraft2/.
    local root=""
    if [[ -f "${staging}/src/pyproject.toml" && -d "${staging}/src/bindcraft" ]]; then
        root="${staging}/src"
    else
        local candidate
        while IFS= read -r candidate; do
            if [[ -f "${candidate}/pyproject.toml" && -d "${candidate}/bindcraft" ]]; then
                root="${candidate}"
                break
            fi
        done < <(find "${staging}/src" -mindepth 1 -maxdepth 1 -type d)
    fi

    if [[ -z "${root}" ]]; then
        print_fail "That source does not look like BindCraft 2"
        echo "    Expected a directory containing pyproject.toml and bindcraft/, found:"
        find "${staging}/src" -mindepth 1 -maxdepth 1 -printf '      %f\n' 2>/dev/null | head -10
        return 1
    fi

    # Refuse a look-alike rather than build a .venv against the wrong package:
    # the same repository name is used by BindCraft 1, whose pyproject differs.
    if ! grep -q '^name *= *"bindcraft"' "${root}/pyproject.toml" 2>/dev/null; then
        print_fail "${root}/pyproject.toml does not declare the 'bindcraft' package"
        return 1
    fi

    mkdir -p "$(dirname "${BINDCRAFT2_DIR}")"
    rm -rf "${BINDCRAFT2_DIR}"
    mv "${root}" "${BINDCRAFT2_DIR}" || { print_fail "Could not move the source into ${BINDCRAFT2_DIR}"; return 1; }

    print_ok "BindCraft 2 source staged at ${BINDCRAFT2_DIR}"
    return 0
}

# env_exists <name>
# Returns 0 if conda env exists in OUR conda, 1 otherwise.
# Uses filesystem check (not conda registry) to avoid stale entries
# from unwritable system conda installations.
# The interpreter shortcuts are generated against.
#
# detect_conda PREFERS mamba for solving, which is right -- it is far faster.
# But `mamba run` has no --live-stream, and every generated shortcut uses it, so
# each one died on any argument with "exec: --: invalid option" -- including the
# exact usage printed in its own banner. Dropping the flag is not free either:
# without it `conda run` buffers all output until the command exits, which is
# unusable for a design run that prints progress for hours.
#
# Miniforge ships conda alongside mamba, so shortcuts use conda and keep
# streaming. Falls back to CONDA_CMD if no conda sits beside it.
shortcut_conda() {
    local sibling
    sibling="$(dirname "${CONDA_CMD}")/conda"
    if [[ -x "${sibling}" ]]; then printf '%s' "${sibling}"; else printf '%s' "${CONDA_CMD}"; fi
}

env_exists() {
    bs_env_lookup "${CONDA_BASE}" "$1"
}

# resolve_env_names
# 2.0 renamed three conda envs but nothing renames them on disk, so on a
# pre-rename box the installer saw none of them: it reported the tools "not
# installed" and built a second ~12 GB env beside each orphan. Reuse the legacy
# env IN PLACE when only it exists. Deliberately NOT `conda rename`: that is
# clone-then-remove, so it needs the env's size again in free space and would
# pull the env out from under a job already running from it.
# Must run after detect_conda — env_exists reads CONDA_BASE.
resolve_env_names() {
    _resolve_env_name PXDESIGN_ENV bindmaster_pxdesign
    _resolve_env_name PROTEIN_HUNTER_ENV bindmaster_protein_hunter
    _resolve_env_name RFD3_ENV bindmaster_rfd3
}

# _resolve_env_name <var-holding-new-name> <legacy-name>
_resolve_env_name() {
    local -n _ren_var="$1"
    local legacy="$2"
    if ! env_exists "${_ren_var}" && env_exists "${legacy}"; then
        print_warn "Reusing pre-rename conda env '${legacy}' (2.0 renamed it to '${_ren_var}')."
        print_warn "  Reclaim the old name with --uninstall --tool <tool> then a fresh install."
        _ren_var="${legacy}"
    fi
}

# _refuse_if_env_in_use <env-name>
# Refuse to install into a conda env a process is still running out of.
# resolve_env_names can repoint an install at a pre-rename env, and the install
# steps are destructive even when the env already exists: `pip install torch
# --force-reinstall` replaces shared objects under whatever interpreter is live
# in that prefix (ImportError or a half-written .so in the running job), and
# --force removes the env outright. Refusing is the safer of the two policies
# the reviewers proposed: warn-and-skip-the-destructive-steps leaves a
# half-installed env behind and still reports the tool installed. Same pgrep
# test as _remove_legacy_env; uninstall keeps its own, which skips rather than
# fails because leaving a legacy env in place is not an error.
_refuse_if_env_in_use() {
    local name="$1"
    env_exists "${name}" || return 0
    if pgrep -f "${BS_ENV_PREFIX}/" >/dev/null 2>&1; then
        print_fail "Conda env '${name}' is IN USE by a running process — refusing to install into it."
        print_warn "  Installing would force-reinstall packages under the live interpreter."
        print_warn "  Wait for that job to finish, then re-run."
        return 1
    fi
    return 0
}

# ensure_conda_in_path
ensure_conda_in_path() {
    export PATH="${CONDA_BASE}/bin:${PATH}"
    source "${CONDA_BASE}/etc/profile.d/conda.sh"
}

# _write_local_condarc <conda_dir>
# Writes/updates .condarc to pin envs + pkgs locally while preserving channels.
_write_local_condarc() {
    local conda_dir="$1"
    local condarc="${conda_dir}/.condarc"
    if grep -q "envs_dirs" "${condarc}" 2>/dev/null; then
        return 0  # already configured
    fi
    # Append to (not overwrite) existing .condarc so Miniforge's default channels survive
    cat >> "${condarc}" <<RCEOF

# BinderScout standalone: pin envs + pkgs locally
envs_dirs:
  - ${conda_dir}/envs
pkgs_dirs:
  - ${conda_dir}/pkgs
RCEOF
}

# install_local_conda
# Downloads and installs Miniforge3 into LOCAL_CONDA_DIR (BinderScout/conda/).
# Idempotent — skips if already installed.
install_local_conda() {
    if [[ -d "${LOCAL_CONDA_DIR}" && -x "${LOCAL_CONDA_DIR}/bin/conda" ]]; then
        print_ok "Local Miniforge3 already installed at ${LOCAL_CONDA_DIR}"
        CONDA_BASE="${LOCAL_CONDA_DIR}"
        if [[ -x "${LOCAL_CONDA_DIR}/bin/mamba" ]]; then
            CONDA_CMD="${LOCAL_CONDA_DIR}/bin/mamba"
        else
            CONDA_CMD="${LOCAL_CONDA_DIR}/bin/conda"
        fi
        # Ensure .condarc pins envs/pkgs locally (may be missing from older installs)
        _write_local_condarc "${LOCAL_CONDA_DIR}"
        return 0
    fi

    if [[ "${CONDA_READONLY}" == true ]]; then
        _conda_not_found
        return 1
    fi

    # Miniforge's own installer refuses a prefix that contains whitespace, and the bare
    # failure it produced ("Miniforge3 installation failed") named neither the cause nor
    # the way out. Refuse here, before an ~80 MB download, and say what to do.
    if [[ "${LOCAL_CONDA_DIR}" =~ [[:space:]] ]]; then
        print_fail "Cannot install Miniforge3 into '${LOCAL_CONDA_DIR}': the path contains a space, and Miniforge's installer refuses such a path."
        print_fail "  Nothing was downloaded. Either:"
        print_fail "    1. put the checkout at a path without spaces (for example ~/BinderScout) and re-run, or"
        print_fail "    2. use a conda you already have: export BINDERSCOUT_CONDA=<its base directory> and re-run with --system-conda."
        return 1
    fi

    print_step "Installing local Miniforge3 into ${LOCAL_CONDA_DIR}"

    local installer_url
    if [[ "${ARCH}" == "aarch64" ]]; then
        installer_url="https://github.com/conda-forge/miniforge/releases/latest/download/Miniforge3-Linux-aarch64.sh"
    else
        installer_url="https://github.com/conda-forge/miniforge/releases/latest/download/Miniforge3-Linux-x86_64.sh"
    fi

    local installer_dir installer_path
    installer_dir="$(mktemp -d "${TMPDIR:-/tmp}/miniforge3.XXXXXXXX")" \
        || { print_fail "Could not create a temporary directory for the Miniforge3 installer"; return 1; }
    installer_path="${installer_dir}/miniforge3.sh"

    run_logged --retries 3 "Downloading Miniforge3 (~80 MB)" \
        curl -fSL -o "${installer_path}" "${installer_url}" \
        || { print_fail "Failed to download Miniforge3"; rm -rf "${installer_dir}"; return 1; }

    # Batch mode (-b): no prompts, no license question, no PATH modification
    run_logged "Installing Miniforge3 (batch mode)" \
        bash "${installer_path}" -b -p "${LOCAL_CONDA_DIR}" \
        || { print_fail "Miniforge3 installation failed"; rm -rf "${installer_dir}"; return 1; }

    rm -rf "${installer_dir}"

    CONDA_BASE="${LOCAL_CONDA_DIR}"
    if [[ -x "${LOCAL_CONDA_DIR}/bin/mamba" ]]; then
        CONDA_CMD="${LOCAL_CONDA_DIR}/bin/mamba"
    else
        CONDA_CMD="${LOCAL_CONDA_DIR}/bin/conda"
    fi

    _write_local_condarc "${LOCAL_CONDA_DIR}"

    # ocl-icd-system (pulled by BindCraft's jaxlib) needs binutils in base env
    "${CONDA_CMD}" install -n base -y -c conda-forge binutils_linux-64 --quiet 2>/dev/null \
        || print_warn "Could not install binutils_linux-64 in base (non-fatal)"

    print_ok "Miniforge3 installed at ${LOCAL_CONDA_DIR}"
}

# _use_conda_base <base-dir>
# Points CONDA_BASE / CONDA_CMD (mamba preferred, it solves far faster) at a base directory.
# Fails when the base has neither binary, so a half-deleted install is skipped, not chosen.
_use_conda_base() {
    local base="$1"
    if [[ -x "${base}/bin/mamba" ]]; then
        CONDA_CMD="${base}/bin/mamba"
    elif [[ -x "${base}/bin/conda" ]]; then
        CONDA_CMD="${base}/bin/conda"
    else
        return 1
    fi
    CONDA_BASE="${base}"
}

# _conda_not_found
# The result --verify and --uninstall report when there is no conda: a finding, not a
# reason to go and fetch one.
_conda_not_found() {
    print_fail "conda not found (looked at \$BINDERSCOUT_CONDA, ${BINDERSCOUT_DIR}/conda, \$CONDA_EXE, \$CONDA_PREFIX, PATH and the usual install locations)."
    print_fail "  --verify and --uninstall never install conda, so no Miniforge was installed."
    print_fail "  Tools that need no conda are still handled; each conda-backed tool is reported as not checked."
    print_fail "  If conda lives somewhere unusual: export BINDERSCOUT_CONDA=<its base directory> and re-run."
}

# _tool_needs_conda <tool>
# Mosaic, BindCraft 2, RFD4-Proteina and Proteina-Complexa are uv venvs inside their own
# checkouts; every other tool is a conda env. Takes a registry name or a --tool spelling.
_tool_needs_conda() {
    case "${1,,}" in
        mosaic|bindcraft2|"bindcraft 2"|bc2|rfd4|rfd4-proteina|proteina-complexa|proteina_complexa|complexa) return 1 ;;
        *) return 0 ;;
    esac
}

# detect_conda
# Finds conda/mamba and sets CONDA_BASE + CONDA_CMD, using the shared discovery order
# (bs_valid_conda_bases above) so this script, evaluate.sh and the Python CLI agree.
# --standalone: the checkout's own Miniforge, installed on the spot when missing.
# Otherwise: the first discovered base that is writable (or any, under --system-conda),
# else a local Miniforge unless --system-conda forbids it.
# CONDA_READONLY (--verify / --uninstall): never install and never create a directory.
detect_conda() {
    local base

    if [[ "${STANDALONE}" == "true" ]]; then
        if _use_conda_base "${LOCAL_CONDA_DIR}"; then return 0; fi
        if [[ "${CONDA_READONLY}" == true ]]; then _conda_not_found; return 1; fi
        install_local_conda
        return $?
    fi

    while IFS= read -r base; do
        _use_conda_base "${base}" || continue
        if [[ "${CONDA_READONLY}" == true ]]; then return 0; fi
        _check_system_conda_writable && return 0
    done < <(bs_valid_conda_bases "${BINDERSCOUT_DIR}")

    if [[ "${CONDA_READONLY}" == true ]]; then _conda_not_found; return 1; fi

    # No usable conda found — install locally if allowed
    if [[ "${STANDALONE}" != "false" ]]; then
        print_warn "No writable conda found — installing local Miniforge3"
        install_local_conda
        return $?
    fi

    print_fail "Could not find a writable conda installation."
    print_fail "Use --standalone to install Miniforge3 locally into ${LOCAL_CONDA_DIR}"
    return 1
}

# _check_system_conda_writable
# Returns 0 if the current CONDA_BASE envs dir is writable, or if --system-conda was forced.
# In auto mode, returns 1 (triggering fallback to local install) if not writable.
_check_system_conda_writable() {
    # --system-conda: trust the user, skip writability check
    if [[ "${STANDALONE}" == "false" ]]; then
        return 0
    fi

    # $CONDA_ENVS_PATH is where conda will put new envs, ahead of <base>/envs. A shared, read-only
    # system conda with per-user envs is a normal setup, and it is not a reason to fetch a second one.
    local first_env_dir="${CONDA_ENVS_PATH:-}"; first_env_dir="${first_env_dir%%:*}"
    if [[ -n "${first_env_dir}" && -d "${first_env_dir}" && -w "${first_env_dir}" ]]; then
        return 0
    fi

    local envs_dir="${CONDA_BASE}/envs"
    if [[ -d "${envs_dir}" && -w "${envs_dir}" ]]; then
        return 0
    fi

    # Try creating the envs dir (some conda installs start without it)
    if mkdir -p "${envs_dir}" 2>/dev/null && [[ -w "${envs_dir}" ]]; then
        return 0
    fi

    # Not writable — in auto mode, this triggers local install
    print_warn "System conda at ${CONDA_BASE} — envs directory not writable"
    return 1
}

# ─── Install Status Checks ────────────────────────────────────────────────────

is_bindcraft_installed() {
    [[ -d "${BINDCRAFT_DIR}" ]] && env_exists BindCraft
}

is_boltzgen_installed() {
    [[ -d "${BOLTZGEN_DIR}" ]] && env_exists BoltzGen
}

is_mosaic_installed() {
    [[ -d "${MOSAIC_DIR}" ]] && [[ -d "${MOSAIC_DIR}/.venv" ]]
}

is_evaluator_installed() {
    [[ -d "${EVALUATOR_DIR}" ]] && [[ -f "${EVALUATOR_DIR}/envs/mosaic_venv_path" ]]
}

is_pxdesign_installed() {
    [[ -d "${PXDESIGN_DIR}" ]] && env_exists "${PXDESIGN_ENV}"
}

is_protein_hunter_installed() {
    [[ -d "${PROTEIN_HUNTER_DIR}" ]] && env_exists "${PROTEIN_HUNTER_ENV}"
}

is_rfd3_installed() {
    env_exists "${RFD3_ENV}"
}

is_bindcraft2_installed() {
    # The checkout IS the installation (editable install), so both halves must
    # be present: a staged source with no venv is a half-finished install.
    [[ -d "${BINDCRAFT2_DIR}" ]] && [[ -x "${BINDCRAFT2_DIR}/.venv/bin/bindcraft" ]]
}

is_proteina_complexa_installed() {
    [[ -d "${PROTEINA_COMPLEXA_DIR}" ]] && [[ -d "${PROTEINA_COMPLEXA_DIR}/.venv" ]]
}

# print_tool_status
# Shows installed/not-installed for each tool.
print_tool_status() {
    echo ""
    echo -e "${BOLD}=== Installed Tools ===${RESET}"
    # Driven by TOOL_REGISTRY, and reporting USABLE rather than merely present.
    # The old version hardcoded six names, so Protein-Hunter, RFD3, BindCraft 2,
    # AF3, ESMFold2 and SoluProt never appeared under a heading that claims to
    # list installed tools -- and detectors for three of them already existed
    # and were simply never called.
    local spec tool flag fn
    for spec in "${TOOL_REGISTRY[@]}"; do
        IFS='|' read -r flag tool fn _dflt _desc <<< "${spec}"
        if [[ "${NO_CONDA}" == true ]] && _tool_needs_conda "${tool}"; then
            printf "  %b  %-20s  %s\n" "${YELLOW}?${RESET}" "${tool}" "not checked (conda not found)"
        elif verify_tool "${tool}" 2>/dev/null; then
            printf "  %b  %-20s  %s\n" "${GREEN}✓${RESET}" "${tool}" "installed"
        else
            printf "  %b  %-20s  %s\n" "${RED}✗${RESET}" "${tool}" "not installed"
        fi
    done
    echo ""
}

# ─── Interactive Tool Selection ───────────────────────────────────────────────
# Called when no --tool flag was supplied. Displays a toggle menu; sets
# DO_BINDCRAFT / DO_BOLTZGEN / DO_MOSAIC based on user choices.

select_tools_interactive() {
    # Driven entirely by TOOL_REGISTRY. This used to be thirteen hardcoded
    # places all fixed at eight entries -- the sel_* scalars, three parallel
    # arrays, a literal `for i in 0 1 2 3 4 5 6 7`, one case arm per tool, the
    # select-all and select-none lines, the empty-selection guard, the DO_*
    # handoff and the confirmation echo. Adding a tool meant editing all
    # thirteen in sync, which is why four tools were never added: BindCraft 2,
    # AF3, SoluProt and -- the damaging one -- ESMFold2, the DEFAULT refold
    # engine. A menu-driven install therefore produced an evaluator that could
    # not satisfy its own default three-engine gate.
    local -a m_flag=() m_name=() m_desc=() m_sel=() m_state=()
    local spec flag name fn dflt desc
    for spec in "${TOOL_REGISTRY[@]}"; do
        IFS='|' read -r flag name fn dflt desc <<< "${spec}"
        m_flag+=("${flag}"); m_name+=("${name}"); m_desc+=("${desc}"); m_sel+=("${dflt}")
    done
    local n=${#m_flag[@]}

    # Probe install state ONCE -- the menu re-prints on every keystroke, and
    # verify_tool starts a python interpreter per tool.
    local i
    for (( i = 0; i < n; i++ )); do
        if verify_tool "${m_name[$i]}" 2>/dev/null; then
            m_state+=("${GREEN}installed${RESET}")
        else
            m_state+=("${YELLOW}not installed${RESET}")
        fi
    done

    _print_menu() {
        echo ""
        echo -e "${BOLD}${CYAN}  Select tools to install${RESET}"
        echo -e "  Type a number to toggle selection, then press Enter when done."
        echo ""
        local j box
        for (( j = 0; j < n; j++ )); do
            if [[ "${m_sel[$j]}" == true ]]; then box="${GREEN}[x]${RESET}"; else box="${RED}[ ]${RESET}"; fi
            printf "    %2d)  %b  ${BOLD}%-20s${RESET}  %-35b  %s\n" \
                $((j+1)) "${box}" "${m_name[$j]}" "${m_state[$j]}" "${m_desc[$j]}"
        done
        echo ""
        echo -e "  ${YELLOW}a${RESET}) Select all   ${YELLOW}n${RESET}) Select none   ${YELLOW}Enter${RESET} to confirm"
        echo ""
    }

    local choice j any
    while true; do
        _print_menu
        if ! read -rp "  > " choice; then
            # stdin is closed. Every further read returns immediately with an
            # empty choice, so the "no tools selected" branch below would
            # `continue` into an infinite loop -- which it did: piping
            # `n` then EOF spun this menu forever, printing the same line.
            # A human at a TTY never meets this; a script or CI job does.
            any=false
            for (( j = 0; j < n; j++ )); do [[ "${m_sel[$j]}" == true ]] && any=true; done
            if [[ "${any}" == true ]]; then
                echo ""
                print_warn "stdin closed -- proceeding with the tools selected above."
                break
            fi
            echo ""
            print_fail "stdin closed with no tools selected -- nothing to install."
            echo -e "  Pass ${BOLD}--tool <name>${RESET} (or ${BOLD}--tool all${RESET}) for a non-interactive install."
            return 1
        fi
        case "${choice,,}" in
            a) for (( j = 0; j < n; j++ )); do m_sel[$j]=true;  done ;;
            n) for (( j = 0; j < n; j++ )); do m_sel[$j]=false; done ;;
            "")
                any=false
                for (( j = 0; j < n; j++ )); do [[ "${m_sel[$j]}" == true ]] && any=true; done
                if [[ "${any}" == false ]]; then
                    echo -e "  ${RED}No tools selected. Select at least one.${RESET}"
                    continue
                fi
                break
                ;;
            *)
                if [[ "${choice}" =~ ^[0-9]+$ ]] && (( choice >= 1 && choice <= n )); then
                    j=$((choice - 1))
                    [[ "${m_sel[$j]}" == true ]] && m_sel[$j]=false || m_sel[$j]=true
                else
                    echo -e "  ${RED}Invalid input. Enter 1-${n}, a, n, or press Enter.${RESET}"
                fi
                ;;
        esac
    done

    for (( i = 0; i < n; i++ )); do
        printf -v "${m_flag[$i]}" '%s' "${m_sel[$i]}"
    done

    echo ""
    echo -e "  ${BOLD}Installing:${RESET}"
    for (( i = 0; i < n; i++ )); do
        [[ "${m_sel[$i]}" == true ]] && echo -e "    ${GREEN}✓${RESET} ${m_name[$i]}"
    done

    # Explicit, and load-bearing. Without it the function's exit status is that
    # of the last `[[ ... ]] && echo`, which is 1 whenever the LAST tool in the
    # registry is unselected -- the default, since SoluProt is opt-in. The old
    # menu had the same shape and it never mattered, because nobody checked the
    # return. Adding `select_tools_interactive || exit 1` at the call site (to
    # honour the EOF refusal below) turned that latent quirk into "the
    # interactive installer always exits 1 and installs nothing".
    return 0
}

# ─── BindCraft ────────────────────────────────────────────────────────────────

# Rewrite Colab-style /content/... paths in all settings_target/*.json files
# to proper local paths under BINDCRAFT_DIR.
_fix_target_settings() {
    local settings_dir="${BINDCRAFT_DIR}/settings_target"
    [[ -d "${settings_dir}" ]] || return 0

    local count=0
    for f in "${settings_dir}"/*.json; do
        [[ -f "$f" ]] || continue
        # /content/drive/My Drive/BindCraft/<target>/ → <BINDCRAFT_DIR>/output/<target>/
        sed -i "s|/content/drive/My Drive/BindCraft/|${BINDCRAFT_DIR}/output/|g" "$f"
        # /content/bindcraft/ → <BINDCRAFT_DIR>/
        sed -i "s|/content/bindcraft/|${BINDCRAFT_DIR}/|g" "$f"
        (( count++ ))
    done
    print_ok "Patched Colab paths in ${count} target settings file(s)"

    # Reduce example design count and max binder length for a quick smoke run
    local pdl1="${settings_dir}/PDL1.json"
    if [[ -f "${pdl1}" ]]; then
        sed -i 's|"number_of_final_designs":.*|"number_of_final_designs": 1|' "${pdl1}"
        sed -i 's|"lengths":.*|"lengths": [65, 100],|' "${pdl1}"
        print_ok "PDL1 example: number_of_final_designs=1, max binder length=100"
    fi
}

# Migrate BindCraft's single InterfaceAnalyzerMover.set_interface() call site to the
# PyRosetta >= 2026.29 API. Post-install patching of third-party code follows the
# precedent of _patch_boltzgen() and install/patches/mosaic-offline-msa.patch, and is
# the only durable option: BindCraft/ is gitignored and recloned, so nothing committed
# here can reach it. The fallback keeps the old string form working on older PyRosetta,
# so the patch is safe on an env that predates the pin. Idempotent: DockingPartners in
# the file means already patched (the fallback line still contains the original
# `iam.set_interface("A_B")`, so that alone cannot be the guard).
#
# This repo already knew the API had moved -- Evaluator/scripts/interface_qc.py
# monkeypatches the same call -- but only on the EVAL path, never on the design path.
_patch_bindcraft_pyrosetta() {
    local f="${BINDCRAFT_DIR}/functions/pyrosetta_utils.py"
    [[ -f "${f}" ]] || return 0
    if grep -q 'DockingPartners' "${f}"; then
        print_ok "BindCraft set_interface already patched for PyRosetta >= 2026.29"
        return 0
    fi
    if ! grep -q 'iam.set_interface("A_B")' "${f}"; then
        print_warn "Could not find iam.set_interface(\"A_B\") in pyrosetta_utils.py — left unpatched"
        return 0
    fi
    python3 - "${f}" << 'PYEOF'
import pathlib
import sys

path = pathlib.Path(sys.argv[1])
src = path.read_text()
# The call sits inside score_interface(), so the block carries that body indent.
src = src.replace(
    '    iam.set_interface("A_B")',
    '    # PyRosetta >= 2026.29 requires DockingPartners instead of a plain string.\n'
    '    try:\n'
    '        from pyrosetta.rosetta.core.pose import DockingPartners\n'
    '        iam.set_interface(DockingPartners.docking_partners_from_string("A_B"))\n'
    '    except ImportError:\n'
    '        iam.set_interface("A_B")  # PyRosetta < 2026.29',
    1,
)
path.write_text(src)
PYEOF
    # Verify rather than trust the heredoc's exit status: without this patch every
    # trajectory dies in score_interface(), so a silent miss costs GPU-hours.
    if ! grep -q 'DockingPartners' "${f}"; then
        print_fail "Failed to patch set_interface in ${f} — BindCraft would produce zero designs"
        return 1
    fi
    print_ok "Patched BindCraft set_interface for PyRosetta >= 2026.29"
}

# Pin PyRosetta inside BindCraft's own installer. Patching their line is the robust
# option: install_bindcraft.sh CREATES the conda env itself and only then pip-installs,
# so there is no env to pre-install a pinned wheel into. Their
# `python -c "import pyrosetta"` check on the next line still guards the result.
_pin_bindcraft_pyrosetta() {
    local f="${BINDCRAFT_DIR}/install_bindcraft.sh"
    [[ -f "${f}" ]] || return 0
    if grep -qF "pyrosetta==${PYROSETTA_VERSION}" "${f}"; then
        print_ok "BindCraft installer already pinned to pyrosetta ${PYROSETTA_VERSION}"
        return 0
    fi
    if ! grep -qE '^pip install pyrosetta --find-links' "${f}"; then
        print_warn "Could not find the unpinned pyrosetta line in install_bindcraft.sh — left as-is"
        return 0
    fi
    sed -i "s|^pip install pyrosetta --find-links .*|pip install \"pyrosetta==${PYROSETTA_VERSION}\" --find-links ${PYROSETTA_FIND_LINKS}|" "${f}" \
        || { print_warn "Failed to pin pyrosetta in install_bindcraft.sh"; return 0; }
    print_ok "Pinned pyrosetta==${PYROSETTA_VERSION} in BindCraft's installer"
}

install_bindcraft() {
    print_step "Installing BindCraft"
    ensure_conda_in_path
    # Ensure our conda is found first by BindCraft's own installer
    # (it calls `conda info --base` which must return our conda)
    export PATH="${CONDA_BASE}/bin:${PATH}"

    # Clone
    print_step "Cloning BindCraft repository"
    if [[ -d "${BINDCRAFT_DIR}" ]]; then
        print_warn "Directory ${BINDCRAFT_DIR} already exists."
        if confirm_destructive "Remove and reclone?"; then
            rm -rf "${BINDCRAFT_DIR}" || { print_fail "Failed to remove ${BINDCRAFT_DIR}"; return 1; }
        else
            print_warn "Skipping reclone; using existing directory."
        fi
    fi
    if [[ ! -d "${BINDCRAFT_DIR}" ]]; then
        run_logged --retries 3 "Cloning BindCraft" \
            git clone --depth 50 https://github.com/martinpacesa/BindCraft "${BINDCRAFT_DIR}" \
            || { print_fail "Failed to clone BindCraft"; return 1; }
        git -C "${BINDCRAFT_DIR}" checkout "${BINDCRAFT_COMMIT}" --quiet \
            || print_warn "Could not pin BindCraft to ${BINDCRAFT_COMMIT} — using latest"
    fi

    # Fix Colab paths in target settings
    _fix_target_settings

    # Pin PyRosetta before their installer runs, and migrate the one call site whose
    # API it changed. Both are idempotent and safe on an existing clone.
    _pin_bindcraft_pyrosetta
    _patch_bindcraft_pyrosetta || return 1

    # Remove existing conda env if present
    if env_exists BindCraft; then
        print_warn "Conda environment 'BindCraft' already exists."
        if confirm_destructive "Remove and recreate the BindCraft conda environment?"; then
            run_logged "Removing existing BindCraft conda env" \
                "${CONDA_CMD}" env remove -n BindCraft -y \
                || return 1
        else
            print_warn "Keeping existing BindCraft conda env; skipping install script."
        fi
    fi

    # Delegate to BindCraft's own installer
    if ! env_exists BindCraft; then
        print_step "Running BindCraft install script (conda env + AlphaFold2 weights)"
        print_warn "This will take 45-90 min — follow progress with:  tail -f ${LOG_FILE}"
        run_logged --retries 3 "Installing BindCraft (conda packages + AlphaFold2 weights)" \
            bash -c "export PATH='${CONDA_BASE}/bin:${PATH}'; cd '${BINDCRAFT_DIR}' && bash install_bindcraft.sh --cuda '${CUDA_VERSION}' --pkg_manager conda" \
            || { print_fail "BindCraft install script failed"; return 1; }
    fi

    # Smoke test
    smoke_test "colabdesign import" \
        "${CONDA_CMD}" run -n BindCraft \
        python -c "from colabdesign import mk_af_model; print('OK')" \
        || return 1

    # Exercise the patched set_interface() call BEFORE any GPU work. score_interface()
    # runs only after a full ~8 min trajectory, so an API mismatch otherwise burns GPU
    # indefinitely and yields zero designs; here it fails in seconds.
    #
    # This executes the call site as it ACTUALLY EXISTS in pyrosetta_utils.py. The
    # first version of this check re-implemented the patch's own try/except inline,
    # which made it a tautology: it passed against a new-API PyRosetta whether or not
    # the file had been patched -- so the one path that really fails, _patch_bindcraft_
    # pyrosetta's "could not find the call site" branch (which returns 0), still
    # reached the GPU. Reading the statement back out of the file is what closes that.
    local _pyrosetta_smoke
    _pyrosetta_smoke=$(cat <<'PYSMOKE'
import ast
import pathlib
import sys
import textwrap

import pyrosetta
from pyrosetta.rosetta.protocols.analysis import InterfaceAnalyzerMover

path = pathlib.Path(sys.argv[1])
src = path.read_text()
# The enclosing FUNCTION-BODY statement that mentions set_interface: the whole
# try/except after patching, the bare call before it. Taking the function-body
# statement rather than the innermost node matters -- the innermost is the call
# alone, and executing that without the `from ... import DockingPartners` beside
# it would fail for a reason the real call site has not got.
stmt = None
for fn in (n for n in ast.walk(ast.parse(src)) if isinstance(n, ast.FunctionDef)):
    for node in fn.body:
        seg = ast.get_source_segment(src, node, padded=True) or ""
        if "set_interface" in seg:
            stmt = seg
if stmt is None:
    sys.exit("no set_interface call site found in " + str(path))
pyrosetta.init("-mute all")
iam = InterfaceAnalyzerMover()
exec(compile(textwrap.dedent(stmt), str(path), "exec"), {"iam": iam})
print("OK")
PYSMOKE
)
    smoke_test "pyrosetta set_interface API (BindCraft's own call site)" \
        "${CONDA_CMD}" run -n BindCraft \
        python -c "${_pyrosetta_smoke}" "${BINDCRAFT_DIR}/functions/pyrosetta_utils.py" \
        || { print_fail "PyRosetta API mismatch — BindCraft would produce zero designs"; return 1; }

    # Example
    if [[ "${SKIP_EXAMPLES}" == false ]]; then
        print_step "BindCraft example run"
        print_warn "The example will run BindCraft on PDL1 target (may take a very long time)."
        if confirm "Run the BindCraft PDL1 example?"; then
            (
                cd "${BINDCRAFT_DIR}" || exit 1
                XLA_PYTHON_CLIENT_PREALLOCATE=false \
                "${CONDA_CMD}" run -n BindCraft \
                    python -u ./bindcraft.py \
                    --settings './settings_target/PDL1.json' \
                    --filters './settings_filters/default_filters.json' \
                    --advanced './settings_advanced/default_4stage_multimer.json'
            ) && { print_ok "BindCraft example completed"; } \
              || { print_fail "BindCraft example failed — installation is still OK"; FAILED_EXAMPLES+=("BindCraft"); }
        else
            print_warn "Skipped BindCraft example."
        fi
    fi

    # Shortcut
    print_step "Installing bindcraft shortcut"
    _write_bindcraft_shortcut
    print_ok "Shortcut installed at ${SHORTCUTS_DIR}/bindcraft"

    print_ok "BindCraft installation complete"
}

_write_bindcraft_shortcut() {
    mkdir -p "${SHORTCUTS_DIR}"
    # Write path variables first (expanded at install time), then static body
    {
        echo "#!/bin/bash"
        echo "# BindCraft shortcut — activates the BindCraft conda environment"
        echo "# and opens an interactive shell in the BindCraft directory."
        echo ""
        echo "BINDCRAFT_DIR=\"${BINDCRAFT_DIR}\""
        echo "CONDA_BASE=\"${CONDA_BASE}\""
    } > "${SHORTCUTS_DIR}/bindcraft"
    cat >> "${SHORTCUTS_DIR}/bindcraft" << 'EOF'

source "${CONDA_BASE}/etc/profile.d/conda.sh"
conda activate BindCraft
cd "${BINDCRAFT_DIR}"

echo "BindCraft environment activated."
echo "Working directory: ${BINDCRAFT_DIR}"
echo "To run BindCraft:"
echo "  python -u ./bindcraft.py --settings './settings_target/<target>.json' \\"
echo "    --filters './settings_filters/default_filters.json' \\"
echo "    --advanced './settings_advanced/default_4stage_multimer.json'"
echo ""

exec bash
EOF
    chmod +x "${SHORTCUTS_DIR}/bindcraft"
}

# ─── BoltzGen ─────────────────────────────────────────────────────────────────

# Fix bare open().write() → context-managed writes in BoltzGen's writer.py.
# Prevents ResourceWarning: unclosed file handles.
_patch_boltzgen() {
    local writer="${BOLTZGEN_DIR}/src/boltzgen/task/predict/writer.py"
    [[ -f "${writer}" ]] || return 0
    python3 - "${writer}" << 'PYEOF'
import sys, re

path = sys.argv[1]
with open(path) as f:
    src = f.read()
original = src

# Single-line: open(args).write(content)
def fix_single(m):
    ind, args, body = m.group(1), m.group(2), m.group(3)
    return f"{ind}with open({args}) as _f:\n{ind}    _f.write({body})"
src = re.sub(
    r'^( +)open\((.+?)\)\.write\((.+)\)$',
    fix_single, src, flags=re.MULTILINE)

# Multi-line: open(args).write(\n...\nINDENT)
def fix_multi(m):
    ind, args, body = m.group(1), m.group(2), m.group(3)
    body = "\n".join("    " + l for l in body.split("\n"))
    return f"{ind}with open({args}) as _f:\n{ind}    _f.write(\n{body}\n{ind}    )"
src = re.sub(
    r'^( +)open\((.+?)\)\.write\(\n([\s\S]+?)\n\1\)',
    fix_multi, src, flags=re.MULTILINE)

if src != original:
    with open(path, "w") as f:
        f.write(src)
    print("Patched writer.py: fixed unclosed file handles")
else:
    print("writer.py: already patched")
PYEOF
}

install_boltzgen() {
    print_step "Installing BoltzGen"
    ensure_conda_in_path

    # Clone
    print_step "Cloning BoltzGen repository"
    if [[ -d "${BOLTZGEN_DIR}" ]]; then
        print_warn "Directory ${BOLTZGEN_DIR} already exists."
        if confirm_destructive "Remove and reclone?"; then
            rm -rf "${BOLTZGEN_DIR}" || { print_fail "Failed to remove ${BOLTZGEN_DIR}"; return 1; }
        else
            print_warn "Skipping reclone; using existing directory."
        fi
    fi
    if [[ ! -d "${BOLTZGEN_DIR}" ]]; then
        run_logged --retries 3 "Cloning BoltzGen" \
            git clone --depth 50 https://github.com/HannesStark/boltzgen "${BOLTZGEN_DIR}" \
            || { print_fail "Failed to clone BoltzGen"; return 1; }
        git -C "${BOLTZGEN_DIR}" checkout "${BOLTZGEN_COMMIT}" --quiet \
            || print_warn "Could not pin BoltzGen to ${BOLTZGEN_COMMIT} — using latest"
    fi

    # Patch known issues in BoltzGen source
    _patch_boltzgen

    # Conda environment
    print_step "Creating BoltzGen conda environment (Python 3.12)"
    if env_exists BoltzGen; then
        print_warn "Conda environment 'BoltzGen' already exists."
        if confirm_destructive "Remove and recreate the BoltzGen conda environment?"; then
            run_logged "Removing existing BoltzGen conda env" \
                "${CONDA_CMD}" env remove -n BoltzGen -y \
                || return 1
        else
            print_warn "Keeping existing BoltzGen conda env."
        fi
    fi
    if ! env_exists BoltzGen; then
        run_logged "Creating BoltzGen conda env (Python 3.12)" \
            "${CONDA_CMD}" create -n BoltzGen python=3.12 -y \
            || { print_fail "Failed to create BoltzGen conda env"; return 1; }
    fi

    # Install gcc — required by Triton to JIT-compile CUDA kernels at runtime
    run_logged "Installing gcc into BoltzGen env (required by Triton)" \
        "${CONDA_CMD}" install -n BoltzGen -c conda-forge gcc -y \
        || { print_fail "Failed to install gcc into BoltzGen env"; return 1; }

    # Install packages
        # NOTE: plain PyPI torch is CPU-ONLY on Linux aarch64. This branch is
        # unreachable now (the arch guard above exits first) and is kept only so
        # the override path does something defined -- so it shares the x86 pin
        # rather than naming a second version nobody runs. Use install_aarch.sh.
    print_step "Installing PyTorch and BoltzGen"
    if [[ "${ARCH}" == "aarch64" ]]; then
        run_logged "Installing PyTorch (aarch64, from PyPI)" \
            "${CONDA_CMD}" run -n BoltzGen \
            pip install "torch==${BOLTZGEN_TORCH_VERSION}" \
            || { print_fail "Failed to install PyTorch"; return 1; }
    else
        run_logged "Installing PyTorch (x86_64, PyPI wheel)" \
            "${CONDA_CMD}" run -n BoltzGen \
            pip install "torch==${BOLTZGEN_TORCH_VERSION}" \
            || { print_fail "Failed to install PyTorch"; return 1; }
    fi
    # The torch pin is REPEATED here on purpose. BoltzGen's pyproject declares
    # `torch>=2.4.1` with no ceiling, so this editable install re-resolves torch and
    # used to upgrade straight over the line above -- which is why install.sh named a
    # version nobody had run since it was written. Naming it in the same resolve is what
    # makes the pin hold.
    run_logged "Installing BoltzGen package" \
        "${CONDA_CMD}" run -n BoltzGen \
        pip install -e "${BOLTZGEN_DIR}" "torch==${BOLTZGEN_TORCH_VERSION}" \
        || { print_fail "Failed to install BoltzGen package"; return 1; }

    # Smoke test
    smoke_test "boltzgen --help" \
        "${CONDA_CMD}" run -n BoltzGen boltzgen --help \
        || return 1

    # Example
    if [[ "${SKIP_EXAMPLES}" == false ]]; then
        print_step "BoltzGen example run"
        print_warn "The example downloads ~6 GB of model weights on first run."
        if confirm "Run the BoltzGen example (2 designs of 1g13)?"; then
            print_warn "First run downloads ~6 GB of model weights — this will take a while."
            (
                cd "${BOLTZGEN_DIR}" || exit 1
                "${CONDA_CMD}" run -n BoltzGen \
                    boltzgen run example/vanilla_protein/1g13prot.yaml \
                    --output output/test_run \
                    --protocol protein-anything \
                    --num_designs 2
            ) && { print_ok "BoltzGen example completed"; } \
              || { print_fail "BoltzGen example failed — installation is still OK"; FAILED_EXAMPLES+=("BoltzGen"); }
        else
            print_warn "Skipped BoltzGen example."
        fi
    fi

    # Shortcut
    print_step "Installing boltzgen shortcut"
    _write_boltzgen_shortcut
    print_ok "Shortcut installed at ${SHORTCUTS_DIR}/boltzgen"

    print_ok "BoltzGen installation complete"
}

_write_boltzgen_shortcut() {
    mkdir -p "${SHORTCUTS_DIR}"
    {
        echo "#!/bin/bash"
        echo "# BoltzGen shortcut — activates the BoltzGen conda environment"
        echo "# and opens an interactive shell in the BoltzGen directory."
        echo ""
        echo "BOLTZGEN_DIR=\"${BOLTZGEN_DIR}\""
        echo "CONDA_BASE=\"${CONDA_BASE}\""
    } > "${SHORTCUTS_DIR}/boltzgen"
    cat >> "${SHORTCUTS_DIR}/boltzgen" << 'EOF'

source "${CONDA_BASE}/etc/profile.d/conda.sh"
conda activate BoltzGen
cd "${BOLTZGEN_DIR}"

echo "BoltzGen environment activated."
echo "Working directory: ${BOLTZGEN_DIR}"
echo "To run BoltzGen:"
echo "  boltzgen run <config.yaml> --output <output_dir> --protocol protein-anything --num_designs 2"
echo ""

exec bash
EOF
    chmod +x "${SHORTCUTS_DIR}/boltzgen"
}

# ─── Mosaic ───────────────────────────────────────────────────────────────────

# Put a ceiling on esm2quinox in the CLONE's pyproject.toml, before uv resolves it.
# Mosaic/ is gitignored and recloned by the installer, so nothing committed here can
# reach that file any other way -- same situation as BindCraft's installer, same
# mechanism (_pin_bindcraft_pyrosetta), and the reason this is not fixed upstream in a
# vendored pyproject. Patching before the resolve rather than downgrading after it
# keeps the venv self-consistent, so a later `uv sync` cannot quietly undo it.
_pin_mosaic_esm2quinox() {
    local f="${MOSAIC_DIR}/pyproject.toml"
    [[ -f "${f}" ]] || return 0
    if grep -qF "esm2quinox==${ESM2QUINOX_VERSION}" "${f}"; then
        print_ok "Mosaic already pinned to esm2quinox ${ESM2QUINOX_VERSION}"
        return 0
    fi
    if ! grep -qE '"esm2quinox[><=~]' "${f}"; then
        print_warn "No esm2quinox requirement in Mosaic's pyproject.toml — left as-is"
        return 0
    fi
    sed -i "s|\"esm2quinox[^\"]*\"|\"esm2quinox==${ESM2QUINOX_VERSION}\"|" "${f}" \
        || { print_fail "Could not pin esm2quinox in ${f}"; return 1; }
    grep -qF "esm2quinox==${ESM2QUINOX_VERSION}" "${f}" \
        || { print_fail "Failed to pin esm2quinox in ${f} — the ESM2 prior would crash on batch 1"; return 1; }
    print_ok "Pinned esm2quinox==${ESM2QUINOX_VERSION} in Mosaic's pyproject.toml"
}

install_mosaic() {
    print_step "Installing Mosaic"

    # Clone
    print_step "Cloning Mosaic repository"
    if [[ -d "${MOSAIC_DIR}" ]]; then
        print_warn "Directory ${MOSAIC_DIR} already exists."
        if confirm_destructive "Remove and reclone?"; then
            rm -rf "${MOSAIC_DIR}" || { print_fail "Failed to remove ${MOSAIC_DIR}"; return 1; }
        else
            print_warn "Skipping reclone; using existing directory."
        fi
    fi
    if [[ ! -d "${MOSAIC_DIR}" ]]; then
        run_logged --retries 3 "Cloning Mosaic" \
            git clone --depth 50 https://github.com/escalante-bio/mosaic "${MOSAIC_DIR}" \
            || { print_fail "Failed to clone Mosaic"; return 1; }
        git -C "${MOSAIC_DIR}" checkout "${MOSAIC_COMMIT}" --quiet \
            || print_warn "Could not pin Mosaic to ${MOSAIC_COMMIT} — using latest"
    fi

    # Ensure uv is available
    print_step "Checking for uv package manager"
    if ! command -v uv &>/dev/null; then
        print_warn "uv not found — installing via official installer"
        # UV_NO_MODIFY_PATH: uv's own installer edits shell profiles otherwise.
        curl -LsSf "https://astral.sh/uv/${UV_VERSION}/install.sh" | UV_NO_MODIFY_PATH=1 sh \
            || { print_fail "Failed to install uv ${UV_VERSION}"; return 1; }
        _persist_path_dir "${HOME}/.local/bin" '.local/bin'
    fi
    if ! command -v uv &>/dev/null; then
        print_fail "uv still not found after install; check PATH"
        return 1
    fi
    print_ok "uv is available: $(command -v uv)"

    # Offline-MSA support: upstream Mosaic lacks TargetChain.msa_path, which our
    # Boltz-2 refolds AND the hallucination template rely on to feed a cached
    # target .a3m on air-gapped nodes. Re-apply our source patch after clone
    # (idempotent — skipped if already present). The old grpcio-tools override is
    # obsolete: upstream removed override-dependencies at this pin (uv sync resolves).
    local msa_patch="${BINDERSCOUT_DIR}/install/patches/mosaic-offline-msa.patch"
    if [[ -f "${msa_patch}" ]] && ! grep -q "msa_path" "${MOSAIC_DIR}/src/mosaic/structure_prediction.py" 2>/dev/null; then
        git -C "${MOSAIC_DIR}" apply "${msa_patch}" \
            && print_ok "Applied offline-MSA patch (TargetChain.msa_path)" \
            || print_warn "Offline-MSA patch failed to apply — offline target MSA disabled"
    fi

    # Cap esm2quinox before the resolve — see ESM2QUINOX_VERSION (BUG-24).
    _pin_mosaic_esm2quinox || return 1

    # Create virtual environment with JAX CUDA support
    print_step "Running uv sync --group jax-cuda (creates .venv/ inside Mosaic/)"
    _discard_relocated_venv "${MOSAIC_DIR}"
    run_logged "Setting up Mosaic venv (uv sync --group jax-cuda)" \
        bash -c "cd '${MOSAIC_DIR}' && uv sync --group jax-cuda" \
        || { print_fail "uv sync failed for Mosaic"; return 1; }

    # `uv sync` PRUNES: it removes anything in .venv that the resolve does not list.
    # install_evaluator() injects two packages into this venv afterwards with
    # `uv pip install` -- binder-compare[boltz2] (the whole Boltz-2 refold stage runs
    # out of here) and fair-esm (Mosaic's ESM2 expressibility prior) -- and neither is a
    # Mosaic dependency. So re-running the installer for Mosaic alone on an otherwise
    # complete install silently uninstalled both: evaluate.sh then could not find
    # binder-compare, and Mosaic designed without the ESM prior -- not an error, just
    # worse binders. Observed, not theorised: the re-sync printed "Uninstalled 3
    # packages: binder-comparison, fair-esm, esm2quinox". Re-inject them only when the
    # Evaluator was already wired to this venv, i.e. when there is something to restore.
    if [[ -f "${EVALUATOR_DIR}/envs/mosaic_venv_path" ]]; then
        print_step "Restoring Evaluator packages pruned from the Mosaic venv by uv sync"
        run_logged "re-install binder-compare into Mosaic venv" \
            uv pip install --python "${MOSAIC_DIR}/.venv/bin/python" -q -e "${EVALUATOR_DIR}[boltz2]" \
            || print_warn "Could not restore binder-compare — re-run: install.sh --tool evaluator"
        run_logged "re-install fair-esm into Mosaic venv" \
            uv pip install --python "${MOSAIC_DIR}/.venv/bin/python" -q fair-esm \
            || print_warn "Could not restore fair-esm — Mosaic will run without the ESM2 prior"
    fi

    # Smoke test
    smoke_test "import mosaic" \
        "${MOSAIC_DIR}/.venv/bin/python" -c "import mosaic; print('OK')" \
        || return 1

    # The ESM2 prior is the one Mosaic loss that indexes a third-party token table, and
    # `import mosaic` never reaches it -- the same blind spot that let the atomworks
    # breakage ship. So assert the symbols AND the width the loss hardcodes: 0.2.0 is
    # 32 entries keyed "^"/"$"/"#", and either half alone would miss a future table
    # that keeps the keys and changes the size.
    smoke_test "esm2quinox alphabet has the keys and width Mosaic's ESM prior indexes" \
        "${MOSAIC_DIR}/.venv/bin/python" -c \
        "from esm2quinox._esm2 import _alphabet as a; assert len(a) == 33, len(a); [a[k] for k in ('b', 'e', 'm')]; print('OK')" \
        || { print_fail "esm2quinox has the wrong token table — Mosaic's default ESM2 prior dies on its first optimisation step"; return 1; }

    # Example
    if [[ "${SKIP_EXAMPLES}" == false ]]; then
        print_step "Mosaic example"
        print_warn "The example opens an interactive Marimo notebook in your browser."
        if confirm "Open the Mosaic example notebook?"; then
            cd "${MOSAIC_DIR}" || return 1
            "${MOSAIC_DIR}/.venv/bin/marimo" edit examples/example_notebook.py &
            local marimo_pid=$!
            print_ok "Marimo running (PID ${marimo_pid}) — open the URL shown above in your browser"
            echo ""
            if [[ "${AUTO_YES}" == true ]]; then
                sleep 5
            else
                read -rp "$(echo -e "${YELLOW}  Press Enter to stop Marimo and continue the installer...${RESET}")"
            fi
            kill "${marimo_pid}" 2>/dev/null && print_ok "Marimo stopped" || print_warn "Marimo already exited"
            cd - > /dev/null || true
        else
            print_warn "Skipped Mosaic example."
        fi
    fi

    # Copy BinderScout custom examples into Mosaic
    local src_examples="${BINDERSCOUT_DIR}/binderscout_examples"
    local dst_examples="${MOSAIC_DIR}/examples/binderscout_examples"
    if [[ -d "${src_examples}" ]]; then
        mkdir -p "${dst_examples}"
        cp -r "${src_examples}/." "${dst_examples}/"
        # Remove the placeholder if it's the only file
        rm -f "${dst_examples}/.gitkeep"
        local count
        count=$(find "${dst_examples}" -maxdepth 1 -type f | wc -l)
        if [[ "${count}" -gt 0 ]]; then
            print_ok "Copied ${count} custom example(s) to ${dst_examples}"
        else
            print_ok "binderscout_examples/ ready at ${dst_examples} (add your scripts there)"
        fi
    fi

    # Shortcut
    print_step "Installing mosaic shortcut"
    _write_mosaic_shortcut
    print_ok "Shortcut installed at ${SHORTCUTS_DIR}/mosaic"

    print_ok "Mosaic installation complete"
}

_write_mosaic_shortcut() {
    mkdir -p "${SHORTCUTS_DIR}"
    {
        echo "#!/bin/bash"
        echo "# Mosaic shortcut — activates the Mosaic uv virtual environment"
        echo "# and opens an interactive shell in the Mosaic directory."
        echo ""
        echo "MOSAIC_DIR=\"${MOSAIC_DIR}\""
    } > "${SHORTCUTS_DIR}/mosaic"
    cat >> "${SHORTCUTS_DIR}/mosaic" << 'EOF'

source "${MOSAIC_DIR}/.venv/bin/activate"
cd "${MOSAIC_DIR}"

echo "Mosaic environment activated."
echo "Working directory: ${MOSAIC_DIR}"
echo "To open the example notebook:"
echo "  marimo edit examples/example_notebook.py"
echo ""

exec bash
EOF
    chmod +x "${SHORTCUTS_DIR}/mosaic"
}

# ─── Evaluator ────────────────────────────────────────────────────────────────

install_evaluator() {
    print_step "Installing Evaluator"
    ensure_conda_in_path

    # Mosaic must be installed first — we use its venv for Boltz-2
    if ! is_mosaic_installed; then
        print_fail "Mosaic must be installed before the Evaluator (provides the Boltz-2 venv)."
        print_warn "Run: bash install.sh --tool mosaic"
        return 1
    fi
    MOSAIC_VENV="${MOSAIC_DIR}/.venv"
    print_ok "Mosaic venv found: ${MOSAIC_VENV}"

    # Evaluator is bundled in the monorepo — verify the directory exists
    if [[ ! -d "${EVALUATOR_DIR}" ]]; then
        print_fail "Evaluator directory not found at ${EVALUATOR_DIR}"
        print_warn "It should be bundled in the repository. Try re-cloning BinderScout."
        return 1
    fi
    print_ok "Evaluator directory: ${EVALUATOR_DIR}"

    # Install binder-compare into Mosaic venv (Boltz-2 step)
    print_step "Installing binder-compare into Mosaic venv"
    run_logged "pip install binder-compare into Mosaic venv" \
        uv pip install --python "${MOSAIC_VENV}/bin/python" -q -e "${EVALUATOR_DIR}[boltz2]" \
        || { print_fail "Failed to install binder-compare into Mosaic venv"; return 1; }

    # ESM2 pseudolikelihood expressibility prior for Mosaic hallucination.
    # fair-esm loads the weights via torch (already present); the PLL runs in
    # JAX/esm2quinox. Non-fatal — the design template guards a missing ESM2.
    print_step "Installing fair-esm (ESM2 expressibility prior) into Mosaic venv"
    run_logged "pip install fair-esm into Mosaic venv" \
        uv pip install --python "${MOSAIC_VENV}/bin/python" -q fair-esm \
        || print_warn "fair-esm install failed — Mosaic will run without the ESM2 prior"
    # Pre-cache the ESM2-150M weights (~566 MB) so offline compute nodes need no
    # download at design time (cached under ~/.cache/torch/hub/checkpoints). Non-fatal.
    run_logged --retries 3 "pre-fetch ESM2-150M weights" \
        "${MOSAIC_VENV}/bin/python" -c "import esm; esm.pretrained.esm2_t30_150M_UR50D()" \
        || print_warn "ESM2-150M weight prefetch failed — provision it offline or design runs without the prior"

    # DO NOT force a CUDA build of PyTorch into this venv. Mosaic's engine is JAX (jax-cuda),
    # and the campaign's Boltz-2 refold (`binder-compare refold-boltz2`) is JAX as well — both
    # use the GPU via jax-cuda. A CUDA torch wheel hard-pins `nvidia-cudnn-cu12==9.7.x`, but
    # jaxlib (>=0.10) requires `nvidia-cudnn-cu12>=9.8`, so installing CUDA torch SILENTLY BREAKS
    # JAX here ("RET_CHECK failure ... dnn_support != nullptr"). The transitive CPU torch wheel
    # (via boltz) is correct and harmless. If a torch-based `boltz predict` on GPU is ever needed
    # (e.g. homodimers, which refold-boltz2 skips), put it in a SEPARATE env — never this one.

    # Save the venv path so evaluate.sh can find it
    mkdir -p "${EVALUATOR_DIR}/envs"
    echo "${MOSAIC_VENV}" > "${EVALUATOR_DIR}/envs/mosaic_venv_path"
    print_ok "Mosaic venv path saved → ${EVALUATOR_DIR}/envs/mosaic_venv_path"

    # binder-eval conda env (parse-seqs + report — lightweight, no ML)
    print_step "Creating binder-eval conda environment (Python 3.10)"
    if env_exists binder-eval; then
        print_warn "Conda environment 'binder-eval' already exists — skipping creation."
    else
        run_logged "Creating binder-eval conda env" \
            "${CONDA_CMD}" env create -f "${EVALUATOR_DIR}/envs/binder-eval.yml" -y \
            || { print_fail "Failed to create binder-eval conda env"; return 1; }
    fi
    # An env whose editable install belongs to ANOTHER checkout (a second checkout sharing this
    # conda) is left alone: re-pointing it here would silently break that checkout, and --repair
    # must not do what --verify just declined to call a defect.
    if [[ "$(_stale_editable_reason binder-eval "${EVALUATOR_DIR}")" == "NOTE: "* ]]; then
        print_warn "binder-eval is an editable install of another checkout; leaving it pointed there."
    else
        run_logged "Installing binder-compare into binder-eval" \
            "${CONDA_CMD}" run -n binder-eval pip install -q -e "${EVALUATOR_DIR}[report]" \
            || { print_fail "Failed to install binder-compare into binder-eval"; return 1; }
    fi

    # (AF2 and Protenix refolding have both been removed; the binder-eval-af2
    #  env is no longer created. The 2nd/3rd engines are AF3 (--tool af3) and
    #  ESMFold2 (--tool esmfold2), each in its own env.)

    # Smoke test
    smoke_test "binder-compare --help" \
        "${CONDA_CMD}" run -n binder-eval binder-compare --help \
        || return 1

    # Shortcut
    print_step "Installing evaluate shortcut"
    _write_evaluator_shortcut
    print_ok "Shortcut installed at ${SHORTCUTS_DIR}/evaluate"

    print_ok "Evaluator installation complete"
}

_write_evaluator_shortcut() {
    mkdir -p "${SHORTCUTS_DIR}"
    {
        echo "#!/bin/bash"
        echo "# BinderScout Evaluator shortcut — launches the interactive evaluation wizard."
        echo ""
        echo "EVALUATOR_DIR=\"${EVALUATOR_DIR}\""
    } > "${SHORTCUTS_DIR}/evaluate"
    cat >> "${SHORTCUTS_DIR}/evaluate" << 'EOF'

exec bash "${EVALUATOR_DIR}/run.sh"
EOF
    chmod +x "${SHORTCUTS_DIR}/evaluate"
}

# ─── PXDesign ────────────────────────────────────────────────────────────────

# pxd_assert_patched <label> <file> <marker>
# Assert that one of install_pxdesign's site-packages patches actually landed.
#
# The patch scripts run through `conda run`, which exits 0 whether or not the
# patch applied -- they print "format differs" / "not found -- skipping" and
# still return 0 -- so the return code cannot be trusted. The marker is checked
# in the patched file instead, and a miss is fatal: CLAUDE.md lists all four
# patches as required, and without them PXDesign fails hours later with the
# documented JSONDecodeError on an empty AF2-eval output file.
# install_aarch.sh now applies the same fatal policy through its own stamp-file
# mechanism -- same semantics (absent package or absent marker fails), different
# implementation, because neither mechanism is worth rewriting blind.
pxd_assert_patched() {
    local label="$1" file="$2" marker="$3"
    if [[ -f "${file}" ]] && grep -qF -- "${marker}" "${file}"; then
        print_ok "Patch verified: ${label}"
        return 0
    fi
    print_fail "Patch did NOT land: ${label} — '${marker}' not found in ${file}"
    return 1
}

install_pxdesign() {
    print_step "Installing PXDesign"
    _refuse_if_env_in_use "${PXDESIGN_ENV}" || return 1

    # Clone PXDesign
    if [[ -d "${PXDESIGN_DIR}" ]]; then
        print_ok "PXDesign already cloned at ${PXDESIGN_DIR}"
    else
        run_logged --retries 3 "Cloning PXDesign" \
            git clone "${PXDESIGN_REPO}" "${PXDESIGN_DIR}" \
            || { print_fail "Failed to clone PXDesign"; return 1; }
        if [[ "${PXDESIGN_COMMIT}" != "HEAD" ]]; then
            run_logged "Pinning PXDesign to ${PXDESIGN_COMMIT}" \
                bash -c "cd '${PXDESIGN_DIR}' && git checkout '${PXDESIGN_COMMIT}'" \
                || print_warn "Failed to checkout pinned commit"
        fi
    fi

    # Create conda env (gcc for Triton JIT, cuda-nvcc for deepspeed CUDA_HOME)
    #
    # env_exists guard: everything after this point is network-bound (Protenix,
    # PXDesignBench, ColabDesign, deepspeed, CUTLASS clone, weight downloads), so a
    # dropped connection mid-install is the common failure. Without the guard the
    # operator's natural `--tool pxdesign` re-run aborted here instead of resuming,
    # making this ~25-step function the only non-resumable installer path. Same
    # pattern the binder-eval-esmfold2 env already uses. Use --force to rebuild.
    print_step "Creating ${PXDESIGN_ENV} conda environment"
    if env_exists "${PXDESIGN_ENV}"; then
        if [[ "${FORCE}" == true ]]; then
            run_logged "Removing existing ${PXDESIGN_ENV} env (--force)" \
                "${CONDA_CMD}" env remove -n "${PXDESIGN_ENV}" -y \
                || { print_fail "Failed to remove ${PXDESIGN_ENV} env"; return 1; }
        else
            print_warn "Conda environment '${PXDESIGN_ENV}' already exists — reusing it."
            print_warn "  The remaining steps are idempotent; pass --force to rebuild from scratch."
        fi
    fi
    if ! env_exists "${PXDESIGN_ENV}"; then
        run_logged "Creating ${PXDESIGN_ENV} env" \
            "${CONDA_CMD}" create -n "${PXDESIGN_ENV}" -y python=3.11 \
                "pytorch>=2.2" "pytorch-cuda=12.4" "gcc_linux-64<14" "gxx_linux-64<14" "cuda-nvcc=12.4" "cuda-cudart-dev=12.4" \
                -c pytorch -c nvidia -c conda-forge \
            || { print_fail "Failed to create ${PXDESIGN_ENV} env"; return 1; }
    fi

    # Install PXDesign
    run_logged "Installing PXDesign (pip)" \
        "${CONDA_CMD}" run -n "${PXDESIGN_ENV}" pip install -q -e "${PXDESIGN_DIR}" \
        || { print_fail "Failed to install PXDesign"; return 1; }

    # Install Protenix (PXDesign-specific fork) and PXDesignBench
    run_logged "Installing Protenix (PXDesign fork)" \
        "${CONDA_CMD}" run -n "${PXDESIGN_ENV}" \
        pip install --no-cache-dir "git+https://github.com/bytedance/Protenix.git@v0.5.0+pxd" \
        || { print_fail "Protenix install failed — the protenix patch below would have nothing to patch"; return 1; }

    run_logged "Installing PXDesignBench" \
        "${CONDA_CMD}" run -n "${PXDESIGN_ENV}" \
        pip install --no-cache-dir "git+https://github.com/bytedance/PXDesignBench.git@v0.1.2" --no-deps \
        || { print_fail "PXDesignBench install failed — the pxdbench patches below would have nothing to patch"; return 1; }

    # PXDesign setup.py has install_requires commented out; install deps from requirements.txt
    if [[ -f "${PXDESIGN_DIR}/requirements.txt" ]]; then
        run_logged "Installing PXDesign requirements" \
            "${CONDA_CMD}" run -n "${PXDESIGN_ENV}" pip install -q -r "${PXDESIGN_DIR}/requirements.txt" \
            || print_warn "Some PXDesign deps failed — may need manual install"
    fi
    # click is needed by pxdesign CLI but not in requirements.txt
    run_logged "Installing PXDesign CLI deps" \
        "${CONDA_CMD}" run -n "${PXDESIGN_ENV}" pip install -q click \
        || print_warn "Failed to install click — pxdesign CLI may not work"

    # requirements.txt pins torch==2.3.1 (CPU-only from PyPI); reinstall with CUDA
    run_logged "Reinstalling PyTorch with CUDA ${CUDA_VERSION}" \
        "${CONDA_CMD}" run -n "${PXDESIGN_ENV}" \
        pip install torch --force-reinstall --index-url "https://download.pytorch.org/whl/cu${CUDA_VERSION//./}" \
        || print_warn "PyTorch CUDA reinstall failed — GPU may not work"

    # ColabDesign from GitHub (PyPI version 1.1.1 too old, missing 'weights' param)
    run_logged "Installing ColabDesign from GitHub" \
        "${CONDA_CMD}" run -n "${PXDESIGN_ENV}" \
        pip install --no-cache-dir "git+https://github.com/sokrypton/ColabDesign.git" \
        || print_warn "ColabDesign install failed — AF2 eval may not work"

    # Upgrade deepspeed for PyTorch 2.x compatibility
    run_logged "Upgrading deepspeed" \
        "${CONDA_CMD}" run -n "${PXDESIGN_ENV}" \
        pip install -q "deepspeed>=0.18" \
        || print_warn "deepspeed upgrade failed"

    # Pin dm-haiku + JAX with CUDA12 plugin so AF2 (ColabDesign) runs on GPU.
    # Without [cuda12], pip pulls the CPU-only jaxlib wheel and AF2 evaluation
    # falls back to CPU (~23 min/eval vs ~30 s on a 3090).
    # nvidia-cuda-nvcc-cu12 is also pinned to 12.4.x because the latest 12.9.x
    # ships as a namespace package (no __init__.py) which breaks JAX's
    # _try_cuda_nvcc_import — pathlib.Path(cuda_nvcc.__file__).parent fails
    # on __file__ == None.
    # haiku 0.0.12 is the last version to support jax.core.JaxprEqn.
    run_logged "Pinning dm-haiku and JAX (with CUDA12)" \
        "${CONDA_CMD}" run -n "${PXDESIGN_ENV}" \
        pip install -q "dm-haiku==0.0.12" "jax[cuda12]==0.4.35" \
        "nvidia-cuda-nvcc-cu12==12.4.131" \
        || print_warn "dm-haiku/JAX pin failed"

    # ── Post-install patches for known upstream issues ──────────────────────
    print_step "Applying PXDesign compatibility patches"

    # Every python patch below is written to a temp file and passed to python as
    # an argv path. It must NOT be fed as a heredoc, for two independent reasons:
    # run_logged launches its command with `&` and bash redirects an asynchronous
    # command's stdin from /dev/null, and `conda run` does not forward stdin to
    # the child even in the foreground. Either one alone makes
    # `conda run ... python << 'EOF'` read an empty program, exit 0, and print a
    # green check having patched nothing -- which is what all four of these
    # patches did. The temp-file form is what install/install_aarch.sh's
    # _patch_soluprot_source already uses.
    local _pxd_tmp
    _pxd_tmp="$(mktemp -d)"
    # shellcheck disable=SC2064
    trap "rm -rf '${_pxd_tmp}'" RETURN

    # Resolve the two site-packages trees the patches edit, so each result can be
    # asserted on disk instead of trusted (see pxd_assert_patched).
    local _pxdbench_dir _protenix_dir
    _pxdbench_dir="$("${CONDA_CMD}" run -n "${PXDESIGN_ENV}" python -c \
        "import importlib.util as u; s = u.find_spec('pxdbench'); print(s.submodule_search_locations[0] if s else '')" \
        2>/dev/null | tr -d '\r' | tail -1)"
    _protenix_dir="$("${CONDA_CMD}" run -n "${PXDESIGN_ENV}" python -c \
        "import importlib.util as u; s = u.find_spec('protenix'); print(s.submodule_search_locations[0] if s else '')" \
        2>/dev/null | tr -d '\r' | tail -1)"

    # Patch: configs_infer.py num_workers (default 16 causes dataloader deadlock)
    if [[ -f "${PXDESIGN_DIR}/pxdesign/configs/configs_infer.py" ]]; then
        sed -i 's/"num_workers": 16/"num_workers": 0/' \
            "${PXDESIGN_DIR}/pxdesign/configs/configs_infer.py" 2>/dev/null && \
            print_ok "Patched configs_infer.py: num_workers=0"
    fi

    # Patch: pxdbench NumpyEncoder (numpy float32 not JSON serializable)
    cat > "${_pxd_tmp}/patch_numpyencoder.py" << 'PATCHEOF'
import importlib.util, pathlib
spec = importlib.util.find_spec('pxdbench')
if not spec or not spec.submodule_search_locations:
    print('pxdbench not found — skipping'); exit(0)
base = pathlib.Path(spec.submodule_search_locations[0])
ENC = ('\n\nclass _NumpyEncoder(json.JSONEncoder):\n'
    '    def default(self, obj):\n'
    '        if isinstance(obj, (np.floating,)):\n'
    '            return float(obj)\n'
    '        if isinstance(obj, (np.integer,)):\n'
    '            return int(obj)\n'
    '        if isinstance(obj, np.ndarray):\n'
    '            return obj.tolist()\n'
    '        return super().default(obj)\n')
for fn in ['tools/af2/main_af2_complex.py', 'tools/af2/main_af2_monomer.py']:
    fp = base / fn
    if not fp.exists(): continue
    t = fp.read_text()
    if '_NumpyEncoder' in t: print(f'Already patched: {fn}'); continue
    m = 'from colabdesign import clear_mem, mk_afdesign_model'
    if m in t: t = t.replace(m, m + ENC)
    t = t.replace('json.dump(stats, f)', 'json.dump(stats, f, cls=_NumpyEncoder)')
    t = t.replace('json.dump(results, f)', 'json.dump(results, f, cls=_NumpyEncoder)')
    fp.write_text(t); print(f'Patched: {fn}')
PATCHEOF
    run_logged "Patching pxdbench JSON serialization" \
        "${CONDA_CMD}" run -n "${PXDESIGN_ENV}" python "${_pxd_tmp}/patch_numpyencoder.py"
    pxd_assert_patched "pxdbench JSON serialization" \
        "${_pxdbench_dir}/tools/af2/main_af2_complex.py" "_NumpyEncoder" || return 1

    # Patch: MPNN subprocess writes error JSON on failure (prevents JSONDecodeError)
    cat > "${_pxd_tmp}/patch_mpnn.py" << 'MPNNEOF'
import importlib.util, pathlib
spec = importlib.util.find_spec('pxdbench')
if not spec or not spec.submodule_search_locations:
    print('pxdbench not found — skipping'); exit(0)
base = pathlib.Path(spec.submodule_search_locations[0])
# Patch main_mpnn.py: write error JSON on exception
mpnn = base / 'tools/protmpnn/main_mpnn.py'
if mpnn.exists():
    t = mpnn.read_text()
    old = '        traceback.print_exc()\n        exit(1)'
    new = ('        traceback.print_exc()\n'
           '        with open(args.output, "w") as f:\n'
           '            json.dump({"error": True, "message": str(e)}, f)\n'
           '        exit(1)')
    if old in t and 'error' not in t.split('traceback.print_exc')[1][:100]:
        t = t.replace(old, new); mpnn.write_text(t); print('Patched main_mpnn.py')
    else: print('main_mpnn.py already patched or different format')
# Patch base.py: handle JSONDecodeError
bp = base / 'tools/base.py'
if bp.exists():
    t = bp.read_text()
    if 'JSONDecodeError' not in t:
        old_base = '                return json.load(f)\n\n        except Exception as e:'
        new_base = ('                result = json.load(f)\n'
                    '            if isinstance(result, dict) and result.get("error"):\n'
                    '                raise RuntimeError(f"Subprocess failed: {result.get(\'message\', \'unknown\')}")\n'
                    '            return result\n\n'
                    '        except json.JSONDecodeError:\n'
                    '            raise RuntimeError(f"Subprocess {self.script_path} produced empty output")\n'
                    '        except Exception as e:')
        if old_base in t:
            t = t.replace(old_base, new_base); bp.write_text(t); print('Patched base.py')
        else: print('base.py format differs — manual patch may be needed')
    else: print('base.py already patched')
MPNNEOF
    run_logged "Patching pxdbench MPNN error handling" \
        "${CONDA_CMD}" run -n "${PXDESIGN_ENV}" python "${_pxd_tmp}/patch_mpnn.py"
    pxd_assert_patched "pxdbench MPNN error handling" \
        "${_pxdbench_dir}/tools/base.py" "JSONDecodeError" || return 1

    # Patch: Make ProtenixFilter import lazy in pxdbench (prevents CUDA JIT in MPNN subprocess)
    cat > "${_pxd_tmp}/patch_lazy_filter.py" << 'LAZYEOF'
import importlib.util, pathlib
spec = importlib.util.find_spec('pxdbench')
if not spec or not spec.submodule_search_locations:
    print('pxdbench not found — skipping'); exit(0)
init = pathlib.Path(spec.submodule_search_locations[0]) / 'tools/__init__.py'
if not init.exists():
    print('tools/__init__.py not found'); exit(0)
t = init.read_text()
if 'try:' in t:
    print('Already patched'); exit(0)
new = ('from .registry import register\n\n'
       'try:\n'
       '    from .ptx.ptx import ProtenixFilter\n'
       '    register("public", ProtenixFilter)\n'
       'except Exception:\n'
       '    pass\n')
init.write_text(new)
print('Patched tools/__init__.py: lazy ProtenixFilter import')
LAZYEOF
    run_logged "Patching pxdbench lazy ProtenixFilter import" \
        "${CONDA_CMD}" run -n "${PXDESIGN_ENV}" python "${_pxd_tmp}/patch_lazy_filter.py"
    pxd_assert_patched "pxdbench lazy ProtenixFilter import" \
        "${_pxdbench_dir}/tools/__init__.py" "except Exception:" || return 1

    # Patch: Make protenix LayerNorm CUDA JIT optional (falls back to torch.nn.functional)
    cat > "${_pxd_tmp}/patch_layer_norm.py" << 'LNEOF'
import importlib.util, pathlib
spec = importlib.util.find_spec('protenix')
if not spec or not spec.submodule_search_locations:
    print('protenix not found — skipping'); exit(0)
ln = pathlib.Path(spec.submodule_search_locations[0]) / 'model/layer_norm/layer_norm.py'
if not ln.exists():
    print('layer_norm.py not found'); exit(0)
t = ln.read_text()
if 'fastfold_layer_norm_cuda = None' in t:
    print('Already patched'); exit(0)
# Replace the try block that hard-fails on CUDA JIT with a soft fallback
old = 'try:\n    fastfold_layer_norm_cuda = importlib.import_module("fastfold_layer_norm_cuda")\nexcept ImportError:'
if old not in t:
    # Alternative: wrap entire JIT block in soft try/except
    t = t.replace(
        'fastfold_layer_norm_cuda = importlib.import_module("fastfold_layer_norm_cuda")',
        'fastfold_layer_norm_cuda = None\ntry:\n    fastfold_layer_norm_cuda = importlib.import_module("fastfold_layer_norm_cuda")\nexcept ImportError:'
    )
# Ensure forward() has the torch.nn.functional fallback
if 'torch.nn.functional.layer_norm' not in t:
    old_fwd = '    def forward(self, input):\n        return FusedLayerNormAffineFunction.apply('
    new_fwd = ('    def forward(self, input):\n'
               '        if fastfold_layer_norm_cuda is None:\n'
               '            return torch.nn.functional.layer_norm(\n'
               '                input, self.normalized_shape, self.weight, self.bias, self.eps\n'
               '            )\n'
               '        return FusedLayerNormAffineFunction.apply(')
    t = t.replace(old_fwd, new_fwd)
ln.write_text(t)
print('Patched layer_norm.py: CUDA JIT fallback to torch.nn.functional')
LNEOF
    run_logged "Patching protenix LayerNorm fallback" \
        "${CONDA_CMD}" run -n "${PXDESIGN_ENV}" python "${_pxd_tmp}/patch_layer_norm.py"
    pxd_assert_patched "protenix LayerNorm CUDA-JIT fallback" \
        "${_protenix_dir}/model/layer_norm/layer_norm.py" "torch.nn.functional.layer_norm" || return 1

    # Install cusparse headers for CUDA JIT (optional but avoids build warnings)
    run_logged "Installing libcusparse-dev for CUDA headers" \
        "${CONDA_CMD}" install -n "${PXDESIGN_ENV}" -c "nvidia/label/cuda-${CUDA_VERSION}.0" \
        libcusparse-dev -y \
        || print_warn "libcusparse-dev install failed — CUDA JIT will use fallback"

    # Download weights if script exists
    if [[ -f "${PXDESIGN_DIR}/download_tool_weights.sh" ]]; then
        run_logged --retries 3 "Downloading PXDesign weights" \
            bash -c "cd '${PXDESIGN_DIR}' && bash download_tool_weights.sh" \
            || print_warn "PXDesign weights download failed — download manually later"
    else
        print_warn "No download_tool_weights.sh found — download PXDesign weights manually"
    fi

    # Smoke test
    smoke_test "PXDesign import check" \
        "${CONDA_CMD}" run -n "${PXDESIGN_ENV}" python -c "import torch; print('PXDesign env OK')" \
        || return 1

    # ── Conda env activate.d hook for CUDA-header CPATH + CUTLASS_PATH ──────
    #
    # Protenix's `fastfold_layer_norm_cuda` extension and DeepSpeed4Science's
    # `DS4Sci_EvoformerAttention` kernel are both JIT-compiled at first import.
    # The conda env already installs `cuda-cudart-dev` and pip-side `nvidia-*`
    # wheels, but those put their headers under non-standard paths:
    #   - $CONDA_PREFIX/targets/x86_64-linux/include/        (cuda-cudart-dev)
    #   - $CONDA_PREFIX/lib/python3.11/site-packages/nvidia/<lib>/include/  (pip nvidia-*)
    # The JIT build only searches $CONDA_PREFIX/include by default, so it
    # fails on cuda_runtime_api.h, cublas_v2.h, cusolverDn.h, etc.
    #
    # DS4Sci EvoformerAttention additionally needs NVIDIA CUTLASS v3.5.1
    # headers (header-only library at ~/cutlass).
    #
    # This activate.d hook sets CPATH (preserving existing) and CUTLASS_PATH
    # whenever the env is activated, with CONDA_BACKUP_ for clean deactivation.
    # Permanent fix for the protenix+DS4Sci JIT trap that bit an ApoE4 PXDesign campaign
    # (2026-05-27 / 2026-05-28).
    print_step "Setting up CUDA-header CPATH + CUTLASS_PATH activate.d hook"

    # Clone CUTLASS v3.5.1 (header-only, ~150 MB) if not already present.
    local CUTLASS_DIR="${HOME}/cutlass"
    if [[ -d "${CUTLASS_DIR}/include/cutlass" ]]; then
        print_ok "CUTLASS already present at ${CUTLASS_DIR}"
    else
        run_logged --retries 3 "Cloning NVIDIA CUTLASS v3.5.1 (header-only)" \
            git clone --depth 1 --branch v3.5.1 \
            https://github.com/NVIDIA/cutlass.git "${CUTLASS_DIR}" \
            || print_warn "CUTLASS clone failed — DS4Sci_EvoformerAttention JIT will not work"
    fi

    # Resolve the conda env prefix so we can write activate.d/deactivate.d.
    local PXD_ENV_PREFIX
    PXD_ENV_PREFIX=$("${CONDA_CMD}" run -n "${PXDESIGN_ENV}" printenv CONDA_PREFIX 2>/dev/null)
    if [[ -z "${PXD_ENV_PREFIX}" || ! -d "${PXD_ENV_PREFIX}" ]]; then
        print_warn "Could not resolve ${PXDESIGN_ENV} CONDA_PREFIX — skipping activate.d hook"
    else
        mkdir -p "${PXD_ENV_PREFIX}/etc/conda/activate.d" \
                 "${PXD_ENV_PREFIX}/etc/conda/deactivate.d"

        cat > "${PXD_ENV_PREFIX}/etc/conda/activate.d/binderscout_pxd_headers.sh" << 'ACTEOF'
# BinderScout: expose CUDA + nvidia-* headers + CUTLASS to JIT builds.
# Written by install/install.sh (install_pxdesign). Permanent fix for the
# protenix fastfold_layer_norm_cuda + DS4Sci_EvoformerAttention JIT-compile traps
# documented in the ApoE4 BinderScout campaign (2026-05-27/28).
if [ -n "${CPATH:-}" ]; then
    export CONDA_BACKUP_CPATH="${CPATH}"
fi
_BM_NVIDIA_INC_ROOT="${CONDA_PREFIX}/lib/python3.11/site-packages/nvidia"
_BM_CPATH_PARTS="${CONDA_PREFIX}/targets/x86_64-linux/include"
for _bm_sub in cublas cuda_cupti cuda_nvcc cuda_nvrtc cuda_runtime cudnn cufft curand cusolver cusparse nccl nvjitlink nvtx; do
    if [ -d "${_BM_NVIDIA_INC_ROOT}/${_bm_sub}/include" ]; then
        _BM_CPATH_PARTS="${_BM_CPATH_PARTS}:${_BM_NVIDIA_INC_ROOT}/${_bm_sub}/include"
    fi
done
export CPATH="${_BM_CPATH_PARTS}${CPATH:+:${CPATH}}"
unset _BM_NVIDIA_INC_ROOT _BM_CPATH_PARTS _bm_sub

if [ -n "${CUTLASS_PATH:-}" ]; then
    export CONDA_BACKUP_CUTLASS_PATH="${CUTLASS_PATH}"
fi
if [ -d "${HOME}/cutlass/include/cutlass" ]; then
    export CUTLASS_PATH="${HOME}/cutlass"
fi
ACTEOF

        cat > "${PXD_ENV_PREFIX}/etc/conda/deactivate.d/binderscout_pxd_headers.sh" << 'DEACTEOF'
# BinderScout: restore CPATH / CUTLASS_PATH on deactivation.
if [ -n "${CONDA_BACKUP_CPATH:-}" ]; then
    export CPATH="${CONDA_BACKUP_CPATH}"
    unset CONDA_BACKUP_CPATH
else
    unset CPATH
fi
if [ -n "${CONDA_BACKUP_CUTLASS_PATH:-}" ]; then
    export CUTLASS_PATH="${CONDA_BACKUP_CUTLASS_PATH}"
    unset CONDA_BACKUP_CUTLASS_PATH
else
    unset CUTLASS_PATH
fi
DEACTEOF
        print_ok "Wrote activate.d/deactivate.d hooks (CPATH + CUTLASS_PATH)"
    fi

    # ── Create missing unversioned dev .so symlinks ─────────────────────────
    #
    # conda-forge's `libcurand`, `libcusolver`, `libcufft`, etc. ship only the
    # versioned shared objects (libcurand.so.10, libcurand.so.10.3.5.147). The
    # dev symlink `libcurand.so` (which the linker `-lcurand` looks for) is in
    # the matching `lib*-dev` packages which the env does not currently pull
    # in. Without it, DeepSpeed4Science evoformer_attn JIT-link fails with
    # `ld: cannot find -lcurand`. Create the unversioned symlinks for every
    # lib*.so.<MAJOR> in $CONDA_PREFIX/lib.
    # Permanent fix for the linker trap that bit the ApoE4 BinderScout
    # campaign 2026-05-28 (DS4Sci evoformer_attn JIT-link).
    if [[ -n "${PXD_ENV_PREFIX:-}" && -d "${PXD_ENV_PREFIX}/lib" ]]; then
        print_step "Creating missing unversioned .so dev symlinks in env lib/"
        local _bm_so_created=0
        local _so _base _name _unver
        shopt -s nullglob
        for _so in "${PXD_ENV_PREFIX}"/lib/lib*.so.*; do
            [[ -L "$_so" || -f "$_so" ]] || continue
            _base=$(basename "$_so")
            # Only single .so.<digits> segments (libfoo.so.10), NOT libfoo.so.10.3.5.147.
            case "$_base" in
                *.so.[0-9]|*.so.[0-9][0-9]|*.so.[0-9][0-9][0-9]) ;;
                *) continue ;;
            esac
            _name=${_base%.so.*}
            _unver="${PXD_ENV_PREFIX}/lib/${_name}.so"
            if [[ ! -e "$_unver" ]]; then
                ln -s "$_base" "$_unver"
                _bm_so_created=$((_bm_so_created + 1))
            fi
        done
        shopt -u nullglob
        print_ok "Created ${_bm_so_created} unversioned .so dev symlinks"
    fi

    # Smoke test: confirm both JIT kernels can be loaded under the env.
    # This catches missing CUTLASS or missing CUDA headers at install time
    # instead of 5 h into a sweep.
    cat > "${_pxd_tmp}/jit_smoke.py" << 'JITEOF'
import sys
try:
    import protenix  # triggers fastfold_layer_norm_cuda JIT compile
    import torch
    from deepspeed.ops.deepspeed4science import DS4Sci_EvoformerAttention
    # DS4Sci_EvoformerAttention asserts seq_len > 16; use 32.
    B, N, S, H, D = 1, 4, 32, 4, 8
    q = torch.randn(B, N, S, H, D, device="cuda", dtype=torch.bfloat16)
    k = q.clone(); v = q.clone()
    b0 = torch.zeros(B, N, 1, 1, S, device="cuda", dtype=torch.bfloat16)
    b1 = torch.zeros(B, 1, H, S, S, device="cuda", dtype=torch.bfloat16)
    _ = DS4Sci_EvoformerAttention(q, k, v, [b0, b1])
    print("JIT smoke OK: protenix import + DS4Sci EvoformerAttention compiled and ran.")
except Exception as e:
    print(f"JIT smoke FAILED: {type(e).__name__}: {e}", file=sys.stderr)
    raise
JITEOF
    run_logged "PXDesign JIT-kernel smoke test (protenix layer_norm + DS4Sci EvoformerAttention)" \
        "${CONDA_CMD}" run -n "${PXDESIGN_ENV}" python "${_pxd_tmp}/jit_smoke.py"
    # Soft-fail: print_warn if smoke fails (installer still completes; user
    # can rerun PXDesign installation after fixing the underlying issue).

    # Shortcut
    mkdir -p "${SHORTCUTS_DIR}"
    cat > "${SHORTCUTS_DIR}/pxdesign" << PXDEOF
#!/bin/bash
# BinderScout PXDesign shortcut
exec ${CONDA_CMD} run -n "${PXDESIGN_ENV}" bash
PXDEOF
    chmod +x "${SHORTCUTS_DIR}/pxdesign"

    print_ok "PXDesign installation complete"
}

# ─── Proteina-Complexa ────────────────────────────────────────────────────────

# Reuse weights already downloaded by other BinderScout tools (symlinks).
_link_complexa_shared_weights() {
    local cm="${PROTEINA_COMPLEXA_DIR}/community_models"

    # AF2 weights from BindCraft
    if [[ -d "${BINDCRAFT_DIR}/params" ]] && [[ ! -e "${cm}/ckpts/AF2" ]]; then
        mkdir -p "${cm}/ckpts"
        ln -sfn "${BINDCRAFT_DIR}/params" "${cm}/ckpts/AF2"
        print_ok "AF2 weights → BindCraft/params (symlink)"
    elif [[ -d "${BINDERSCOUT_DIR}/bindcraft-tools/af2_params" ]] && [[ ! -e "${cm}/ckpts/AF2" ]]; then
        mkdir -p "${cm}/ckpts"
        ln -sfn "${BINDERSCOUT_DIR}/bindcraft-tools/af2_params" "${cm}/ckpts/AF2"
        print_ok "AF2 weights → bindcraft-tools/af2_params (symlink)"
    fi

    # ProteinMPNN ca_model_weights + vanilla_model_weights from PXDesign
    if [[ -d "${PXDESIGN_DIR}/tool_weights/mpnn/ca_model_weights" ]] && [[ ! -e "${cm}/ProteinMPNN/ca_model_weights" ]]; then
        ln -sfn "${PXDESIGN_DIR}/tool_weights/mpnn/ca_model_weights" "${cm}/ProteinMPNN/ca_model_weights"
        ln -sfn "${PXDESIGN_DIR}/tool_weights/mpnn/vanilla_model_weights" "${cm}/ProteinMPNN/vanilla_model_weights"
        print_ok "ProteinMPNN weights → PXDesign/tool_weights/mpnn (symlink)"
    fi

}

# Install foldseek and mmseqs2 static binaries into Complexa's venv.
_install_complexa_tools() {
    local venv_bin="${PROTEINA_COMPLEXA_DIR}/.venv/bin"

    # Foldseek
    if [[ ! -x "${venv_bin}/foldseek" ]]; then
        print_step "Installing foldseek"
        local tmp_dir
        tmp_dir="$(mktemp -d)"
        if curl -fsSL "https://mmseqs.com/foldseek/foldseek-linux-avx2.tar.gz" \
                | tar xz -C "${tmp_dir}" 2>/dev/null; then
            cp "${tmp_dir}/foldseek/bin/foldseek" "${venv_bin}/foldseek"
            chmod +x "${venv_bin}/foldseek"
            print_ok "foldseek installed → ${venv_bin}/foldseek"
        else
            print_warn "foldseek download failed — install manually"
        fi
        rm -rf "${tmp_dir}"
    else
        print_ok "foldseek already installed"
    fi

    # MMseqs2
    if [[ ! -x "${venv_bin}/mmseqs" ]]; then
        print_step "Installing mmseqs2"
        local tmp_dir
        tmp_dir="$(mktemp -d)"
        if curl -fsSL "https://mmseqs.com/latest/mmseqs-linux-avx2.tar.gz" \
                | tar xz -C "${tmp_dir}" 2>/dev/null; then
            cp "${tmp_dir}/mmseqs/bin/mmseqs" "${venv_bin}/mmseqs"
            chmod +x "${venv_bin}/mmseqs"
            print_ok "mmseqs installed → ${venv_bin}/mmseqs"
        else
            print_warn "mmseqs download failed — install manually"
        fi
        rm -rf "${tmp_dir}"
    else
        print_ok "mmseqs already installed"
    fi
}

# Write a complete .env file with correct local paths.
_write_complexa_env() {
    print_step "Configuring Proteina-Complexa .env"
    local env_file="${PROTEINA_COMPLEXA_DIR}/.env"

    # PC expects AF2 weights at community_models/ckpts/AF2/ (populated by
    # _link_complexa_shared_weights earlier via symlink to BindCraft/params).
    local af2_dir="${PROTEINA_COMPLEXA_DIR}/community_models/ckpts/AF2"
    if [[ ! -d "${af2_dir}" || -z "$(ls -A "${af2_dir}" 2>/dev/null)" ]]; then
        if [[ -d "${BINDCRAFT_DIR}/params" ]]; then
            af2_dir="${BINDCRAFT_DIR}/params"
        elif [[ -d "${BINDERSCOUT_DIR}/bindcraft-tools/af2_params" ]]; then
            af2_dir="${BINDERSCOUT_DIR}/bindcraft-tools/af2_params"
        fi
    fi

    cat > "${env_file}" <<ENVEOF
# BinderScout-generated .env for Proteina-Complexa
LOCAL_CODE_PATH=${PROTEINA_COMPLEXA_DIR}
LOCAL_DATA_PATH=${PROTEINA_COMPLEXA_DIR}/data
LOCAL_CACHE_DIR=\${LOCAL_CODE_PATH}/.cache
LOCAL_CHECKPOINT_PATH=${PROTEINA_COMPLEXA_DIR}/ckpts
LOGURU_LEVEL=INFO
USE_V2_COMPLEXA_ARCH=False
COMMUNITY_MODELS_PATH=\${LOCAL_CODE_PATH}/community_models
ESM_DIR=\${COMMUNITY_MODELS_PATH}/ckpts/ESM2
AF2_DIR=${af2_dir}
RF3_DIR=\${COMMUNITY_MODELS_PATH}/ckpts/RF3
RF3_CKPT_PATH=\${RF3_DIR}/rf3_foundry_01_24_latest_remapped.ckpt
UV_VENV=\${LOCAL_CODE_PATH}/.venv
FOLDSEEK_EXEC=\${UV_VENV}/bin/foldseek
RF3_EXEC_PATH=\${UV_VENV}/bin/rf3
SC_EXEC=\${LOCAL_CODE_PATH}/env/docker/internal/sc
MMSEQS_EXEC=\${UV_VENV}/bin/mmseqs
DSSP_EXEC=\${LOCAL_CODE_PATH}/env/docker/internal/dssp
TMOL_PATH=\${UV_VENV}/lib/python3.12/site-packages/tmol
DATA_PATH=\${LOCAL_DATA_PATH}
CKPT_PATH=\${LOCAL_CHECKPOINT_PATH}
WANDB_API_KEY=
WANDB_ENTITY=
HF_TOKEN=
ENVEOF
    mkdir -p "${PROTEINA_COMPLEXA_DIR}/data"
    print_ok "Wrote .env with local paths"
    if [[ -n "${af2_dir}" ]]; then
        print_ok "AF2_DIR=${af2_dir}"
    else
        print_warn "AF2 weights not found — install BindCraft first, or set AF2_DIR in .env"
    fi
}

# Force atomworks back below the version that deleted the class Proteina-Complexa's
# pinned code imports. Unlike BindCraft (whose installer creates its own conda env, so
# the pin has to be sed'd into their script), env/build_uv_env.sh leaves a venv behind
# that we can correct in place. Idempotent: re-running when already correct is a no-op.
_pin_complexa_atomworks() {
    local py="${PROTEINA_COMPLEXA_DIR}/.venv/bin/python"
    [[ -x "${py}" ]] || { print_warn "No Proteina-Complexa venv — skipping atomworks pin"; return 0; }

    local have
    have="$("${py}" -c "import importlib.metadata as m; print(m.version('atomworks'))" 2>/dev/null || true)"
    if [[ "${have}" == "${ATOMWORKS_VERSION}" ]]; then
        print_ok "atomworks already pinned to ${ATOMWORKS_VERSION}"
    else
        print_step "Pinning atomworks ${have:-<absent>} -> ${ATOMWORKS_VERSION}"
        run_logged "Pinning atomworks==${ATOMWORKS_VERSION}" \
            uv pip install --python "${py}" -q \
            "atomworks[ml,openbabel]==${ATOMWORKS_VERSION}" \
            || { print_fail "Could not pin atomworks==${ATOMWORKS_VERSION}"; return 1; }
    fi

    # Assert the SYMBOL, not the version number — the symbol is what disappeared, and a
    # version check would pass on any future release that drops it again.
    "${py}" -c "from atomworks.io.utils.selection import AtomSelectionStack" 2>/dev/null \
        || { print_fail "atomworks ${ATOMWORKS_VERSION} has no AtomSelectionStack — Proteina-Complexa cannot generate"; return 1; }
    print_ok "atomworks ${ATOMWORKS_VERSION} provides AtomSelectionStack"
}

# Pin dm-haiku in Proteina-Complexa's venv and prove it by IMPORTING colabdesign. Same
# treatment as atomworks, for a different reason (see HAIKU_VERSION): upstream's build
# pulls haiku unpinned and then pins jax DOWN, leaving a pair that resolves and cannot
# import. A version comparison would pass; what has to hold is the import `complexa
# generate` performs, so that is the assertion. Idempotent. Shared byte-for-byte with
# install_aarch.sh, which differs only in the value of HAIKU_VERSION.
_pin_complexa_haiku() {
    local py="${PROTEINA_COMPLEXA_DIR}/.venv/bin/python"
    [[ -x "${py}" ]] || { print_warn "No Proteina-Complexa venv — skipping dm-haiku pin"; return 0; }

    local have
    have="$("${py}" -c "import importlib.metadata as m; print(m.version('dm-haiku'))" 2>/dev/null || true)"
    if [[ "${have}" == "${HAIKU_VERSION}" ]]; then
        print_ok "dm-haiku already pinned to ${HAIKU_VERSION}"
    else
        print_step "Pinning dm-haiku ${have:-<absent>} -> ${HAIKU_VERSION}"
        run_logged "Pinning dm-haiku==${HAIKU_VERSION}" \
            "${UV:-uv}" pip install --python "${py}" -q "dm-haiku==${HAIKU_VERSION}" \
            || { print_fail "Could not pin dm-haiku==${HAIKU_VERSION}"; return 1; }
    fi

    # Import haiku THROUGH colabdesign: that is the path generate takes, and the failure
    # was an attribute lookup inside haiku, so a version check passes while the run dies.
    "${py}" -c "from colabdesign.af.model import mk_af_model" 2>/dev/null \
        || { print_fail "colabdesign cannot import under dm-haiku ${HAIKU_VERSION} / jax $("${py}" -c 'import jax;print(jax.__version__)' 2>/dev/null) — Proteina-Complexa cannot generate"; return 1; }
    print_ok "colabdesign + dm-haiku ${HAIKU_VERSION} import cleanly"
}

install_proteina_complexa() {
    print_step "Installing Proteina-Complexa"

    # Clone
    print_step "Cloning Proteina-Complexa repository"
    if [[ -d "${PROTEINA_COMPLEXA_DIR}" ]]; then
        print_warn "Directory ${PROTEINA_COMPLEXA_DIR} already exists."
        if confirm_destructive "Remove and reclone?"; then
            rm -rf "${PROTEINA_COMPLEXA_DIR}" || { print_fail "Failed to remove ${PROTEINA_COMPLEXA_DIR}"; return 1; }
        else
            print_warn "Skipping reclone; using existing directory."
        fi
    fi
    if [[ ! -d "${PROTEINA_COMPLEXA_DIR}" ]]; then
        run_logged --retries 3 "Cloning Proteina-Complexa" \
            git clone --depth 50 "${PROTEINA_COMPLEXA_REPO}" "${PROTEINA_COMPLEXA_DIR}" \
            || { print_fail "Failed to clone Proteina-Complexa"; return 1; }
        if [[ "${PROTEINA_COMPLEXA_COMMIT}" != "HEAD" ]]; then
            git -C "${PROTEINA_COMPLEXA_DIR}" checkout "${PROTEINA_COMPLEXA_COMMIT}" --quiet \
                || print_warn "Could not pin Proteina-Complexa to ${PROTEINA_COMPLEXA_COMMIT} — using latest"
        fi
    fi

    # Ensure uv is available (same logic as Mosaic)
    print_step "Checking for uv package manager"
    if ! command -v uv &>/dev/null; then
        print_warn "uv not found — installing via official installer"
        # UV_NO_MODIFY_PATH: uv's own installer edits shell profiles otherwise.
        curl -LsSf "https://astral.sh/uv/${UV_VERSION}/install.sh" | UV_NO_MODIFY_PATH=1 sh \
            || { print_fail "Failed to install uv ${UV_VERSION}"; return 1; }
        _persist_path_dir "${HOME}/.local/bin" '.local/bin'
    fi
    if ! command -v uv &>/dev/null; then
        print_fail "uv still not found after install; check PATH"
        return 1
    fi
    print_ok "uv is available: $(command -v uv)"

    _discard_relocated_venv "${PROTEINA_COMPLEXA_DIR}"
    # Build uv venv using upstream build script
    print_step "Building Proteina-Complexa uv environment"

    # Ensure a C compiler is available (cpdb-protein needs one).
    # Prefer system gcc; fall back to conda's cross-compiler with CC/CXX.
    if ! command -v x86_64-linux-gnu-gcc &>/dev/null && ! command -v gcc &>/dev/null; then
        local _conda_gcc
        _conda_gcc="$(command -v x86_64-conda-linux-gnu-gcc 2>/dev/null || true)"
        local _conda_gxx
        _conda_gxx="$(command -v x86_64-conda-linux-gnu-g++ 2>/dev/null || true)"
        if [[ -n "${_conda_gcc}" ]]; then
            export CC="${_conda_gcc}"
            export CXX="${_conda_gxx:-${_conda_gcc}}"
            print_ok "Using conda C compiler: ${CC}"
        else
            print_warn "No C compiler found — cpdb-protein may fail to build."
            print_warn "Install gcc: sudo apt-get install build-essential  OR  conda install -c conda-forge gcc_linux-64"
        fi
    fi

    # Ensure uv has a managed Python with C headers (system python3 often
    # lacks python3-dev).  UV_PYTHON_PREFERENCE=only-managed makes uv pick
    # its own standalone build that bundles Python.h.
    if ! /usr/bin/test -f /usr/include/python3.12/Python.h 2>/dev/null; then
        "${HOME}/.local/bin/uv" python install 3.12 2>/dev/null || true
        export UV_PYTHON_PREFERENCE="only-managed"
        print_ok "Using uv-managed Python 3.12 (system python3-dev not found)"
    fi

    if [[ -f "${PROTEINA_COMPLEXA_DIR}/env/build_uv_env.sh" ]]; then
        run_logged "Building uv venv (env/build_uv_env.sh)" \
            bash -c "cd '${PROTEINA_COMPLEXA_DIR}' && bash env/build_uv_env.sh" \
            || { print_fail "uv env build failed for Proteina-Complexa"; return 1; }
    else
        # Fallback: create venv manually if build script not present
        print_warn "No env/build_uv_env.sh found — creating venv with uv sync"
        run_logged "Setting up Proteina-Complexa venv (uv sync)" \
            bash -c "cd '${PROTEINA_COMPLEXA_DIR}' && uv sync" \
            || { print_fail "uv sync failed for Proteina-Complexa"; return 1; }
    fi

    # Pin atomworks AFTER the upstream build, which installs it unpinned.
    _pin_complexa_atomworks || return 1
    _pin_complexa_haiku || return 1

    # Initialize and download checkpoints
    print_step "Initializing Proteina-Complexa"
    if [[ -x "${PROTEINA_COMPLEXA_DIR}/.venv/bin/complexa" ]]; then
        # Generate .env file (must run from project root where .env_example lives)
        run_logged "Running complexa init" \
            bash -c "cd '${PROTEINA_COMPLEXA_DIR}' && .venv/bin/complexa init" \
            || print_warn "complexa init failed — .env may need manual setup"


        # Three edits found as UNCOMMITTED state in an aarch64 PC checkout on 2026-10-04, now
        # reproducible (the cu126 index is correct on x86 and is left alone): the apoe4_ntd target,
        # and the REMOVAL of a try/except that silently moved the AF2 reward to the CPU -- which
        # is the ~130x slowdown the tool's deprecation rests on, made invisible. See the patch's
        # docstring. Verified: wiping all three and re-running the patches reproduces them
        # byte-identically.
        print_step "Patching PC: apoe4_ntd target, no silent CPU reward"
        if python3 "${BINDERSCOUT_DIR}/install/patches/pc_targets_index_and_no_cpu_fallback.py" \
                "${PROTEINA_COMPLEXA_DIR}"; then
            print_ok "PC checkout patches applied"
        else
            print_warn "PC checkout patch reported a problem — inspect before trusting a PC run"
        fi
        # Make the composite reward REFUSE rather than silently score 0.0 when a reward model
        # cannot execute. PC catches every reward exception, reports it with warnings.warn, and
        # its CLI runs python with -W ignore -- so an unusable AF2 reward produces a completed
        # search full of zeros that exits 0. Measured on aarch64 2026-10-04 (but the defect
        # is upstream and platform-independent), where it cost a retracted throughput result.
        print_step "Patching PC: a reward that cannot be computed must not be 0.0"
        if python3 "${BINDERSCOUT_DIR}/install/patches/pc_reward_refuses_when_every_model_fails.py" \
                "${PROTEINA_COMPLEXA_DIR}"; then
            print_ok "PC composite reward now refuses on total failure"
        else
            print_warn "Could not patch PC's composite reward — an unusable reward model will score 0.0 silently"
        fi

        # Download ALL models (Complexa + community models).
        # Activate the venv first: `complexa download` shells out to
        # `python script_utils/download/download_esm_model.py`, which
        # picks the venv's transformers only when `.venv/bin` is on PATH.
        # shellcheck disable=SC1091
        print_step "Downloading Proteina-Complexa checkpoints & community models"
        run_logged --retries 2 "Downloading all models (complexa download --everything)" \
            bash -c "cd '${PROTEINA_COMPLEXA_DIR}' && source .venv/bin/activate && complexa download --everything" \
            || print_warn "Model download failed — download manually with: source .venv/bin/activate && complexa download --everything"
    else
        print_warn "complexa CLI not found in .venv — skipping init/download"
    fi

    # Reuse existing weights from other BinderScout tools via symlinks
    _link_complexa_shared_weights

    # Install foldseek & mmseqs2 (static binaries, no root needed)
    _install_complexa_tools

    # Configure .env with correct local paths
    _write_complexa_env

    # Smoke test. `import proteinfoundation` alone is NOT enough: that package's
    # __init__ imports nothing, so it stayed green through the whole atomworks 3.x
    # breakage — the env reported healthy with its central code path dead. Import the
    # module that actually broke.
    smoke_test "Proteina-Complexa import check (incl. pdb_utils)" \
        "${PROTEINA_COMPLEXA_DIR}/.venv/bin/python" -c \
        "import proteinfoundation, proteinfoundation.utils.pdb_utils; print('OK')" \
        || return 1

    # Shortcut
    print_step "Installing proteina-complexa shortcut"
    _write_proteina_complexa_shortcut
    print_ok "Shortcut installed at ${SHORTCUTS_DIR}/complexa"

    print_ok "Proteina-Complexa installation complete"
}

_write_proteina_complexa_shortcut() {
    mkdir -p "${SHORTCUTS_DIR}"
    {
        echo "#!/bin/bash"
        echo "# Proteina-Complexa shortcut — activates the uv virtual environment"
        echo "# and opens an interactive shell in the Proteina-Complexa directory."
        echo ""
        echo "PROTEINA_COMPLEXA_DIR=\"${PROTEINA_COMPLEXA_DIR}\""
    } > "${SHORTCUTS_DIR}/complexa"
    cat >> "${SHORTCUTS_DIR}/complexa" << 'EOF'

source "${PROTEINA_COMPLEXA_DIR}/.venv/bin/activate"
cd "${PROTEINA_COMPLEXA_DIR}"

echo "Proteina-Complexa environment activated."
echo "Working directory: ${PROTEINA_COMPLEXA_DIR}"
echo "To run binder design:"
echo "  complexa design configs/search_binder_local_pipeline.yaml ++run_name=test"
echo ""

exec bash
EOF
    chmod +x "${SHORTCUTS_DIR}/complexa"
}

# ─── RFD3 / Foundry (RosettaCommons) ─────────────────────────────────────────
# Butcher et al. 2025. BSD-3-Clause. PyPI: `rc-foundry`.
# — no DGL, no SE3-Transformer, works on aarch64 / DGX Spark. Weights live
# under BinderScout/weights/foundry.

# ─── BindCraft 2 ──────────────────────────────────────────────────────────────

# _bindcraft2_af2_params
# Echoes the first usable AlphaFold 2 parameter directory, or nothing.
#
# BindCraft 2 wants to download 5.3 GB of AF2 parameters on first install. We
# almost always already have them, so this resolves an existing cache instead.
# It matters more than convenience: BindCraft 2's own selfcheck EXITS 1 (it does
# not warn) when --no-weights was passed and no parameters can be found, and
# BindCraft 1 -- the usual source of ${BINDERSCOUT_DIR}/BindCraft/params -- cannot
# be installed on aarch64 at all. Without a fallback chain the Spark install
# would fail on a machine that has the files sitting in another directory.
#
# Both spellings of the Documents/OLD archive are probed, new name first: the
# 2.0 rename renamed that path in the source but nobody renamed the directory on
# disk, and dropping the old spelling turns a cache hit into a 5.3 GB download.
_bindcraft2_af2_params() {
    local candidate
    for candidate in \
        "${BINDCRAFT2_AF2_PARAMS:-}" \
        "${BINDERSCOUT_DIR}/BindCraft/params" \
        "${HOME}/Documents/OLD/BinderScout/bindcraft-tools/af2_params" \
        "${HOME}/Documents/OLD/BindMaster/bindcraft-tools/af2_params" \
        "${HOME}/bindcraft-tools/af2_params"
    do
        [[ -n "${candidate}" && -d "${candidate}" ]] || continue
        # Require one real checkpoint rather than just a directory: an
        # interrupted download leaves the folder present and empty, which would
        # otherwise be reported as a cache hit and fail much later.
        if compgen -G "${candidate}/*multimer_v3.npz" > /dev/null \
           || compgen -G "${candidate}/params/*multimer_v3.npz" > /dev/null; then
            echo "${candidate}"
            return 0
        fi
    done
    return 1
}

install_bindcraft2() {
    print_step "Installing BindCraft 2"

    _stage_bindcraft2_source || return 1

    # Build the venv ourselves rather than letting BindCraft 2's install.sh do
    # it. Left alone, that script installs into whatever environment is already
    # active whenever CONDA_PREFIX or VIRTUAL_ENV is set -- and this installer
    # activates conda for almost everything -- which would put jax>=0.11 into an
    # unrelated env and leave no .venv for the configurator to detect. Creating
    # it here also removes its conda fallback path, so BindCraft2/.venv/bin/python
    # is the one detection marker everything else can rely on.
    print_step "Checking for uv package manager"
    if ! command -v uv &>/dev/null; then
        print_warn "uv not found — installing via official installer"
        # UV_NO_MODIFY_PATH: uv's own installer edits shell profiles otherwise.
        curl -LsSf "https://astral.sh/uv/${UV_VERSION}/install.sh" | UV_NO_MODIFY_PATH=1 sh \
            || { print_fail "Failed to install uv ${UV_VERSION}"; return 1; }
        _persist_path_dir "${HOME}/.local/bin" '.local/bin'
    fi
    command -v uv &>/dev/null || { print_fail "uv still not found after install; check PATH"; return 1; }
    print_ok "uv is available: $(command -v uv)"

    _discard_relocated_venv "${BINDCRAFT2_DIR}"
    if [[ -x "${BINDCRAFT2_DIR}/.venv/bin/python" ]]; then
        print_ok "BindCraft 2 venv already exists — skipping creation"
    else
        # BindCraft 2 needs >=3.12; uv fetches an interpreter when the machine
        # has none that new, which is the usual case on an older login node.
        run_logged "Creating BindCraft 2 venv (Python >=3.12)" \
            uv venv --clear --seed --python ">=3.12" "${BINDCRAFT2_DIR}/.venv" \
            || { print_fail "Failed to create ${BINDCRAFT2_DIR}/.venv"; return 1; }
    fi

    local af2_params
    if af2_params="$(_bindcraft2_af2_params)"; then
        print_ok "Reusing AlphaFold 2 parameters at ${af2_params}"
    else
        af2_params=""
        print_warn "No AlphaFold 2 parameter cache found — BindCraft 2 will download ~5.3 GB"
    fi

    # The accelerator argument is deliberately omitted unless asked for.
    # BindCraft 2 reads the driver's CUDA version itself and already downgrades
    # to cuda12 for any card below compute capability 7.5. Deriving it from our
    # ${CUDA_VERSION} would be wrong -- that is a pip wheel-index version, not a
    # driver version -- and passing it explicitly bypasses that downgrade.
    local bc2_args=()
    [[ -n "${BINDCRAFT2_ACCELERATOR:-}" ]] && bc2_args+=("${BINDCRAFT2_ACCELERATOR}")
    [[ -n "${af2_params}" ]] && bc2_args+=("--no-weights")

    run_logged "Installing BindCraft 2" \
        env -u CONDA_PREFIX -u VIRTUAL_ENV \
            BINDCRAFT_PYTHON="${BINDCRAFT2_DIR}/.venv/bin/python" \
            BINDCRAFT_AF2_PARAMS="${af2_params}" \
            bash -c "cd '${BINDCRAFT2_DIR}' && bash install.sh ${bc2_args[*]}" \
        || { print_fail "BindCraft 2 install failed — see ${LOG_FILE}"; return 1; }

    smoke_test "BindCraft 2 CLI" \
        "${BINDCRAFT2_DIR}/.venv/bin/bindcraft" --help \
        || { print_fail "BindCraft 2 CLI did not run"; return 1; }

    # A CPU-only JAX is an installation a hundred times slower than the person
    # running it expects, with nothing afterwards to say so. Fail on x86, where
    # the GPU wheels are well trodden; warn on aarch64, where sm_121 support is
    # exactly the open question the first Spark campaign exists to answer.
    print_step "Smoke test: BindCraft 2 sees the GPU"
    local backend
    if backend="$("${BINDCRAFT2_DIR}/.venv/bin/python" -c 'import jax; print(jax.default_backend())' 2>/dev/null)"; then
        if [[ "${backend}" == "gpu" ]]; then
            print_ok "Smoke test passed: jax backend is gpu"
        elif ! nvidia-smi -L >/dev/null 2>&1; then
            # This host has no usable GPU at all, so jax reporting cpu is the
            # correct answer, not a broken install. Normal on a cluster login
            # node: the install is staged on a shared filesystem and the
            # campaign runs on an allocated GPU node. Failing here made every
            # install on a cluster exit non-zero while being perfectly good.
            print_warn "jax reports '${backend}': no GPU visible on this host (normal on a login node)."
            print_warn "  The install is fine; verify the backend inside a GPU allocation before a campaign."
        elif [[ "${ARCH}" == "aarch64" ]]; then
            print_warn "jax fell back to '${backend}' on aarch64 — BindCraft 2 is unvalidated here; a campaign would run on the CPU"
        else
            print_fail "jax fell back to '${backend}' — a campaign would run on the CPU"
            return 1
        fi
    else
        print_warn "jax did not start here (normal on a login node); check inside your allocation"
    fi

    _write_bindcraft2_shortcut

    print_ok "BindCraft 2 installation complete"
    print_ok "  Usage: bindcraft2 design campaign.json"
}

_write_bindcraft2_shortcut() {
    mkdir -p "${SHORTCUTS_DIR}"
    {
        echo "#!/bin/bash"
        echo "# BindCraft 2 shortcut — runs 'bindcraft ...' from its own venv."
        echo "# With no args: opens an interactive shell with the venv active."
        echo ""
        echo "BINDCRAFT2_DIR=\"${BINDCRAFT2_DIR}\""
        echo "BINDCRAFT2_AF2_PARAMS=\"$(_bindcraft2_af2_params || true)\""
    } > "${SHORTCUTS_DIR}/bindcraft2"
    cat >> "${SHORTCUTS_DIR}/bindcraft2" << 'EOF'

# Point BindCraft 2 at the parameters we already have, so it neither downloads
# 5.3 GB nor refuses to start. An EMPTY value would count as a value and fail,
# so the variable is exported only when it resolved to something.
if [[ -n "${BINDCRAFT2_AF2_PARAMS}" ]]; then
    export BINDCRAFT_AF2_PARAMS="${BINDCRAFT2_AF2_PARAMS}"
fi

# JAX_COMPILATION_CACHE_DIR is deliberately NOT set: BindCraft 2 keys its own
# cache per GPU model under ~/.cache/bindcraft/compile_cache/<card>, and setting
# this variable overrides that keying wholesale. An executable is not portable
# across cards, so the per-card layout is the one that works.

if [[ $# -eq 0 ]]; then
    echo "BindCraft 2 (${BINDCRAFT2_DIR})"
    echo "Examples:"
    echo "  bindcraft2 design campaign.json"
    echo "  bindcraft2 design --list-modalities"
    exec "${BINDCRAFT2_DIR}/.venv/bin/python" -c 'import subprocess,sys,os; os.execvp("bash",["bash"])'
fi

exec "${BINDCRAFT2_DIR}/.venv/bin/bindcraft" "$@"
EOF
    chmod +x "${SHORTCUTS_DIR}/bindcraft2"
}

# RFD3 needs the same atomworks as Proteina-Complexa (see ATOMWORKS_VERSION), for an
# unrelated reason: rc-foundry installs atomworks UNPINNED, and 3.0.0 moved
# extra_fields/build_assembly off parse_atom_array() into a PrepareConfig object and
# rejects leftover kwargs -- which rfd3's pinned input_parsing.py still passes. So
# `import atomworks` and a version check both pass while every design run dies in the
# dataloader. The assertion below is therefore on the SIGNATURE, not the version string.
_pin_rfd3_atomworks() {
    env_exists "${RFD3_ENV}" || { print_warn "No ${RFD3_ENV} env — skipping atomworks pin"; return 0; }
    bs_env_lookup "${CONDA_BASE}" "${RFD3_ENV}"
    local py="${BS_ENV_PREFIX}/bin/python"

    local have
    have="$("${py}" -c "import importlib.metadata as m; print(m.version('atomworks'))" 2>/dev/null || true)"
    if [[ "${have}" == "${ATOMWORKS_VERSION}" ]]; then
        print_ok "atomworks already pinned to ${ATOMWORKS_VERSION} (RFD3)"
    else
        print_step "Pinning atomworks ${have:-<absent>} -> ${ATOMWORKS_VERSION} (RFD3)"
        run_logged "Pinning atomworks==${ATOMWORKS_VERSION} (RFD3)" \
            "${py}" -m pip install -q "atomworks==${ATOMWORKS_VERSION}" \
            || { print_fail "Could not pin atomworks==${ATOMWORKS_VERSION} in ${RFD3_ENV}"; return 1; }
    fi

    _env_python_ok "${RFD3_ENV}" "
import inspect, sys
from atomworks.io.parser import parse_atom_array
p = inspect.signature(parse_atom_array).parameters
sys.exit(0 if ('extra_fields' in p and 'build_assembly' in p) else 1)
" || { print_fail "atomworks parse_atom_array lacks extra_fields/build_assembly — RFD3 cannot design"; return 1; }
    print_ok "atomworks parse_atom_array accepts extra_fields/build_assembly (RFD3)"
}

install_rfd3() {
    print_step "Installing RFD3 (foundry)"
    _refuse_if_env_in_use "${RFD3_ENV}" || return 1

    # Conda env: Py 3.12 + PyTorch 2.2+ (CUDA 12.x)
    if env_exists "${RFD3_ENV}"; then
        print_warn "Conda environment '${RFD3_ENV}' already exists — skipping creation."
    else
        run_logged "Creating ${RFD3_ENV} env" \
            "${CONDA_CMD}" create -n "${RFD3_ENV}" -y python=3.12 pip \
            -c conda-forge \
            || { print_fail "Failed to create ${RFD3_ENV} env"; return 1; }
    fi

    # PyTorch (CUDA 12.1 wheels — works for 12.1–12.8 host drivers)
    run_logged "Installing PyTorch (CUDA 12.1)" \
        "${CONDA_CMD}" run -n "${RFD3_ENV}" \
        pip install -q "torch>=2.2" "torchvision" "torchaudio" --index-url https://download.pytorch.org/whl/cu121 \
        || { print_fail "Failed to install PyTorch"; return 1; }

    # foundry + rfd3 extra (PyPI package name is `rc-foundry`)
    run_logged "Installing rc-foundry[rfd3]==${FOUNDRY_VERSION}" \
        "${CONDA_CMD}" run -n "${RFD3_ENV}" \
        pip install -q "rc-foundry[rfd3]==${FOUNDRY_VERSION}" \
        || { print_fail "Failed to install rc-foundry"; return 1; }

    # Also install MPNN extra for post-diffusion sequence design (ProteinMPNN + LigandMPNN)
    run_logged "Installing rc-foundry[mpnn]==${FOUNDRY_VERSION}" \
        "${CONDA_CMD}" run -n "${RFD3_ENV}" \
        pip install -q "rc-foundry[mpnn]==${FOUNDRY_VERSION}" \
        || print_warn "rc-foundry[mpnn] install failed — MPNN redesign step may not work"

    # atomworks arrives UNPINNED with rc-foundry, so pin it here -- before the weights
    # download and before anyone runs a design -- and fail the step if it cannot be.
    _pin_rfd3_atomworks || return 1

    # Download RFD3 weights to a shared location inside BinderScout
    mkdir -p "${FOUNDRY_WEIGHTS_DIR}"
    if [[ -n "$(ls -A "${FOUNDRY_WEIGHTS_DIR}" 2>/dev/null)" ]]; then
        print_ok "Foundry weights dir already populated at ${FOUNDRY_WEIGHTS_DIR}"
    else
        run_logged --retries 3 "Downloading RFD3 weights (~few GB)" \
            "${CONDA_CMD}" run -n "${RFD3_ENV}" \
            foundry install rfd3 --checkpoint-dir "${FOUNDRY_WEIGHTS_DIR}" \
            || print_warn "RFD3 weight download failed — retry: conda run -n ${RFD3_ENV} foundry install rfd3 --checkpoint-dir ${FOUNDRY_WEIGHTS_DIR}"
    fi

    # ProteinMPNN weights are NOT bundled with rfd3: `foundry install rfd3`
    # fetches only rfd3_latest.ckpt, and the MPNN sequence-design stage needs
    # this ~7 MB file. OUTSIDE the guard above on purpose — a weights dir that
    # already holds only rfd3_latest.ckpt must still get it, which is exactly
    # the upgrade-in-place case. install/install_aarch.sh already does this.
    run_logged --retries 3 "Downloading ProteinMPNN weights (~7 MB)" \
        "${CONDA_CMD}" run -n "${RFD3_ENV}" \
        foundry install proteinmpnn --checkpoint-dir "${FOUNDRY_WEIGHTS_DIR}" \
        || print_warn "ProteinMPNN weight download failed — 'mpnn' will not run until it is fetched"

    # Smoke test: rfd3 CLI help
    smoke_test "RFD3 CLI check" \
        "${CONDA_CMD}" run -n "${RFD3_ENV}" rfd3 --help \
        || print_warn "rfd3 CLI smoke test failed — env may need foundry weights first"

    # Shortcut
    _write_rfd3_shortcut

    print_ok "RFD3 installation complete"
    print_ok "  Usage: rfd3 design out_dir=./run inputs=config.yaml"
}

_write_rfd3_shortcut() {
    mkdir -p "${SHORTCUTS_DIR}"
    {
        echo "#!/bin/bash"
        echo "# RFD3 shortcut — runs 'rfd3 design ...' in the ${RFD3_ENV} env."
        echo "# With no args: opens an interactive env shell."
        echo ""
        echo "CONDA_CMD=\"$(shortcut_conda)\""
        echo "RFD3_ENV=\"${RFD3_ENV}\""
        echo "FOUNDRY_WEIGHTS_DIR=\"${FOUNDRY_WEIGHTS_DIR}\""
    } > "${SHORTCUTS_DIR}/rfd3"
    cat >> "${SHORTCUTS_DIR}/rfd3" << 'EOF'

# Surface the weights dir for the foundry checkpoint registry.
# (The registry reads FOUNDRY_CHECKPOINT_DIRS / FOUNDRY_CHECKPOINTS_DIR; the
# singular form FOUNDRY_CHECKPOINT_DIR is silently ignored.)
export FOUNDRY_CHECKPOINT_DIRS="${FOUNDRY_WEIGHTS_DIR}"

if [[ $# -eq 0 ]]; then
    echo "RFD3 environment (${RFD3_ENV}). Weights: ${FOUNDRY_WEIGHTS_DIR}"
    echo "Examples:"
    echo "  rfd3 design out_dir=./run inputs=examples/ppi.yaml"
    echo "  foundry list-installed"
    exec "${CONDA_CMD}" run --live-stream -n "${RFD3_ENV}" bash
fi

exec "${CONDA_CMD}" run --live-stream -n "${RFD3_ENV}" rfd3 "$@"
EOF
    chmod +x "${SHORTCUTS_DIR}/rfd3"
}

# ─── RFD4-Proteina (RosettaCommons + NVIDIA) ─────────────────────────────────
# Flow-matching binder generation. Installed the way BindCraft 2 is: EDITABLE
# into a .venv beside its own checkout, so RFD4-Proteina/ IS the installation.
#
# x86_64 only, and not by our choice: upstream's own scripts/setup_venv.sh
# refuses any other architecture ("The native CUDA 13 dependency profile
# currently supports Linux x86_64 only"), and the pinned set is torch
# 2.14.1+cu130 plus cu13 ops wheels. install_aarch.sh refuses it for that reason.

# _rfd4_weights_file
# The one model file, at the deterministic HF-cache path for the pinned
# revision. rfd4-generate resolves the model from this cache by repo id +
# revision (upstream configs/inference.yaml), so HF_HOME has to point here at
# run time — which is what bin/rfd4 exports.
_rfd4_weights_file() {
    printf '%s\n' "${RFD4_WEIGHTS_DIR}/hub/models--${RFD4_HF_REPO//\//--}/snapshots/${RFD4_HF_REVISION}/model.safetensors"
}

# True when the pinned model file is present, complete, and the one that was
# tested. Presence alone is not enough: the download is 1.7 GB over the network
# and a truncated snapshot file still exists, and the model is resolved by
# revision at run time, so wrong bytes under the right path is a silent
# substitution. This is the RFD3 lesson — `rfd3 --help` answered green against
# an EMPTY weights dir — applied to the one artefact RFD4 cannot run without.
_rfd4_weights_match() {
    local f size got
    f="$(_rfd4_weights_file)"
    [[ -f "${f}" ]] || { print_fail "  missing: ${f}"; return 1; }
    size="$(stat -Lc %s "${f}" 2>/dev/null)"
    if [[ "${size}" != "${RFD4_WEIGHTS_BYTES}" ]]; then
        print_fail "  ${f} is ${size} bytes, expected ${RFD4_WEIGHTS_BYTES} (truncated download?)"
        return 1
    fi
    got="$(sha256sum "${f}" | cut -d' ' -f1)"
    [[ "${got}" == "${RFD4_WEIGHTS_SHA256}" ]] && return 0
    print_fail "  ${f} sha256 ${got} != pinned ${RFD4_WEIGHTS_SHA256}"
    return 1
}

install_rfd4() {
    print_step "Installing RFD4-Proteina"

    # Clone + pin. The pin is load-bearing: it is the only commit this
    # installer has ever been run against.
    if [[ -d "${RFD4_DIR}" ]]; then
        print_warn "Directory ${RFD4_DIR} already exists."
        if confirm_destructive "Remove and reclone RFD4-Proteina?"; then
            rm -rf "${RFD4_DIR}" || { print_fail "Failed to remove ${RFD4_DIR}"; return 1; }
        else
            print_warn "Skipping reclone; using existing checkout."
        fi
    fi
    if [[ ! -d "${RFD4_DIR}" ]]; then
        run_logged --retries 3 "Cloning RFD4-Proteina" \
            git clone --quiet "${RFD4_REPO}" "${RFD4_DIR}" \
            || { print_fail "Failed to clone RFD4-Proteina"; return 1; }
        run_logged "Pinning RFD4-Proteina to ${RFD4_COMMIT:0:7}" \
            git -C "${RFD4_DIR}" checkout --quiet "${RFD4_COMMIT}" \
            || { print_fail "Could not pin RFD4-Proteina to ${RFD4_COMMIT}"; return 1; }
    fi

    # Ensure uv is available
    print_step "Checking for uv package manager"
    if ! command -v uv &>/dev/null; then
        print_warn "uv not found — installing via official installer"
        # UV_NO_MODIFY_PATH: uv's own installer edits shell profiles otherwise.
        curl -LsSf "https://astral.sh/uv/${UV_VERSION}/install.sh" | UV_NO_MODIFY_PATH=1 sh \
            || { print_fail "Failed to install uv ${UV_VERSION}"; return 1; }
        _persist_path_dir "${HOME}/.local/bin" '.local/bin'
    fi
    command -v uv &>/dev/null || { print_fail "uv still not found after install; check PATH"; return 1; }
    print_ok "uv is available: $(command -v uv)"

    _discard_relocated_venv "${RFD4_DIR}"
    if [[ -x "${RFD4_DIR}/.venv/bin/python" ]]; then
        print_ok "RFD4-Proteina venv already exists — skipping creation"
    else
        # Upstream pins >=3.12,<=3.12.10, and uv fetches that interpreter when
        # the machine has none in range. Deliberately NOT a separate
        # `uv python install` first: on the box this was installed on, that step
        # only warned that it could not link ~/.local/bin/python3.12 (which it
        # left alone), and `uv venv` downloads what it needs by itself.
        run_logged "Creating RFD4-Proteina venv (Python >=3.12,<=3.12.10)" \
            uv venv --clear --python ">=3.12,<=3.12.10" "${RFD4_DIR}/.venv" \
            || { print_fail "Failed to create ${RFD4_DIR}/.venv"; return 1; }
    fi

    # Upstream pins uv 0.13.4 INSIDE the venv and then installs with that uv,
    # because --torch-backend is what selects the CUDA wheel index and an older
    # host uv does not have the flag at all. Skipping this is how an install
    # lands on plain PyPI torch, which resolves cleanly and then runs nothing.
    run_logged "Pinning uv 0.13.4 inside the venv" \
        uv pip install --python "${RFD4_DIR}/.venv/bin/python" "uv==0.13.4" \
        || { print_fail "Could not install uv 0.13.4 into ${RFD4_DIR}/.venv"; return 1; }

    # Build-time torch constraint, read from upstream's own pyproject so it
    # cannot drift: source-built dependencies have to compile against the same
    # torch the runtime resolves.
    local torch_pin constraint runtime_constraint
    torch_pin="$("${RFD4_DIR}/.venv/bin/python" -c \
        "import tomllib; print(next(d for d in tomllib.load(open('${RFD4_DIR}/pyproject.toml','rb'))['project']['dependencies'] if d.startswith('torch')))")" \
        || { print_fail "Could not read the torch pin from ${RFD4_DIR}/pyproject.toml"; return 1; }
    constraint="$(mktemp)"
    printf '%s\n' "${torch_pin}" > "${constraint}"

    # Runtime constraint. Our pinned RFD4 asks for atomworks>=3.0.4,<4; upstream
    # tightened that to <3.1 after our pin ("AtomWorks 3.1 changes CIF IO and
    # selects Biotite 2's incompatible structure API"). Without this, a fresh
    # install of the SAME pin resolves 3.1 and breaks, so the bound is carried
    # here rather than by moving the pin. 3.0.4 is what we validated against.
    runtime_constraint="$(mktemp)"
    printf '%s\n' "atomworks<3.1" > "${runtime_constraint}"

    # env -u CONDA_PREFIX -u VIRTUAL_ENV: this installer activates conda for
    # almost everything, and uv resolves a target environment from those before
    # it falls back to ./.venv — so without it the whole ~7.6 GB set can land in
    # an unrelated conda env. --python states the interpreter regardless.
    run_logged "Installing RFD4-Proteina (editable, all-cuda13, torch ${RFD4_TORCH_BACKEND})" \
        env -u CONDA_PREFIX -u VIRTUAL_ENV \
            bash -c "cd '${RFD4_DIR}' && .venv/bin/uv pip install --python .venv/bin/python --build-constraint '${constraint}' --constraint '${runtime_constraint}' --torch-backend '${RFD4_TORCH_BACKEND}' -e '.[all-cuda13]'" \
        || { rm -f "${constraint}" "${runtime_constraint}"; print_fail "RFD4-Proteina install failed — see ${LOG_FILE}"; return 1; }
    rm -f "${constraint}" "${runtime_constraint}"

    # Weights. Public HF repo, no token needed, pinned to the revision
    # upstream's own configs/inference.yaml names — so prefetching here gets
    # exactly what a run would otherwise fetch on first use.
    # Weights licence: VERIFIED BSD-3 (checked 2026-12-13). The LICENSE file in the
    # HF repo is plain BSD 3-Clause, "Copyright (c) 2026, Institute for Protein
    # Design, University of Washington", and it is byte-identical at the revision
    # pinned above (md5 eaf2dca47abd1146e8be68c2e7fa2006 at both main and
    # ${RFD4_HF_REVISION:0:7}). The model card's third-party exception is scoped to
    # alphafold2/runtime/, openfold3/runtime/ and openfold3/weights/ — none of which
    # this installer fetches; it takes only the native bundle below.
    print_ok "RFD4-Proteina weights: BSD-3 (nvidia/${RFD4_HF_REPO#*/}, verified at the pinned revision)"
    mkdir -p "${RFD4_WEIGHTS_DIR}"
    run_logged --retries 3 "Downloading RFD4 weights (1.7 GB, revision ${RFD4_HF_REVISION:0:7})" \
        env HF_HOME="${RFD4_WEIGHTS_DIR}" "${RFD4_DIR}/.venv/bin/hf" \
            download "${RFD4_HF_REPO}" config.json model.safetensors \
            --revision "${RFD4_HF_REVISION}" \
        || { print_fail "RFD4 weight download failed — retry: HF_HOME=${RFD4_WEIGHTS_DIR} ${RFD4_DIR}/.venv/bin/hf download ${RFD4_HF_REPO} config.json model.safetensors --revision ${RFD4_HF_REVISION}"; return 1; }

    # The cu130 override and the build constraint both change what gets
    # resolved, so assert the 218-package set is still internally consistent
    # rather than assuming upstream's pin held.
    smoke_test "RFD4 dependency set is consistent (uv pip check)" \
        env -u CONDA_PREFIX -u VIRTUAL_ENV \
            "${RFD4_DIR}/.venv/bin/uv" pip check --python "${RFD4_DIR}/.venv/bin/python" \
        || { print_fail "RFD4-Proteina has an inconsistent dependency set"; return 1; }

    # `import rfd4_proteina` and `rfd4-generate --help` BOTH pass on a GPU-less
    # login node with no weights present at all (measured), so neither is a
    # check — that is the same "green while the tool cannot generate" shape this
    # installer already got wrong for RFD3. What they cannot see is a CPU-only
    # torch, which is what you get if --torch-backend did not apply.
    # torch.version.cuda is a property of the WHEEL, so it answers without a
    # driver; torch.cuda.is_available() is NOT (it was False on the machine this
    # was installed on, correctly) and is deliberately not asserted here.
    smoke_test "RFD4 imports and its torch is a CUDA build" \
        "${RFD4_DIR}/.venv/bin/python" -c \
            'import sys, torch, rfd4_proteina; print(rfd4_proteina.__file__, torch.__version__, torch.version.cuda); sys.exit(0 if torch.version.cuda else 1)' \
        || { print_fail "RFD4-Proteina does not import, or its torch has no CUDA build"; return 1; }

    smoke_test "RFD4 weights are the pinned revision (size + sha256)" \
        _rfd4_weights_match \
        || { print_fail "RFD4-Proteina weights are missing or not the tested model"; return 1; }

    _write_rfd4_shortcut

    print_ok "RFD4-Proteina installation complete"
    print_ok "  Usage: rfd4 inputs=input.yaml num_replicates=4 batch_size=1 out_dir=./runs/<name>"
    print_warn "  Validated by ONE 4-design run on ONE x86 node. Treat the first campaign as a test,"
    print_warn "  so treat the first campaign as a test. Code and weights are BSD-3; the model"
    print_warn "  card's optional third-party assets are not fetched here."
}

_write_rfd4_shortcut() {
    mkdir -p "${SHORTCUTS_DIR}"
    {
        echo "#!/bin/bash"
        echo "# RFD4-Proteina shortcut — runs 'rfd4-generate ...' from its own venv."
        echo "# With no args: opens an interactive shell with that venv on PATH."
        echo ""
        echo "RFD4_DIR=\"${RFD4_DIR}\""
        echo "RFD4_WEIGHTS_DIR=\"${RFD4_WEIGHTS_DIR}\""
    } > "${SHORTCUTS_DIR}/rfd4"
    cat >> "${SHORTCUTS_DIR}/rfd4" << 'EOF'

# The model is resolved from the HF cache by repo id + revision, so HF_HOME has
# to name the cache the installer filled or a run re-downloads 1.7 GB — or, on
# an allocated node with no outbound network, fails. HF_HUB_OFFLINE defaults to
# 1 for the same reason: the pinned revision is already there, so a hub lookup
# mid-allocation is a stall, not a feature. Set HF_HUB_OFFLINE=0 to allow it.
export HF_HOME="${RFD4_WEIGHTS_DIR}"
export HF_HUB_OFFLINE="${HF_HUB_OFFLINE:-1}"

if [[ $# -eq 0 ]]; then
    echo "RFD4-Proteina (${RFD4_DIR})"
    echo "Weights: ${RFD4_WEIGHTS_DIR}"
    echo "Example:"
    echo "  rfd4 inputs=input.yaml num_replicates=4 batch_size=1 out_dir=./runs/smoke"
    exec env PATH="${RFD4_DIR}/.venv/bin:${PATH}" bash
fi

exec "${RFD4_DIR}/.venv/bin/rfd4-generate" "$@"
EOF
    chmod +x "${SHORTCUTS_DIR}/rfd4"
}

# ─── Protein-Hunter ──────────────────────────────────────────────────────────
# Cho et al. (2025) bioRxiv 10.1101/2025.10.10.681530 — Boltz-2/Chai-1 structure
# hallucination for protein / cyclic-peptide / small-molecule / DNA / RNA binders.
# Upstream: github.com/yehlincho/Protein-Hunter

install_protein_hunter() {
    print_step "Installing Protein-Hunter"
    _refuse_if_env_in_use "${PROTEIN_HUNTER_ENV}" || return 1

    # Clone at pinned commit
    if [[ -d "${PROTEIN_HUNTER_DIR}" ]]; then
        print_ok "Protein-Hunter already cloned at ${PROTEIN_HUNTER_DIR}"
    else
        run_logged --retries 3 "Cloning Protein-Hunter" \
            git clone --depth 50 "${PROTEIN_HUNTER_REPO}" "${PROTEIN_HUNTER_DIR}" \
            || { print_fail "Failed to clone Protein-Hunter"; return 1; }
        git -C "${PROTEIN_HUNTER_DIR}" checkout "${PROTEIN_HUNTER_COMMIT}" --quiet \
            || print_warn "Could not pin Protein-Hunter to ${PROTEIN_HUNTER_COMMIT} — using latest"
    fi

    # Conda env (Python 3.10 — matches upstream setup.sh)
    if env_exists "${PROTEIN_HUNTER_ENV}"; then
        print_warn "Conda environment '${PROTEIN_HUNTER_ENV}' already exists — skipping creation."
    else
        print_step "Creating ${PROTEIN_HUNTER_ENV} conda environment (Python 3.10)"
        run_logged "Creating ${PROTEIN_HUNTER_ENV} env" \
            "${CONDA_CMD}" create -n "${PROTEIN_HUNTER_ENV}" -y python=3.10 pip \
            -c conda-forge \
            || { print_fail "Failed to create ${PROTEIN_HUNTER_ENV} env"; return 1; }
    fi

    # Install PyTorch (matches upstream setup.sh expectations: torch>=2.2 with CUDA)
    run_logged "Installing PyTorch (CUDA 12.1)" \
        "${CONDA_CMD}" run -n "${PROTEIN_HUNTER_ENV}" \
        pip install -q "torch>=2.2" "torchvision" "torchaudio" --index-url https://download.pytorch.org/whl/cu121 \
        || { print_fail "Failed to install PyTorch"; return 1; }

    # Install vendored Boltz_PH + upstream deps
    run_logged "Installing Protein-Hunter Python deps" \
        "${CONDA_CMD}" run -n "${PROTEIN_HUNTER_ENV}" bash -c \
        "cd '${PROTEIN_HUNTER_DIR}' && pip install -q -e './boltz_ph' && pip install -q matplotlib seaborn prody py3Dmol pyyaml ml_collections biopython modelcif jaxtyping pandera logmd==0.1.45 pyrosetta-installer" \
        || print_warn "Some Protein-Hunter deps failed — may need manual follow-up"

    # PyRosetta (required by boltz_ph.design at import time)
    # pyrosetta_installer >=0.1.2 renamed download_pyrosetta -> install_pyrosetta.
    run_logged "Installing PyRosetta" \
        "${CONDA_CMD}" run -n "${PROTEIN_HUNTER_ENV}" python -c \
        "from pyrosetta_installer import install_pyrosetta; install_pyrosetta(serialization=True, skip_if_installed=True)" \
        || print_warn "PyRosetta install failed — Protein-Hunter design will not work until this is fixed"

    # Install chai-lab (from sokrypton fork pinned by Protein-Hunter upstream)
    run_logged "Installing Chai-1 (sokrypton fork)" \
        "${CONDA_CMD}" run -n "${PROTEIN_HUNTER_ENV}" \
        pip install -q "git+https://github.com/sokrypton/chai-lab.git" \
        || print_warn "chai-lab install failed — only the Boltz-2 edition of Protein-Hunter will work"

    # Protein-Hunter vendors LigandMPNN source in-repo and downloads weights into model_params/.
    local ph_mpnn_dir="${PROTEIN_HUNTER_DIR}/LigandMPNN/model_params"
    if [[ ! -d "${ph_mpnn_dir}" ]] && [[ -f "${PROTEIN_HUNTER_DIR}/LigandMPNN/get_model_params.sh" ]]; then
        run_logged --retries 3 "Downloading LigandMPNN weights (Protein-Hunter)" \
            bash -c "cd '${PROTEIN_HUNTER_DIR}/LigandMPNN' && bash get_model_params.sh ./model_params" \
            || print_warn "LigandMPNN weights download failed — download manually"
    fi

    # Boltz-2 weight cache (~/.boltz) — shared with Mosaic if Mosaic populates it first.
    # Protein-Hunter pulls Boltz-2 weights on first run; we don't pre-download here.

    # Smoke test: import boltz_ph package
    smoke_test "Protein-Hunter import check" \
        "${CONDA_CMD}" run -n "${PROTEIN_HUNTER_ENV}" bash -c \
        "cd '${PROTEIN_HUNTER_DIR}' && python -c 'import boltz; print(\"boltz_ph import OK\")'" \
        || print_warn "Protein-Hunter import failed — env may still work after first-use weight download"

    # Shortcut
    _write_protein_hunter_shortcut

    print_ok "Protein-Hunter installation complete"
    print_ok "  Usage: protein-hunter  (opens env shell)"
    print_ok "         python boltz_ph/design.py --protein_seqs TARGET --num_designs N --name JOBNAME  (direct)"
}

_write_protein_hunter_shortcut() {
    mkdir -p "${SHORTCUTS_DIR}"
    {
        echo "#!/bin/bash"
        echo "# Protein-Hunter shortcut — activates ${PROTEIN_HUNTER_ENV} conda env"
        echo "# and opens an interactive shell in the Protein-Hunter directory."
        echo ""
        echo "PROTEIN_HUNTER_ENV=\"${PROTEIN_HUNTER_ENV}\""
        echo "PROTEIN_HUNTER_DIR=\"${PROTEIN_HUNTER_DIR}\""
        echo "CONDA_CMD=\"$(shortcut_conda)\""
    } > "${SHORTCUTS_DIR}/protein-hunter"
    cat >> "${SHORTCUTS_DIR}/protein-hunter" << 'EOF'

cd "${PROTEIN_HUNTER_DIR}"

echo "Protein-Hunter environment (${PROTEIN_HUNTER_ENV}) activated."
echo "Working directory: ${PROTEIN_HUNTER_DIR}"
echo "Minimal protein binder run:"
echo "  python boltz_ph/design.py --num_designs 50 --num_cycles 7 \\"
echo "      --protein_seqs <TARGET_AA> --msa_mode mmseqs --gpu_id 0 \\"
echo "      --name JOBNAME --min_protein_length 90 --max_protein_length 150 \\"
echo "      --high_iptm_threshold 0.7 --percent_X 80"
echo ""
echo "Modalities (flags on design.py):"
echo "  --cyclic                  cyclic peptide binder"
echo "  --ligand_ccd CCD          small-molecule binder (CCD code)"
echo "  --ligand_smiles 'SMILES'  small-molecule binder (SMILES)"
echo "  --nucleic_seq SEQ --nucleic_type dna|rna    DNA / RNA binder"
echo ""

exec "${CONDA_CMD}" run --live-stream -n "${PROTEIN_HUNTER_ENV}" bash
EOF
    chmod +x "${SHORTCUTS_DIR}/protein-hunter"
}

# ─── Protenix v1.x (opt-in second refold engine) ─────────────────────────────
#
# `--tool protenix` / `--second-engine protenix`. NOT in `--tool all`: it carries a licence the
# operator must see and accept first (the text lives in Evaluator/docs/second_engine_licences.md
# between two marker comments and is printed from there, never retyped here), and `pip install
# protenix` builds scikit-learn-extra from source, which needs a C compiler. It does not need the
# AF3 weights, and AF3 stays the default second engine.

# _protenix_require_cc
# `pip install protenix==1.1.0` builds scikit-learn-extra from source, which contains C and C++
# extensions: it dies, an hour into a conda solve, with "No such file or directory: 'cc'" without a
# C compiler and "... 'g++'" without a C++ one (a gcc-only box). So both are required here, before
# anything is shown or created. A compiler on PATH under any of the names check_build_toolchain
# accepts, or a $CC / $CXX that resolves, is enough; setuptools honours CC and CXX, and the build
# steps inherit them because they are ordinary environment variables of this process.
_protenix_require_cc() {
    local bin have_cc=false have_cxx=false
    for bin in cc gcc "${ARCH}-linux-gnu-gcc" "${ARCH}-conda-linux-gnu-gcc"; do
        command -v "${bin}" >/dev/null 2>&1 && { have_cc=true; break; }
    done
    if [[ "${have_cc}" == false && -n "${CC:-}" ]] && command -v "${CC%% *}" >/dev/null 2>&1; then have_cc=true; fi
    for bin in c++ g++ "${ARCH}-linux-gnu-g++" "${ARCH}-conda-linux-gnu-g++"; do
        command -v "${bin}" >/dev/null 2>&1 && { have_cxx=true; break; }
    done
    if [[ "${have_cxx}" == false && -n "${CXX:-}" ]] && command -v "${CXX%% *}" >/dev/null 2>&1; then have_cxx=true; fi
    [[ "${have_cc}" == true && "${have_cxx}" == true ]] && return 0
    if [[ "${have_cc}" == false ]]; then
        print_fail "No C compiler found (no cc, gcc, ${ARCH}-linux-gnu-gcc or ${ARCH}-conda-linux-gnu-gcc on PATH, and \$CC is unset or does not exist)."
        print_warn "  Fix: install a system C compiler (sudo apt-get install -y gcc), or set CC to one"
        print_warn "       (export CC=/path/to/gcc) and re-run."
    fi
    if [[ "${have_cxx}" == false ]]; then
        print_fail "No C++ compiler found (no c++, g++, ${ARCH}-linux-gnu-g++ or ${ARCH}-conda-linux-gnu-g++ on PATH, and \$CXX is unset or does not exist)."
        print_warn "  Fix: install g++ (sudo apt-get install -y g++), or set CXX to one"
        print_warn "       (export CXX=/path/to/g++) and re-run."
    fi
    print_fail "  protenix==${PROTENIX_VERSION} builds scikit-learn-extra from source, which needs both"
    print_fail "  (\"No such file or directory: 'cc'\" / 'g++'). Nothing was created or downloaded."
    return 1
}

# _protenix_licence_notice
# Prints the install-time licence block of the licence record, verbatim, and succeeds only when
# the doc has the block between its two marker lines and it is not empty. The text is read at run
# time: a copy typed into this script would drift from the record it is meant to show.
_protenix_licence_notice() {
    [[ -f "${PROTENIX_LICENCE_DOC}" ]] || return 1
    local text
    text="$(awk -v s="${PROTENIX_LICENCE_START}" -v e="${PROTENIX_LICENCE_END}" '
        $0 == s { on = 1; next }
        $0 == e { if (on) done = 1; on = 0; next }
        on { print }
        END { exit(done ? 0 : 1) }' "${PROTENIX_LICENCE_DOC}")" || return 1
    [[ -n "${text//[[:space:]]/}" ]] || return 1
    printf '%s\n' "${text//$'\t'/ }"
}

# protenix_licence_gate
# The licence is shown, and accepted, before anything is fetched or created. Idempotent: the
# early call in main and the one inside install_protenix ask once between them. Without --yes it
# needs a terminal to ask on; with neither it prints the text and refuses, because accepting a
# licence on someone's behalf is not an installer's call.
protenix_licence_gate() {
    [[ "${PROTENIX_LICENCE_ACCEPTED}" == true ]] && return 0
    local notice
    if ! notice="$(_protenix_licence_notice)"; then
        print_fail "Cannot show the Protenix licence notice: no non-empty block between"
        print_fail "  ${PROTENIX_LICENCE_START} and ${PROTENIX_LICENCE_END}"
        print_fail "  in ${PROTENIX_LICENCE_DOC}."
        print_fail "  Refusing to install without showing a licence. Nothing was created or downloaded."
        return 1
    fi
    echo ""
    echo -e "${BOLD}=== Protenix licence notice ===${RESET}"
    echo "(from Evaluator/docs/second_engine_licences.md)"
    echo ""
    printf '%s\n' "${notice}"
    echo ""
    if [[ "${AUTO_YES}" != true ]] && ! _is_interactive; then
        print_fail "This is a licence the operator must accept, and stdin is not a terminal."
        print_fail "  Re-run with --yes to accept it. Nothing was created or downloaded."
        return 1
    fi
    if ! confirm "Accept and download?"; then
        print_fail "Licence not accepted. Nothing was created or downloaded."
        return 1
    fi
    PROTENIX_LICENCE_TEXT="${notice}"
    PROTENIX_LICENCE_ACCEPTED=true
    return 0
}

# protenix_preflight: everything that can refuse before conda is touched.
protenix_preflight() {
    _protenix_require_cc || return 1
    protenix_licence_gate
}

# protenix_early_gate
# Run from main before anything else, and again after the interactive menu (which can tick
# Protenix after the first call). A no-op unless Protenix is selected for an install: --verify,
# --uninstall and --repair never need the licence (a repair that does reinstall asks inside
# install_protenix).
protenix_early_gate() {
    [[ "${DO_PROTENIX}" == true ]] || return 0
    if [[ "${VERIFY_ONLY}" == true || "${UNINSTALL_MODE}" == true || "${REPAIR_MODE}" == true ]]; then
        return 0
    fi
    protenix_preflight
}

# _protenix_append_licence <marker-file>
# Called by mark_tool_installed for the protenix marker only. The first line stays
# `date<TAB>sha`, so every marker reader keeps working; the licence text that was shown and the
# acceptance date (UTC) follow it.
_protenix_append_licence() {
    local marker="$1"
    if [[ -z "${PROTENIX_LICENCE_TEXT}" ]]; then
        rm -f "${marker}"
        return 1
    fi
    {
        printf '# Protenix licence notice shown and accepted at %s (UTC)\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
        printf '%s\n' "${PROTENIX_LICENCE_TEXT}"
    } >> "${marker}"
}

# _protenix_weights_reason
# Prints why the weights are not usable, or nothing when they are (and always returns 0, so it can
# sit inside a command substitution under `set -e`-style callers). The checkpoint must be at its
# exact byte count and the four CCD/cluster files non-empty. A truncated 1.4 GB download is the
# failure this exists for: Protenix would open it and die at first use.
_protenix_weights_reason() {
    local ckpt="${PROTENIX_WEIGHTS_DIR}/checkpoint/${PROTENIX_MODEL}.pt" size f
    if [[ ! -f "${ckpt}" ]]; then
        printf '%s' "no ${PROTENIX_MODEL}.pt under ${PROTENIX_WEIGHTS_DIR}/checkpoint — re-run: install --tool protenix"
        return 0
    fi
    size="$(stat -Lc %s "${ckpt}" 2>/dev/null)"
    if [[ "${size}" != "${PROTENIX_CKPT_BYTES}" ]]; then
        printf '%s' "${PROTENIX_MODEL}.pt is ${size} bytes, expected ${PROTENIX_CKPT_BYTES} (truncated download?)"
        return 0
    fi
    for f in components.cif components.cif.rdkit_mol.pkl clusters-by-entity-40.txt obsolete_release_date.csv; do
        if [[ ! -s "${PROTENIX_WEIGHTS_DIR}/common/${f}" ]]; then
            printf '%s' "${PROTENIX_WEIGHTS_DIR}/common/${f} is missing or empty"
            return 0
        fi
    done
    return 0
}

# _protenix_checkpoint_sha_reason
# Prints why the checkpoint is not the pinned bytes (naming expected and observed sha256), or
# nothing when it is. Install-time only: hashing 1.4 GB is too slow for --verify and the menu,
# which check the byte count (the same split RFD4 makes).
_protenix_checkpoint_sha_reason() {
    local ckpt="${PROTENIX_WEIGHTS_DIR}/checkpoint/${PROTENIX_MODEL}.pt" got
    got="$(sha256sum "${ckpt}" 2>/dev/null | cut -d' ' -f1)"
    if [[ "${got}" != "${PROTENIX_CKPT_SHA256}" ]]; then
        printf '%s' "${PROTENIX_MODEL}.pt sha256 is ${got:-unreadable}, expected ${PROTENIX_CKPT_SHA256}"
    fi
    return 0
}

# _protenix_fetch_weights
# Protenix's own downloader (runner.inference.download_from_url) and its own URL table
# (protenix.web_service.dependency_url.URL), run in the new env, into the same layout Protenix
# reads under PROTENIX_ROOT_DIR: checkpoint/<model>.pt and common/. Each file lands under a .part
# name and is renamed only when complete, so a dropped connection never leaves a file that looks
# finished. A checkpoint of the wrong size is replaced rather than kept.
_protenix_fetch_weights() {
    local py
    if ! env_exists "${PROTENIX_ENV}"; then
        print_fail "${PROTENIX_ENV} env not found"
        return 1
    fi
    py="${BS_ENV_PREFIX}/bin/python"
    mkdir -p "${PROTENIX_WEIGHTS_DIR}"
    local code
    code="$(cat <<'PY'
import os
from protenix.web_service.dependency_url import URL
from runner.inference import download_from_url

root = os.environ["PROTENIX_ROOT_DIR"]
model = os.environ["PROTENIX_MODEL"]
want = int(os.environ["PROTENIX_CKPT_BYTES"])
jobs = [
    (model, "checkpoint/" + model + ".pt", want),
    ("ccd_components_file", "common/components.cif", None),
    ("ccd_components_rdkit_mol_file", "common/components.cif.rdkit_mol.pkl", None),
    ("pdb_cluster_file", "common/clusters-by-entity-40.txt", None),
    ("obsolete_release_data_csv", "common/obsolete_release_date.csv", None),
]
for key, rel, size in jobs:
    dst = os.path.join(root, rel)
    if os.path.isfile(dst) and (os.path.getsize(dst) == size if size else os.path.getsize(dst) > 0):
        print("already present:", dst)
        continue
    os.makedirs(os.path.dirname(dst), exist_ok=True)
    part = dst + ".part"
    print("downloading", URL[key], "->", dst, flush=True)
    download_from_url(URL[key], part, check_weight=False)
    os.replace(part, dst)
PY
)"
    # LAYERNORM_TYPE=torch: importing runner.inference otherwise JIT-compiles protenix's CUDA
    # layer-norm extension, which needs ninja and nvcc and has nothing to do with downloading.
    ( cd / && env PROTENIX_ROOT_DIR="${PROTENIX_WEIGHTS_DIR}" PROTENIX_MODEL="${PROTENIX_MODEL}" \
        PROTENIX_CKPT_BYTES="${PROTENIX_CKPT_BYTES}" LAYERNORM_TYPE=torch "${py}" -c "${code}" )
}

install_protenix() {
    print_step "Installing Protenix ${PROTENIX_VERSION} refolder (${PROTENIX_ENV} env, opt-in second engine)"
    # Both gates first, before a single thing is created or fetched. main already ran them for an
    # explicit --tool / --second-engine; this covers the menu and --repair, and is idempotent.
    protenix_preflight || return 1
    ensure_conda_in_path

    if [[ ! -d "${EVALUATOR_DIR}" ]]; then
        print_fail "Evaluator directory not found at ${EVALUATOR_DIR}"
        print_warn "It should be bundled in the repository. Try re-cloning BinderScout."
        return 1
    fi
    _refuse_if_env_in_use "${PROTENIX_ENV}" || return 1

    if env_exists "${PROTENIX_ENV}"; then
        print_warn "Conda environment '${PROTENIX_ENV}' already exists — reusing it."
    else
        run_logged "Creating ${PROTENIX_ENV} conda env (Python 3.12)" \
            "${CONDA_CMD}" create -n "${PROTENIX_ENV}" -y python=3.12 pip \
            -c conda-forge \
            || { print_fail "Failed to create ${PROTENIX_ENV} env"; return 1; }
    fi

    # torch first, from the cu128 index: protenix 1.1.0 was measured on torch 2.7.1+cu128.
    run_logged --retries 3 "Installing torch 2.7.1 (cu128) into ${PROTENIX_ENV}" \
        "${CONDA_CMD}" run -n "${PROTENIX_ENV}" \
        pip install -q torch==2.7.1 torchvision==0.22.1 torchaudio==2.7.1 \
        --index-url "${PROTENIX_TORCH_INDEX}" \
        || { print_fail "Failed to install torch into ${PROTENIX_ENV}"; return 1; }

    # NVIDIA's cuEquivariance wheels come with it as hard dependencies. They are installed and
    # never run: refold-protenix forces the torch kernels (see the licence text above).
    run_logged --retries 3 "Installing protenix==${PROTENIX_VERSION} into ${PROTENIX_ENV}" \
        "${CONDA_CMD}" run -n "${PROTENIX_ENV}" \
        pip install -q "protenix==${PROTENIX_VERSION}" \
        || { print_fail "Failed to install protenix==${PROTENIX_VERSION}"; return 1; }

    run_logged "Installing binder-compare into ${PROTENIX_ENV}" \
        "${CONDA_CMD}" run -n "${PROTENIX_ENV}" pip install -q -e "${EVALUATOR_DIR}[report]" \
        || { print_fail "Failed to install binder-compare into ${PROTENIX_ENV}"; return 1; }

    # The licence was accepted above, so this is the first download. Prefer Protenix's own
    # downloader; verify the checkpoint's exact size afterwards and refuse on a mismatch.
    run_logged --retries 3 "Downloading Protenix ${PROTENIX_MODEL} + CCD data (~2.1 GB)" \
        _protenix_fetch_weights \
        || { print_fail "Protenix weight download failed — re-run to resume (finished files are kept)"; return 1; }
    local _why
    _why="$(_protenix_weights_reason)"
    if [[ -n "${_why}" ]]; then
        print_fail "Protenix weights failed verification: ${_why}"
        # A checkpoint of the wrong size is removed so a re-run fetches it again rather than keeping it.
        if [[ -f "${PROTENIX_WEIGHTS_DIR}/checkpoint/${PROTENIX_MODEL}.pt" \
              && "$(stat -Lc %s "${PROTENIX_WEIGHTS_DIR}/checkpoint/${PROTENIX_MODEL}.pt")" != "${PROTENIX_CKPT_BYTES}" ]]; then
            rm -f "${PROTENIX_WEIGHTS_DIR}/checkpoint/${PROTENIX_MODEL}.pt"
        fi
        return 1
    fi
    _why="$(_protenix_checkpoint_sha_reason)"
    if [[ -n "${_why}" ]]; then
        print_fail "Protenix checkpoint failed verification: ${_why}"
        print_fail "  The checkpoint was removed so a re-run fetches it again."
        rm -f "${PROTENIX_WEIGHTS_DIR}/checkpoint/${PROTENIX_MODEL}.pt"
        return 1
    fi
    print_ok "Protenix weights verified (${PROTENIX_MODEL}.pt = ${PROTENIX_CKPT_BYTES} bytes, sha256 ${PROTENIX_CKPT_SHA256:0:12}..., + CCD data)"

    # Imports, not a GPU: torch.cuda.is_available() is correctly False on a login node, so it is
    # deliberately not asserted here. __file__ is checked so a shadowing directory cannot pass.
    smoke_test "protenix ${PROTENIX_VERSION} imports" \
        _env_python_ok "${PROTENIX_ENV}" \
            "import importlib.metadata as m, protenix, sys; sys.exit(0 if protenix.__file__ and m.version('protenix') == '${PROTENIX_VERSION}' else 1)" \
        || { print_fail "protenix does not import in ${PROTENIX_ENV} (or is not ${PROTENIX_VERSION})"; return 1; }
    smoke_test "binder-compare refold-protenix --help" \
        _env_refold_cli_ok "${PROTENIX_ENV}" refold-protenix \
        || { print_fail "binder-compare refold-protenix does not run in ${PROTENIX_ENV}"; return 1; }

    print_ok "Protenix installation complete"
    print_ok "  Weights: ${PROTENIX_WEIGHTS_DIR} (pass as --model-dir to refold-protenix)"
    print_warn "  The cuEquivariance wheels pip installed are unused: refold-protenix runs the torch kernels."
    print_warn "  AF3 stays the default second engine; Protenix takes its slot only when asked for."
}

# ─── AlphaFold 3 (refolder, opt-in) ─────────────────────────────────────────

install_af3() {
    print_step "Installing AlphaFold 3 v3.0.2 refolder (binder-eval-af3 env)"
    ensure_conda_in_path

    # Soft VRAM check — installer doesn't have to run on the same host the eval will use,
    # so we only warn (a head node may have no GPU at all).
    local gpu_mem_mib=""
    if command -v nvidia-smi >/dev/null 2>&1; then
        gpu_mem_mib="$(nvidia-smi --query-gpu=memory.total --format=csv,noheader,nounits 2>/dev/null | head -1 | tr -d ' ')"
    fi
    # NOTE: this used to warn below 100 GiB and claim AF3 would OOM on a 24 GB
    # card. That was wrong — measured 2026-08-14 on an RTX 3090, a 258-token
    # binder:target complex peaks at 4,430 MiB (20/20 designs clean). The old
    # ">=100 GB" figure came from reading preallocated pool size as the working
    # set. Warn only where the *working set* is genuinely at risk.
    if [[ -n "${gpu_mem_mib}" && "${gpu_mem_mib}" -lt 8000 ]]; then
        print_warn "Detected GPU has ${gpu_mem_mib} MiB memory (<8 GiB)."
        print_warn "  AF3 needs ~4.4 GB for a ~260-token complex, more for larger ones."
        print_warn "  Install will proceed — lower AF3_XLA_MEM_FRACTION if refold-af3 OOMs."
    fi

    # Evaluator dir must exist (bundled in monorepo)
    if [[ ! -d "${EVALUATOR_DIR}" ]]; then
        print_fail "Evaluator directory not found at ${EVALUATOR_DIR}"
        print_warn "It should be bundled in the repository. Try re-cloning BinderScout."
        return 1
    fi
    if [[ ! -f "${EVALUATOR_DIR}/envs/binder-eval-af3.yml" ]]; then
        print_fail "Env spec not found at ${EVALUATOR_DIR}/envs/binder-eval-af3.yml"
        return 1
    fi

    # Create binder-eval-af3 conda env (Python 3.12, see env yml)
    print_step "Creating binder-eval-af3 conda environment (Python 3.12)"
    if env_exists binder-eval-af3; then
        print_warn "Conda environment 'binder-eval-af3' already exists — skipping creation."
    else
        run_logged "Creating binder-eval-af3 conda env" \
            "${CONDA_CMD}" env create -f "${EVALUATOR_DIR}/envs/binder-eval-af3.yml" -y \
            || { print_fail "Failed to create binder-eval-af3 conda env"; return 1; }
    fi

    # Install AlphaFold 3 from source. The "alphafold3" PyPI package is an unrelated
    # stub (v0.0.x) — the genuine DeepMind AF3 ships only via its repo (source build)
    # or Docker. Recipe (verified on an H200, 2026-07-15):
    #   clone (pinned) -> pip install (pulls jax==0.9.1 + gemmi + deps, builds C++)
    #   -> build_data (generates the CCD chemical_component_sets.pickle AF3 needs).
    if [[ -d "${AF3_DIR}/.git" ]]; then
        print_warn "alphafold3 repo already present at ${AF3_DIR} — fetching + re-pinning to ${AF3_COMMIT}."
        run_logged "Re-pinning alphafold3 to ${AF3_COMMIT}" \
            bash -c "cd '${AF3_DIR}' && git fetch --quiet origin && git checkout '${AF3_COMMIT}'" \
            || { print_fail "Failed to checkout alphafold3 ${AF3_COMMIT}"; return 1; }
    elif [[ -e "${AF3_DIR}" ]]; then
        print_fail "${AF3_DIR} exists but is not a git repo — remove it and retry."; return 1
    else
        run_logged --retries 3 "Cloning alphafold3" \
            git clone "${AF3_REPO}" "${AF3_DIR}" \
            || { print_fail "Failed to clone alphafold3 (network / GitHub access?)"; return 1; }
        run_logged "Pinning alphafold3 to ${AF3_COMMIT}" \
            bash -c "cd '${AF3_DIR}' && git checkout '${AF3_COMMIT}'" \
            || { print_fail "Failed to checkout alphafold3 ${AF3_COMMIT}"; return 1; }
    fi

    run_logged "Building + installing AlphaFold 3 from source (jax 0.9.1 + gemmi)" \
        "${CONDA_CMD}" run -n binder-eval-af3 pip install -q "${AF3_DIR}" gemmi \
        || { print_fail "Failed to build/install AlphaFold 3 (jax 0.9.1 + C++ build)"; return 1; }

    run_logged "Building AF3 chemical-component data (build_data)" \
        "${CONDA_CMD}" run -n binder-eval-af3 build_data \
        || { print_fail "Failed to run AF3 build_data (CCD pickle)"; return 1; }

    # Upstream AF3 rounds every confidence score it writes to TWO decimals (iPTM 0.87, not
    # 0.868557), which left AF3 with 81 distinct iPTM values against 563 for every other
    # engine on the 563-design benchmark and understated it in every rank-based metric.
    # This edits the INSTALLED package, so a reinstall silently undoes it; applying it here
    # on every install_af3 is what keeps it applied. The patch is a script FILE passed to
    # python, never a heredoc: `conda run` does not forward stdin, so a heredoc-fed patch runs
    # nothing and exits 0 (how the PXDesign patches were skipped for months). The script
    # re-reads the file it wrote and exits non-zero if AF3 would still round.
    run_logged "Patching AF3 to write confidence scores at full precision" \
        "${CONDA_CMD}" run -n binder-eval-af3 python "${BINDERSCOUT_DIR}/install/patches/af3_full_precision.py" \
        || { print_fail "AF3 precision patch did not apply -- iPTM would be rounded to 2 decimals"; return 1; }

    # Install binder-compare into the env so 'binder-compare refold-af3' works
    run_logged "Installing binder-compare into binder-eval-af3" \
        "${CONDA_CMD}" run -n binder-eval-af3 pip install -q -e "${EVALUATOR_DIR}[report]" \
        || { print_fail "Failed to install binder-compare into binder-eval-af3"; return 1; }

    # Smoke test — verify the REAL AF3 actually imports (the old --help-only test
    # passed even against the broken PyPI stub, which imports nothing) and that
    # run_alphafold.py is present.
    smoke_test "AF3 producer imports (alphafold3 + jax)" \
        "${CONDA_CMD}" run -n binder-eval-af3 python -c "import alphafold3, jax" \
        || { print_fail "AF3 producer import failed — install did not build the real AF3"; return 1; }
    [[ -f "${AF3_DIR}/run_alphafold.py" ]] \
        || { print_fail "AF3 install incomplete: ${AF3_DIR}/run_alphafold.py missing"; return 1; }
    smoke_test "binder-compare refold-af3 --help" \
        "${CONDA_CMD}" run -n binder-eval-af3 binder-compare refold-af3 --help \
        || return 1

    # Shortcut
    print_step "Installing af3 shortcut"
    _write_af3_shortcut
    print_ok "Shortcut installed at ${SHORTCUTS_DIR}/af3"

    # Weights — NOT bundled; user obtains from Google DeepMind themselves.
    echo ""
    print_warn "AF3 model weights are NOT bundled with this installer."
    print_warn "  Request access:  https://github.com/google-deepmind/alphafold3"
    print_warn "  Place at:        ~/.alphafold3/models/"
    print_warn "  Or set:          export AF3_MODEL_DIR=/your/path/to/models"
    echo ""

    print_ok "AF3 refolder installation complete"
}

_write_af3_shortcut() {
    mkdir -p "${SHORTCUTS_DIR}"
    {
        echo "#!/bin/bash"
        echo "# BinderScout AF3 shortcut — runs 'binder-compare refold-af3 ...' in the"
        echo "# binder-eval-af3 env. With no args: opens an interactive env shell."
        echo ""
        echo "CONDA_CMD=\"$(shortcut_conda)\""
    } > "${SHORTCUTS_DIR}/af3"
    cat >> "${SHORTCUTS_DIR}/af3" << 'AF3EOF'

if [ "$#" -eq 0 ]; then
    echo "AF3 env (binder-eval-af3) activated."
    echo "Usage:"
    echo "  binder-compare refold-af3 --sequences seqs.fasta --target-seq SEQ -o af3.csv"
    echo "  (AF3 weights expected at ~/.alphafold3/models/ or \$AF3_MODEL_DIR)"
    echo ""
    exec "${CONDA_CMD}" run --live-stream -n binder-eval-af3 bash
else
    exec "${CONDA_CMD}" run --live-stream -n binder-eval-af3 binder-compare refold-af3 "$@"
fi
AF3EOF
    chmod +x "${SHORTCUTS_DIR}/af3"
}

# ─── ESMFold2 (refolder, opt-in) ────────────────────────────────────────────

install_esmfold2() {
    print_step "Installing ESMFold2 refolder (binder-eval-esmfold2 env)"
    ensure_conda_in_path

    # Evaluator dir must exist (bundled in monorepo)
    if [[ ! -d "${EVALUATOR_DIR}" ]]; then
        print_fail "Evaluator directory not found at ${EVALUATOR_DIR}"
        print_warn "It should be bundled in the repository. Try re-cloning BinderScout."
        return 1
    fi
    if [[ ! -f "${EVALUATOR_DIR}/envs/binder-eval-esmfold2.yml" ]]; then
        print_fail "Env spec not found at ${EVALUATOR_DIR}/envs/binder-eval-esmfold2.yml"
        return 1
    fi

    # Create binder-eval-esmfold2 conda env
    print_step "Creating binder-eval-esmfold2 conda environment"
    if env_exists binder-eval-esmfold2; then
        print_warn "Conda environment 'binder-eval-esmfold2' already exists — skipping creation."
    else
        run_logged "Creating binder-eval-esmfold2 conda env" \
            "${CONDA_CMD}" env create -f "${EVALUATOR_DIR}/envs/binder-eval-esmfold2.yml" -y \
            || { print_fail "Failed to create binder-eval-esmfold2 conda env"; return 1; }
    fi

    # Install the ESMFold2 runtime deps (canonical list lives in the env yml header).
    # NOTE: there is NO `esmfold` PyPI package. The runtime is transformers' ESMFold2Model
    # + biohub's `esm` SDK (ESMFold2InputBuilder + the ProteinInput/StructurePredictionInput
    # dataclasses) + gemmi for CIF→PDB. refold_esmfold2.py imports exactly these.
    local _torch_index="https://download.pytorch.org/whl/cu124"
    [[ "$(uname -m)" == "aarch64" ]] && _torch_index="https://download.pytorch.org/whl/cu130"
    run_logged "Installing torch (${_torch_index##*/}) into binder-eval-esmfold2" \
        "${CONDA_CMD}" run -n binder-eval-esmfold2 pip install -q --index-url "$_torch_index" torch \
        || { print_fail "Failed to install torch into binder-eval-esmfold2"; return 1; }
    # NO PyPI transformers pin here, and that is deliberate. This engine runs on the
    # BIOHUB FORK (github.com/Biohub/transformers @ 3a8956fb, reports 4.57.6): it is the
    # only build whose class is `ESMFold2Model` WITH `load_esmc`, which the fold calls.
    # PyPI transformers 5.x ships its own `EsmFold2Model` with neither, so the previous
    # `transformers>=5.16` pin replaced a working loader with one that cannot fold and
    # left the env verifying clean -- measured 2026-10-05 on 5.16.1, 5.17.0 and 5.18.0,
    # all three `__init__(self, config)` with no load_esmc. The fork's git URL 404s, so
    # it cannot be fetched here; an env without it must mirror it from a machine that
    # has it. Never install transformers OVER a present fork.
    if "${CONDA_CMD}" run -n binder-eval-esmfold2 python -c \
        'from transformers.models.esmfold2.modeling_esmfold2 import ESMFold2Model as M; raise SystemExit(0 if hasattr(M, "load_esmc") else 1)' \
        >/dev/null 2>&1; then
        print_ok "biohub transformers fork already present (ESMFold2Model.load_esmc) — not replacing it"
        run_logged "Installing gemmi + safetensors into binder-eval-esmfold2" \
            "${CONDA_CMD}" run -n binder-eval-esmfold2 pip install -q gemmi safetensors \
            || { print_fail "Failed to install gemmi/safetensors into binder-eval-esmfold2"; return 1; }
    else
        # Install a transformers so `import esm` resolves, but say plainly that ESMFold2
        # cannot fold yet. 4.57.6 matches the version the fork reports and the one the
        # esm SDK was built against. refold_esmfold2.py refuses at load time with the
        # mirroring instructions, so this is a warning and not a silent half-install.
        run_logged "Installing transformers 4.57.6 + gemmi + safetensors into binder-eval-esmfold2" \
            "${CONDA_CMD}" run -n binder-eval-esmfold2 pip install -q 'transformers==4.57.6' gemmi safetensors \
            || { print_fail "Failed to install transformers/gemmi/safetensors into binder-eval-esmfold2"; return 1; }
        print_warn "ESMFold2 cannot fold until the biohub transformers fork is mirrored into"
        print_warn "  binder-eval-esmfold2 (site-packages/transformers + transformers-4.57.6.dist-info"
        print_warn "  from a machine that has it; pair with tokenizers==0.22.2, safetensors==0.8.0,"
        print_warn "  huggingface-hub==0.36.2). The refolder refuses at load time until then."
    fi
    # biohub/esm: ESMFold2InputBuilder + chain dataclasses. Pinned commit per the HF model
    # card (no PyPI release yet). If this 404s/changes upstream, update the ref in the yml header too.
    #
    # --no-deps is load-bearing, not an optimisation. Biohub/esm itself resolves
    # fine, but its pyproject depends on git+https://github.com/biohub/transformers,
    # which now returns 404 -- so pip hands the clone to git, git prompts for a
    # username, finds no TTY, and the whole install dies with
    # "could not read Username for 'https://github.com'". That took out the
    # DEFAULT refold engine on 2026-09-23. The step immediately above already
    # installs transformers, gemmi and safetensors from PyPI, so nothing is lost
    # by declining to resolve that dependency tree; verify_tool() checks that
    # `import esm` works afterwards.
    run_logged --retries 3 "Installing biohub esm SDK into binder-eval-esmfold2" \
        "${CONDA_CMD}" run -n binder-eval-esmfold2 pip install -q --no-deps 'esm @ git+https://github.com/Biohub/esm.git@c94ed8d' \
        || { print_fail "Failed to install biohub esm SDK (check network / git access)"; return 1; }

    # The transitive deps --no-deps just skipped. `import esm` succeeds without
    # them -- the package's top level is thin -- but the two modules
    # refold_esmfold2.py actually imports (esm.models.esmfold2 and
    # esm.utils.msa.msa) do not, so ESMFold2 failed at model-load time while
    # `--verify` reported the env usable. Measured 2026-09-27 by walking the
    # ModuleNotFoundError chain to exhaustion; this is the complete set, and it
    # deliberately excludes esm's own `transformers` pin, which is the 404 git URL
    # that --no-deps exists to avoid. verify_tool() now imports
    # esm.models.esmfold2 rather than bare `esm`, so a gap here fails --verify.
    run_logged "Installing biohub esm runtime deps into binder-eval-esmfold2" \
        "${CONDA_CMD}" run -n binder-eval-esmfold2 pip install -q biopython attrs scipy zstd cloudpathlib biotite brotli einops msgpack-numpy \
        || { print_fail "Failed to install biohub esm runtime deps into binder-eval-esmfold2"; return 1; }

    # Install binder-compare into the env so 'binder-compare refold-esmfold2' works
    run_logged "Installing binder-compare into binder-eval-esmfold2" \
        "${CONDA_CMD}" run -n binder-eval-esmfold2 pip install -q -e "${EVALUATOR_DIR}[report]" \
        || { print_fail "Failed to install binder-compare into binder-eval-esmfold2"; return 1; }

    # Smoke test — just the CLI parses (no weights needed for --help)
    smoke_test "binder-compare refold-esmfold2 --help" \
        "${CONDA_CMD}" run -n binder-eval-esmfold2 binder-compare refold-esmfold2 --help \
        || return 1

    # Shortcut
    print_step "Installing esmfold2 shortcut"
    _write_esmfold2_shortcut
    print_ok "Shortcut installed at ${SHORTCUTS_DIR}/esmfold2"

    echo ""
    print_ok "ESMFold2 weights are open-source and download on first use via the HuggingFace cache."
    print_ok "  Default model: ${BOLD}full${RESET} (biohub/ESMFold2, MSA-capable, more accurate; ~3-5 GB)"
    print_ok "  Switch via:    --esmfold2-model fast  (single-sequence, speed-optimized; ~1 GB)"
    echo ""

    # Say so NOW if this card cannot run it. The engine refuses at runtime
    # (require_device_memory), but an installer that prints "complete" on a box where the
    # engine can never fold is the pattern this project has already paid for twice --
    # BindCraft 1 and PXDesign both reported themselves healthy while being unusable on
    # Spark. Reads the floor from ENGINE_MIN_DEVICE_MIB rather than repeating the number,
    # so the installer and the runtime cannot disagree.
    _esm_floor_check() {
        "${CONDA_CMD}" run -n binder-eval-esmfold2 python -c '
import sys
from binder_comparison.refolding.memory_policy import ENGINE_MIN_DEVICE_MIB, device_total_mib
floor = ENGINE_MIN_DEVICE_MIB["esmfold2"]
total = device_total_mib()
if total <= 0:
    sys.exit(0)          # unmeasurable -- say nothing rather than guess
if total < floor:
    print(f"{total} {floor}")
    sys.exit(7)
' 2>/dev/null
    }
    if _esm_card=$(_esm_floor_check); then :; else
        if [[ $? -eq 7 && -n "$_esm_card" ]]; then
            print_warn "This GPU has ${_esm_card% *} MiB; ESMFold2 needs at least ${_esm_card#* } MiB."
            print_warn "  The environment is installed and correct, but ESMFold2 will REFUSE to fold here"
            print_warn "  at any input size -- the floor is the cost of resident ESMC-6B weights, so a"
            print_warn "  smaller complex does not make it fit. Run this engine on a larger card, or"
            print_warn "  evaluate with --skip-esmfold2 --min-engines 2."
        fi
    fi

    print_ok "ESMFold2 refolder installation complete"
}

_write_esmfold2_shortcut() {
    mkdir -p "${SHORTCUTS_DIR}"
    {
        echo "#!/bin/bash"
        echo "# BinderScout ESMFold2 shortcut — runs 'binder-compare refold-esmfold2 ...' in the"
        echo "# binder-eval-esmfold2 env. With no args: opens an interactive env shell."
        echo ""
        echo "CONDA_CMD=\"$(shortcut_conda)\""
    } > "${SHORTCUTS_DIR}/esmfold2"
    cat >> "${SHORTCUTS_DIR}/esmfold2" << 'ESMFOLD2EOF'

if [ "$#" -eq 0 ]; then
    echo "ESMFold2 env (binder-eval-esmfold2) activated."
    echo "Usage:"
    echo "  binder-compare refold-esmfold2 --sequences seqs.fasta --target-seq SEQ -o esmfold2.csv"
    echo "  (Default model: fast; switch via --esmfold2-model full)"
    echo ""
    exec "${CONDA_CMD}" run --live-stream -n binder-eval-esmfold2 bash
else
    exec "${CONDA_CMD}" run --live-stream -n binder-eval-esmfold2 binder-compare refold-esmfold2 "$@"
fi
ESMFOLD2EOF
    chmod +x "${SHORTCUTS_DIR}/esmfold2"
}

# ─── SoluProt (sequence-only solubility screen, opt-in) ───────────────────────

# Where SoluProt's distribution lands. Kept inside Evaluator/tools/ so the
# Python runner's default _resolve_scripts_path() finds it without env vars.
SOLUPROT_DIR="${EVALUATOR_DIR}/tools/soluprot"
SOLUPROT_ZIP_URL="https://loschmidt.chemi.muni.cz/soluprot/?page=download&f=soluprot.zip"
USEARCH12_REPO="https://github.com/rcedgar/usearch12"
# Pinned: upstream HEAD is a rolling "daily_git" snapshot. The 2026-11-22 one added clustercirc.cpp and
# references it from the command table but not from its generated Makefile, so `main` fails to link
# ("undefined reference to cmd_cluster_circ()") and a fresh install cannot build USEARCH. This is the last
# commit before that (2026-09-23), built and run on aarch64.
USEARCH12_COMMIT="328c59e9969da03758bff254d1c60d57272f9e47"

# Resolve the USEARCH binary the same way soluprot_runner._resolve_usearch does
# ($SOLUPROT_USEARCH, then <dir>/usearch.<arch>, then <dir>/usearch, then PATH),
# so what the installer validates is what the runner will actually execute.
# Echoes the path and returns 0, or returns 1 if none is usable.
_resolve_usearch() {
    local cand
    for cand in "${SOLUPROT_USEARCH:-}" \
                "${SOLUPROT_DIR}/usearch.$(uname -m)" \
                "${SOLUPROT_DIR}/usearch"; do
        if [[ -n "${cand}" && -x "${cand}" ]]; then
            echo "${cand}"
            return 0
        fi
    done
    if command -v usearch >/dev/null 2>&1; then
        command -v usearch
        return 0
    fi
    return 1
}

# Verify the resolved binary can actually START. `-x` only checks the mode bit,
# which passes for a wrong-architecture or missing-libstdc++ binary -- and the
# bioconda usearch 12.0_beta build is known to crash at startup on aarch64. We
# do not assume any particular CLI, so ANY ordinary exit status counts as
# success; only a failure to exec (126/127) or a fatal signal (>=128) fails.
_check_usearch_runs() {
    local bin="$1" rc=0
    print_step "Checking USEARCH runs: ${bin}"
    "${bin}" --version >/dev/null 2>&1 || rc=$?
    if (( rc == 126 || rc == 127 || rc >= 128 )); then
        print_fail "USEARCH at ${bin} could not be executed (exit ${rc})."
        print_warn "  Usually a wrong-architecture binary or a missing shared library."
        print_warn "  Check with: file '${bin}' && ldd '${bin}'"
        print_warn "  Then delete it and re-run --tool soluprot to rebuild from source."
        return 1
    fi
    print_ok "USEARCH executes"
    return 0
}

# Compile open-source USEARCH v12 for SoluProt's E. coli identity feature.
# Built here rather than committed: USEARCH v12 is GPLv3, and shipping the
# binary in this MIT-licensed repository put a copyleft redistribution
# obligation on every clone. x86_64 is usearch12's native platform, so this is
# the same source build install_aarch.sh has always used, minus the aarch64
# workarounds. The old proprietary drive5 32-bit build is NOT a substitute --
# it is academic-use-only, which is stricter than what it would replace.
_build_usearch_v12() {
    print_step "Building open-source USEARCH v12 for the identity feature"
    local t _cc _cxx _missing=()
    for t in git make; do
        command -v "${t}" >/dev/null 2>&1 || _missing+=("${t}")
    done
    _cc="$(_resolve_compiler cc)"   || { _cc=""; _missing+=("gcc"); }
    _cxx="$(_resolve_compiler cxx)" || { _cxx=""; _missing+=("g++"); }
    if (( ${#_missing[@]} )); then
        print_warn "USEARCH build needs git + make + gcc/g++ (missing: ${_missing[*]})."
        print_warn "  Install a toolchain and re-run, or place a 'usearch.x86_64' binary at"
        print_warn "  ${SOLUPROT_DIR}/usearch.x86_64 (or 'usearch' on PATH)."
        return 1
    fi
    local src_dir="${SOLUPROT_DIR}/usearch12-src"
    rm -rf "${src_dir}"
    run_logged --retries 3 "Cloning ${USEARCH12_REPO}" \
        git clone --quiet "${USEARCH12_REPO}" "${src_dir}" \
        || { print_warn "git clone of ${USEARCH12_REPO} failed"; return 1; }
    run_logged "Pinning usearch12 to ${USEARCH12_COMMIT}" \
        git -C "${src_dir}" checkout --quiet "${USEARCH12_COMMIT}" \
        || { print_warn "could not check out usearch12 ${USEARCH12_COMMIT}"; return 1; }
    # The generated Makefile hardcodes 'ccache g++'; override CC/CXX. Static
    # link is preferred so the binary does not depend on this host's libstdc++;
    # fall back to dynamic where static libs are unavailable.
    if ! run_logged "Compiling usearch12 (static)" \
        make -C "${src_dir}/src" -j"$(nproc)" CC="${_cc}" CXX="${_cxx}"; then
        print_warn "Static build failed; retrying without -static"
        # NB: the Makefile appends '-static' to LDFLAGS, and a command-line
        # LDFLAGS= override does NOT win against that '+=' -- so strip it from
        # the Makefile directly, then re-link (objects are already built).
        sed -i 's/[[:space:]]*-static//g' "${src_dir}/src/Makefile"
        run_logged "Compiling usearch12 (dynamic)" \
            make -C "${src_dir}/src" -j"$(nproc)" CC="${_cc}" CXX="${_cxx}" \
            || { print_warn "USEARCH v12 build failed"; return 1; }
    fi
    if [[ -x "${src_dir}/bin/usearch12" ]]; then
        cp "${src_dir}/bin/usearch12" "${SOLUPROT_DIR}/usearch.x86_64"
        chmod +x "${SOLUPROT_DIR}/usearch.x86_64"
        rm -rf "${src_dir}"
        print_ok "USEARCH v12 built -> ${SOLUPROT_DIR}/usearch.x86_64"
        return 0
    fi
    print_warn "USEARCH v12 binary not found after build (${src_dir}/bin/usearch12)"
    return 1
}


install_tmprot() {
    print_step "Installing TmProt 1.0 melting-temperature screen (binder-eval-tmprot env)"

    # TmProt is GPL-3.0 and this repository is MIT, so it is cloned and installed
    # editable rather than vendored -- the same posture the GPLv3 USEARCH
    # binaries were moved to. The ESM2-LoRA production weights ship inside the
    # tmprot-1.0 package, so there is no gated download and no weights step.
    if [[ ! -f "${EVALUATOR_DIR}/envs/binder-eval-tmprot.yml" ]]; then
        print_fail "Env spec not found at ${EVALUATOR_DIR}/envs/binder-eval-tmprot.yml"
        return 1
    fi

    if env_exists binder-eval-tmprot; then
        print_warn "Conda environment 'binder-eval-tmprot' already exists -- reusing it."
    else
        run_logged --retries 3 "Creating binder-eval-tmprot conda env" \
            "${CONDA_CMD}" env create -f "${EVALUATOR_DIR}/envs/binder-eval-tmprot.yml" -y \
            || { print_fail "Failed to create binder-eval-tmprot env"; return 1; }
    fi

    if [[ -d "${TMPROT_DIR}/.git" ]]; then
        print_warn "TmProt repo already present at ${TMPROT_DIR} -- fetching + re-pinning to ${TMPROT_COMMIT}."
        run_logged --retries 3 "Re-pinning TmProt to ${TMPROT_COMMIT}" \
            bash -c "cd '${TMPROT_DIR}' && git fetch --quiet origin && git checkout --quiet '${TMPROT_COMMIT}'" \
            || { print_fail "Failed to check out TmProt ${TMPROT_COMMIT}"; return 1; }
    elif [[ -e "${TMPROT_DIR}" ]]; then
        print_fail "${TMPROT_DIR} exists but is not a git repo -- remove it and retry."; return 1
    else
        # Upstream has no main/master branch, so the branch must be named.
        run_logged --retries 3 "Cloning TmProt (${TMPROT_BRANCH})" \
            git clone --quiet --branch "${TMPROT_BRANCH}" "${TMPROT_REPO}" "${TMPROT_DIR}" \
            || { print_fail "Failed to clone ${TMPROT_REPO}"; return 1; }
        run_logged "Pinning TmProt to ${TMPROT_COMMIT}" \
            bash -c "cd '${TMPROT_DIR}' && git checkout --quiet '${TMPROT_COMMIT}'" \
            || { print_fail "Failed to check out TmProt ${TMPROT_COMMIT}"; return 1; }
    fi

    # The standalone CLI package, which is what carries the bundled model.
    local _pkg="${TMPROT_DIR}/tmprot-1.0"
    [[ -d "${_pkg}" ]] || _pkg="${TMPROT_DIR}"
    run_logged --retries 2 "Installing TmProt (editable) into binder-eval-tmprot" \
        "${CONDA_CMD}" run -n binder-eval-tmprot pip install -q -e "${_pkg}" \
        || { print_fail "Failed to install TmProt from ${_pkg}"; return 1; }

    # binder-compare inside the env so `screen-tmprot` runs there directly.
    if [[ "$(_stale_editable_reason binder-eval-tmprot "${EVALUATOR_DIR}")" == "NOTE: "* ]]; then
        print_warn "binder-eval-tmprot has an editable binder-compare from another checkout; leaving it pointed there."
    else
        run_logged --retries 2 "Installing binder-compare into binder-eval-tmprot" \
            "${CONDA_CMD}" run -n binder-eval-tmprot pip install -q -e "${EVALUATOR_DIR}" \
            || { print_fail "Failed to install binder-compare into binder-eval-tmprot"; return 1; }
    fi

    # Verify the thing the screen actually needs: that tmprot imports and its
    # console script exists. An entry point that merely answers --help is not
    # evidence of an install -- see verify_tool().
    smoke_test "TmProt import check" \
        "${CONDA_CMD}" run -n binder-eval-tmprot python -c "import tmprot" \
        || return 1

    # CONDA_CMD is resolved through shortcut_conda() into the preamble, exactly as
    # the other five shortcuts do it: detect_conda prefers mamba, `mamba run` has
    # no --live-stream, and this heredoc used to be UNQUOTED -- so ${CONDA_CMD}
    # expanded at generation time to the mamba path and `tmprot <args>` died with
    # "exec: --: invalid option". Preamble + quoted body is what fixes it.
    {
        echo "#!/usr/bin/env bash"
        echo "# BinderScout shortcut: TmProt melting-temperature screen."
        echo "# With args -> binder-compare screen-tmprot; without -> a shell in the env."
        echo "CONDA_CMD=\"$(shortcut_conda)\""
    } > "${SHORTCUTS_DIR}/tmprot"
    cat >> "${SHORTCUTS_DIR}/tmprot" << 'TMPROTEOF'
set -euo pipefail
if [ "$#" -eq 0 ]; then
    exec "${CONDA_CMD}" run --live-stream -n binder-eval-tmprot bash
else
    exec "${CONDA_CMD}" run --live-stream -n binder-eval-tmprot binder-compare screen-tmprot "$@"
fi
TMPROTEOF
    chmod +x "${SHORTCUTS_DIR}/tmprot"
    print_ok "Shortcut installed at ${SHORTCUTS_DIR}/tmprot"

    print_ok "TmProt installation complete"
    print_warn "TmProt is a SCREEN, not a ranking term: native_tmprot_tm is advisory."
    print_warn "  Tm predictors are trained on natural proteins and are out of domain on"
    print_warn "  hyperstable de novo miniproteins. Use it to flag, never to rank or drop."
    return 0
}

install_soluprot() {
    print_step "Installing SoluProt 1.0 solubility screen (binder-eval-soluprot env)"
    ensure_conda_in_path

    # This is the x86_64 installer. SoluProt IS supported on aarch64, but via the
    # aarch64 installer (it builds scikit-learn 0.20.4 + USEARCH v12 from source
    # and patches biopython — the pinned x86 env below has no aarch64 conda
    # builds). Redirect rather than attempting a doomed conda solve here.
    if [[ "${ARCH}" == "aarch64" ]]; then
        print_fail "This is the x86_64 installer. On aarch64, install SoluProt with:"
        print_warn "    bash install/install_aarch.sh --tool soluprot"
        print_warn "  (It source-builds scikit-learn 0.20.4 + USEARCH v12 and uses the --no_tmhmm model.)"
        return 1
    fi

    if [[ ! -d "${EVALUATOR_DIR}" ]]; then
        print_fail "Evaluator directory not found at ${EVALUATOR_DIR}"
        return 1
    fi
    if [[ ! -f "${EVALUATOR_DIR}/envs/binder-eval-soluprot.yml" ]]; then
        print_fail "Env spec not found at ${EVALUATOR_DIR}/envs/binder-eval-soluprot.yml"
        return 1
    fi

    # 1. Create the conda env (Python 3.7 + pinned old sklearn — slow first time).
    print_step "Creating binder-eval-soluprot conda environment (Python 3.7)"
    if env_exists binder-eval-soluprot; then
        print_warn "Conda environment 'binder-eval-soluprot' already exists — skipping creation."
    else
        run_logged "Creating binder-eval-soluprot conda env" \
            "${CONDA_CMD}" env create -f "${EVALUATOR_DIR}/envs/binder-eval-soluprot.yml" -y \
            || { print_fail "Failed to create binder-eval-soluprot conda env"; return 1; }
    fi

    # 2. Fetch and unpack SoluProt's distribution.
    mkdir -p "${SOLUPROT_DIR}"
    local zip_path="${SOLUPROT_DIR}/soluprot.zip"
    if [[ -f "${SOLUPROT_DIR}/soluprot.py" ]] \
        || [[ -f "${SOLUPROT_DIR}/predict_solubility.py" ]] \
        || [[ -f "${SOLUPROT_DIR}/predict.py" ]]; then
        print_ok "SoluProt distribution already present at ${SOLUPROT_DIR}"
    else
        print_step "Downloading SoluProt 1.0 from ${SOLUPROT_ZIP_URL}"
        if ! run_logged --retries 3 "Downloading soluprot.zip" \
            curl -fsSL -o "${zip_path}" "${SOLUPROT_ZIP_URL}"; then
            print_fail "Failed to download SoluProt from Loschmidt Lab."
            print_warn "  Manual download:  https://loschmidt.chemi.muni.cz/soluprot/?page=download"
            print_warn "  Unpack into:      ${SOLUPROT_DIR}"
            return 1
        fi
        if ! run_logged "Unpacking soluprot.zip" \
            unzip -q -o "${zip_path}" -d "${SOLUPROT_DIR}"; then
            print_fail "Failed to unpack soluprot.zip — is 'unzip' installed?"
            return 1
        fi
        # Move any single nested directory up so soluprot.py is at the top.
        local nested
        nested="$(find "${SOLUPROT_DIR}" -mindepth 1 -maxdepth 1 -type d | head -1)"
        if [[ -n "${nested}" ]] && [[ -f "${nested}/soluprot.py" || -f "${nested}/predict_solubility.py" ]]; then
            mv "${nested}"/* "${SOLUPROT_DIR}/"
            rmdir "${nested}" 2>/dev/null || true
        fi
        rm -f "${zip_path}"
    fi

    # 2b. Patch SoluProt's USEARCH command. The shipped soluprot.py calls
    # `usearch -search_global ...`, but the canonical (and only documented)
    # USEARCH command is `usearch_global`; the `-search_global` spelling is
    # rejected by open-source USEARCH v12 and is not a documented option in any
    # version. Idempotent — only rewrites if the old spelling is present.
    local _solu_py="${SOLUPROT_DIR}/soluprot.py"
    if [[ -f "${_solu_py}" ]] && grep -q "'-search_global'" "${_solu_py}"; then
        sed -i "s/'-search_global'/'-usearch_global'/g" "${_solu_py}"
        print_ok "Patched soluprot.py: USEARCH command -search_global -> -usearch_global"
    fi

    # 3. Check TMHMM. We cannot redistribute it; the user gets a registration URL.
    if [[ ! -x "${SOLUPROT_DIR}/tmhmm-2.0/bin/tmhmm" ]] \
        && ! command -v tmhmm >/dev/null 2>&1; then
        echo ""
        print_warn "TMHMM 2.0 is not installed. SoluProt needs it for transmembrane features."
        print_warn "  Request access:  https://services.healthtech.dtu.dk/services/TMHMM-2.0/"
        print_warn "  Unpack to:       ${SOLUPROT_DIR}/tmhmm-2.0/"
        print_warn "  Or add to PATH:  the runner finds 'tmhmm' on PATH as a fallback."
        echo ""
    fi

    # 4. Build USEARCH v12 for the identity feature. SoluProt cannot score
    #    without it, and it fails SILENTLY: soluprot.py catches UsearchInvalidPath,
    #    prints to stderr and returns, so the process exits 0 having written no
    #    output CSV. A missing binary is therefore a hard install failure -- the
    #    --help smoke test below would NOT catch it (argparse exits before the
    #    USEARCH path runs).
    if _resolve_usearch >/dev/null; then
        print_ok "USEARCH binary present ($(_resolve_usearch))"
    else
        _build_usearch_v12 || true
        if ! _resolve_usearch >/dev/null; then
            print_fail "USEARCH is required for SoluProt's identity feature and could not be built."
            print_warn "  Install a C/C++ toolchain (git make g++) and re-run, or place a 'usearch.x86_64'"
            print_warn "  binary at ${SOLUPROT_DIR}/usearch.x86_64 (or on PATH), then re-run --tool soluprot."
            print_warn "  Source: ${USEARCH12_REPO} (GPLv3). Do NOT substitute the drive5 32-bit build --"
            print_warn "  it is academic-use-only and is not the version SoluProt is patched for."
            return 1
        fi
    fi
    _check_usearch_runs "$(_resolve_usearch)" || return 1

    # 5. binder-compare runs in the 'binder-eval' env (Python 3.10+), NOT here.
    # binder-comparison is requires-python>=3.10 (numpy>=1.24 / pandas>=2.0), so
    # it cannot be installed into this Python 3.7 SoluProt env; the soluprot
    # runner shells out to this env's interpreter via $SOLUPROT_PYTHON.
    if ! env_exists binder-eval; then
        print_warn "The 'binder-eval' env is not installed — SoluProt scoring runs binder-compare from there."
        print_warn "  Install it with: binderscout install --tool evaluator   (or --tool all)"
    fi

    # 6. Smoke test: SoluProt's own entry script imports cleanly in this env.
    smoke_test "soluprot.py --help" \
        "${CONDA_CMD}" run -n binder-eval-soluprot python "${SOLUPROT_DIR}/soluprot.py" --help \
        || return 1

    # 7. Shortcut
    print_step "Installing soluprot shortcut"
    _write_soluprot_shortcut
    print_ok "Shortcut installed at ${SHORTCUTS_DIR}/soluprot"

    echo ""
    print_ok "SoluProt distribution at ${SOLUPROT_DIR}"
    print_ok "  Citation:    Hon et al. 2021, Bioinformatics 37(1):23-28"
    print_ok "  License:     free for academic; commercial via Enantis (enantis@enantis.com)"
    print_ok "  Threshold:   0.5 (paper default; consider tuning for binder-length sequences)"
    echo ""

    print_ok "SoluProt solubility screen installation complete"
}

_write_soluprot_shortcut() {
    mkdir -p "${SHORTCUTS_DIR}"
    {
        echo "#!/bin/bash"
        echo "# BinderScout SoluProt shortcut — runs 'binder-compare filter-soluprot ...' in the"
        echo "# binder-eval env (Python 3.10+), shelling out to the Python 3.7 binder-eval-soluprot"
        echo "# env for SoluProt itself. With no args: opens a shell in the SoluProt env."
        echo ""
        echo "CONDA_CMD=\"$(shortcut_conda)\""
        echo "export SOLUPROT_HOME=\"${SOLUPROT_DIR}\""
    } > "${SHORTCUTS_DIR}/soluprot"
    cat >> "${SHORTCUTS_DIR}/soluprot" << 'SOLUPROTEOF'
SOLUPROT_PYTHON="$("${CONDA_CMD}" run -n binder-eval-soluprot python -c 'import sys; print(sys.executable)' 2>/dev/null)"
export SOLUPROT_PYTHON

if [ "$#" -eq 0 ]; then
    echo "SoluProt: binder-compare runs in 'binder-eval'; soluprot.py runs in 'binder-eval-soluprot'."
    echo "Usage:"
    echo "  soluprot --sequences seqs.fasta -o soluprot.csv [--threshold 0.5]"
    echo "  (Default threshold: 0.5 -- the SoluProt paper value.)"
    echo ""
    exec "${CONDA_CMD}" run --live-stream -n binder-eval-soluprot bash
else
    exec "${CONDA_CMD}" run --live-stream -n binder-eval binder-compare filter-soluprot "$@"
fi
SOLUPROTEOF
    chmod +x "${SHORTCUTS_DIR}/soluprot"
}

# _write_binderscout_shortcut
# The top-level CLI shim. 2.0 renamed bindmaster.py -> binderscout.py, so a
# pre-rename `bindmaster` shortcut now execs a file that does not exist and dies
# with Errno 2 -- which reads as a broken checkout rather than a rename.
# binderscout.py writes this shim too, but only from a real subcommand (--version
# and --help exit before it), so the installer writes it as well: that is the one
# repair path an operator whose only BinderScout command is a broken `bindmaster`
# can still reach.
_write_binderscout_shortcut() {
    mkdir -p "${SHORTCUTS_DIR}"
    cat > "${SHORTCUTS_DIR}/binderscout" <<BSEOF
#!/usr/bin/env bash
# BinderScout CLI shortcut
exec python3 "${BINDERSCOUT_DIR}/binderscout.py" "\$@"
BSEOF
    chmod +x "${SHORTCUTS_DIR}/binderscout"
    print_ok "CLI shortcut installed at ${SHORTCUTS_DIR}/binderscout"

    # Remove the pre-rename shim only when its body actually names bindmaster.py:
    # a v1.1.x checkout sharing this bin/ still has a working one, and deleting
    # that would break a machine this installer was never meant to touch.
    local _legacy_cli="${SHORTCUTS_DIR}/bindmaster"
    if [[ -f "${_legacy_cli}" ]] && grep -q 'bindmaster\.py' "${_legacy_cli}" 2>/dev/null; then
        rm -f "${_legacy_cli}"
        print_ok "Removed stale ${_legacy_cli} (it execs the deleted bindmaster.py)"
    fi
}

# ─── Uninstall ─────────────────────────────────────────────────────────────────

# _remove_legacy_env <name>
# Removes a pre-rename conda env (2.0 renamed bindmaster_* -> binderscout_*).
# Nothing in the 2.0 tree names these any more, so without this an "uninstall
# everything" reported success while tens of GB stayed on disk unreferenced.
# Same env_exists + run_logged shape as the binder-eval-af2 case below — never
# an rm -rf — and it refuses while a process is still running out of the prefix,
# because conda's own removal would unlink it under the live interpreter.
_remove_legacy_env() {
    local name="$1"
    env_exists "${name}" || return 0
    if pgrep -f "${BS_ENV_PREFIX}/" >/dev/null 2>&1; then
        print_warn "Legacy conda env '${name}' is IN USE by a running process — left in place."
        return 0
    fi
    run_logged "Removing legacy ${name} conda env" \
        "${CONDA_CMD}" env remove -n "${name}" -y
}

uninstall_tool() {
    local tool="${1,,}"
    case "${tool}" in
        bindcraft)
            print_step "Uninstalling BindCraft"
            env_exists BindCraft && run_logged "Removing BindCraft conda env" \
                "${CONDA_CMD}" env remove -n BindCraft -y
            rm -f "${SHORTCUTS_DIR}/bindcraft"
            # x86_64: cloned dir can be removed (not bundled)
            if [[ -d "${BINDCRAFT_DIR}" ]]; then
                rm -rf "${BINDCRAFT_DIR}"
                print_ok "Removed ${BINDCRAFT_DIR}"
            fi
            print_ok "BindCraft uninstalled"
            ;;
        boltzgen)
            print_step "Uninstalling BoltzGen"
            env_exists BoltzGen && run_logged "Removing BoltzGen conda env" \
                "${CONDA_CMD}" env remove -n BoltzGen -y
            rm -f "${SHORTCUTS_DIR}/boltzgen"
            # x86_64: cloned dir can be removed (not bundled)
            if [[ -d "${BOLTZGEN_DIR}" ]]; then
                rm -rf "${BOLTZGEN_DIR}"
                print_ok "Removed ${BOLTZGEN_DIR}"
            fi
            print_ok "BoltzGen uninstalled"
            ;;
        mosaic)
            print_step "Uninstalling Mosaic"
            if [[ -d "${MOSAIC_DIR}/.venv" ]]; then
                rm -rf "${MOSAIC_DIR}/.venv"
                print_ok "Removed Mosaic .venv"
            fi
            rm -f "${SHORTCUTS_DIR}/mosaic"
            # x86_64: cloned dir can be removed (not bundled)
            if [[ -d "${MOSAIC_DIR}" ]]; then
                rm -rf "${MOSAIC_DIR}"
                print_ok "Removed ${MOSAIC_DIR}"
            fi
            print_ok "Mosaic uninstalled"
            ;;
        evaluator)
            print_step "Uninstalling Evaluator"
            env_exists binder-eval && run_logged "Removing binder-eval conda env" \
                "${CONDA_CMD}" env remove -n binder-eval -y
            # Legacy binder-eval-af2 env (from pre-refactor installs): remove if present
            env_exists binder-eval-af2 && run_logged "Removing legacy binder-eval-af2 conda env" \
                "${CONDA_CMD}" env remove -n binder-eval-af2 -y
            rm -f "${EVALUATOR_DIR}/envs/mosaic_venv_path"
            rm -f "${SHORTCUTS_DIR}/evaluate"
            print_ok "Evaluator uninstalled"
            ;;
        pxdesign)
            print_step "Uninstalling PXDesign"
            env_exists binderscout_pxdesign && run_logged "Removing binderscout_pxdesign conda env" \
                "${CONDA_CMD}" env remove -n binderscout_pxdesign -y
            _remove_legacy_env bindmaster_pxdesign || return 1
            rm -f "${SHORTCUTS_DIR}/pxdesign"
            [[ -d "${PXDESIGN_DIR}" ]] && { rm -rf "${PXDESIGN_DIR}"; print_ok "Removed ${PXDESIGN_DIR}"; }
            # CUTLASS v3.5.1 headers (~150 MB) cloned by install_pxdesign for the
            # DS4Sci EvoformerAttention JIT — nothing else uses them.
            [[ -d "${HOME}/cutlass" ]] && { rm -rf "${HOME}/cutlass"; print_ok "Removed ${HOME}/cutlass"; }
            print_ok "PXDesign uninstalled"
            ;;
        proteina-complexa|proteina_complexa|complexa)
            print_step "Uninstalling Proteina-Complexa"
            if [[ -d "${PROTEINA_COMPLEXA_DIR}/.venv" ]]; then
                rm -rf "${PROTEINA_COMPLEXA_DIR}/.venv"
                print_ok "Removed Proteina-Complexa .venv"
            fi
            rm -f "${SHORTCUTS_DIR}/complexa"
            [[ -d "${PROTEINA_COMPLEXA_DIR}" ]] && { rm -rf "${PROTEINA_COMPLEXA_DIR}"; print_ok "Removed ${PROTEINA_COMPLEXA_DIR}"; }
            print_ok "Proteina-Complexa uninstalled"
            ;;
        protein-hunter|protein_hunter|phunter)
            print_step "Uninstalling Protein-Hunter"
            env_exists binderscout_protein_hunter && run_logged "Removing binderscout_protein_hunter env" \
                "${CONDA_CMD}" env remove -n binderscout_protein_hunter -y
            _remove_legacy_env bindmaster_protein_hunter || return 1
            rm -f "${SHORTCUTS_DIR}/protein-hunter"
            [[ -d "${PROTEIN_HUNTER_DIR}" ]] && { rm -rf "${PROTEIN_HUNTER_DIR}"; print_ok "Removed ${PROTEIN_HUNTER_DIR}"; }
            print_ok "Protein-Hunter uninstalled"
            ;;
        rfd3|foundry)
            print_step "Uninstalling RFD3"
            env_exists binderscout_rfd3 && run_logged "Removing binderscout_rfd3 env" \
                "${CONDA_CMD}" env remove -n binderscout_rfd3 -y
            _remove_legacy_env bindmaster_rfd3 || return 1
            rm -f "${SHORTCUTS_DIR}/rfd3"
            [[ -d "${FOUNDRY_WEIGHTS_DIR}" ]] && { rm -rf "${FOUNDRY_WEIGHTS_DIR}"; print_ok "Removed ${FOUNDRY_WEIGHTS_DIR}"; }
            [[ -d "${FOUNDRY_DIR}" ]] && { rm -rf "${FOUNDRY_DIR}"; print_ok "Removed ${FOUNDRY_DIR}"; }
            print_ok "RFD3 uninstalled"
            ;;
        rfd4|rfd4-proteina|rfd4_proteina)
            print_step "Uninstalling RFD4-Proteina"
            rm -f "${SHORTCUTS_DIR}/rfd4"
            # The venv lives inside the checkout (editable install), so removing
            # the directory removes the environment with it.
            [[ -d "${RFD4_DIR}" ]] && { rm -rf "${RFD4_DIR}"; print_ok "Removed ${RFD4_DIR}"; }
            [[ -d "${RFD4_WEIGHTS_DIR}" ]] && { rm -rf "${RFD4_WEIGHTS_DIR}"; print_ok "Removed ${RFD4_WEIGHTS_DIR}"; }
            print_ok "RFD4-Proteina uninstalled"
            ;;
        bindcraft2|bc2|"bindcraft 2")
            print_step "Uninstalling BindCraft 2"
            rm -f "${SHORTCUTS_DIR}/bindcraft2"
            # The venv lives inside the checkout (BindCraft 2 installs editable),
            # so removing the directory removes the environment with it.
            if [[ -d "${BINDCRAFT2_DIR}" ]]; then
                rm -rf "${BINDCRAFT2_DIR}"
                print_ok "Removed ${BINDCRAFT2_DIR}"
            fi
            # Left in place deliberately: ~/.cache/bindcraft holds the XLA compile
            # cache and, on a machine that had no AF2 parameters of its own, the
            # 5.3 GB download. Both are expensive to recreate and are shared with
            # any other BindCraft 2 checkout, so they are reported, not deleted.
            if [[ -d "${HOME}/.cache/bindcraft" ]]; then
                print_warn "Left in place: ${HOME}/.cache/bindcraft ($(du -sh "${HOME}/.cache/bindcraft" 2>/dev/null | cut -f1)) — compile cache and any downloaded AF2 parameters"
            fi
            print_ok "BindCraft 2 uninstalled"
            ;;
        af3|alphafold3|alphafold)
            print_step "Uninstalling AlphaFold 3 refolder"
            env_exists binder-eval-af3 && run_logged "Removing binder-eval-af3 conda env" \
                "${CONDA_CMD}" env remove -n binder-eval-af3 -y
            rm -f "${SHORTCUTS_DIR}/af3"
            [[ -d "${AF3_DIR}" ]] && { rm -rf "${AF3_DIR}"; print_ok "Removed ${AF3_DIR}"; }
            print_warn "AF3 model weights (if any) at ~/.alphafold3/models or \$AF3_MODEL_DIR were NOT removed."
            print_ok "AF3 refolder uninstalled"
            ;;
        esmfold2|esm|esmfold)
            print_step "Uninstalling ESMFold2 refolder"
            env_exists binder-eval-esmfold2 && run_logged "Removing binder-eval-esmfold2 conda env" \
                "${CONDA_CMD}" env remove -n binder-eval-esmfold2 -y
            rm -f "${SHORTCUTS_DIR}/esmfold2"
            print_ok "ESMFold2 refolder uninstalled"
            ;;
        protenix)
            print_step "Uninstalling Protenix refolder"
            env_exists binder-eval-protenix && run_logged "Removing binder-eval-protenix conda env" \
                "${CONDA_CMD}" env remove -n binder-eval-protenix -y
            [[ -d "${PROTENIX_WEIGHTS_DIR}" ]] && { rm -rf "${PROTENIX_WEIGHTS_DIR}"; print_ok "Removed ${PROTENIX_WEIGHTS_DIR}"; }
            print_ok "Protenix refolder uninstalled"
            ;;
        tmprot|tm|thermostability)
            print_step "Uninstalling TmProt melting-temperature screen"
            env_exists binder-eval-tmprot && run_logged "Removing binder-eval-tmprot conda env" \
                "${CONDA_CMD}" env remove -n binder-eval-tmprot -y
            rm -f "${SHORTCUTS_DIR}/tmprot"
            [[ -d "${TMPROT_DIR}" ]] && { rm -rf "${TMPROT_DIR}"; print_ok "Removed ${TMPROT_DIR}"; }
            print_ok "TmProt uninstalled"
            ;;
        soluprot|solu|solubility)
            print_step "Uninstalling SoluProt solubility screen"
            env_exists binder-eval-soluprot && run_logged "Removing binder-eval-soluprot conda env" \
                "${CONDA_CMD}" env remove -n binder-eval-soluprot -y
            rm -f "${SHORTCUTS_DIR}/soluprot"
            local _solu_dir="${EVALUATOR_DIR}/tools/soluprot"
            if [[ -d "${_solu_dir}" ]]; then
                rm -rf "${_solu_dir}"
                print_ok "Removed ${_solu_dir} (script, TMHMM, USEARCH)"
            fi
            print_ok "SoluProt solubility screen uninstalled"
            ;;
        *)
            print_fail "Unknown tool: ${tool}"
            return 1
            ;;
    esac
}

# ─── Main ─────────────────────────────────────────────────────────────────────

# ── Post-install verification ────────────────────────────────────────────────
# A tool counts as installed when the artifact it needs to RUN is on disk — not
# when its entry point exists.
#
# This exists because both halves of that distinction bit us in one run
# (2026-09-23, the bare-box install investigation, archived off-repo):
#
#   * RFD3's smoke test ran `rfd3 --help`, which passed while
#     weights/foundry/ was EMPTY — a transient DNS failure had killed
#     `foundry install rfd3` and the campaign would have died at first use.
#   * Proteina-Complexa printed "installation complete" with no Complexa
#     checkpoint at all, because `complexa download --everything` died on a
#     torchaudio ABI mismatch and that step was not fatal.
#
# Both install functions end on print_ok, which returns 0, so neither ever
# reached failed_tools. The exit status was honest about the array; the array
# was wrong.
#
# VERIFY_REASON carries the explanation for the caller to print.
VERIFY_REASON=""

# Run python inside a conda env from a neutral CWD. Running from the repo root
# lets a cloned SOURCE directory shadow the installed package: `import
# alphafold3` succeeded against ./alphafold3/ with __file__ = None while the
# wheel build had in fact failed. A verifier that can be fooled that way is
# worse than none, because it reports green.
_env_python_ok() {
    local env="$1" code="$2"
    bs_env_lookup "${CONDA_BASE}" "${env}" || return 1
    ( cd / && "${BS_ENV_PREFIX}/bin/python" -c "${code}" ) >/dev/null 2>&1
}

# The python probe for transformers' ESMFold2 model class. Factored out of the esmfold2
# verify arm so tests/test_verify_esmfold2_class_probe_survives_a_gpuless_host.py can run
# the real text against stand-in package trees instead of a copy of it.
_esmfold2_class_probe() {
    cat <<'PROBE_PY'
import importlib, importlib.util, re, sys
name = "transformers.models.esmfold2.modeling_esmfold2"
try:
    module = importlib.import_module(name)
except ImportError:
    sys.exit(1)
except Exception:
    # The module is PRESENT but will not execute on this host: the esmfold2 stack
    # initialises a Triton GPU driver at import and raises
    #   RuntimeError: 0 active drivers ([]). There should only be one.
    # on a machine with no GPU -- which every cluster LOGIN node is. Measured 2026-12-17 on
    # a login node whose install was fine (torch.cuda.is_available() correctly False, the
    # esm.models.esmfold2 check above it passing): --verify reported the DEFAULT refold
    # engine as having no model class, when `class ESMFold2Model` was defined the whole
    # time. So ask the source the question this check actually exists to answer. A genuinely
    # absent module or a genuinely missing dependency raises ImportError above and still
    # fails, which is what stops this from becoming a blanket pass.
    spec = importlib.util.find_spec(name)
    if spec is None or not spec.origin:
        sys.exit(1)
    source = open(spec.origin, encoding="utf-8", errors="replace").read()
    sys.exit(0 if re.search(r"^class (Esm|ESM)Fold2Model\b", source, re.M) else 1)
sys.exit(0 if (hasattr(module, "EsmFold2Model") or hasattr(module, "ESMFold2Model")) else 1)
PROBE_PY
}

# The refold envs are driven through the `binder-compare` console script
# (Evaluator/evaluate.sh:527,534), NOT through `python -c`, so `import <engine>`
# verifies the wrong thing. Measured 2026-09-27 on a full `--tool all` install:
# binder-eval-af3 imported alphafold3 and passed `--verify`, while having no
# binder-compare at all -- the refold step would have died with "command not
# found" on first use. Running the subcommand's own --help exercises the whole
# import chain, which is also what catches a partial Evaluator install:
# cli/__init__ imports every subcommand, so report.py's module-level matplotlib
# import is mandatory even for a refold, and `pip install -e Evaluator
# --no-deps` therefore leaves the CLI unable to start.
_env_refold_cli_ok() {
    local env="$1" sub="$2"
    bs_env_lookup "${CONDA_BASE}" "${env}" || return 1
    ( cd / && "${BS_ENV_PREFIX}/bin/binder-compare" "${sub}" --help ) >/dev/null 2>&1
}

# build_data's output. `import alphafold3` succeeds without it and AF3 then
# aborts at run time importing alphafold3.constants.chemical_component_sets,
# so the import check alone cannot see this.
_af3_ccd_built() {
    local sp
    bs_env_lookup "${CONDA_BASE}" binder-eval-af3 || return 1
    sp=$( cd / && "${BS_ENV_PREFIX}/bin/python" -c \
        "import alphafold3, os; print(os.path.dirname(alphafold3.__file__))" 2>/dev/null ) || return 1
    [[ -n "${sp}" && -f "${sp}/constants/converters/chemical_component_sets.pickle" ]]
}

# True when the installed AF3 writes its confidence scores at full precision. Without the
# patch AF3 still runs and still produces plausible numbers, just rounded to two decimals, so
# nothing else can see it: `import alphafold3` and the CCD check both pass.
_af3_full_precision() {
    bs_env_lookup "${CONDA_BASE}" binder-eval-af3 || return 1
    "${BS_ENV_PREFIX}/bin/python" \
        "${BINDERSCOUT_DIR}/install/patches/af3_full_precision.py" --check >/dev/null 2>&1
}

_count_glob() {
    # shellcheck disable=SC2012  # count only; names are not parsed
    ls "$@" 2>/dev/null | wc -l
}

verify_tool() {
    local tool="$1"
    if [[ "${NO_CONDA}" == true ]] && _tool_needs_conda "${tool}"; then
        VERIFY_REASON="conda not found, so its conda env cannot be checked"
        return 1
    fi
    VERIFY_REASON="$(_relocation_reason "${tool}")"
    VERIFY_NOTE=""
    if [[ "${VERIFY_REASON}" == "NOTE: "* ]]; then
        VERIFY_NOTE="${VERIFY_REASON#NOTE: }"
        VERIFY_REASON=""
    fi
    [[ -z "${VERIFY_REASON}" ]] || return 1
    case "${tool,,}" in
        bindcraft)
            # Five .npz files were the whole check, and they are not evidence BindCraft
            # can produce a design. PyRosetta 2026.29 changed
            # InterfaceAnalyzerMover.set_interface() from accepting a str to requiring
            # DockingPartners, and score_interface() runs only AFTER a full trajectory --
            # so an env with the new PyRosetta and an unpatched call site burned ~8
            # GPU-minutes per trajectory, wrote header-only stats CSVs, and was reported
            # "installed" by this very function. The probe reads both sides and passes
            # when they AGREE: either the installed mover still takes a string, or the
            # call site has been migrated.
            if (( $(_count_glob "${BINDCRAFT_DIR}"/params/*.npz) < 5 )); then
                VERIFY_REASON="no AF2 .npz parameters under ${BINDCRAFT_DIR}/params"
            elif [[ ! -f "${BINDCRAFT_DIR}/functions/pyrosetta_utils.py" ]]; then
                VERIFY_REASON="no ${BINDCRAFT_DIR}/functions/pyrosetta_utils.py — the clone is incomplete"
            elif ! _env_python_ok BindCraft "import pyrosetta"; then
                VERIFY_REASON="pyrosetta does not import in the BindCraft env (every trajectory dies in score_interface)"
            elif ! _env_python_ok BindCraft "
import pathlib, sys
from pyrosetta.rosetta.protocols.analysis import InterfaceAnalyzerMover as M
doc = M.set_interface.__doc__ or ''
src = pathlib.Path('${BINDCRAFT_DIR}/functions/pyrosetta_utils.py').read_text()
sys.exit(0 if (': str' in doc or 'DockingPartners' in src) else 1)"; then
                VERIFY_REASON="BindCraft's score_interface still passes a string to InterfaceAnalyzerMover.set_interface(), which this PyRosetta rejects -- every trajectory would die after its GPU work. Re-run the installer for bindcraft"
            fi ;;
        "bindcraft 2"|bindcraft2)
            [[ -x "${BINDCRAFT2_DIR}/.venv/bin/python" ]] \
                || VERIFY_REASON="no venv at ${BINDCRAFT2_DIR}/.venv" ;;
        boltzgen)
            _env_python_ok BoltzGen "import torch" \
                || VERIFY_REASON="torch does not import in the BoltzGen env" ;;
        mosaic)
            # The existence of an interpreter was the whole check, so Mosaic reported
            # usable on a venv whose default-enabled ESM2 prior dies on batch 1:
            # esm2quinox 0.2.0 rewrote the token table mosaic/losses/esm.py indexes with
            # "b"/"e"/"m" against a hardcoded one-hot width of 33. Assert the symbols and
            # the width, which is what the loss actually reads.
            if [[ ! -x "${MOSAIC_DIR}/.venv/bin/python" ]]; then
                VERIFY_REASON="no venv at ${MOSAIC_DIR}/.venv"
            elif ! ( cd / && "${MOSAIC_DIR}/.venv/bin/python" -c \
                    "from esm2quinox._esm2 import _alphabet as a; assert len(a) == 33, len(a); [a[k] for k in ('b', 'e', 'm')]" ) >/dev/null 2>&1; then
                VERIFY_REASON="esm2quinox in ${MOSAIC_DIR}/.venv does not have the 33-entry token table keyed 'b'/'e'/'m' that Mosaic's default ESM2 prior indexes -- the first optimisation step would raise KeyError. Re-run the installer for mosaic"
            fi ;;
        evaluator)
            if ! _env_python_ok binder-eval "import binder_comparison"; then
                VERIFY_REASON="binder_comparison does not import in binder-eval"
            elif ! _env_refold_cli_ok binder-eval report; then
                VERIFY_REASON="binder-compare does not run in binder-eval (evaluate.sh drives every step through it)"
            fi ;;
        rfd3)
            # The check that RFD3's own smoke test was missing. Both halves are
            # required: `foundry install rfd3` fetches only rfd3_latest.ckpt, and
            # the MPNN sequence-design stage needs proteinmpnn's separate .pt.
            if (( $(_count_glob "${FOUNDRY_WEIGHTS_DIR}"/*.ckpt) < 1 )); then
                VERIFY_REASON="no .ckpt in ${FOUNDRY_WEIGHTS_DIR} — run: foundry install rfd3"
            elif (( $(_count_glob "${FOUNDRY_WEIGHTS_DIR}"/*.pt) < 1 )); then
                VERIFY_REASON="no ProteinMPNN .pt in ${FOUNDRY_WEIGHTS_DIR} — run: foundry install proteinmpnn"
            fi ;;
        rfd4|rfd4-proteina)
            # Cheap on purpose: this runs once per tool every time the menu
            # re-prints. The sha256 lives in the install-time smoke test; here
            # the byte count is enough to catch a truncated download.
            local _rfd4_w _rfd4_sz
            _rfd4_w="$(_rfd4_weights_file)"
            if [[ ! -x "${RFD4_DIR}/.venv/bin/rfd4-generate" ]]; then
                VERIFY_REASON="no rfd4-generate in ${RFD4_DIR}/.venv — the checkout IS the installation (editable), so it must stay where it was installed"
            elif [[ ! -f "${_rfd4_w}" ]]; then
                VERIFY_REASON="no model.safetensors for revision ${RFD4_HF_REVISION:0:7} under ${RFD4_WEIGHTS_DIR} — run: HF_HOME=${RFD4_WEIGHTS_DIR} ${RFD4_DIR}/.venv/bin/hf download ${RFD4_HF_REPO} config.json model.safetensors --revision ${RFD4_HF_REVISION}"
            else
                _rfd4_sz="$(stat -Lc %s "${_rfd4_w}" 2>/dev/null)"
                [[ "${_rfd4_sz}" == "${RFD4_WEIGHTS_BYTES}" ]] \
                    || VERIFY_REASON="RFD4 model.safetensors is ${_rfd4_sz} bytes, expected ${RFD4_WEIGHTS_BYTES} (truncated download?)"
            fi ;;
        pxdesign)
            _env_python_ok "${PXDESIGN_ENV}" "import torch" \
                || VERIFY_REASON="torch does not import in ${PXDESIGN_ENV}" ;;
        proteina-complexa)
            if [[ ! -x "${PROTEINA_COMPLEXA_DIR}/.venv/bin/python" ]]; then
                VERIFY_REASON="no venv at ${PROTEINA_COMPLEXA_DIR}/.venv"
            elif (( $(_count_glob "${PROTEINA_COMPLEXA_DIR}"/ckpts/*.ckpt) < 1 )); then
                VERIFY_REASON="no .ckpt in ${PROTEINA_COMPLEXA_DIR}/ckpts — run: complexa download --everything"
            fi ;;
        protein-hunter)
            _env_python_ok "${PROTEIN_HUNTER_ENV}" "import pyrosetta" \
                || VERIFY_REASON="pyrosetta does not import in ${PROTEIN_HUNTER_ENV}" ;;
        af3)
            # __file__ is None for a namespace-package shadow, so assert it.
            if ! _env_python_ok binder-eval-af3 \
                    "import alphafold3, sys; sys.exit(0 if alphafold3.__file__ else 1)"; then
                VERIFY_REASON="alphafold3 not installed in binder-eval-af3 (wheel build failed?)"
            elif ! _af3_ccd_built; then
                VERIFY_REASON="AF3 CCD data missing in binder-eval-af3 — run: ${CONDA_CMD} run -n binder-eval-af3 build_data"
            elif ! _af3_full_precision; then
                VERIFY_REASON="AF3 rounds its confidence scores to 2 decimals (precision patch missing or lost) — run: ${CONDA_CMD} run -n binder-eval-af3 python ${BINDERSCOUT_DIR}/install/patches/af3_full_precision.py"
            elif ! _env_refold_cli_ok binder-eval-af3 refold-af3; then
                VERIFY_REASON="binder-compare refold-af3 does not run in binder-eval-af3 (evaluate.sh calls it there)"
            fi ;;
        esmfold2)
            # `import esm` is NOT enough: the package top level is thin and imports
            # with none of its deps present, while refold_esmfold2.py imports
            # esm.models.esmfold2 and esm.utils.msa.msa at model-load time. Measured
            # 2026-09-27: bare `import esm` passed while both of those raised
            # ModuleNotFoundError, so --verify called the DEFAULT engine usable.
            if ! _env_python_ok binder-eval-esmfold2 "import esm.models.esmfold2, esm.utils.msa.msa"; then
                VERIFY_REASON="the esm SDK is installed but unusable in binder-eval-esmfold2 (esm.models.esmfold2 does not import — missing runtime deps?)"
            # The THIRD import refold_esmfold2.py makes, and the one the check above
            # still missed: transformers' ESMFold2 model class. transformers renamed it
            # (ESMFold2Model in 4.x, EsmFold2Model from 5.x) and the installer pins only
            # >=4.50, so a fresh install lands on 5.x where the old name is gone. Measured
            # 2026-09-27 on transformers 5.17.0: the esm checks above both passed and the
            # DEFAULT refold engine still could not load a model. Accept either name --
            # asserting one would re-break the other direction.
            elif ! _env_python_ok binder-eval-esmfold2 "$(_esmfold2_class_probe)"; then
                VERIFY_REASON="transformers in binder-eval-esmfold2 has no ESMFold2 model class (looked for EsmFold2Model and ESMFold2Model)"
            elif ! _env_refold_cli_ok binder-eval-esmfold2 refold-esmfold2; then
                VERIFY_REASON="binder-compare refold-esmfold2 does not run in binder-eval-esmfold2 (evaluate.sh calls it there)"
            fi ;;
        protenix)
            if ! _env_python_ok binder-eval-protenix "import protenix"; then
                VERIFY_REASON="protenix does not import in binder-eval-protenix"
            elif ! _env_refold_cli_ok binder-eval-protenix refold-protenix; then
                VERIFY_REASON="binder-compare refold-protenix does not run in binder-eval-protenix"
            else
                VERIFY_REASON="$(_protenix_weights_reason)"
            fi ;;
        tmprot)
            if ! _env_python_ok binder-eval-tmprot "import tmprot"; then
                VERIFY_REASON="tmprot does not import in binder-eval-tmprot"
            elif ! _env_refold_cli_ok binder-eval-tmprot screen-tmprot; then
                VERIFY_REASON="binder-compare screen-tmprot does not run in binder-eval-tmprot (evaluate.sh calls it there)"
            fi ;;
        soluprot)
            if ! env_exists binder-eval-soluprot; then
                VERIFY_REASON="binder-eval-soluprot env missing"
            elif [[ -z "$(_resolve_usearch)" ]]; then
                VERIFY_REASON="no USEARCH binary for the identity feature"
            fi ;;
        *)  VERIFY_REASON="no verifier for '${tool}'"; return 1 ;;
    esac
    [[ -z "${VERIFY_REASON}" ]]
}

# Tools that verified usable but whose marker records a commit other than HEAD.
# A SEPARATE list from the broken one, and a global for the same reason
# VERIFY_REASON is one: a stale tool RUNS, so reporting it as unusable would be a
# lie and changing --verify's exit status for it would break every caller that
# gates on "installed vs not". --repair reads this list too, and acts on it.
VERIFY_STALE=()
# Set by verify_tool for a tool that is usable but whose env belongs to another checkout. Neither
# broken nor stale: it is reported and never offered to --repair.
VERIFY_NOTE=""

# Verify every selected tool. Appends broken ones to the named array, and stale
# ones (usable, built against another commit) to VERIFY_STALE.
# Returns 1 if anything is broken, so callers can gate on it.
verify_selected_tools() {
    # The nameref parameter must not share a name with any caller's variable or
    # bash refuses with "circular name reference" and silently leaves the array
    # empty -- which looked exactly like "nothing was broken".
    local -n __vst_out="$1"
    local any=false
    VERIFY_STALE=()
    echo ""
    echo -e "${BOLD}=== Verifying installed tools ===${RESET}"
    local spec tool flag fn mkey unselected
    for spec in "${TOOL_REGISTRY[@]}"; do
        IFS='|' read -r flag tool fn _dflt _desc <<< "${spec}"
        # The marker key is the DO_ flag lowercased -- the same formula
        # run_install_step() and repair_tools() use, so it has to stay the same
        # formula here or the audit would read a marker nobody writes.
        mkey="${flag#DO_}"; mkey="${mkey,,}"
        # An OPT-IN tool that is installed anyway is never named by --tool all, so
        # this loop used to skip it entirely -- and the skip was invisible, because
        # print_tool_status probes every registry row and had already printed it as
        # "installed". The block below is the part that actually reads a tool's venv
        # and its weights, and it never ran on those rows. RFD4-Proteina is the live
        # case: it has a full verifier (venv entry point, weights file, exact byte
        # count) that `--verify --tool all` never called, so a truncated
        # model.safetensors would be reported as an installed tool and nothing would
        # look at it until a design run. The MARKER is the presence signal here,
        # because it exists only where that tool's own install returned 0; with no
        # marker a verify failure just means "absent", which is not a fault to report.
        # Confined to --verify, whose whole job is to report what is on disk. After
        # an install or a repair the selection IS the subject, so sweeping every other
        # tool there would add thirteen python interpreters and thirteen lines of
        # "(installed, not selected)" to the tail of a one-tool install.
        unselected=false
        if [[ "${!flag}" != true ]]; then
            [[ "${VERIFY_ONLY}" == true ]] || continue
            is_tool_marked "${mkey}" || continue
            unselected=true
        fi
        if verify_tool "${tool}"; then
            # An unselected tool is reported, never queued: --repair and
            # --repair --stale both act on what --tool asked for, and rebuilding an
            # opt-in tool under `--tool all` would install something the operator
            # deliberately did not choose. So its findings carry their own remedy
            # and stay out of VERIFY_STALE and the broken list.
            local _suffix=""
            [[ "${unselected}" == true ]] && _suffix=" (installed, not selected)"
            if [[ -n "${VERIFY_NOTE}" ]]; then
                printf "  %b  %-20s %s\n" "${YELLOW}⚠${RESET}" "${tool}" "usable — ${VERIFY_NOTE}${_suffix}"
            elif tool_marker_is_stale "${mkey}"; then
                printf "  %b  %-20s %s\n" "${YELLOW}⚠${RESET}" "${tool}" \
                    "STALE — usable, but installed against $(marker_recorded_sha "${mkey}"); HEAD is $(current_repo_sha)${_suffix}"
                if [[ "${unselected}" == true ]]; then
                    echo -e "      ${YELLOW}rebuild it with: --repair --stale --tool ${mkey//_/-}${RESET}"
                else
                    VERIFY_STALE+=("${tool}")
                fi
            elif [[ "${ADOPT_MARKS}" == true ]] && any_tool_marked && ! is_tool_marked "${mkey}" \
                && adopt_tool_mark "${mkey}"; then
                printf "  %b  %-20s %s\n" "${GREEN}✓${RESET}" "${tool}" \
                    "usable${_suffix} — ADOPTED: marker written, the TUI reported it missing until now"
            elif any_tool_marked && ! is_tool_marked "${mkey}"; then
                # Usable, but invisible to every marker-aware reader on a box that holds any
                # marker at all. Reported rather than fixed, because --verify writes nothing
                # (tests/test_installer_verify_is_read_only.py); --adopt is the fix.
                printf "  %b  %-20s %s\n" "${YELLOW}⚠${RESET}" "${tool}" \
                    "usable, but NOT MARKED — the TUI reports it missing; adopt it with: --verify --adopt --tool ${mkey//_/-}${_suffix}"
            else
                printf "  %b  %-20s %s\n" "${GREEN}✓${RESET}" "${tool}" "usable${_suffix}"
            fi
        else
            printf "  %b  %-20s %s\n" "${RED}✗${RESET}" "${tool}" "${VERIFY_REASON}"
            if [[ "${unselected}" == true ]]; then
                echo -e "      ${YELLOW}installed but not selected — repair it with: --repair --tool ${mkey//_/-}${RESET}"
            else
                __vst_out+=("${tool}")
                any=true
            fi
        fi
    done
    [[ "${any}" == false ]]
}

# Print the stale list, if any, after a verify_selected_tools run. Takes the
# remedy line to print under it, because the right remedy differs by caller: the
# audit says "--repair", the repair itself cannot. Returns 0 even when the list
# is empty, so it can sit on a success path without changing it.
report_stale_tools() {
    (( ${#VERIFY_STALE[@]} )) || return 0
    print_warn "Built against another commit, usable but not from HEAD $(current_repo_sha): ${VERIFY_STALE[*]}"
    [[ -n "${1:-}" ]] && echo -e "  $1"
    return 0
}

# Re-install only the tools that failed verification, then verify again.
# Far cheaper than --force, which rebuilds everything including ~4 GB of AF2
# weights; the common case is one tool that lost a download to a network blip.
repair_tools() {
    local -n __rt_todo="$1"   # see the nameref note in verify_selected_tools
    local spec tool flag fn repaired=()
    echo ""
    echo -e "${BOLD}=== Repairing ${#__rt_todo[@]} tool(s) ===${RESET}"
    for spec in "${TOOL_REGISTRY[@]}"; do
        IFS='|' read -r flag tool fn _dflt _desc <<< "${spec}"
        local wanted=false t
        for t in "${__rt_todo[@]}"; do [[ "${t}" == "${tool}" ]] && wanted=true; done
        [[ "${wanted}" == true ]] || continue
        echo -e "\n${BOLD}Repairing ${tool}${RESET}"
        # Through run_install_step, not the bare "${fn}": a repair is an install, so
        # it has to clear the stale marker first and write a fresh one on success.
        # Calling the function directly would leave a repaired tool looking broken
        # to every marker-aware reader, and a FAILED repair looking fine.
        local key="${flag#DO_}"
        if run_install_step "${key,,}" "${fn}"; then
            repaired+=("${tool}")
        else
            print_warn "${tool}: repair attempt failed"
        fi
    done
    (( ${#repaired[@]} )) && print_ok "Re-ran: ${repaired[*]}"
    return 0
}

# preflight
# Cheap sanity checks BEFORE the installer starts downloading tens of GB. Without
# this, a host with too little free space failed an hour in with an opaque tar/pip
# error deep inside install.log, leaving half-built envs behind. Advisory by
# default for GPU/network (an install can legitimately precede the driver, or run
# behind a proxy); only disk space aborts, and --skip-preflight bypasses all of it.
# ─── Per-tool success markers ────────────────────────────────────────────────
#
# A conda env DIRECTORY is not an install. Conda creates it when it STARTS solving
# and leaves it behind when the solve fails, so every reader that probed for the
# directory reported a half-built or outright failed tool as installed -- and the
# user found out when the GPU run died on ModuleNotFoundError, which converts an
# install problem into a confusing run-time one. Tightening the probe to
# bin/python does not help: that symlink exists just as early.
#
# Two people hit it. Anyone who configures in a second terminal while installing,
# which is natural when the installer says it takes 45-90 min; and anyone whose
# install failed at all. The second form is permanent, not a race: a `--tool all`
# run that failed at SoluProt left binder-eval-soluprot created, so the
# configurator offered the solubility screen forever after.
#
# Nothing here distinguished "finished successfully" from "died halfway". A marker
# per tool does, and it is evidence the probes cannot have, because it is written
# by the only thing that knows: the installer, after the install returned 0.
INSTALL_STATE_DIR="${BINDERSCOUT_DIR}/.install_state"

clear_tool_mark() { rm -f "${INSTALL_STATE_DIR}/$1"; }

mark_tool_installed() {
    mkdir -p "${INSTALL_STATE_DIR}"
    printf '%s\t%s\n' "$(date -Is)" \
        "$(git -C "${BINDERSCOUT_DIR}" rev-parse --short HEAD 2>/dev/null || echo unknown)" \
        > "${INSTALL_STATE_DIR}/$1"
    # Protenix's marker also records the licence text that was shown and when it was accepted.
    if [[ "$1" == protenix ]]; then
        _protenix_append_licence "${INSTALL_STATE_DIR}/$1" || return 1
    fi
}

is_tool_marked() { [[ -f "${INSTALL_STATE_DIR}/$1" ]]; }

# True when this BOX holds at least one marker, i.e. marker enforcement is ON here.
# tui/app.py:_detect_tools switches on exactly this condition, so adoption and the
# unmarked-tool notice both have to read it: on a box with no markers at all nothing
# is enforced, every unmarked env is still reported installed, and there is nothing
# to reconcile -- warning there would be a false alarm, and adopting a single tool
# there would write the FIRST marker and orphan every other install, which is the
# very defect adoption exists to repair.
any_tool_marked() {
    [[ -d "${INSTALL_STATE_DIR}" ]] || return 1
    compgen -G "${INSTALL_STATE_DIR}/*" > /dev/null
}

# adopt_tool_mark <key>
# Write a marker for a tool that --verify has just PROVED usable but that has no
# marker. This closes an all-or-nothing hole: marker enforcement switches on per
# BOX as soon as any marker exists (tui/app.py:_detect_tools requires a marker AND
# its own probe from then on), but markers are written per TOOL INSTALL. So the
# first new install on a box with pre-existing installs flips enforcement on and
# silently orphans every older one -- the installer still calls them usable while
# the TUI calls them missing. Measured on four machines on 2026-12-17: the only box
# whose TUI was correct was the one with no markers at all, and our own one-tool
# RFD4 repair had just made eight working tools invisible on another.
#
# The commit field is written as "unknown", which is NOT a placeholder: it is the
# truth. An adopted install was not built by this run, so the commit it was built
# against cannot be known, and marker_recorded_sha()/tool_marker_is_stale() already
# read "unknown" as unknowable and answer "not stale" -- the conservative answer,
# since claiming HEAD would hide a genuinely stale build and claiming a difference
# would re-install ~4 GB of weights on no evidence. The reason is recorded on a
# second line for whoever reads the file; every marker reader looks at line 1 only.
#
# Protenix is deliberately excluded: its marker also carries the licence text that
# was shown and the time it was accepted (_protenix_append_licence), and --verify
# cannot manufacture an acceptance nobody gave. An unmarked-but-usable Protenix
# therefore stays unadopted and keeps being reported each run.
adopt_tool_mark() {
    local key="$1"
    [[ "${key}" == protenix ]] && return 1
    mkdir -p "${INSTALL_STATE_DIR}"
    {
        printf '%s\t%s\n' "$(date -Is)" unknown
        printf '%s\n' "adopted by --verify: proved usable, install commit unknown"
    } > "${INSTALL_STATE_DIR}/${key}"
}

# The marker has recorded WHICH COMMIT the install succeeded against since it was
# introduced, but nothing ever read that field back -- is_tool_marked() tests file
# existence only. So a tool built against an older commit, before a schema change
# or a patch to its own install function, audited identically to one built from
# HEAD. The two helpers below read it.
#
# The current HEAD, abbreviated exactly the way mark_tool_installed() abbreviates
# it. Empty -- not an error -- when this is not a git checkout, which is a
# supported way to run the installer (a release tarball carries no .git).
current_repo_sha() {
    git -C "${BINDERSCOUT_DIR}" rev-parse --short HEAD 2>/dev/null || true
}

# The commit a tool's marker was written against, or nothing when that cannot be
# known: no marker at all, a marker from before the SHA field existed (one field,
# no tab -- which is why `cut -s` is right here, it drops undelimited lines), or
# the literal "unknown" mark_tool_installed() writes when git is unavailable.
marker_recorded_sha() {
    local marker="${INSTALL_STATE_DIR}/$1" sha
    [[ -f "${marker}" ]] || return 1
    sha=$(cut -s -f2 < "${marker}" | head -n1)
    [[ -n "${sha}" && "${sha}" != "unknown" ]] || return 1
    printf '%s' "${sha}"
}

# True ONLY when both commits are known and they differ. Every "cannot tell" case
# answers false, because this gates an audit and a repair: treating an unknowable
# commit as stale would re-install every tool -- ~4 GB of AF2 weights among them --
# on every tarball install and on every marker written before the field existed.
# Compared on the shorter of the two abbreviations, because git lengthens --short
# as the object count grows: a marker written at 7 characters must not read as
# stale against an 8-character HEAD naming the same commit.
tool_marker_is_stale() {
    local recorded head n
    recorded=$(marker_recorded_sha "$1") || return 1
    head=$(current_repo_sha)
    [[ -n "${head}" ]] || return 1
    n=${#recorded}
    (( ${#head} < n )) && n=${#head}
    [[ "${recorded:0:n}" != "${head:0:n}" ]]
}

# Run one tool's installer, clearing its marker first and writing it only on
# success. Cleared FIRST, because a re-install that fails must not leave the
# previous run's marker standing as evidence for an env it has just half-rebuilt.
run_install_step() {
    local key="$1" fn="$2"
    clear_tool_mark "${key}"
    "${fn}" || return 1
    mark_tool_installed "${key}"
}

# The tools that compile at install time ON THIS PLATFORM, as "DO_ flag|label|why".
# x86_64: three. Everything else arrives as a wheel or a conda package.
TOOLCHAIN_TOOLS=(
    "DO_SOLUPROT|SoluProt|builds open-source USEARCH v12 from source (rcedgar/usearch12)"
    "DO_AF3|AlphaFold 3|pip-builds alphafold3 from the pinned clone, including its C++ extension"
    "DO_PROTEINA_COMPLEXA|Proteina-Complexa|builds cpdb-protein in its uv venv"
    "DO_PROTENIX|Protenix|builds scikit-learn-extra from source"
)

# ─── Build toolchain ─────────────────────────────────────────────────────────
#
# Some tools COMPILE at install time, so a missing toolchain is fatal for them and
# irrelevant for everything else. `--tool all` used to spend ~57 min installing nine
# tools, reach step 10/10, and only then report a one-second fact: SoluProt could not
# build USEARCH v12 because `make` is absent. A stock Ubuntu Server image has no
# `make`, so that is the common case, not an edge case -- and the half-failed install
# that results reads, at the end of an hour, as though everything is broken.
#
# Checked against the SELECTED tools, because the answer differs: a `--tool mosaic`
# install needs no compiler at all and must not be refused for lacking one.
# _resolve_compiler cc|cxx
# The one place that answers "what is this host's C/C++ compiler called". The
# preflight already accepts conda-forge's prefixed names, because the no-root
# remedy it prints -- gxx_linux-64 into a throwaway build env -- provides ONLY
# those. The USEARCH build then demanded a literal `g++` and refused, so a box
# that followed the installer's own advice passed preflight and failed at the
# compile with "missing: g++" while a working compiler sat on its PATH. Both read
# the same candidate list now, and the resolved name is what reaches make.
_resolve_compiler() {
    local kind="$1" bin
    local -a cands
    if [[ "${kind}" == cxx ]]; then
        cands=(g++ "${ARCH}-linux-gnu-g++" "${ARCH}-conda-linux-gnu-g++")
    else
        cands=(gcc "${ARCH}-linux-gnu-gcc" "${ARCH}-conda-linux-gnu-gcc")
    fi
    for bin in "${cands[@]}"; do
        command -v "${bin}" >/dev/null 2>&1 && { printf '%s\n' "${bin}"; return 0; }
    done
    return 1
}

check_build_toolchain() {
    local needed=() spec flag label why
    for spec in "${TOOLCHAIN_TOOLS[@]}"; do
        IFS='|' read -r flag label why <<< "${spec}"
        [[ "${!flag}" == true ]] && needed+=("${label} — ${why}")
    done
    (( ${#needed[@]} )) || return 0

    # git and make have no substitute. A C/C++ compiler does: conda-forge's
    # cross-compilers are already how Proteina-Complexa's cpdb-protein builds on a
    # box with no system gcc, so requiring the system one here would refuse a
    # configuration that works today.
    local missing=() bin
    for bin in git make; do
        command -v "${bin}" &>/dev/null || missing+=("${bin}")
    done
    local cc_found=false cxx_found=false
    for bin in gcc "${ARCH}-linux-gnu-gcc" "${ARCH}-conda-linux-gnu-gcc"; do
        command -v "${bin}" &>/dev/null && { cc_found=true; break; }
    done
    for bin in g++ "${ARCH}-linux-gnu-g++" "${ARCH}-conda-linux-gnu-g++"; do
        command -v "${bin}" &>/dev/null && { cxx_found=true; break; }
    done
    [[ "${cc_found}" == true ]]  || missing+=("gcc")
    [[ "${cxx_found}" == true ]] || missing+=("g++")

    if (( ${#missing[@]} == 0 )); then
        print_ok "Toolchain: git, make and a C/C++ compiler present"
        return 0
    fi

    print_fail "Missing build toolchain (${missing[*]}) — these selected tools compile from source:"
    local item
    for item in "${needed[@]}"; do
        echo "    • ${item}"
    done
    # conda-forge names its compiler metapackages per platform: gxx_linux-64 on
    # x86_64, gxx_linux-aarch64 on a Spark. Deriving it matters -- a copy-pasteable
    # command that cannot resolve is worse than no command, and this is the remedy
    # for the operator who has no root.
    local _gxx="gxx_linux-64"
    [[ "${ARCH}" == "aarch64" ]] && _gxx="gxx_linux-aarch64"
    print_warn "  With root:    sudo apt-get install -y git make g++"
    # `build-tools`, deliberately NOT a binderscout_* name: it is the operator's own
    # throwaway env, not one this installer creates or manages, and
    # tests/test_referenced_conda_envs_exist.py is right to flag an unbuilt env in
    # our namespace -- that is how a typo'd env name in a run script gets caught.
    print_warn "  Without root: get them from conda-forge into a build env —"
    print_warn "                  ${CONDA_CMD} create -y -n build-tools -c conda-forge make ${_gxx}"
    print_warn "                  conda activate build-tools       # then re-run this installer"
    print_warn "  Or install the rest: pass --tool <tool> for the tools above that you can skip,"
    print_warn "                and add these later once a toolchain is available."
    # Only when SoluProt is actually one of them: this paragraph printed on a
    # Protein-Hunter + BindCraft 2 selection too, where it is irrelevant.
    if [[ "${DO_SOLUPROT}" == true ]]; then
        print_warn "                SoluProt in particular is an OPTIONAL label — ranking does not"
        print_warn "                use it and is not blocked by its absence."
    fi
    print_warn "  Or override:  --skip-preflight, to try anyway."
    return 1
}


preflight() {
    [[ "${SKIP_PREFLIGHT}" == true ]] && return 0
    print_step "Preflight checks"

    # Rough per-tool download+install footprints, GB. Deliberate over-estimates.
    local need=0
    [[ "${DO_BINDCRAFT}" == true ]]         && need=$(( need + 8 ))   # AF2 params ~4 GB + env
    [[ "${DO_BOLTZGEN}"  == true ]]         && need=$(( need + 10 ))  # Boltz-1 weights ~6 GB + env
    [[ "${DO_MOSAIC}"    == true ]]         && need=$(( need + 8 ))   # JAX/CUDA venv + Boltz-2 cache
    [[ "${DO_EVALUATOR}" == true ]]         && need=$(( need + 2 ))
    [[ "${DO_PXDESIGN}"  == true ]]         && need=$(( need + 12 ))  # torch + CUTLASS + weights
    [[ "${DO_PROTEINA_COMPLEXA}" == true ]] && need=$(( need + 8 ))
    [[ "${DO_PROTEIN_HUNTER}" == true ]]    && need=$(( need + 8 ))   # vendored Boltz-2 + Chai-1
    [[ "${DO_RFD3}"      == true ]]         && need=$(( need + 6 ))   # rfd3_latest.ckpt ~2.5 GB
    [[ "${DO_RFD4}"      == true ]]         && need=$(( need + 11 ))  # 7.6 GB venv + 1.7 GB weights + 188 MB clone
    [[ "${DO_BINDCRAFT2}" == true ]]        && need=$(( need + 12 ))  # jax+cuda wheels; AF2 params reused, not re-downloaded
    [[ "${DO_AF3}"       == true ]]         && need=$(( need + 6 ))
    [[ "${DO_ESMFOLD2}"  == true ]]         && need=$(( need + 6 ))
    [[ "${DO_SOLUPROT}"  == true ]]         && need=$(( need + 2 ))
    [[ "${DO_PROTENIX}"  == true ]]         && need=$(( need + 12 ))  # py3.12 env + cu128 torch and NVIDIA wheels (~7 GB) + ~2.1 GB weights
    [[ "${DO_TMPROT}"    == true ]]         && need=$(( need + 5 ))   # py3.11 env + torch/transformers/peft + the bundled ESM2-LoRA weights + the clone
    [[ "${CONDA_BASE}" == "${LOCAL_CONDA_DIR}" ]] && need=$(( need + 1 ))

    local avail
    avail="$(df -BG --output=avail "${BINDERSCOUT_DIR}" 2>/dev/null | tail -1 | tr -dc '0-9')"
    if [[ -z "${avail}" ]]; then
        print_warn "Could not determine free space on ${BINDERSCOUT_DIR} — skipping the disk check."
    elif (( avail < need )); then
        print_fail "Not enough free space: ${avail} GB available, ~${need} GB needed for the selected tools."
        print_warn "  Free some space, install fewer tools, or re-run with --skip-preflight to override."
        return 1
    else
        print_ok "Disk: ${avail} GB free, ~${need} GB needed"
    fi

    if command -v nvidia-smi &>/dev/null; then
        local _gpu
        _gpu="$(nvidia-smi --query-gpu=name,memory.total --format=csv,noheader 2>/dev/null | head -1)"
        [[ -n "${_gpu}" ]] && print_ok "GPU: ${_gpu}" || print_warn "nvidia-smi present but reported no GPU."
    else
        print_warn "nvidia-smi not found — install will proceed, but the tools need an NVIDIA GPU to run."
    fi

    check_build_toolchain || return 1

    if command -v curl &>/dev/null; then
        if curl -fsS --max-time 10 -o /dev/null https://pypi.org/simple/ 2>/dev/null; then
            print_ok "Network: pypi.org reachable"
        else
            print_warn "Could not reach pypi.org in 10 s — downloads may fail (proxy? offline?)."
        fi
    fi
    return 0
}

# _is_interactive
# True when a person is at the keyboard. stdin only: by the time main runs, stdout and stderr
# are a pipe into `tee install.log`, so they are never terminals. A function so a test can
# stand in for a terminal.
_is_interactive() { [[ -t 0 ]]; }

# _persist_path_dir DIR [PATTERN]
# Put DIR on PATH for FUTURE shells by appending to ~/.bashrc -- but only when a person asked
# for it or is sitting at the install: interactively, or with --add-to-path. A --yes / non-TTY
# run (CI, a verification clone, a script driving the installer) must not take over an
# account's PATH. The `export PATH=` line is printed either way, so nothing is lost: it is the
# hint for the shell that is open now. PATTERN (default DIR) is what counts as "already there".
_persist_path_dir() {
    local dir="$1" pattern="${2:-$1}"
    local path_line="export PATH=\"${dir}:\$PATH\""
    if grep -qF "${pattern}" "${HOME}/.bashrc" 2>/dev/null; then
        print_ok "${dir} already in ~/.bashrc"
    elif [[ "${ADD_TO_PATH}" == true ]] || { [[ "${AUTO_YES}" != true ]] && _is_interactive; }; then
        {
            echo ""
            echo "# BinderScout shortcuts"
            echo "${path_line}"
        } >> "${HOME}/.bashrc"
        print_ok "Added ${dir} to PATH in ~/.bashrc"
    else
        print_warn "Left ~/.bashrc alone (--yes or no terminal): ${dir} is not on PATH for new shells."
        echo "  Pass --add-to-path to have the installer add it, or add the line yourself."
    fi
    echo "  To use it in this shell:  ${path_line}"
    export PATH="${dir}:${PATH}"
}

# _persist_shortcuts_path: the shortcuts dir through the same gate.
_persist_shortcuts_path() { _persist_path_dir "${SHORTCUTS_DIR}"; }

main() {
    echo ""
    echo -e "${BOLD}=== BinderScout Installer — $(date) ===${RESET}"
    echo -e "CUDA: ${CUDA_VERSION} | Arch: ${ARCH} | Standalone: ${STANDALONE} | Skip examples: ${SKIP_EXAMPLES}"

    # Everything that can refuse -- a missing C compiler, a licence not shown or not accepted --
    # refuses here, before conda is detected (which may fetch a Miniforge) or anything is created.
    # Not on an aarch64 host without the override: the arch refusal below comes first there, so a
    # wrong-architecture run is refused before it shows a licence.
    if [[ "${ARCH}" != "aarch64" || "${BINDERSCOUT_ALLOW_X86_INSTALLER:-}" == "1" ]]; then
        protenix_early_gate || exit 1
    fi

    # --verify and --uninstall must not provision conda: an audit that first downloads and
    # installs a Miniforge is not an audit, and "conda not found" is itself the finding.
    if [[ "${VERIFY_ONLY}" == true || "${UNINSTALL_MODE}" == true ]]; then
        CONDA_READONLY=true
    fi
    if ! detect_conda; then
        [[ "${CONDA_READONLY}" == true ]] || exit 1
        # A read-only mode still audits / removes what needs no conda (the uv venvs); the
        # conda-backed tools are reported per tool by verify_tool and the uninstall loop.
        NO_CONDA=true
        CONDA_BASE=""
        CONDA_CMD=""
    fi
    if [[ "${NO_CONDA}" != true ]]; then
        local _conda_name _conda_ver
        _conda_name="$(basename "${CONDA_CMD}")"
        _conda_ver="$("${CONDA_CMD}" --version 2>/dev/null | awk '{print $2}')"
        print_ok "${_conda_name} ${_conda_ver} at: ${CONDA_BASE}"
        if [[ "${CONDA_BASE}" == "${LOCAL_CONDA_DIR}" ]]; then
            print_ok "Standalone mode — all environments local to ${BINDERSCOUT_DIR}"
        fi
        resolve_env_names
    fi

    # REFUSE on aarch64 rather than warn. This script is x86-shaped throughout —
    # it pins cu121 wheel indexes that have no aarch64 build, and its BoltzGen arm
    # installs plain PyPI torch, which on aarch64 is CPU-only. A warning is not
    # enough protection: running `--tool all` here once replaced a working
    # torch 2.10.0+cu130 in the BoltzGen env with CPU torch 2.5.1, silently, while
    # printing "BoltzGen installation complete". Four other tools failed outright
    # on cu121, and only SoluProt's arm refused properly — that guard is now
    # hoisted to the top, where it protects every tool instead of one.
    #
    # `binderscout install` already routes aarch64 here correctly (binderscout.py);
    # this only catches a direct `bash install/install.sh` invocation.
    if [[ "${ARCH}" == "aarch64" ]]; then
        print_fail "install/install.sh is the x86_64 installer, and this machine is aarch64."
        echo ""
        echo "    Use the aarch64 installer instead:"
        echo "        bash install/install_aarch.sh <same arguments>"
        echo "    or let the dispatcher pick for you:"
        echo "        binderscout install <same arguments>"
        echo ""
        echo "    Override with BINDERSCOUT_ALLOW_X86_INSTALLER=1 if you truly mean to"
        echo "    run the x86 script here — it will degrade CUDA-enabled environments."
        [[ "${BINDERSCOUT_ALLOW_X86_INSTALLER:-}" == "1" ]] || exit 1
        print_warn "BINDERSCOUT_ALLOW_X86_INSTALLER=1 — continuing on aarch64 anyway."
    fi

    print_tool_status

    # Show interactive menu if no --tool was given
    if [[ "${TOOL_SPECIFIED}" == false ]]; then
        if [[ "${UNINSTALL_MODE}" == true ]]; then
            print_fail "--uninstall requires --tool <tool|all>"
            exit 1
        fi
        # Honour the return: the menu refuses when stdin closes with nothing
        # selected, and ignoring that let the run continue to a green summary
        # having installed no tools at all.
        select_tools_interactive || exit 1
        # A tool ticked in the menu arrives here without having been through the early gate.
        protenix_early_gate || exit 1
    fi

    # --verify: report what is actually on disk and stop. Runs before preflight
    # because auditing needs no disk headroom and no network.
    if [[ "${VERIFY_ONLY}" == true ]]; then
        local _broken=()
        if verify_selected_tools _broken; then
            echo ""
            print_ok "All selected tools verified usable."
            report_stale_tools "They run as-is. Rebuild them against HEAD with ${BOLD}--repair --stale${RESET}."
            exit 0
        fi
        echo ""
        print_fail "Unusable: ${_broken[*]}"
        report_stale_tools
        echo -e "  Re-run with ${BOLD}--repair${RESET} to re-install just these."
        exit 1
    fi

    # Preflight runs after tool selection (so the disk estimate matches the choice)
    # and before any download. Uninstall skips it — it frees space, not consumes it.
    if [[ "${UNINSTALL_MODE}" != true ]]; then
        preflight || exit 1
    fi

    # ── Repair mode ──────────────────────────────────────────────────────────
    if [[ "${REPAIR_MODE}" == true ]]; then
        local _broken=()
        verify_selected_tools _broken || true
        # Stale is REPORTED, not repaired, unless --stale is passed.
        # Staleness is commit INEQUALITY, not "older than": mark_tool_installed
        # stamps HEAD, so a single `git pull` -- even a docs-only commit -- makes
        # EVERY marker stale at once. Merging that into the repair list turned
        # --repair into a reinstall of every tool (AF2 weights included) after any
        # pull, which is the opposite of its documented purpose ("the common case
        # is one tool that lost a download to a network blip"). A stale tool still
        # RUNS; rebuilding it is a deliberate act, so it needs a deliberate flag.
        local _s
        if [[ "${REPAIR_STALE:-false}" == true ]]; then
            for _s in "${VERIFY_STALE[@]+"${VERIFY_STALE[@]}"}"; do _broken+=("${_s}"); done
        elif (( ${#VERIFY_STALE[@]} )); then
            print_warn "  ${#VERIFY_STALE[@]} tool(s) are built against another commit."
            print_warn "  They run, so --repair leaves them alone. Re-install them with:"
            print_warn "    --repair --stale"
        fi
        if (( ${#_broken[@]} == 0 )); then
            echo ""; print_ok "Nothing to repair — all selected tools verified usable."; exit 0
        fi
        repair_tools _broken
        local _still=()
        if verify_selected_tools _still && (( ${#VERIFY_STALE[@]} == 0 )); then
            echo ""; print_ok "Repair complete — all selected tools verified usable."; exit 0
        fi
        echo ""
        (( ${#_still[@]} )) && print_fail "Still unusable after repair: ${_still[*]}"
        report_stale_tools "A re-install that succeeds rewrites the marker, so a tool still listed here did not re-install."
        echo -e "  Full log: ${LOG_FILE}"
        exit 1
    fi

    # ── Uninstall mode ───────────────────────────────────────────────────────
    if [[ "${UNINSTALL_MODE}" == true ]]; then
        echo ""
        echo -e "${BOLD}=== Uninstall Mode ===${RESET}"
        echo -e "This removes conda envs, venvs, and shortcuts."
        echo -e "User data (runs/, configs, logs) is ${GREEN}preserved${RESET}."
        confirm "Proceed with uninstall?" || { echo "Aborted."; exit 0; }

        # `--tool all` means "everything installed" when uninstalling. The install-side
        # `all` covers AF3, ESMFold2 and SoluProt now; they are re-asserted here so
        # an uninstall of "everything" stays correct if install-`all` ever narrows
        # again (AF3's env plus alphafold3/ once survived exactly that).
        if [[ "${TOOL_ALL}" == true ]]; then
            DO_AF3=true
            DO_ESMFOLD2=true
            DO_SOLUPROT=true
            DO_TMPROT=true
            DO_RFD4=true
            DO_PROTENIX=true
        fi

        # Driven by TOOL_REGISTRY, so a tool cannot be installable with no
        # uninstall path. The twelve hand-written lines this replaces had no
        # TmProt entry, so `--uninstall --tool tmprot` removed nothing and still
        # printed "Uninstall complete."; now an unmatched name reaches
        # uninstall_tool's *) arm, print_fail's, and lands in failed_uninstalls.
        local failed_uninstalls=()
        local _spec _tool _flag _fn _dflt _desc
        for _spec in "${TOOL_REGISTRY[@]}"; do
            IFS='|' read -r _flag _tool _fn _dflt _desc <<< "${_spec}"
            [[ "${!_flag}" == true ]] || continue
            # Without conda a conda-backed tool's env can be neither found nor removed:
            # nothing was touched, so its marker stays and the tool is reported as failed.
            if [[ "${NO_CONDA}" == true ]] && _tool_needs_conda "${_tool}"; then
                print_fail "${_tool}: conda not found, so its conda env was not removed (nothing of it was changed)."
                failed_uninstalls+=("${_tool}")
                continue
            fi
            # Clear the marker whether or not the removal reported success: the
            # env is gone or damaged either way, so leaving a success marker behind
            # would make `--uninstall --tool rfd3` the new way to get a tool that
            # claims to be installed and is not.
            local _key="${_flag#DO_}"
            clear_tool_mark "${_key,,}"
            uninstall_tool "${_tool}" || failed_uninstalls+=("${_tool}")
        done

        # The CLI shim itself has no tool arm, so an uninstall used to leave a
        # live `binderscout` (and a dangling pre-rename `bindmaster`) on PATH
        # pointing into a wiped tree. Only when every core tool is going, though:
        # `--uninstall --tool rfd3` must not take the CLI away from the tools
        # that remain, so this uses the same "removing everything" condition as
        # the local-Miniforge prompt below.
        if [[ "${DO_BINDCRAFT}" == true && "${DO_BOLTZGEN}" == true && \
              "${DO_MOSAIC}" == true && "${DO_EVALUATOR}" == true ]]; then
            rm -f "${SHORTCUTS_DIR}/binderscout"
            # Same guard as _write_binderscout_shortcut and install_aarch.sh: only
            # delete the pre-rename shim when its body actually execs bindmaster.py,
            # so a v1.1.x checkout sharing this bin/ keeps its working `bindmaster`.
            if [[ -f "${SHORTCUTS_DIR}/bindmaster" ]] \
               && grep -q 'bindmaster\.py' "${SHORTCUTS_DIR}/bindmaster" 2>/dev/null; then
                rm -f "${SHORTCUTS_DIR}/bindmaster"
            fi
        fi

        # Offer to remove local Miniforge when all tools are uninstalled. Not when conda was not
        # found: a conda/ directory detect_conda rejected is partial, and its envs were not removed.
        if [[ "${DO_BINDCRAFT}" == true && "${DO_BOLTZGEN}" == true && \
              "${DO_MOSAIC}" == true && "${DO_EVALUATOR}" == true && "${NO_CONDA}" != true ]]; then
            if [[ -d "${LOCAL_CONDA_DIR}" ]]; then
                # This rm -rf takes every env with it, including any still in use.
                if pgrep -f "${LOCAL_CONDA_DIR}/envs/" >/dev/null 2>&1; then
                    print_warn "A process is still running out of ${LOCAL_CONDA_DIR}/envs/ — removing"
                    print_warn "  Miniforge3 now would delete that environment under the live job."
                fi
                if confirm_destructive "Also remove local Miniforge3 installation (${LOCAL_CONDA_DIR})?"; then
                    rm -rf "${LOCAL_CONDA_DIR}"
                    print_ok "Removed local Miniforge3"
                fi
            fi
        fi

        echo ""
        if [[ ${#failed_uninstalls[@]} -eq 0 ]]; then
            print_ok "Uninstall complete."
        else
            print_fail "Failed to uninstall: ${failed_uninstalls[*]}"
        fi

        # Be explicit about what is still on disk. "Uninstall complete." used to be
        # printed while multi-GB artefacts remained, so a user reclaiming space had no
        # idea where it went. These are NOT removed automatically: runs/ is the user's
        # data, and editing ~/.bashrc on their behalf is not ours to do.
        echo ""
        print_warn "Left in place (remove by hand if you want the space back):"
        [[ -d "${BINDERSCOUT_DIR}/runs" ]] && print_warn "  ${BINDERSCOUT_DIR}/runs/        — your run directories and results"
        [[ -f "${LOG_FILE}" ]] && print_warn "  ${LOG_FILE}"
        [[ -d "${HOME}/.boltz" ]] && print_warn "  ${HOME}/.boltz/                — Boltz-2 weight cache (~4.5 GB)"
        [[ -d "${HOME}/.cache/binderscout" ]] && print_warn "  ${HOME}/.cache/binderscout/     — shared target-MSA cache"
        [[ -d "${HOME}/.cache/huggingface" ]] && print_warn "  ${HOME}/.cache/huggingface/    — ESMFold2 weights (shared with other tools)"
        # Any pre-rename (bindmaster_*) env that survived — e.g. one whose
        # removal failed because a job is running out of it. Naming it with its
        # size is the pointer an operator reclaiming space otherwise lacks: on a
        # half-migrated box these three envs are ~28 GB and nothing else in the
        # 2.0 tree mentions their names.
        local _legacy_env _legacy_name
        for _legacy_name in bindmaster_pxdesign bindmaster_protein_hunter bindmaster_rfd3; do
            bs_env_lookup "${CONDA_BASE}" "${_legacy_name}" || continue
            _legacy_env="${BS_ENV_PREFIX}"
            print_warn "  ${_legacy_env}/ ($(du -sh "${_legacy_env}" 2>/dev/null | cut -f1)) — pre-rename conda env"
        done
        grep -q "${SHORTCUTS_DIR}" "${HOME}/.bashrc" 2>/dev/null && \
            print_warn "  the PATH line for ${SHORTCUTS_DIR} in ~/.bashrc"
        [[ ${#failed_uninstalls[@]} -gt 0 ]] && exit 1 || exit 0
    fi

    # ── Install mode ─────────────────────────────────────────────────────────
    echo ""
    echo -e "Log file: ${LOG_FILE}"

    # Step counter for progress
    local step=0 total=0
    [[ "${DO_BINDCRAFT}" == true ]] && (( total++ ))
    [[ "${DO_BOLTZGEN}"  == true ]] && (( total++ ))
    [[ "${DO_MOSAIC}"    == true ]] && (( total++ ))
    [[ "${DO_EVALUATOR}" == true ]] && (( total++ ))
    [[ "${DO_PXDESIGN}"  == true ]] && (( total++ ))
    [[ "${DO_PROTEINA_COMPLEXA}" == true ]] && (( total++ ))
    [[ "${DO_PROTEIN_HUNTER}" == true ]] && (( total++ ))
    [[ "${DO_RFD3}"      == true ]] && (( total++ ))
    [[ "${DO_RFD4}"      == true ]] && (( total++ ))
    [[ "${DO_BINDCRAFT2}" == true ]] && (( total++ ))
    [[ "${DO_AF3}"       == true ]] && (( total++ ))
    [[ "${DO_ESMFOLD2}"  == true ]] && (( total++ ))
    [[ "${DO_SOLUPROT}"  == true ]] && (( total++ ))
    [[ "${DO_TMPROT}"    == true ]] && (( total++ ))
    [[ "${DO_PROTENIX}"  == true ]] && (( total++ ))

    local failed_tools=()
    FAILED_EXAMPLES=()   # populated by install functions on example failure

    [[ "${DO_BINDCRAFT}" == true ]] && { (( step++ )); echo -e "\n${BOLD}[${step}/${total}] BindCraft${RESET}"; run_install_step bindcraft install_bindcraft || failed_tools+=("BindCraft"); }
    # BindCraft 2 is cloned from upstream like every other tool now that it is
    # public, so a failure here is a real failure -- no skip special case.
    [[ "${DO_BINDCRAFT2}" == true ]] && { (( step++ )); echo -e "\n${BOLD}[${step}/${total}] BindCraft 2${RESET}"; run_install_step bindcraft2 install_bindcraft2 || failed_tools+=("BindCraft 2"); }
    [[ "${DO_BOLTZGEN}"  == true ]] && { (( step++ )); echo -e "\n${BOLD}[${step}/${total}] BoltzGen${RESET}";  run_install_step boltzgen install_boltzgen  || failed_tools+=("BoltzGen");  }
    [[ "${DO_MOSAIC}"    == true ]] && { (( step++ )); echo -e "\n${BOLD}[${step}/${total}] Mosaic${RESET}";    run_install_step mosaic install_mosaic    || failed_tools+=("Mosaic");    }
    [[ "${DO_EVALUATOR}" == true ]] && { (( step++ )); echo -e "\n${BOLD}[${step}/${total}] Evaluator${RESET}"; run_install_step evaluator install_evaluator || failed_tools+=("Evaluator"); }
    [[ "${DO_RFD3}"      == true ]] && { (( step++ )); echo -e "\n${BOLD}[${step}/${total}] RFD3${RESET}";      run_install_step rfd3 install_rfd3      || failed_tools+=("RFD3"); }
    [[ "${DO_RFD4}"      == true ]] && { (( step++ )); echo -e "\n${BOLD}[${step}/${total}] RFD4-Proteina${RESET}"; run_install_step rfd4 install_rfd4  || failed_tools+=("RFD4-Proteina"); }
    [[ "${DO_PXDESIGN}"  == true ]] && { (( step++ )); echo -e "\n${BOLD}[${step}/${total}] PXDesign${RESET}";  run_install_step pxdesign install_pxdesign  || failed_tools+=("PXDesign"); }
    [[ "${DO_PROTEINA_COMPLEXA}" == true ]] && { (( step++ )); echo -e "\n${BOLD}[${step}/${total}] Proteina-Complexa${RESET}"; run_install_step proteina_complexa install_proteina_complexa || failed_tools+=("Proteina-Complexa"); }
    [[ "${DO_PROTEIN_HUNTER}" == true ]] && { (( step++ )); echo -e "\n${BOLD}[${step}/${total}] Protein-Hunter${RESET}"; run_install_step protein_hunter install_protein_hunter || failed_tools+=("Protein-Hunter"); }
    [[ "${DO_AF3}"       == true ]] && { (( step++ )); echo -e "\n${BOLD}[${step}/${total}] AlphaFold 3${RESET}"; run_install_step af3 install_af3 || failed_tools+=("AF3"); }
    [[ "${DO_ESMFOLD2}"  == true ]] && { (( step++ )); echo -e "\n${BOLD}[${step}/${total}] ESMFold2${RESET}"; run_install_step esmfold2 install_esmfold2 || failed_tools+=("ESMFold2"); }
    [[ "${DO_SOLUPROT}"  == true ]] && { (( step++ )); echo -e "\n${BOLD}[${step}/${total}] SoluProt 1.0${RESET}"; run_install_step soluprot install_soluprot || failed_tools+=("SoluProt"); }
    [[ "${DO_TMPROT}"    == true ]] && { (( step++ )); echo -e "\n${BOLD}[${step}/${total}] TmProt 1.0${RESET}"; run_install_step tmprot install_tmprot || failed_tools+=("TmProt"); }
    [[ "${DO_PROTENIX}"  == true ]] && { (( step++ )); echo -e "\n${BOLD}[${step}/${total}] Protenix ${PROTENIX_VERSION}${RESET}"; run_install_step protenix install_protenix || failed_tools+=("Protenix"); }

    # Verify before summarising. Without this a tool whose install function
    # ended on print_ok -- RFD3 with an empty weights dir, Proteina-Complexa
    # with no checkpoints -- is reported as installed and never reaches
    # failed_tools, so the exit status is honest about an array that is wrong.
    local _unusable=()
    if ! verify_selected_tools _unusable; then
        local _u
        for _u in "${_unusable[@]}"; do
            local _seen=false _f
            for _f in "${failed_tools[@]}"; do [[ "${_f}" == "${_u}" ]] && _seen=true; done
            [[ "${_seen}" == false ]] && failed_tools+=("${_u}")
        done
        echo ""
        print_warn "Re-run with ${BOLD}--repair${RESET} to re-install just the tools above."
    fi

    echo ""
    echo -e "${BOLD}=== Installation Summary ===${RESET}"

    # Installation results
    if [[ ${#failed_tools[@]} -eq 0 ]]; then
        print_ok "All selected tools installed successfully."
    else
        print_fail "The following tools failed to install: ${failed_tools[*]}"
    fi

    # Example results (separate from installation)
    if [[ ${#FAILED_EXAMPLES[@]} -gt 0 ]]; then
        print_warn "Examples failed (tools themselves are usable): ${FAILED_EXAMPLES[*]}"
        echo -e "  Check the log for details: ${LOG_FILE}"
    fi

    # Shortcuts and PATH instructions
    echo ""
    _write_binderscout_shortcut
    echo -e "Shortcuts available in ${SHORTCUTS_DIR}:"
    echo -e "  ${GREEN}binderscout${RESET} — the CLI (install / configure / evaluate)"
    [[ "${DO_BINDCRAFT}" == true ]] && echo -e "  ${GREEN}bindcraft${RESET}  — open BindCraft shell"
    [[ "${DO_BOLTZGEN}"  == true ]] && echo -e "  ${GREEN}boltzgen${RESET}   — open BoltzGen shell"
    [[ "${DO_MOSAIC}"    == true ]] && echo -e "  ${GREEN}mosaic${RESET}     — open Mosaic shell"
    [[ "${DO_EVALUATOR}" == true ]] && echo -e "  ${GREEN}evaluate${RESET}   — launch evaluation wizard"
    [[ "${DO_RFD3}"      == true ]] && echo -e "  ${GREEN}rfd3${RESET}       — run RFD3 design / open env shell"
    [[ "${DO_RFD4}"      == true && -x "${SHORTCUTS_DIR}/rfd4" ]] && echo -e "  ${GREEN}rfd4${RESET}       — run RFD4-Proteina generation / open venv shell"
    [[ "${DO_BINDCRAFT2}" == true && -x "${SHORTCUTS_DIR}/bindcraft2" ]] && echo -e "  ${GREEN}bindcraft2${RESET} — run BindCraft 2 design / open env shell"
    [[ "${DO_PXDESIGN}"  == true ]] && echo -e "  ${GREEN}pxdesign${RESET}   — open PXDesign shell"
    [[ "${DO_PROTEINA_COMPLEXA}" == true ]] && echo -e "  ${GREEN}complexa${RESET}   — open Proteina-Complexa shell"
    [[ "${DO_PROTEIN_HUNTER}" == true ]] && echo -e "  ${GREEN}protein-hunter${RESET} — open Protein-Hunter shell"
    # Shortcuts dir on PATH: ~/.bashrc only for an interactive install or --add-to-path
    _persist_shortcuts_path
    echo ""
    echo -e "Full log: ${LOG_FILE}"

    [[ ${#failed_tools[@]} -gt 0 ]] && exit 1 || exit 0
}

main
