#!/bin/bash
# BinderScout Installer — DGX Spark (aarch64) Edition
# Platform: NVIDIA DGX Spark (GB10 Blackwell), aarch64, CUDA 13.0, Ubuntu 24.04
#
# BindCraft, BoltzGen, and Mosaic are cloned from upstream on first install
# (same as x86_64). Pre-cached resources (AF2 weights, ARM64 binaries) are
# read from TOOLS_DIR to avoid redundant downloads.
#
# Usage:
#   bash install/install_aarch.sh [--tool bindcraft|boltzgen|mosaic|evaluator|pxdesign|af3|esmfold2|all] [--tools-dir PATH] [--skip-examples]
#
# --tools-dir: path to pre-cached resources. Defaults to the first of
#              ~/Documents/OLD/{BinderScout,BindMaster}/bindcraft-tools present.

# ─── Constants ────────────────────────────────────────────────────────────────
BINDERSCOUT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SHORTCUTS_DIR="${BINDERSCOUT_DIR}/bin"
LOCAL_CONDA_DIR="${BINDERSCOUT_DIR}/conda"
LOG_FILE="${BINDERSCOUT_DIR}/install_aarch.log"

BINDCRAFT_DIR="${BINDERSCOUT_DIR}/BindCraft"
BOLTZGEN_DIR="${BINDERSCOUT_DIR}/BoltzGen"
MOSAIC_DIR="${BINDERSCOUT_DIR}/Mosaic"
EVALUATOR_DIR="${BINDERSCOUT_DIR}/Evaluator"
FOUNDRY_WEIGHTS_DIR="${BINDERSCOUT_DIR}/weights/foundry"

# RFD4-Proteina. INSTALLABLE here as of 2026-10-29 — opt-in, and newly so.
# This entry previously REFUSED, on the grounds that upstream's
# scripts/setup_venv.sh exits 1 for any non-x86_64 arch and that "the pinned
# wheels (torch 2.14.1+cu130, cu13 ops) have never been built on aarch64".
# The second half of that is false, measured 2026-10-29: every CUDA-13
# dependency publishes a linux_aarch64 wheel --
#   tmol 0.2.0                        manylinux_2_28_aarch64
#   cuequivariance-torch 0.13.0       py3-none-any
#   cuequivariance-ops-cu13 0.13.0    manylinux_2_28_aarch64
#   cuequivariance-ops-torch-cu13     manylinux_2_28_aarch64
# and a dry-run resolve of `.[all-cuda13] --torch-backend cu130` on GB10
# returned the exact pinned set (torch 2.14.1+cu130, tmol 0.2.0,
# tmol-ops-cu13 0.2.0, triton 3.8.0). Upstream's guard is stale, not load-
# bearing, and we never invoke setup_venv.sh anyway -- install_rfd4 builds the
# venv with uv directly, so the guard was never in our path.
#
# Kept OUT of --tool all: validated by a resolve plus an install on one GB10,
# NOT by a design campaign. Promote it only after a real generation run here.
RFD4_DIR="${BINDERSCOUT_DIR}/RFD4-Proteina"
RFD4_REPO="https://github.com/RosettaCommons/RFD4-Proteina.git"
RFD4_COMMIT="aaccdd2ad0720c180468df5f9cf037a713d403e5"
RFD4_WEIGHTS_DIR="${BINDERSCOUT_DIR}/weights/rfd4"
RFD4_HF_REPO="nvidia/RFD4-Proteina"
RFD4_HF_REVISION="a06e2509c7033b010fc43614e9fd840303588502"
RFD4_WEIGHTS_BYTES=1742660596
RFD4_WEIGHTS_SHA256="5b549dd61adb2f6c6b5cb95bda13f40f5e31556b4e6c755edc0ca6f011c68fb0"
# cu130, matching every other torch install on this platform.
RFD4_TORCH_BACKEND="${RFD4_TORCH_BACKEND:-cu130}"
# AlphaFold 3 (DeepMind, Evaluator refolding). NOT a real PyPI package — the
# "alphafold3" PyPI name is an unrelated stub. Installed from the official repo
# (pinned); refold_af3.py resolves run_alphafold.py at ${AF3_DIR}. alphafold3/ gitignored.
AF3_REPO="https://github.com/google-deepmind/alphafold3"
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

PROTEINA_COMPLEXA_REPO="${PROTEINA_COMPLEXA_REPO:-https://github.com/NVIDIA-Digital-Bio/proteina-complexa.git}"
# Was the literal "HEAD", so two installs a week apart got different code while every
# other tool here was pinned. Same commit as install.sh: the one install/patches/pc_*.py
# were written against and verified to re-apply byte-identically.
PROTEINA_COMPLEXA_COMMIT="${PROTEINA_COMPLEXA_COMMIT:-32b71ae1d9a8767414eae3921cf35969430db82f}"
PROTEINA_COMPLEXA_DIR="${BINDERSCOUT_DIR}/Proteina-Complexa"
# atomworks is pinned HERE, next to PROTEINA_COMPLEXA_COMMIT, because upstream's
# env build installs it unpinned and atomworks 3.0.0 (2026-10-05) DELETED
# AtomSelectionStack, which src/proteinfoundation/utils/pdb_utils.py imports at module
# level -- so a fresh install dies at the first generate step. The digit is a ceiling
# below 3.0.0, not the claim: _pin_complexa_atomworks() asserts the SYMBOL.
ATOMWORKS_VERSION="2.2.1"
# dm-haiku is pinned for Proteina-Complexa for the same reason as atomworks: it is pulled in
# unpinned, and from 0.0.14 on haiku declares jax only as an OPTIONAL EXTRA, so a resolver
# happily places a haiku next to a jax it cannot import under and reports success. Only
# running the code catches that, so _pin_complexa_haiku() IMPORTS colabdesign.
# The value differs from install.sh's (0.0.13) because the jax does: this platform's PC venv
# runs jax 0.6.2, and 0.0.15 is the haiku already measured against jax 0.6.x on this
# hardware (the BindCraft env, which pins it beside ColabDesign). It has NOT been measured in
# PC's own venv -- the import assertion is what will say so if it is wrong.
HAIKU_VERSION="0.0.15"

TMPROT_REPO="https://github.com/loschmidt/TmProt.git"
TMPROT_BRANCH="v1.0.1"   # release tag; the former pin was a commit that no longer exists upstream
TMPROT_COMMIT="5f35209034f9cfc8a30d6a5ca1a91224f1b7e4d8"
TMPROT_DIR="${BINDERSCOUT_DIR}/TmProt"

# aarch64: VALIDATED on GB10/sm_121 — jax-cuda13 0.11.1 takes the GPU, biotraj
# (the only source build in the tree) compiles, and a campaign runs to completion
# with the two guard settings run_bindcraft2.sh injects. Out of --tool all for
# throughput, not capability: ~7.4 min/trajectory here vs ~90 s on a GH200.

# Pinned commits for reproducible installs (same as x86_64)
BINDCRAFT_COMMIT="7cd4ace"
# v0.3.2 (31d9d9b, 2026-05-01). Taken for f5d3c46, which fixes `binding` being
# dropped whenever a chain also declares `not_binding` (it was an elif), plus
# range-token validation, a weighted_minimum_rmsd alignment-weight fix and gemmi
# 0.6/0.7 compatibility. Deliberately NOT upstream head: the 153 commits after
# v0.3.2 replace BoltzGen's internal iPTM/PAE ranking with ESMFold2 ipSAE
# (~33 GB more disk, network on first use) and colon-join multi-chain sequences,
# which changes the extractor contract. See docs/upstream_pin_review.md.
BOLTZGEN_COMMIT="31d9d9b"
MOSAIC_COMMIT="82593a8"
# esm2quinox is pinned HERE, next to MOSAIC_COMMIT, because Mosaic asks for
# `esm2quinox>=0.1.0` with no ceiling and 0.2.0 rewrote the private token table that
# mosaic/losses/esm.py indexes: 32 entries keyed "^"/"$"/"#" instead of 33 keyed
# "b"/"e"/"m", against a hardcoded one-hot width of 33. The ESM2 expressibility prior is
# on by default, so a fresh resolve dies with KeyError: 'b' inside the jitted loss, on
# the first optimisation step. _pin_mosaic_esm2quinox() caps it before uv resolves.
ESM2QUINOX_VERSION="0.1.0"
# uv is pinned because it IS the resolver that builds the Mosaic, BindCraft 2 and
# Proteina-Complexa venvs here. Only used when uv is ABSENT; a box that has uv keeps it.
UV_VERSION="0.11.7"

PXDESIGN_REPO="https://github.com/bytedance/PXDesign.git"
# Was the literal "HEAD" -- see PROTEINA_COMPLEXA_COMMIT above.
PXDESIGN_COMMIT="f788441313c84c3074fe9596ac2433f96b15c763"
PXDESIGN_DIR="${BINDERSCOUT_DIR}/PXDesign"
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

ARCH="$(uname -m)"     # expected: aarch64
CUDA_VERSION="13.0"    # DGX Spark GB10 (Blackwell, sm_121)
FOUNDRY_VERSION="0.1.9"   # rc-foundry release pinned for RFD3 (matches install.sh)

# Pre-cached resources (AF2 weights, ARM64 binaries). BOTH spellings are probed,
# new name first: the 2.0 rename renamed this archive directory in the source
# tree, but it lives OUTSIDE the repo and was never renamed on disk, so the new
# spelling alone misses the cache and the installer re-downloads ~3 GB of AF2
# weights that are sitting right there. $TOOLS_DIR from the environment wins, and
# --tools-dir still overrides both.
TOOLS_DIR="${TOOLS_DIR:-}"
if [[ -z "${TOOLS_DIR}" ]]; then
    for _candidate_tools in "${HOME}/Documents/OLD/BinderScout/bindcraft-tools" \
                            "${HOME}/Documents/OLD/BindMaster/bindcraft-tools"; do
        [[ -d "${_candidate_tools}" ]] && { TOOLS_DIR="${_candidate_tools}"; break; }
    done
fi

CONDA_CMD=""          # set by detect_conda: full path to mamba (preferred) or conda

# ─── Colors ───────────────────────────────────────────────────────────────────
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
BOLD='\033[1m'
RESET='\033[0m'

# ─── Defaults ─────────────────────────────────────────────────────────────────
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
DO_BOLTZGEN=false
DO_MOSAIC=false
DO_EVALUATOR=false
DO_PXDESIGN=false
DO_AF3=false            # in --tool all (builds the env only -- the gated weights are NOT bundled or fetched)
DO_BINDCRAFT2=false     # opt-in via --tool bindcraft2 + --bc2-source (see the note above)
DO_PROTEIN_HUNTER=false # opt-in via --tool protein-hunter. PyRosetta comes from the graylab
                        # conda channel -- the same aarch64 build install_bindcraft() already
                        # uses here -- not from the pip wheel, which has no aarch64 build and
                        # whose installer hard-aborts on this architecture. UNVALIDATED on
                        # aarch64 hardware, so it is kept out of --tool all.
DO_RFD3=false           # opt-in via --tool rfd3. Should work (pip-only, no DGL) but is
                        # UNVALIDATED on aarch64 hardware, so it is kept out of --tool all.
DO_RFD4=false           # opt-in (--tool rfd4): installable here since 2026-10-29, not in --tool all.
                        # The flag exists so --verify and --uninstall can still name the
                        # tool, and so the two installers do not drift (tests/
                        # test_installers_do_not_drift.py).
DO_PROTEINA_COMPLEXA=false  # opt-in via --tool proteina-complexa. Deprecated here until
                        # 2026-09-26: the original reason ("no CUDA jaxlib for aarch64") was
                        # disproved, and the real blocker -- jax 0.4.x cannot compile an
                        # AF2-class graph for sm_121 -- is fixed by jax 0.6.2, which BindCraft 1
                        # already uses on this hardware. UNVALIDATED end to end, so not in
                        # --tool all: the throughput question that drove the deprecation
                        # (3300 AF2 calls per replicate) is only answerable by running it.
DO_ESMFOLD2=false       # in --tool all (default refold engine) (lightweight 4th refold engine; no gated weights)
DO_SOLUPROT=false       # in --tool all (sequence-only E. coli solubility screen; source-builds scikit-learn 0.20.4 + USEARCH v12, uses the --no_tmhmm model)
DO_PROTENIX=false        # opt-in (--tool protenix / --second-engine protenix): never in --tool all; needs a C compiler and an accepted licence
DO_TMPROT=false         # in `--tool all`: sequence-only melting-temperature screen. GPL-3.0, so cloned
                        # and installed editable rather than vendored. Advisory only -- it has
                        # no filter mode, because Tm predictors are out of domain on hyperstable
                        # de novo miniproteins.

# The one list, mirroring install.sh's. Every per-tool loop below derives from it,
# in install order.
#
# It arrives here because this file's menu and status table were still the ORIGINAL
# five-place versions -- `local tools=("BindCraft" "BoltzGen" "Mosaic" "Evaluator"
# "PXDesign")` -- long after install.sh grew to fourteen tools. On DGX Spark the
# documented default install (`binderscout install`, no --tool) therefore could not
# select ESMFold2 AT ALL, and ESMFold2 is the DEFAULT refold engine: the resulting
# evaluator had two engines against a 3-engine gate, so every design was ranked last
# and the operator found out at report time, after paying for every refold. Both
# detectors already existed here (verify_tool) and were simply never called.
#
# Format: DO_ flag | display name | install function | menu default | description
#
# The menu defaults are the aarch64 ones, not install.sh's. ESMFold2 is ON because it
# is the DEFAULT refold engine. RFD3 is OFF here although install.sh defaults it ON --
# it is unvalidated on this hardware. AF3 is ON beside ESMFold2 because the report's
# gate wants three engines (its weights are gated by DeepMind, but install_af3 only
# builds the env and prints where to request them). BindCraft 2 OFF (hosting-restricted licence), RFD4-Proteina OFF (install_rfd4
# refuses on this platform), and Proteina-Complexa / Protein-Hunter OFF (installable
# but unvalidated end to end here). Each of those is a deliberate opt-in.
TOOL_REGISTRY=(
    "DO_BINDCRAFT|BindCraft|install_bindcraft|true|Binder design via AlphaFold2 (conda, Python 3.10, jax 0.6.2 for sm_121)"
    "DO_BOLTZGEN|BoltzGen|install_boltzgen|true|Structure generation with Boltz-1 (conda, Python 3.12, cu130 wheels, ~6 GB download)"
    "DO_MOSAIC|Mosaic|install_mosaic|true|JAX-based protein design with Marimo notebooks (uv venv; esmj excluded on aarch64)"
    "DO_EVALUATOR|Evaluator|install_evaluator|true|Evaluate binders: refold, ranked report (requires Mosaic)"
    "DO_PXDESIGN|PXDesign|install_pxdesign|false|Protenix-based de novo binder design (conda, aarch64 post-install patches)"
    "DO_RFD3|RFD3|install_rfd3|false|RFD3 / foundry -- all-atom diffusion (conda); UNVALIDATED on aarch64 hardware"
    "DO_RFD4|RFD4-Proteina|install_rfd4|false|RFD4-Proteina -- flow-matching binder generation (uv venv, cu130; opt-in, newly validated on aarch64; code and weights BSD-3)"
    "DO_PROTEINA_COMPLEXA|Proteina-Complexa|install_proteina_complexa|false|NVIDIA flow matching + test-time compute (uv venv); runs here, throughput UNMEASURED"
    "DO_BINDCRAFT2|BindCraft 2|install_bindcraft2|false|AF2 hallucination rewritten for JAX, no PyRosetta (uv venv; ~7.4 min/trajectory here)"
    "DO_PROTEIN_HUNTER|Protein-Hunter|install_protein_hunter|false|Boltz/Chai hallucination: protein/cyclic/ligand/DNA/RNA binders (conda; PyRosetta from graylab conda)"
    "DO_AF3|AF3|install_af3|true|AlphaFold 3 refold engine -- builds the env; the weights are gated and requested separately (conda)"
    "DO_ESMFOLD2|ESMFold2|install_esmfold2|true|DEFAULT refold engine -- the cross-engine gate needs 3 engines (conda)"
    "DO_PROTENIX|Protenix|install_protenix|false|Protenix v1.x refold engine, opt-in replacement for AF3 as the second engine (conda; Apache-2.0 v1.x, ~2 GB weights, needs a C compiler)"
    "DO_SOLUPROT|SoluProt|install_soluprot|true|Sequence-only E. coli solubility screen, pre-refold (conda, Python 3.7; source-builds USEARCH)"
    "DO_TMPROT|TmProt|install_tmprot|true|Sequence-only melting-temperature screen, advisory only (conda; GPL-3.0, not redistributed)"
)

# ─── Argument Parsing ─────────────────────────────────────────────────────────
while [[ $# -gt 0 ]]; do
    case "$1" in
        --tool)
            TOOL_SPECIFIED=true
            case "${2,,}" in
                all)
                    TOOL_ALL=true
                    # ESMFold2 is the DEFAULT refold engine, so `all` must include it —
                    # otherwise evaluate.sh skips it and consensus_iptm is built from
                    # fewer engines than the cross-engine gate assumes.
                    DO_BINDCRAFT=true; DO_BOLTZGEN=true; DO_MOSAIC=true; DO_EVALUATOR=true; DO_PXDESIGN=true
                    DO_ESMFOLD2=true      # RFD3 is opt-in here: --tool rfd3 (see the note on DO_RFD3)
                    # AF3 too: the report's cross-engine gate defaults to THREE engines, so
                    # without it a default install ranks every design last. install_af3 only
                    # BUILDS the env and prints where to request the gated weights; it does
                    # not fetch them and does not fail without them.
                    DO_AF3=true
                    # SoluProt labels every design with a solubility score that the
                    # report shows beside the refold numbers, so a full install without
                    # it produces a report missing a documented column. (It used to gate
                    # GPU work too; that filter mode was removed 2026-09-28.) On this
                    # platform it also source-builds scikit-learn 0.20.4 and USEARCH
                    # v12, so `all` now requires a C/C++ toolchain.
                    DO_SOLUPROT=true
                    # TmProt is standard too (owner decision 2026-11-22): an advisory Tm
                    # column, never a filter. GPL-3.0, so cloned and installed, never
                    # redistributed. NOT yet run on aarch64 hardware: see CHANGELOG.
                    DO_TMPROT=true ;;
                bindcraft)
                    DO_BINDCRAFT=true ;;
                boltzgen)
                    DO_BOLTZGEN=true ;;
                mosaic)
                    DO_MOSAIC=true ;;
                evaluator)
                    DO_EVALUATOR=true ;;
                pxdesign)
                    DO_PXDESIGN=true ;;
                bindcraft2|bc2)
                    DO_BINDCRAFT2=true ;;
                rfd3|foundry)
                    DO_RFD3=true ;;
                rfd4|rfd4-proteina|rfd4_proteina)
                    # Accepted so that --verify and --uninstall still work for a
                    # tree copied from an x86 box; install_rfd4() then REFUSES.
                    DO_RFD4=true ;;
                protein-hunter|protein_hunter|phunter)
                    DO_PROTEIN_HUNTER=true ;;
                proteina-complexa|proteina_complexa|complexa)
                    # The 2026-07-29 deprecation reason ("no CUDA jaxlib for aarch64") was
                    # disproved on 09-18; the real blocker was that jax 0.4.x cannot compile an
                    # AF2-class graph for sm_121. That is fixed twice over on this hardware now
                    # (BindCraft 1 on jax[cuda12]==0.6.2, BindCraft 2 on jax-cuda13 0.11.1), and
                    # PC's AF2 reward is the same ColabDesign, so it inherits the fix.
                    # Opt-in, NOT in --tool all: unvalidated end to end here.
                    DO_PROTEINA_COMPLEXA=true ;;
                af3|alphafold3|alphafold)
                    DO_AF3=true ;;
                esmfold2|esm|esmfold)
                    DO_ESMFOLD2=true ;;
                soluprot|solu|solubility)
                    DO_SOLUPROT=true ;;
                protenix)
                    DO_PROTENIX=true ;;
                tmprot|tm|thermostability)
                    DO_TMPROT=true ;;
                *)
                    echo -e "${RED}Invalid --tool value: $2. Must be one of: all, bindcraft, bindcraft2, boltzgen, mosaic, evaluator, pxdesign, proteina-complexa, protein-hunter, rfd3, af3, esmfold2, protenix, soluprot, tmprot${RESET}"
                    exit 1
                    ;;
            esac
            shift 2
            ;;
        --tools-dir)
            TOOLS_DIR="$2"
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
Usage: $0 [--tool TOOL] [--tools-dir PATH] [--cuda VERSION] [--skip-examples] [--yes] [--force]
       $0 --uninstall --tool <tool|all> [--yes]

DGX Spark (aarch64) edition. CUDA ${CUDA_VERSION}. Tools are cloned from upstream on first install.

  --tool        Which tool(s) to install (or uninstall). Omit for interactive selection.
                  all                  bindcraft, boltzgen, mosaic, evaluator, pxdesign,
                                       esmfold2 (the default refold engine)
                  bindcraft|boltzgen|mosaic|evaluator|pxdesign
                                       install one tool
                  bindcraft2|bc2       BindCraft 2 — the eighth design tool, and the only
                                       AF2-hallucination designer that runs on this
                                       platform (BindCraft 1 needs PyRosetta and conda
                                       jaxlib, neither of which exists for aarch64).
                                       VALIDATED on GB10/sm_121, but kept out of
                                       --tool all on throughput: ~7.4 min/trajectory
                                       here against ~90 s on a GH200, so run
                                       production campaigns on x86. Not a public
                                       download — pass the copy you were given with
                                       --bc2-source (a .zip, a directory, or a git URL
                                       once upstream opens).
                  protein-hunter       Protein-Hunter — opt-in on aarch64, and NEWLY enabled:
                                       this platform used to refuse it outright, on the
                                       incorrect grounds that PyRosetta has no aarch64 build.
                                       It does — the graylab conda channel ships the same
                                       serialization flavour BindCraft already uses here, and
                                       that is what this installs instead of the pip wheel.
                                       Chai-1 is skipped (the Boltz-2 edition does not use
                                       it). UNVALIDATED on aarch64 hardware, so not in
                                       --tool all. gemmi builds from source: needs a
                                       C/C++ toolchain.
                  rfd3                 RFD3 / foundry — opt-in on aarch64. Pure pip (no DGL),
                                       so it should work, but it is UNVALIDATED on aarch64
                                       hardware and is therefore not in --tool all.
                  rfd4                 RFD4-Proteina — the ninth design tool. Installable
                                       here since 2026-10-29, opt-in, NOT in --tool all.
                                       Upstream's scripts/setup_venv.sh refuses non-x86_64,
                                       but we never call it: the venv is built with uv and
                                       wheels are selected with --torch-backend cu130. Every
                                       CUDA-13 dependency publishes a linux_aarch64 wheel
                                       (tmol, cuequivariance-ops-cu13, -torch-cu13), and a
                                       resolve on GB10 returned the exact pinned set.
                                       Validated by install, NOT by a design campaign.
                  af3                  AlphaFold 3 v3.0.2 refolder — also in --tool
                                       all. The install builds the env only: the gated
                                       AF3 weights are never fetched, you obtain them from
                                       https://github.com/google-deepmind/alphafold3
                                       (evaluate.sh skips AF3 until they are found)
                  esmfold2             ESMFold2 refolder — opt-in only;
                                       lightweight 4th refold engine, no gated weights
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
                  soluprot             SoluProt solubility screen — opt-in. aarch64
                                       enabled: builds scikit-learn 0.20.4 + USEARCH
                                       v12 from source, patches biopython, uses the
                                       --no_tmhmm model (TMHMM/USEARCH x86 binaries
                                       are not used). Needs a C/C++ toolchain.
  --bc2-source  Where BindCraft 2's source is: a .zip, an unpacked directory, or a
                git URL. Equivalent to exporting BINDCRAFT2_SOURCE. Optional —
                defaults to https://github.com/PacesaLab/BindCraft2 at v1.0.4.
  --second-engine NAME
                Install the named second refold engine: protenix. The same as
                --tool NAME; opt-in, never in --tool all, licence shown and accepted
                first. AF3 is installed with --tool af3, not with this flag.
  --tools-dir   Path to pre-cached resources (AF2 weights, ARM64 binaries).
                Default: <repo>/../../OLD/BinderScout/bindcraft-tools
  --cuda        CUDA version (default: 13.0). Only 13.0 has been tested on DGX Spark (GB10).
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
  --force       Let --yes accept the destructive prompts too. Re-clones tool
                repos and re-creates conda envs, DELETING what is there —
                including BindCraft/params/*.npz (~4 GB of AF2 weights).
  --verify      Check what is actually on disk for the selected tools and exit.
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
                verify again. Far cheaper than --force, which rebuilds everything.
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

# ─── CUDA version warning ─────────────────────────────────────────────────────
if [[ "${CUDA_VERSION}" != "13.0" ]]; then
    echo -e "\033[1;33m⚠ CUDA ${CUDA_VERSION} selected — only 13.0 has been tested on DGX Spark (GB10).\033[0m"
    echo -e "\033[1;33m⚠ PyTorch cu130 wheels and JAX CUDA plugin may not work with other CUDA versions.\033[0m"
fi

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
env_exists() {
    bs_env_lookup "${CONDA_BASE}" "$1"
}

# shortcut_conda
# The interpreter the generated shortcuts are built against.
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
#
# Ported from install.sh, which fixed this and pinned it with
# tests/test_installer_tool_registry.py; that test only ever looked at install.sh,
# so this file kept emitting all five shortcuts against ${CONDA_CMD}.
shortcut_conda() {
    local sibling
    sibling="$(dirname "${CONDA_CMD}")/conda"
    if [[ -x "${sibling}" ]]; then printf '%s' "${sibling}"; else printf '%s' "${CONDA_CMD}"; fi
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

# ─── Platform Checks ──────────────────────────────────────────────────────────

check_arch() {
    if [[ "${ARCH}" != "aarch64" ]]; then
        print_warn "Expected aarch64 (DGX Spark) but detected: ${ARCH}"
        confirm "Continue anyway? ARM64 binaries and settings may not match." || exit 1
    else
        print_ok "Architecture: ${ARCH} — DGX Spark compatible"
    fi
}

check_tools_dir() {
    if [[ -n "${TOOLS_DIR}" && -d "${TOOLS_DIR}" ]]; then
        print_ok "Pre-cached tools directory: ${TOOLS_DIR}"
    else
        print_warn "Pre-cached tools directory not found: '${TOOLS_DIR}'"
        print_warn "  AF2 weights will be downloaded from Google (~3 GB)."
        print_warn "  Specify --tools-dir to use local cache."
        TOOLS_DIR=""
    fi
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

# print_tool_status
# Shows installed/not-installed for each tool.
print_tool_status() {
    echo ""
    echo -e "${BOLD}=== Installed Tools ===${RESET}"
    # Driven by TOOL_REGISTRY, and reporting USABLE rather than merely present.
    # The old version here hardcoded FIVE names (BindCraft, BoltzGen, Mosaic,
    # Evaluator, PXDesign), so nine of fourteen tools never appeared under a
    # heading that claims to list installed tools -- including ESMFold2, the
    # default refold engine. verify_tool() already existed in this file and was
    # simply never called from here.
    local spec tool flag
    for spec in "${TOOL_REGISTRY[@]}"; do
        IFS='|' read -r flag tool _fn _dflt _desc <<< "${spec}"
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
    # Driven entirely by TOOL_REGISTRY, as install.sh's menu already is. This used
    # to be the ORIGINAL five-place version -- the sel_* scalars, three parallel
    # arrays, a literal `for i in 0 1 2 3 4`, one case arm per tool, the
    # select-all and select-none lines, the empty-selection guard, the DO_*
    # handoff and a block of `[[ "$DO_X" == true ]] && echo` lines that
    # advertised AF3, RFD3, Proteina-Complexa, ESMFold2, SoluProt and TmProt
    # although this code path could never set any of their flags. So nine tools
    # were unselectable, and the damaging one was ESMFold2, the DEFAULT refold
    # engine: a menu-driven install on DGX Spark produced an evaluator with two
    # engines against its own default three-engine gate, which ranks every
    # design last and says so only at report time.
    local -a m_flag=() m_name=() m_desc=() m_sel=() m_state=()
    local spec flag name dflt desc
    for spec in "${TOOL_REGISTRY[@]}"; do
        IFS='|' read -r flag name _fn dflt desc <<< "${spec}"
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

    local choice j any stdin_closed=false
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
                stdin_closed=true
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

    # With stdin closed, confirm() reads EOF and returns 1 -- so the branch above
    # announced "proceeding with the tools selected above" and the installer then
    # printed "Aborted." and exited 0, having installed nothing. A zero exit over
    # no work is the failure mode this release exists to remove, and the EOF branch
    # was added for exactly this path. The selection above IS the confirmation here.
    if [[ "${stdin_closed}" == true ]]; then
        print_warn "stdin closed -- taking the selection above as confirmed."
    else
        confirm "Proceed with installation?" || { echo "Aborted."; exit 0; }
    fi

    # Explicit, and load-bearing. Without it the function's exit status is that
    # of the last `[[ ... ]] && echo`, which is 1 whenever the LAST tool in the
    # registry is unselected. The old
    # menu had the same shape and it never mattered, because nobody checked the
    # return. Adding `select_tools_interactive || exit 1` at the call site (to
    # honour the EOF refusal above) would otherwise turn that latent quirk into
    # "the interactive installer always exits 1 and installs nothing".
    return 0
}

# ─── BindCraft helpers ────────────────────────────────────────────────────────

# Rewrite Colab-style /content/... paths in settings_target/*.json files.
_fix_target_settings() {
    local settings_dir="${BINDCRAFT_DIR}/settings_target"
    [[ -d "${settings_dir}" ]] || return 0
    local count=0
    for f in "${settings_dir}"/*.json; do
        [[ -f "$f" ]] || continue
        sed -i "s|/content/drive/My Drive/BindCraft/|${BINDCRAFT_DIR}/output/|g" "$f"
        sed -i "s|/content/bindcraft/|${BINDCRAFT_DIR}/|g" "$f"
        (( count++ ))
    done
    print_ok "Patched Colab paths in ${count} target settings file(s)"
    local pdl1="${settings_dir}/PDL1.json"
    if [[ -f "${pdl1}" ]]; then
        sed -i 's|"number_of_final_designs":.*|"number_of_final_designs": 1|' "${pdl1}"
        sed -i 's|"lengths":.*|"lengths": [65, 100],|' "${pdl1}"
        print_ok "PDL1 example: number_of_final_designs=1, max binder length=100"
    fi
}

# Copy pre-built ARM64 binaries into BindCraft/functions/.
# Priority: 1) bundled tools/aarch64/  2) TOOLS_DIR  3) system dssp as fallback
_install_bindcraft_binaries_aarch64() {
    local funcs_dir="${BINDCRAFT_DIR}/functions"
    mkdir -p "${funcs_dir}"

    local bundled_dir="${BINDERSCOUT_DIR}/tools/aarch64"

    # ── DAlphaBall ──────────────────────────────────────────────────────────
    local dab_src=""
    if [[ -f "${bundled_dir}/DAlphaBall.gcc" ]]; then
        dab_src="${bundled_dir}/DAlphaBall.gcc"
    elif [[ -n "${TOOLS_DIR}" && -f "${TOOLS_DIR}/DAlphaBall/src/DAlphaBall.gcc" ]]; then
        dab_src="${TOOLS_DIR}/DAlphaBall/src/DAlphaBall.gcc"
    fi

    if [[ -n "${dab_src}" ]]; then
        cp "${dab_src}" "${funcs_dir}/DAlphaBall.gcc" && chmod +x "${funcs_dir}/DAlphaBall.gcc"
        print_ok "Installed ARM64 DAlphaBall.gcc"
    else
        print_warn "DAlphaBall.gcc not found — surface scoring will be disabled in BindCraft"
    fi

    # ── dssp / mkdssp ────────────────────────────────────────────────────────
    local dssp_src=""
    if [[ -f "${bundled_dir}/dssp" ]]; then
        dssp_src="${bundled_dir}/dssp"
    elif [[ -n "${TOOLS_DIR}" && -f "${TOOLS_DIR}/dssp-2.3.0/mkdssp" ]]; then
        dssp_src="${TOOLS_DIR}/dssp-2.3.0/mkdssp"
    fi

    if [[ -n "${dssp_src}" ]]; then
        cp "${dssp_src}" "${funcs_dir}/dssp" && chmod +x "${funcs_dir}/dssp"
        print_ok "Installed ARM64 dssp"
    else
        _link_system_dssp "${funcs_dir}"
    fi
}

_link_system_dssp() {
    local funcs_dir="$1"
    if command -v mkdssp &>/dev/null; then
        ln -sf "$(command -v mkdssp)" "${funcs_dir}/dssp"
        print_ok "Linked system mkdssp → ${funcs_dir}/dssp"
    elif command -v dssp &>/dev/null; then
        ln -sf "$(command -v dssp)" "${funcs_dir}/dssp"
        print_ok "Linked system dssp → ${funcs_dir}/dssp"
    else
        print_warn "dssp/mkdssp not found — install via: sudo apt install dssp"
    fi
}

# Install AF2 weights: copy from TOOLS_DIR cache, or download as fallback.
_install_af2_params() {
    local params_dir="${BINDCRAFT_DIR}/params"
    mkdir -p "${params_dir}"

    if [[ -f "${params_dir}/params_model_5_ptm.npz" ]]; then
        print_ok "AF2 weights already present in ${params_dir}"; return 0
    fi

    if [[ -n "${TOOLS_DIR}" ]]; then
        # Layout: af2_params/params/*.npz
        local src="${TOOLS_DIR}/af2_params/params"
        if [[ -d "${src}" ]] && ls "${src}"/*.npz &>/dev/null; then
            print_step "Copying AF2 weights from pre-cached tools (no download)"
            run_logged "Copying AF2 weights" cp -r "${src}/." "${params_dir}/" \
                || { print_fail "Failed to copy AF2 weights"; return 1; }
            [[ -f "${params_dir}/params_model_5_ptm.npz" ]] \
                || { print_fail "AF2 weight copy incomplete"; return 1; }
            print_ok "AF2 weights installed from local cache"; return 0
        fi

        # Flat layout: af2_params/*.npz
        local src_flat="${TOOLS_DIR}/af2_params"
        if [[ -d "${src_flat}" ]] && ls "${src_flat}"/*.npz &>/dev/null; then
            run_logged "Copying AF2 weights (flat)" \
                bash -c "cp '${src_flat}'/*.npz '${params_dir}/'" \
                || { print_fail "Failed to copy AF2 weights"; return 1; }
            print_ok "AF2 weights installed from local cache"; return 0
        fi

        print_warn "AF2 weights not found in tools dir — will download"
    fi

    # Fallback: download (~3 GB)
    print_warn "Downloading AF2 weights from Google (~3 GB) — takes several minutes"
    local params_file="${params_dir}/alphafold_params_2022-12-06.tar"
    run_logged --retries 3 "Downloading AF2 weights" \
        wget -q -O "${params_file}" \
        "https://storage.googleapis.com/alphafold/alphafold_params_2022-12-06.tar" \
        || { print_fail "Failed to download AF2 weights"; return 1; }
    [[ -s "${params_file}" ]] || { print_fail "Downloaded file is empty"; return 1; }
    tar tf "${params_file}" >/dev/null 2>&1 || { print_fail "Corrupt download"; return 1; }
    tar -xf "${params_file}" -C "${params_dir}" \
        || { print_fail "Failed to extract AF2 weights"; return 1; }
    [[ -f "${params_dir}/params_model_5_ptm.npz" ]] \
        || { print_fail "Extraction incomplete"; return 1; }
    rm -f "${params_file}"
    print_ok "AF2 weights downloaded and extracted"
}

# Patch dssp_path, dalphaball_path, and af_params_dir in every advanced settings JSON.
# BindCraft ships these as empty strings; they must point to the actual binaries/params.
_fix_advanced_settings() {
    local advanced_dir="${BINDCRAFT_DIR}/settings_advanced"
    [[ -d "${advanced_dir}" ]] || return 0

    local dssp_bin="${BINDCRAFT_DIR}/functions/dssp"
    local dab_bin="${BINDCRAFT_DIR}/functions/DAlphaBall.gcc"
    local params_dir="${BINDCRAFT_DIR}/params"

    local count=0
    for f in "${advanced_dir}"/*.json; do
        [[ -f "$f" ]] || continue
        # Only write paths for binaries that actually exist
        if [[ -f "${dssp_bin}" ]]; then
            sed -i "s|\"dssp_path\": \"\"|\"dssp_path\": \"${dssp_bin}\"|g" "$f"
        fi
        if [[ -f "${dab_bin}" ]]; then
            sed -i "s|\"dalphaball_path\": \"\"|\"dalphaball_path\": \"${dab_bin}\"|g" "$f"
        fi
        (( count++ ))
    done
    print_ok "Patched dssp_path and dalphaball_path in ${count} advanced settings file(s)"
}

# ─── BindCraft ────────────────────────────────────────────────────────────────

# Migrate BindCraft's single set_interface() call site for PyRosetta >= 2026.29,
# which requires a DockingPartners object instead of a plain string. Same body as
# install.sh's copy; idempotent, and safe on an already-patched clone.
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

install_bindcraft() {
    print_step "Installing BindCraft (aarch64 / CUDA ${CUDA_VERSION})"
    ensure_conda_in_path
    # Ensure our conda is found first by BindCraft's own installer
    export PATH="${CONDA_BASE}/bin:${PATH}"

    # Clone if missing (matches x86_64 installer behavior)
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

    _fix_target_settings
    # Migrate the one call site whose API PyRosetta 2026.29 changed. Unlike x86 we
    # do NOT pin the version: PyRosetta comes from the graylab CONDA channel here
    # (install.sh pip-installs it from a find-links index), and that channel does
    # not publish the same version strings, so a pin copied across would simply fail
    # to solve. The patch is the portable half and it is what repairs the failure --
    # which matters because verify_tool()'s BindCraft arm tells the operator to
    # "re-run the installer", and before this there was nothing here to re-run.
    _patch_bindcraft_pyrosetta || return 1
    _install_bindcraft_binaries_aarch64
    _install_af2_params || return 1
    _fix_advanced_settings

    # PyRosetta's pr.init() passes paths through shlex.split() then into
    # Rosetta's C++ option parser, which chokes on spaces even when the token
    # is correctly quoted. Work around by creating space-free symlinks.
    if [[ "${BINDCRAFT_DIR}" == *" "* ]]; then
        # mktemp -d, not a fixed /tmp name: that path is shared by every user of the host.
        local _link_dir
        _link_dir="$(mktemp -d "${TMPDIR:-/tmp}/binderscout_bindcraft_bin.XXXXXXXX")" \
            || { print_fail "Could not create a temporary directory for the PyRosetta symlinks"; return 1; }
        local _dab="${BINDCRAFT_DIR}/functions/DAlphaBall.gcc"
        local _dssp="${BINDCRAFT_DIR}/functions/dssp"
        [[ -f "${_dab}" ]]  && ln -sf "${_dab}"  "${_link_dir}/DAlphaBall.gcc"
        [[ -f "${_dssp}" ]] && ln -sf "${_dssp}" "${_link_dir}/dssp"
        # Re-patch settings JSONs to use space-free symlink paths
        local _adv="${BINDCRAFT_DIR}/settings_advanced"
        if [[ -d "${_adv}" ]]; then
            for f in "${_adv}"/*.json; do
                [[ -f "$f" ]] || continue
                # a settings file patched by an earlier run points at that run's link dir
                sed -i -E "s#[^\"]*binderscout_bindcraft_bin[^\"/]*/(DAlphaBall.gcc|dssp)#${_link_dir}/\1#g" "$f"
                sed -i "s|${BINDCRAFT_DIR}/functions/DAlphaBall.gcc|${_link_dir}/DAlphaBall.gcc|g" "$f"
                sed -i "s|${BINDCRAFT_DIR}/functions/dssp|${_link_dir}/dssp|g" "$f"
            done
        fi
        print_ok "Created space-free symlinks in ${_link_dir} (PyRosetta workaround)"
    fi

    if env_exists BindCraft; then
        print_warn "Conda environment 'BindCraft' already exists."
        if confirm_destructive "Remove and recreate the BindCraft conda environment?"; then
            run_logged "Removing BindCraft conda env" \
                "${CONDA_CMD}" env remove -n BindCraft -y || return 1
        else
            print_warn "Keeping existing env — skipping package installation."
            # Still refresh the shortcut. It is generated (it carries the GB10
            # guard) and lives in a gitignored bin/, so this early return was the
            # one path by which re-running the installer could NOT repair a
            # wrapper -- exactly the repair an operator runs it for.
            _write_bindcraft_shortcut
            _bindcraft_smoke_test; return $?
        fi
    fi

    print_step "Creating BindCraft conda env (Python 3.10)"
    run_logged "Creating BindCraft conda env" \
        "${CONDA_CMD}" create --name BindCraft python=3.10 -y \
        || { print_fail "Failed to create BindCraft conda env"; return 1; }

    # ── Step 1: conda packages ────────────────────────────────────────────────
    # On aarch64, jaxlib CUDA conda packages don't exist — install only the
    # non-CUDA conda packages here. JAX + CUDA come from PyPI in step 2.
    # PyRosetta is available for aarch64 via the graylab conda channel.
    print_step "Installing conda packages (PyRosetta + scientific libs)"
    print_warn "This takes 20–40 min — follow progress with:  tail -f ${LOG_FILE}"
    run_logged "Installing BindCraft conda packages" \
        "${CONDA_CMD}" install -n BindCraft \
            pip biopython matplotlib scipy seaborn pandas \
            dm-tree einops absl-py tqdm \
            pyrosetta \
            -c conda-forge \
            --channel https://conda.graylab.jhu.edu \
            -y \
        || { print_fail "Failed to install BindCraft conda packages"; return 1; }

    # ── Step 2: JAX with CUDA 12 plugins (PyPI — aarch64 wheels exist here) ──
    # jax-cuda12-plugin does NOT pull in cuDNN or the full CUDA runtime.
    # nvidia-cudnn-cu12 needs libcudart.so.12 + friends at dlopen time, so we
    # install the complete set of nvidia-cu12 runtime packages explicitly.
    # Pinned to 0.6.2, and the version is load-bearing on GB10 (sm_121).
    # jaxlib 0.4.34's bundled LLVM knows sm_20..sm_90a only.  Asked for sm_121 it
    # falls back to a subtarget with no bf16, and ColabDesign runs AF2 in bf16 by
    # default (colabdesign/af/model.py: use_bfloat16=True) -- so every AF2 graph
    # dies at compile time with:
    #     Unsupported conversion from bf16 to f16
    #     LLVM ERROR: Unsupported rounding mode for conversion.
    # 0.5.3 is NOT enough: it tops out at sm_120.  0.6.2 is the first jaxlib that
    # knows sm_121/sm_121a AND still ships a cp310 wheel (so the py3.10 env, and
    # its aarch64 conda PyRosetta, are unchanged).  It also still exposes the
    # deprecated jax.lib.xla_bridge.get_backend that ColabDesign's clear_mem()
    # calls, so ColabDesign needs no patch.
    # Measured on a GB10, 120aa target + 40aa binder, AF2 fwd+bwd:
    #   0.4.34 + bf16 disabled : 5.40 s/iter   (the only way to make 0.4.34 run)
    #   0.6.2  + bf16 enabled  : 2.39 s/iter   (2.3x faster, and half the memory)
    print_step "Installing JAX 0.6.2 with CUDA 12 plugins (PyPI)"
    run_logged "Installing JAX + CUDA 12 plugins" \
        "${CONDA_CMD}" run -n BindCraft \
        pip install \
            "numpy<2.0.0" \
            "jax[cuda12]==0.6.2" \
            "nvidia-cudnn-cu12" \
            "nvidia-cuda-runtime-cu12" \
            "nvidia-cublas-cu12" \
            "nvidia-cusolver-cu12" \
            "nvidia-cusparse-cu12" \
            "nvidia-cufft-cu12" \
            "nvidia-cuda-nvrtc-cu12" \
            "nvidia-nvjitlink-cu12" \
        || { print_fail "Failed to install JAX"; return 1; }

    # ── Step 3: ColabDesign and BindCraft Python dependencies ─────────────────
    print_step "Installing ColabDesign and dependencies"
    run_logged "Installing ColabDesign" \
        "${CONDA_CMD}" run -n BindCraft \
        pip install \
            "colabdesign @ git+https://github.com/sokrypton/ColabDesign.git" \
            "chex==0.1.90" \
            "dm-haiku==0.0.15" \
            "optax==0.2.5" \
            "ml-collections==1.1.0" \
            "immutabledict" \
            "joblib" \
            "py3dmol" \
            "fsspec" \
            "pdbfixer" \
        || { print_fail "Failed to install ColabDesign"; return 1; }

    run_logged "Cleaning conda cache" "${CONDA_CMD}" clean -a -y

    _bindcraft_smoke_test || return 1

    if [[ "${SKIP_EXAMPLES}" == false ]]; then
        print_step "BindCraft example run (PDL1)"
        if confirm "Run the BindCraft PDL1 example?"; then
            (
                cd "${BINDCRAFT_DIR}" || exit 1
                XLA_PYTHON_CLIENT_PREALLOCATE=false \
                "${CONDA_CMD}" run -n BindCraft \
                    python -u ./bindcraft.py \
                    --settings './settings_target/PDL1.json' \
                    --filters './settings_filters/default_filters.json' \
                    --advanced './settings_advanced/default_4stage_multimer.json'
            ) && print_ok "BindCraft example completed" \
              || { print_fail "BindCraft example failed — installation is still OK"; FAILED_EXAMPLES+=("BindCraft"); }
        else
            print_warn "Skipped BindCraft example."
        fi
    fi

    _write_bindcraft_shortcut
    print_ok "Shortcut installed at ${SHORTCUTS_DIR}/bindcraft"
    print_ok "BindCraft installation complete"
}

_bindcraft_smoke_test() {
    smoke_test "colabdesign import" \
        "${CONDA_CMD}" run -n BindCraft \
        python -c "from colabdesign import mk_af_model; print('OK')" \
        || return 1
    # PREALLOCATE=false is load-bearing on GB10: the GPU pool IS system RAM, and jax's default reserves 75%
    # of it (~91 GiB) at import, so a 2x2 matmul prints its result and then exits non-zero when the kernel
    # kills it (the same failure the Proteina-Complexa smoke test below documents). Seen 2026-12-07 on a
    # clean `--tool all` install: correct output, "Smoke test FAILED".
    XLA_PYTHON_CLIENT_PREALLOCATE=false smoke_test "JAX GPU matmul" \
        "${CONDA_CMD}" run -n BindCraft \
        python -c "import jax.numpy as jnp; print(jnp.dot(jnp.ones((2,2)), jnp.ones((2,2))))"
}

_write_bindcraft_shortcut() {
    mkdir -p "${SHORTCUTS_DIR}"
    {
        echo "#!/bin/bash"
        echo "# BindCraft shortcut — activates the BindCraft conda environment"
        echo "# and opens an interactive shell in the BindCraft directory."
        echo ""
        echo "BINDCRAFT_DIR=\"${BINDCRAFT_DIR}\""
        echo "CONDA_BASE=\"${CONDA_BASE}\""
        echo "BINDERSCOUT_DIR=\"${BINDERSCOUT_DIR}\""
    } > "${SHORTCUTS_DIR}/bindcraft"
    cat >> "${SHORTCUTS_DIR}/bindcraft" << 'EOF'

source "${CONDA_BASE}/etc/profile.d/conda.sh"
conda activate BindCraft
cd "${BINDCRAFT_DIR}"

echo "BindCraft environment activated."
echo "Working directory: ${BINDCRAFT_DIR}"
echo "To run BindCraft:"
echo "  XLA_PYTHON_CLIENT_PREALLOCATE=false python -u ./bindcraft.py \\"
echo "    --settings './settings_target/<target>.json' \\"
echo "    --filters './settings_filters/default_filters.json' \\"
echo "    --advanced './settings_advanced/default_4stage_multimer.json'"
echo ""


# GB10 (DGX Spark): the GPU pool IS system RAM, so a framework's default
# "fraction of device memory" is a fraction of the whole machine. This wrapper
# opens an interactive shell, so it exports the ceilings with gb10_apply rather
# than wrapping a command in gpurun -- see tools/gb10-env.sh's header for why
# the two shapes differ. GENERATED: bin/ is gitignored, so a hand-applied guard
# lives on one disk and any reinstall silently reverts it.
if [[ -r "${BINDERSCOUT_DIR}/tools/gb10-env.sh" ]]; then
    # shellcheck disable=SC1091
    source "${BINDERSCOUT_DIR}/tools/gb10-env.sh"
    gb10_apply bindcraft
fi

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
    print_step "Installing BoltzGen (aarch64)"
    ensure_conda_in_path

    # Clone if missing (matches x86_64 installer behavior)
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

    if env_exists BoltzGen; then
        print_warn "Conda environment 'BoltzGen' already exists."
        if confirm_destructive "Remove and recreate the BoltzGen conda environment?"; then
            run_logged "Removing BoltzGen conda env" \
                "${CONDA_CMD}" env remove -n BoltzGen -y || return 1
        else
            print_warn "Keeping existing BoltzGen env."
        fi
    fi
    if ! env_exists BoltzGen; then
        run_logged "Creating BoltzGen conda env (Python 3.12)" \
            "${CONDA_CMD}" create -n BoltzGen python=3.12 -y \
            || { print_fail "Failed to create BoltzGen conda env"; return 1; }
    fi

    run_logged "Installing gcc into BoltzGen env (Triton dependency)" \
        "${CONDA_CMD}" install -n BoltzGen -c conda-forge gcc -y \
        || { print_fail "Failed to install gcc"; return 1; }

    # On aarch64 / DGX Spark (GB10), PyPI's default torch is CPU-only.
    # Use the cu130 wheel index (CUDA 13.0, Blackwell sm_121).
    # Note: PyTorch emits a UserWarning about cuda capability 12.1 (GB10) not
    # being in the native arch list — this is harmless. The cu130 build ships
    # compute_120 PTX which JIT-compiles to sm_121 at runtime.
    run_logged "Installing PyTorch (aarch64, CUDA 13.0)" \
        "${CONDA_CMD}" run -n BoltzGen \
        pip install "torch==2.10.0+cu130" --index-url https://download.pytorch.org/whl/cu130 \
        || { print_fail "Failed to install PyTorch"; return 1; }

    # On aarch64, gemmi==0.6.5 has no binary wheel and fails to build from source.
    # gemmi 0.7.4 ships manylinux_2_28_aarch64 wheels — relax the pin (idempotent).
    local boltzgen_toml="${BOLTZGEN_DIR}/pyproject.toml"
    if grep -q '"gemmi==0.6.5"' "${boltzgen_toml}"; then
        sed -i 's/"gemmi==0.6.5"/"gemmi>=0.6.5"/' "${boltzgen_toml}"
        print_ok "BoltzGen pyproject.toml: relaxed gemmi pin to >=0.6.5 (aarch64 binary wheel)"
    fi

    run_logged "Installing BoltzGen package" \
        "${CONDA_CMD}" run -n BoltzGen \
        pip install -e "${BOLTZGEN_DIR}" \
        || { print_fail "Failed to install BoltzGen package"; return 1; }

    # BoltzGen pulls cuequivariance-ops-cu12 which needs libnvrtc.so.12, but the
    # cu130 PyTorch ships CUDA 13 runtime only. Swap to the cu13 builds (same API).
    run_logged "Swapping cuequivariance-ops to cu13 (matching CUDA 13 runtime)" \
        "${CONDA_CMD}" run -n BoltzGen \
        pip install cuequivariance-ops-cu13 cuequivariance-ops-torch-cu13 --force-reinstall --no-deps \
        || print_warn "cuequivariance cu13 swap failed — kernels may fall back to Python"

    # PyTorch DataLoader with num_workers>=1 deadlocks on aarch64/DGX Spark
    # (futex_wait_queue in worker process). Setting the CLI default to 0 forces
    # single-process data loading, which completes design in ~24 s per structure.
    local _bg_cli="${BOLTZGEN_DIR}/src/boltzgen/cli/boltzgen.py"
    if [[ -f "${_bg_cli}" ]]; then
        sed -i '/"--num_workers"/,/default=/{s/default=1,/default=0,/}' "${_bg_cli}" \
            && print_ok "Patched boltzgen CLI: num_workers default 1 → 0 (aarch64 deadlock fix)" \
            || print_warn "Could not patch num_workers default"
    fi

    smoke_test "boltzgen --help" \
        "${CONDA_CMD}" run -n BoltzGen boltzgen --help || return 1
    smoke_test "PyTorch GPU matmul" \
        "${CONDA_CMD}" run -n BoltzGen \
        python -c "import torch; x=torch.randn(2,2,device='cuda'); print(x@x.T)" \
        || return 1

    if [[ "${SKIP_EXAMPLES}" == false ]]; then
        print_step "BoltzGen example run"
        print_warn "First run downloads ~6 GB of model weights."
        if confirm "Run the BoltzGen example (2 designs of 1g13)?"; then
            (
                cd "${BOLTZGEN_DIR}" || exit 1
                "${CONDA_CMD}" run -n BoltzGen \
                    boltzgen run example/vanilla_protein/1g13prot.yaml \
                    --output output/test_run \
                    --protocol protein-anything \
                    --num_designs 2
            ) && print_ok "BoltzGen example completed" \
              || { print_fail "BoltzGen example failed — installation is still OK"; FAILED_EXAMPLES+=("BoltzGen"); }
        else
            print_warn "Skipped BoltzGen example."
        fi
    fi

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
        echo "BINDERSCOUT_DIR=\"${BINDERSCOUT_DIR}\""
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


# GB10 (DGX Spark): the GPU pool IS system RAM, so a framework's default
# "fraction of device memory" is a fraction of the whole machine. This wrapper
# opens an interactive shell, so it exports the ceilings with gb10_apply rather
# than wrapping a command in gpurun -- see tools/gb10-env.sh's header for why
# the two shapes differ. GENERATED: bin/ is gitignored, so a hand-applied guard
# lives on one disk and any reinstall silently reverts it.
if [[ -r "${BINDERSCOUT_DIR}/tools/gb10-env.sh" ]]; then
    # shellcheck disable=SC1091
    source "${BINDERSCOUT_DIR}/tools/gb10-env.sh"
    gb10_apply boltzgen
fi

exec bash
EOF
    chmod +x "${SHORTCUTS_DIR}/boltzgen"
}

# ─── Mosaic ───────────────────────────────────────────────────────────────────

# Patch Mosaic/pyproject.toml for aarch64:
#   esmj has no aarch64 wheel — add the platform_machine exclusion.
# Safe to call on an already-patched file (idempotent).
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

_patch_mosaic_pyproject() {
    local toml="${MOSAIC_DIR}/pyproject.toml"
    [[ -f "${toml}" ]] || { print_warn "pyproject.toml not found at ${toml}"; return 0; }

    if grep -q '"esmj"' "${toml}" && ! grep -q 'platform_machine' "${toml}"; then
        sed -i 's|"esmj",|"esmj; platform_machine != '"'"'aarch64'"'"'",|' "${toml}"
        print_ok "Patched esmj: excluded on aarch64"
    else
        print_ok "Mosaic pyproject.toml: esmj already has aarch64 exclusion"
    fi

    # Mosaic 82593a8 pins required-environments to x86_64, which breaks uv
    # resolution on aarch64. Strip it so uv resolves for this platform.
    # UNTESTED on DGX Spark — verify uv sync resolves after this.
    if grep -q 'required-environments' "${toml}"; then
        sed -i '/required-environments = /d' "${toml}"
        print_ok "Removed required-environments x86_64 pin (aarch64 resolution)"
    fi
}

install_mosaic() {
    print_step "Installing Mosaic (aarch64 / CUDA ${CUDA_VERSION})"

    # Clone if missing (matches x86_64 installer behavior)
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

    if ! command -v uv &>/dev/null; then
        print_warn "uv not found — installing via official installer"
        # UV_NO_MODIFY_PATH: uv's own installer edits shell profiles otherwise.
        curl -LsSf "https://astral.sh/uv/${UV_VERSION}/install.sh" | UV_NO_MODIFY_PATH=1 sh \
            || { print_fail "Failed to install uv ${UV_VERSION}"; return 1; }
        _persist_path_dir "${HOME}/.local/bin" '.local/bin'
    fi
    if ! command -v uv &>/dev/null; then
        print_fail "uv still not found after install; check PATH"; return 1
    fi
    print_ok "uv: $(command -v uv)"

    _patch_mosaic_pyproject

    # Cap esm2quinox before the resolve -- see ESM2QUINOX_VERSION (BUG-24).
    _pin_mosaic_esm2quinox || return 1

    # Offline-MSA support: re-apply TargetChain.msa_path patch (upstream lacks it;
    # our refolds + hallucination template need it). Idempotent.
    local msa_patch="${BINDERSCOUT_DIR}/install/patches/mosaic-offline-msa.patch"
    if [[ -f "${msa_patch}" ]] && ! grep -q "msa_path" "${MOSAIC_DIR}/src/mosaic/structure_prediction.py" 2>/dev/null; then
        git -C "${MOSAIC_DIR}" apply "${msa_patch}" \
            && print_ok "Applied offline-MSA patch (TargetChain.msa_path)" \
            || print_warn "Offline-MSA patch failed to apply — offline target MSA disabled"
    fi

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
    # worse binders. Re-inject them only when the Evaluator was already wired to this
    # venv, i.e. when there is something to restore.
    if [[ -f "${EVALUATOR_DIR}/envs/mosaic_venv_path" ]]; then
        print_step "Restoring Evaluator packages pruned from the Mosaic venv by uv sync"
        run_logged "re-install binder-compare into Mosaic venv" \
            uv pip install --python "${MOSAIC_DIR}/.venv/bin/python" -q -e "${EVALUATOR_DIR}[boltz2]" \
            || print_warn "Could not restore binder-compare — re-run: install_aarch.sh --tool evaluator"
        run_logged "re-install fair-esm into Mosaic venv" \
            uv pip install --python "${MOSAIC_DIR}/.venv/bin/python" -q fair-esm \
            || print_warn "Could not restore fair-esm — Mosaic will run without the ESM2 prior"
    fi

    smoke_test "import mosaic" \
        "${MOSAIC_DIR}/.venv/bin/python" -c "import mosaic; print('OK')" || return 1

    # The ESM2 prior is the one Mosaic loss that indexes a third-party token table, and
    # `import mosaic` never reaches it -- the same blind spot that let the atomworks
    # breakage ship. Assert the symbols AND the width the loss hardcodes.
    smoke_test "esm2quinox alphabet has the keys and width Mosaic's ESM prior indexes" \
        "${MOSAIC_DIR}/.venv/bin/python" -c \
        "from esm2quinox._esm2 import _alphabet as a; assert len(a) == 33, len(a); [a[k] for k in ('b', 'e', 'm')]; print('OK')" \
        || { print_fail "esm2quinox has the wrong token table — Mosaic's default ESM2 prior dies on its first optimisation step"; return 1; }

    if [[ "${SKIP_EXAMPLES}" == false ]]; then
        print_step "Mosaic example"
        if confirm "Open the Mosaic example notebook in Marimo?"; then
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

    # Copy BinderScout custom examples into Mosaic/examples/
    local src_examples="${BINDERSCOUT_DIR}/binderscout_examples"
    local dst_examples="${MOSAIC_DIR}/examples/binderscout_examples"
    if [[ -d "${src_examples}" ]]; then
        mkdir -p "${dst_examples}"
        cp -r "${src_examples}/." "${dst_examples}/" 2>/dev/null || true
        rm -f "${dst_examples}/.gitkeep" 2>/dev/null || true
        local count
        count=$(find "${dst_examples}" -maxdepth 1 -type f | wc -l)
        if [[ "${count}" -gt 0 ]]; then
            print_ok "Copied ${count} custom example(s) to ${dst_examples}"
        else
            print_ok "binderscout_examples/ ready at ${dst_examples} (add your Marimo scripts there)"
        fi
    fi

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
        echo "BINDERSCOUT_DIR=\"${BINDERSCOUT_DIR}\""
    } > "${SHORTCUTS_DIR}/mosaic"
    cat >> "${SHORTCUTS_DIR}/mosaic" << 'EOF'

source "${MOSAIC_DIR}/.venv/bin/activate"
cd "${MOSAIC_DIR}"

echo "Mosaic environment activated."
echo "Working directory: ${MOSAIC_DIR}"
echo "To open the example notebook:"
echo "  marimo edit examples/example_notebook.py"
echo ""


# GB10 (DGX Spark): the GPU pool IS system RAM, so a framework's default
# "fraction of device memory" is a fraction of the whole machine. This wrapper
# opens an interactive shell, so it exports the ceilings with gb10_apply rather
# than wrapping a command in gpurun -- see tools/gb10-env.sh's header for why
# the two shapes differ. GENERATED: bin/ is gitignored, so a hand-applied guard
# lives on one disk and any reinstall silently reverts it.
if [[ -r "${BINDERSCOUT_DIR}/tools/gb10-env.sh" ]]; then
    # shellcheck disable=SC1091
    source "${BINDERSCOUT_DIR}/tools/gb10-env.sh"
    gb10_apply mosaic
fi

exec bash
EOF
    chmod +x "${SHORTCUTS_DIR}/mosaic"
}

# ─── Evaluator ─────────────────────────────────────────────────────────────

install_evaluator() {
    print_step "Installing Evaluator"
    ensure_conda_in_path

    # Mosaic must be installed first — we use its venv for Boltz-2
    if ! is_mosaic_installed; then
        print_fail "Mosaic must be installed before the Evaluator (provides the Boltz-2 venv)."
        print_warn "Run: bash install_aarch.sh --tool mosaic"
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
    # fair-esm loads the weights via torch; the PLL runs in JAX/esm2quinox.
    # Non-fatal — the design template guards a missing ESM2 (fine on aarch64).
    print_step "Installing fair-esm (ESM2 expressibility prior) into Mosaic venv"
    run_logged "pip install fair-esm into Mosaic venv" \
        uv pip install --python "${MOSAIC_VENV}/bin/python" -q fair-esm \
        || print_warn "fair-esm install failed — Mosaic will run without the ESM2 prior"
    # Pre-cache the ESM2-150M weights (~566 MB) so offline compute nodes need no
    # download at design time (cached under ~/.cache/torch/hub/checkpoints). Non-fatal.
    run_logged --retries 3 "pre-fetch ESM2-150M weights" \
        "${MOSAIC_VENV}/bin/python" -c "import esm; esm.pretrained.esm2_t30_150M_UR50D()" \
        || print_warn "ESM2-150M weight prefetch failed — provision it offline or design runs without the prior"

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
    #  env is no longer created. AF3 is installed separately via `install_af3`,
    #  ESMFold2 via `install_esmfold2`.)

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

# _run_pxdesign_patch <label> <script-path>
# Runs one post-install patch script in the PXDesign env.
#
# The body MUST reach python as an argv PATH, never on stdin. Two independent
# reasons, both real: run_logged launches its command with `&`, and bash
# redirects an async command's stdin from /dev/null; and `conda run` in its
# default capture mode does not forward stdin to the child either. A heredoc-fed
# `python` therefore read an empty program from /dev/null, exited 0, and every
# patch below silently no-opped behind a green check — surfacing hours later as
# the documented JSONDecodeError on an empty AF2-eval output file.
#
# The rc alone is not trusted for the same reason: each script asserts its own
# effect on the patched file and only then writes "OK" to the stamp file named
# in argv[1]. No stamp means no patch, whatever the rc said.
_run_pxdesign_patch() {
    local label="$1" script="$2"
    local stamp rc=0
    stamp="$(mktemp)"
    run_logged "${label}" \
        "${CONDA_CMD}" run -n "${PXDESIGN_ENV}" python "${script}" "${stamp}" || rc=1
    [[ "$(cat "${stamp}" 2>/dev/null)" == "OK" ]] || rc=1
    rm -f "${stamp}" "${script}"
    return ${rc}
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

    # Create conda env (gcc needed for Triton JIT compilation used by deepspeed)
    #
    # env_exists guard so a re-run after a mid-install network failure resumes rather
    # than aborting here — every remaining step in this function is network-bound.
    # Mirrors install.sh. Use --force to rebuild from scratch.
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
                gcc_linux-aarch64 gxx_linux-aarch64 -c conda-forge \
            || { print_fail "Failed to create ${PXDESIGN_ENV} env"; return 1; }
    fi

    # aarch64: install PyTorch from PyPI with cu130 index (no conda pytorch-cuda for aarch64)
    run_logged "Installing PyTorch (aarch64, CUDA 13.0)" \
        "${CONDA_CMD}" run -n "${PXDESIGN_ENV}" \
        pip install torch --index-url https://download.pytorch.org/whl/cu130 \
        || { print_fail "Failed to install PyTorch"; return 1; }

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
    run_logged "Reinstalling PyTorch with CUDA 13.0 (aarch64)" \
        "${CONDA_CMD}" run -n "${PXDESIGN_ENV}" \
        pip install torch --force-reinstall --index-url https://download.pytorch.org/whl/cu130 \
        || print_warn "PyTorch CUDA reinstall failed — GPU may not work"

    # ColabDesign from GitHub (PyPI version 1.1.1 too old, missing 'weights' param)
    run_logged "Installing ColabDesign from GitHub" \
        "${CONDA_CMD}" run -n "${PXDESIGN_ENV}" \
        pip install --no-cache-dir "git+https://github.com/sokrypton/ColabDesign.git" \
        || print_warn "ColabDesign install failed — AF2 eval may not work"

    # Pin JAX <=0.4.34 here (PXDesign's ColabDesign path; BindCraft itself now
    # uses 0.6.2 -- see the sm_121 note in install_bindcraft)
    run_logged "Pinning JAX for ColabDesign compatibility" \
        "${CONDA_CMD}" run -n "${PXDESIGN_ENV}" \
        pip install -q "jax<=0.4.34" "jaxlib<=0.4.34" \
        || print_warn "JAX pin failed — AF2 eval may not work"

    # Upgrade deepspeed for PyTorch 2.10+ compatibility (torch.amp.custom_fwd changes)
    run_logged "Upgrading deepspeed" \
        "${CONDA_CMD}" run -n "${PXDESIGN_ENV}" \
        pip install -q "deepspeed>=0.18" \
        || print_warn "deepspeed upgrade failed"

    # Pin dm-haiku + JAX (haiku 0.0.12 is last to support jax.core.JaxprEqn)
    run_logged "Pinning dm-haiku and JAX versions" \
        "${CONDA_CMD}" run -n "${PXDESIGN_ENV}" \
        pip install -q "dm-haiku==0.0.12" "jax==0.4.35" "jaxlib==0.4.35" \
        || print_warn "dm-haiku/JAX pin failed"

    # ── Post-install patches for known upstream issues ──────────────────────
    # A patch that did not land is FATAL here, same as install.sh: CLAUDE.md
    # lists all of them as required, and the advisory variant let PXDesign
    # report installed and then fail hours later on an empty AF2-eval file.
    # The two installers keep different assertion MECHANISMS (a stamp file the
    # patch script writes here, a grep of the patched file on x86) but now the
    # same semantics: a missing package or a missing marker fails the install.
    print_step "Applying PXDesign compatibility patches (aarch64)"

    # Patch: configs_infer.py num_workers (default 16 causes dataloader deadlock)
    if [[ -f "${PXDESIGN_DIR}/pxdesign/configs/configs_infer.py" ]]; then
        sed -i 's/"num_workers": 16/"num_workers": 0/' \
            "${PXDESIGN_DIR}/pxdesign/configs/configs_infer.py" 2>/dev/null && \
            print_ok "Patched configs_infer.py: num_workers=0"
    fi

    # Patch: pxdbench NumpyEncoder (numpy float32 not JSON serializable)
    local pxd_patch
    pxd_patch="$(mktemp)"
    cat > "${pxd_patch}" << 'PATCHEOF'
import importlib.util, pathlib, sys
stamp = pathlib.Path(sys.argv[1])
spec = importlib.util.find_spec('pxdbench')
if not spec or not spec.submodule_search_locations:
    raise SystemExit('FAILED: pxdbench is not installed — patch cannot be applied')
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
verified = 0
for fn in ['tools/af2/main_af2_complex.py', 'tools/af2/main_af2_monomer.py']:
    fp = base / fn
    if not fp.exists(): continue
    t = fp.read_text()
    if '_NumpyEncoder' in t:
        print(f'Already patched: {fn}')
    else:
        m = 'from colabdesign import clear_mem, mk_afdesign_model'
        if m in t: t = t.replace(m, m + ENC)
        t = t.replace('json.dump(stats, f)', 'json.dump(stats, f, cls=_NumpyEncoder)')
        t = t.replace('json.dump(results, f)', 'json.dump(results, f, cls=_NumpyEncoder)')
        fp.write_text(t); print(f'Patched: {fn}')
    if '_NumpyEncoder' not in fp.read_text():
        raise SystemExit(f'FAILED: {fn} still has no _NumpyEncoder')
    verified += 1
# A loop that skipped every file patched nothing, so stamping OK here would be
# the same silent success the temp-file rewrite exists to remove.
if not verified:
    raise SystemExit('FAILED: no pxdbench AF2 eval file was found to patch')
stamp.write_text('OK')
PATCHEOF
    _run_pxdesign_patch "Patching pxdbench JSON serialization" "${pxd_patch}" \
        || { print_fail "pxdbench JSON patch did not apply — the AF2 eval will die on a numpy float32"; return 1; }

    # Patch: pxdbench AF2 eval must not use bf16 on aarch64.
    # The AF2 eval runs under JAX_PLATFORMS=cpu here (the JAX CUDA backend is
    # unusable for this tool's pinned jax), and jaxlib's *AArch64* backend cannot
    # lower a bf16 convert under SVE.  ColabDesign defaults use_bfloat16=True, so
    # the eval subprocess aborts (SIGABRT) with
    #     LLVM ERROR: Cannot select: nxv4bf16 = AArch64ISD::UINT_TO_FP_MERGE_PASSTHRU
    # and pxdbench then reads the empty output file and dies on a JSONDecodeError
    # that says nothing about the real cause.  Bisected on a GB10: bf16 on = abort,
    # bf16 off = AF2 completes on CPU in 89 s.  x86 is unaffected, so this patch
    # lives only in the aarch64 installer.
    pxd_patch="$(mktemp)"
    cat > "${pxd_patch}" << 'PATCHEOF'
import importlib.util, pathlib, re, sys
stamp = pathlib.Path(sys.argv[1])
spec = importlib.util.find_spec('pxdbench')
if not spec or not spec.submodule_search_locations:
    raise SystemExit('FAILED: pxdbench is not installed - patch cannot be applied')
base = pathlib.Path(spec.submodule_search_locations[0]) / 'tools' / 'af2'
verified = 0
for fn in ('main_af2_complex.py', 'main_af2_monomer.py'):
    fp = base / fn
    if not fp.exists():
        print(f'{fn} not found - skipping'); continue
    t = fp.read_text()
    if 'use_bfloat16' in t:
        print(f'Already patched: {fn}'); verified += 1; continue
    t2, n = re.subn(r'(prediction_model = mk_afdesign_model\(\n)',
                    r'\1        use_bfloat16=False,\n', t, count=1)
    if not n:
        raise SystemExit(f'FAILED: mk_afdesign_model anchor not found in {fn}')
    fp.write_text(t2); print(f'Patched {fn} (use_bfloat16=False)')
    if 'use_bfloat16' not in fp.read_text():
        raise SystemExit(f'FAILED: {fn} still runs AF2 in bf16')
    verified += 1
# Same reason as the JSON patch above: skipping every file is not success.
if not verified:
    raise SystemExit('FAILED: no pxdbench AF2 eval file was found to patch')
stamp.write_text('OK')
PATCHEOF
    _run_pxdesign_patch "Patching pxdbench AF2 eval (no bf16 on aarch64)" "${pxd_patch}" \
        || { print_fail "bf16 patch did not apply — the AF2 eval will SIGABRT on this platform"; return 1; }

    # Patch: protenix torch_ext_compile.py.  TWO independent fixes, and they are
    # applied independently on purpose -- an env patched by an older installer has
    # the arch fix but not the C++ one, and a single "already patched" guard would
    # skip the second one forever.
    #   1. arch: CUDA 13 dropped sm_70, and Blackwell needs sm_120.  sm_120 cubin
    #      runs on GB10's sm_121 (minor-version compatibility), so one gencode is
    #      enough -- verified by a fused-kernel run on this box.
    #   2. -std=c++17 -> c++20: torch >= 2.9 headers hard-error with
    #      "C++20 or later compatible compiler is required to use PyTorch", so the
    #      extension fails to build against the cu130 torch we install below.
    pxd_patch="$(mktemp)"
    cat > "${pxd_patch}" << 'PATCHEOF'
import importlib.util, pathlib, re, sys
stamp = pathlib.Path(sys.argv[1])
spec = importlib.util.find_spec('protenix')
if not spec or not spec.submodule_search_locations:
    raise SystemExit('FAILED: protenix is not installed — patch cannot be applied')
base = pathlib.Path(spec.submodule_search_locations[0])
fp = base / 'model' / 'layer_norm' / 'torch_ext_compile.py'
if not fp.exists():
    raise SystemExit(f'FAILED: {fp} does not exist — patch cannot be applied')
t = fp.read_text()
orig = t
# Set TORCH_CUDA_ARCH_LIST
if 'TORCH_CUDA_ARCH_LIST' not in t:
    t = t.replace(
        'def compile(name, sources, extra_include_paths, build_directory):',
        'def compile(name, sources, extra_include_paths, build_directory):\n'
        '    os.environ["TORCH_CUDA_ARCH_LIST"] = "12.0"'
    )
# Replace all gencode lines with sm_120 only
if 'compute_120' not in t:
    t = re.sub(
        r'(\s*"-gencode",\s*"arch=compute_\d+,code=sm_\d+",?\s*\n?)+',
        '            "-gencode",\n            "arch=compute_120,code=sm_120",\n',
        t
    )
# torch >= 2.9 requires C++20; protenix hardcodes c++17.
t = t.replace('"-std=c++17"', '"-std=c++20"')
if t == orig:
    print('Already patched')
else:
    fp.write_text(t)
    # Stale objects were built against the old torch ABI -- drop them or the rebuild
    # links against headers it no longer matches.
    for stale in list(fp.parent.glob('*.so')) + list(fp.parent.glob('*.o')) + \
                 list(fp.parent.glob('build.ninja')) + list(fp.parent.glob('.ninja_*')):
        stale.unlink()
    print('Patched torch_ext_compile.py (sm_120 + C++20); cleared stale build artifacts')
# This patch is load-bearing: without it the fused LayerNorm extension does not
# build at all on GB10, so assert the file on disk rather than the exit code.
final = fp.read_text()
missing = [m for m in ('TORCH_CUDA_ARCH_LIST',) if m not in final]
if 'arch=compute_' in final and 'compute_120' not in final:
    missing.append('arch=compute_120,code=sm_120')
if '"-std=c++17"' in final:
    missing.append('-std=c++20')
if missing:
    raise SystemExit('FAILED: torch_ext_compile.py still lacks ' + ', '.join(missing))
stamp.write_text('OK')
PATCHEOF
    _run_pxdesign_patch "Patching protenix CUDA arch (sm_120) + C++20" "${pxd_patch}" \
        || { print_fail "protenix sm_120/C++20 patch did not apply — the fused LayerNorm extension will not build"; return 1; }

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

    # Shortcut
    mkdir -p "${SHORTCUTS_DIR}"
    cat > "${SHORTCUTS_DIR}/pxdesign" << PXDEOF
#!/bin/bash
# BinderScout PXDesign shortcut
# GB10: export the framework ceilings before the shell starts. GENERATED --
# bin/ is gitignored, so a hand-applied guard lives on one disk and any
# reinstall reverts it. This heredoc is UNQUOTED, so paths expand here.
if [[ -r "${BINDERSCOUT_DIR}/tools/gb10-env.sh" ]]; then
    # shellcheck disable=SC1091
    source "${BINDERSCOUT_DIR}/tools/gb10-env.sh"
    gb10_apply pxdesign
fi
exec ${CONDA_CMD} run -n "${PXDESIGN_ENV}" bash
PXDEOF
    chmod +x "${SHORTCUTS_DIR}/pxdesign"

    print_ok "PXDesign installation complete"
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
    # The licence is accepted; say what is NOT established before the install work starts. Does not
    # block. (aarch64 only: install.sh builds for x86_64, where cu128 is the right wheel index.)
    print_warn "UNVALIDATED ON aarch64 HARDWARE: this Protenix install path has never been run on an aarch64 machine by this installer."
    print_warn "  It installs torch 2.7.1 from the cu128 wheel index, while every other tool here pins cu130. An arch-wrong"
    print_warn "  torch can report torch.cuda.is_available() == True and then fail every kernel launch."
    print_warn "  The only smoke of Protenix on a GB10 ran torch 2.7.1+cu128 (Evaluator/docs/second_engine_licences.md, 'Environments"
    print_warn "  used in the benchmark'), by hand, not through this installer."
    print_warn "  Before relying on it, launch a real kernel (not just is_available()):"
    print_warn "    ${CONDA_CMD} run -n ${PROTENIX_ENV} python -c \"import torch; print((torch.ones(8, device='cuda') * 2).sum().item())\""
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

    # aarch64 hosts (DGX Spark / GH200) have enough unified memory by design,
    # but warn if we can read VRAM and it's surprisingly small (e.g. CPU-only build host).
    local gpu_mem_mib=""
    if command -v nvidia-smi >/dev/null 2>&1; then
        gpu_mem_mib="$(nvidia-smi --query-gpu=memory.total --format=csv,noheader,nounits 2>/dev/null | head -1 | tr -d ' ')"
    fi
    # See install.sh: the old <100 GiB warning was preallocation misread as the
    # working set. Measured 4,430 MiB peak for a 258-token complex (RTX 3090).
    if [[ -n "${gpu_mem_mib}" && "${gpu_mem_mib}" -lt 8000 ]]; then
        print_warn "Detected GPU has ${gpu_mem_mib} MiB memory (<8 GiB)."
        print_warn "  AF3 needs ~4.4 GB for a ~260-token complex, more for larger ones."
        print_warn "  Install will proceed — lower AF3_XLA_MEM_FRACTION if refold-af3 OOMs."
    fi

    if [[ ! -d "${EVALUATOR_DIR}" ]]; then
        print_fail "Evaluator directory not found at ${EVALUATOR_DIR}"
        return 1
    fi
    if [[ ! -f "${EVALUATOR_DIR}/envs/binder-eval-af3.yml" ]]; then
        print_fail "Env spec not found at ${EVALUATOR_DIR}/envs/binder-eval-af3.yml"
        return 1
    fi

    print_step "Creating binder-eval-af3 conda environment (Python 3.12)"
    if env_exists binder-eval-af3; then
        print_warn "Conda environment 'binder-eval-af3' already exists — skipping creation."
    else
        run_logged "Creating binder-eval-af3 conda env" \
            "${CONDA_CMD}" env create -f "${EVALUATOR_DIR}/envs/binder-eval-af3.yml" -y \
            || { print_fail "Failed to create binder-eval-af3 conda env"; return 1; }
    fi

    # Install AlphaFold 3 from source. The "alphafold3" PyPI package is an unrelated
    # stub — the genuine DeepMind AF3 ships only via its repo (source build). Same
    # recipe as install.sh; on aarch64 (GH200 / DGX Spark) pip resolves the aarch64
    # jax[cuda12] wheels. Clone (pinned) -> pip install (jax 0.9.1 + gemmi + C++) ->
    # build_data (CCD chemical_component_sets.pickle, required at import).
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
        || { print_fail "Failed to build/install AlphaFold 3 (jax 0.9.1 + C++ build; check aarch64 jax[cuda12] wheels)"; return 1; }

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

    run_logged "Installing binder-compare into binder-eval-af3" \
        "${CONDA_CMD}" run -n binder-eval-af3 pip install -q -e "${EVALUATOR_DIR}[report]" \
        || { print_fail "Failed to install binder-compare into binder-eval-af3"; return 1; }

    smoke_test "AF3 producer imports (alphafold3 + jax)" \
        "${CONDA_CMD}" run -n binder-eval-af3 python -c "import alphafold3, jax" \
        || { print_fail "AF3 producer import failed — install did not build the real AF3"; return 1; }
    [[ -f "${AF3_DIR}/run_alphafold.py" ]] \
        || { print_fail "AF3 install incomplete: ${AF3_DIR}/run_alphafold.py missing"; return 1; }
    smoke_test "binder-compare refold-af3 --help" \
        "${CONDA_CMD}" run -n binder-eval-af3 binder-compare refold-af3 --help \
        || return 1

    print_step "Installing af3 shortcut"
    _write_af3_shortcut
    print_ok "Shortcut installed at ${SHORTCUTS_DIR}/af3"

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

    run_logged "Installing BindCraft 2 (this compiles biotraj on aarch64)" \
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
        echo "BINDERSCOUT_DIR=\"${BINDERSCOUT_DIR}\""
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

# GB10 (DGX Spark): the GPU pool IS system RAM, so every "fraction of device
# memory" knob is a fraction of the whole machine. JAX's default
# (preallocate=true, MEM_FRACTION=0.75) reserves 91.3 GiB at import -- that is
# the documented hard-reboot path, not an out-of-memory error. BindCraft 2 is
# JAX, so its budget is a RESERVATION, not a ceiling.
#
# This is generated, not hand-applied. The guard used to be edited into this
# file by hand, and a --force reinstall silently reverted it on 2026-09-22,
# leaving BindCraft 2 uncapped on the one box where that reboots the machine.
#
# Two shapes, per tools/gb10-env.sh's header: an interactive env-shell exports
# the framework ceilings with gb10_apply; a wrapper that execs a real job must
# go through gpurun, which is what joins MPS and gets a driver-enforced cap.
GB10_ENV="${BINDERSCOUT_DIR}/tools/gb10-env.sh"
GB10_GPURUN="${BINDERSCOUT_DIR}/tools/gpurun"

if [[ $# -eq 0 ]]; then
    echo "BindCraft 2 (${BINDCRAFT2_DIR})"
    echo "Examples:"
    echo "  bindcraft2 design campaign.json"
    echo "  bindcraft2 design --list-modalities"
    if [[ -r "${GB10_ENV}" ]]; then
        # shellcheck disable=SC1090
        source "${GB10_ENV}"
        gb10_apply bindcraft2
    fi
    exec "${BINDCRAFT2_DIR}/.venv/bin/python" -c 'import subprocess,sys,os; os.execvp("bash",["bash"])'
fi

if [[ -r "${GB10_ENV}" && -x "${GB10_GPURUN}" ]]; then
    # shellcheck disable=SC1090
    GB10_CAP="$(source "${GB10_ENV}"; gb10_budget bindcraft2)"
    if [[ "${GB10_CAP}" =~ ^[0-9]+$ ]]; then
        exec "${GB10_GPURUN}" --cap "${GB10_CAP}" --name bindcraft2 -- \
            "${BINDCRAFT2_DIR}/.venv/bin/bindcraft" "$@"
    fi
    echo "bindcraft2: WARNING -- no usable GB10 budget for bindcraft2; running uncapped." >&2
    echo "            Check tools/gb10-env.sh:gb10_budget." >&2
fi

exec "${BINDCRAFT2_DIR}/.venv/bin/bindcraft" "$@"
EOF
    chmod +x "${SHORTCUTS_DIR}/bindcraft2"
}

# ─── Protein-Hunter (aarch64) ─────────────────────────────────────────────────
# Ported from install.sh with four platform deltas. The one that matters is
# PyRosetta: upstream's `pyrosetta-installer` is a thin wheel downloader whose
# allow-list is ['ubuntu','mac','m1'], so on aarch64 it prints "Could not find
# PyRosetta wheel" and exits 1 -- and even patched it would 404, because the
# release mirror publishes no cxx11thread.serialization flavour for aarch64.
# The graylab CONDA channel does: pyrosetta 2023.11, py310, linux-aarch64,
# build tag PyRosetta4.conda.aarch64.cxx11thread.serialization -- the same
# package install_bindcraft() already uses on this platform, and the same
# serialization flavour PH asks the wheel installer for.
install_protein_hunter() {
    print_step "Installing Protein-Hunter (aarch64)"
    _refuse_if_env_in_use "${PROTEIN_HUNTER_ENV}" || return 1

    if [[ -d "${PROTEIN_HUNTER_DIR}" ]]; then
        print_ok "Protein-Hunter already cloned at ${PROTEIN_HUNTER_DIR}"
    else
        run_logged --retries 3 "Cloning Protein-Hunter" \
            git clone --depth 50 "${PROTEIN_HUNTER_REPO}" "${PROTEIN_HUNTER_DIR}" \
            || { print_fail "Failed to clone Protein-Hunter"; return 1; }
        git -C "${PROTEIN_HUNTER_DIR}" checkout "${PROTEIN_HUNTER_COMMIT}" --quiet \
            || print_warn "Could not pin Protein-Hunter to ${PROTEIN_HUNTER_COMMIT} — using latest"
    fi

    # PyRosetta goes in the ENV-CREATION solve, not afterwards. It depends on
    # zlib <1.3.0a0, which conda-forge's newer python-3.10 builds conflict with,
    # so adding it later drags python 3.10.21 back to 3.10.14 -- and every pip
    # package built against the first interpreter is then orphaned. numpy is
    # pinned <2 in the same solve: rosetta.so reaches numpy.core, which numpy 2
    # renamed, and boltz_ph pins numpy<2 anyway, so the two agree.
    if env_exists "${PROTEIN_HUNTER_ENV}"; then
        print_warn "Conda environment '${PROTEIN_HUNTER_ENV}' already exists — skipping creation."
        print_warn "  If it predates this installer it may lack PyRosetta; the smoke test below will say."
    else
        print_step "Creating ${PROTEIN_HUNTER_ENV} conda environment (Python 3.10 + PyRosetta)"
        run_logged "Creating ${PROTEIN_HUNTER_ENV} env" \
            "${CONDA_CMD}" create -n "${PROTEIN_HUNTER_ENV}" -y \
            python=3.10 pip "numpy<2" pyrosetta \
            -c conda-forge --channel https://conda.graylab.jhu.edu \
            || { print_fail "Failed to create ${PROTEIN_HUNTER_ENV} env with PyRosetta"; return 1; }
    fi

    # cu130, matching every other torch install on this platform (x86 uses cu121).
    run_logged "Installing PyTorch (CUDA 13.0)" \
        "${CONDA_CMD}" run -n "${PROTEIN_HUNTER_ENV}" \
        pip install -q "torch>=2.2" "torchvision" "torchaudio" --index-url https://download.pytorch.org/whl/cu130 \
        || { print_fail "Failed to install PyTorch"; return 1; }

    # pyrosetta-installer is deliberately absent from this list -- see the header.
    # gemmi 0.6.5 has no aarch64 wheel and builds from its sdist here; that is the
    # only source build in the set and it needs a C/C++ toolchain.
    run_logged "Installing Protein-Hunter Python deps (gemmi builds from source)" \
        "${CONDA_CMD}" run -n "${PROTEIN_HUNTER_ENV}" bash -c \
        "cd '${PROTEIN_HUNTER_DIR}' && pip install -q -e './boltz_ph' && pip install -q matplotlib seaborn prody py3Dmol pyyaml ml_collections biopython modelcif jaxtyping pandera logmd==0.1.45" \
        || print_warn "Some Protein-Hunter deps failed — may need manual follow-up"

    # Chai-1 is skipped on aarch64, and skipping costs nothing we use: the
    # Boltz-2 entrypoint (boltz_ph/design.py) never imports chai_lab -- only the
    # chai_ph/ backend does -- and install.sh already treats the step as
    # non-fatal on x86 for the same reason.
    print_warn "Skipping Chai-1 on aarch64 — the Boltz-2 edition does not use it."

    # DAlphaBall is invoked by a hardcoded in-repo path, so the ARM64 binary has
    # to be copied over the x86 one. Only --use_alphafold3_validation needs it.
    local ph_dab="${PROTEIN_HUNTER_DIR}/utils/DAlphaBall.gcc"
    if [[ -f "${BINDERSCOUT_DIR}/tools/aarch64/DAlphaBall.gcc" && -f "${ph_dab}" ]]; then
        [[ -f "${ph_dab}.x86.bak" ]] || cp "${ph_dab}" "${ph_dab}.x86.bak"
        cp "${BINDERSCOUT_DIR}/tools/aarch64/DAlphaBall.gcc" "${ph_dab}" \
            && chmod +x "${ph_dab}" \
            && print_ok "Installed ARM64 DAlphaBall (x86 original kept as .x86.bak)"
    else
        print_warn "No ARM64 DAlphaBall available — --use_alphafold3_validation will not work"
    fi

    local ph_mpnn_dir="${PROTEIN_HUNTER_DIR}/LigandMPNN/model_params"
    if [[ ! -d "${ph_mpnn_dir}" ]] && [[ -f "${PROTEIN_HUNTER_DIR}/LigandMPNN/get_model_params.sh" ]]; then
        run_logged --retries 3 "Downloading LigandMPNN weights (Protein-Hunter)" \
            bash -c "cd '${PROTEIN_HUNTER_DIR}/LigandMPNN' && bash get_model_params.sh ./model_params" \
            || print_warn "LigandMPNN weights download failed — download manually"
    fi

    # design.py aborts at startup with "CCD component ALA not found!" if mols/ is
    # absent, which reads like a bug rather than a missing cache. Mosaic populates
    # the same directory, so on a machine with Mosaic this usually passes already.
    if [[ ! -f "${HOME}/.boltz/mols/ALA.pkl" ]]; then
        print_warn "Boltz-2 cache incomplete (~/.boltz/mols/ALA.pkl missing). Bootstrap it with:"
        echo "    conda run -n ${PROTEIN_HUNTER_ENV} python -c \"from boltz.main import download_boltz2; from pathlib import Path; download_boltz2(cache=Path.home()/'.boltz')\""
    else
        print_ok "Boltz-2 cache present at ${HOME}/.boltz"
    fi

    # Two smoke tests, because the two halves fail independently: PyRosetta is
    # the platform risk, boltz the dependency risk.
    smoke_test "PyRosetta (aarch64 conda build)" \
        "${CONDA_CMD}" run -n "${PROTEIN_HUNTER_ENV}" python -c \
        "import pyrosetta; print(pyrosetta.version())" \
        || print_warn "PyRosetta import failed — Protein-Hunter design will not run"

    smoke_test "Protein-Hunter import check" \
        "${CONDA_CMD}" run -n "${PROTEIN_HUNTER_ENV}" bash -c \
        "cd '${PROTEIN_HUNTER_DIR}' && python -c 'import boltz; print(\"boltz_ph import OK\")'" \
        || print_warn "Protein-Hunter import failed — env may still work after first-use weight download"

    _write_protein_hunter_shortcut

    print_ok "Protein-Hunter installation complete (aarch64 — UNVALIDATED, please report results)"
    print_ok "  Usage: protein-hunter  (opens env shell)"
    print_ok "         python boltz_ph/design.py --protein_seqs TARGET --num_designs N --name JOBNAME"
}

_write_protein_hunter_shortcut() {
    mkdir -p "${SHORTCUTS_DIR}"
    {
        echo "#!/bin/bash"
        echo "# Protein-Hunter shortcut — activates the Protein-Hunter conda env"
        echo "# and opens an interactive shell in the Protein-Hunter directory."
        echo ""
        echo "PROTEIN_HUNTER_ENV=\"${PROTEIN_HUNTER_ENV}\""
        echo "PROTEIN_HUNTER_DIR=\"${PROTEIN_HUNTER_DIR}\""
        echo "CONDA_CMD=\"$(shortcut_conda)\""
        echo "BINDERSCOUT_DIR=\"${BINDERSCOUT_DIR}\""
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


# GB10 (DGX Spark): the GPU pool IS system RAM, so a framework's default
# "fraction of device memory" is a fraction of the whole machine. This wrapper
# opens an interactive shell, so it exports the ceilings with gb10_apply rather
# than wrapping a command in gpurun -- see tools/gb10-env.sh's header for why
# the two shapes differ. GENERATED: bin/ is gitignored, so a hand-applied guard
# lives on one disk and any reinstall silently reverts it.
if [[ -r "${BINDERSCOUT_DIR}/tools/gb10-env.sh" ]]; then
    # shellcheck disable=SC1091
    source "${BINDERSCOUT_DIR}/tools/gb10-env.sh"
    gb10_apply protein-hunter
fi

exec "${CONDA_CMD}" run --live-stream -n "${PROTEIN_HUNTER_ENV}" bash
EOF
    chmod +x "${SHORTCUTS_DIR}/protein-hunter"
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
    print_step "Installing RFD3 (foundry) — aarch64"
    _refuse_if_env_in_use "${RFD3_ENV}" || return 1
    ensure_conda_in_path

    # NOTE: UNVALIDATED on aarch64 hardware. RFD3 should port cleanly (pure pip, no
    # DGL / SE3-Transformer), which is why the docs claim aarch64 support — but the
    # aarch64 installer had no --tool rfd3 case at all, so that claim was untestable.
    # Kept out of `--tool all` until someone confirms it on a Spark / GH200.
    # Mirrors install.sh's install_rfd3(); the only difference is the CUDA wheel index.
    if env_exists "${RFD3_ENV}"; then
        print_warn "Conda environment '${RFD3_ENV}' already exists — skipping creation."
    else
        run_logged "Creating ${RFD3_ENV} env" \
            "${CONDA_CMD}" create -n "${RFD3_ENV}" -y python=3.12 pip \
            -c conda-forge \
            || { print_fail "Failed to create ${RFD3_ENV} env"; return 1; }
    fi

    # cu130 wheels for Blackwell/GB10 (the x86 installer pins cu121).
    run_logged "Installing PyTorch (cu130, aarch64)" \
        "${CONDA_CMD}" run -n "${RFD3_ENV}" \
        pip install -q torch torchvision torchaudio --index-url https://download.pytorch.org/whl/cu130 \
        || { print_fail "Failed to install PyTorch"; return 1; }

    run_logged "Installing rc-foundry[rfd3]==${FOUNDRY_VERSION}" \
        "${CONDA_CMD}" run -n "${RFD3_ENV}" \
        pip install -q "rc-foundry[rfd3]==${FOUNDRY_VERSION}" \
        || { print_fail "Failed to install rc-foundry"; return 1; }

    run_logged "Installing rc-foundry[mpnn]==${FOUNDRY_VERSION}" \
        "${CONDA_CMD}" run -n "${RFD3_ENV}" \
        pip install -q "rc-foundry[mpnn]==${FOUNDRY_VERSION}" \
        || print_warn "rc-foundry[mpnn] install failed — MPNN redesign step may not work"

    # atomworks arrives UNPINNED with rc-foundry, so pin it here -- before the weights
    # download and before anyone runs a design -- and fail the step if it cannot be.
    _pin_rfd3_atomworks || return 1

    mkdir -p "${FOUNDRY_WEIGHTS_DIR}"
    if [[ -n "$(ls -A "${FOUNDRY_WEIGHTS_DIR}" 2>/dev/null)" ]]; then
        print_ok "Foundry weights dir already populated at ${FOUNDRY_WEIGHTS_DIR}"
    else
        run_logged --retries 3 "Downloading RFD3 weights (~2.5 GB)" \
            "${CONDA_CMD}" run -n "${RFD3_ENV}" \
            foundry install rfd3 --checkpoint-dir "${FOUNDRY_WEIGHTS_DIR}" \
            || print_warn "RFD3 weight download failed — retry: conda run -n ${RFD3_ENV} foundry install rfd3 --checkpoint-dir ${FOUNDRY_WEIGHTS_DIR}"
    fi

    # ProteinMPNN weights are NOT bundled with rfd3 (foundry install rfd3 fetches only
    # rfd3_latest.ckpt) — the MPNN sequence-design stage needs this ~7 MB file.
    run_logged --retries 3 "Downloading ProteinMPNN weights (~7 MB)" \
        "${CONDA_CMD}" run -n "${RFD3_ENV}" \
        foundry install proteinmpnn --checkpoint-dir "${FOUNDRY_WEIGHTS_DIR}" \
        || print_warn "ProteinMPNN weight download failed — 'mpnn' will not run until it is fetched"

    smoke_test "RFD3 CLI check" \
        "${CONDA_CMD}" run -n "${RFD3_ENV}" rfd3 --help \
        || print_warn "rfd3 CLI smoke test failed — env may need foundry weights first"

    _write_rfd3_shortcut

    print_ok "RFD3 installation complete (aarch64 — please report whether it works)"
    print_ok "  Usage: rfd3 design out_dir=./run inputs=config.yaml"
}


_write_rfd3_shortcut() {
    mkdir -p "${SHORTCUTS_DIR}"
    {
        echo "#!/bin/bash"
        echo "# RFD3 shortcut — runs 'rfd3 design ...' in the RFD3 conda env."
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

# ─── RFD4-Proteina — installable here since 2026-10-29 (opt-in) ──────────────

# Same body as install.sh's copy: verify_tool() calls it on both platforms.
_rfd4_weights_file() {
    printf '%s\n' "${RFD4_WEIGHTS_DIR}/hub/models--${RFD4_HF_REPO//\//--}/snapshots/${RFD4_HF_REVISION}/model.safetensors"
}

# Ported verbatim from install/install.sh (2026-10-29) — the body is arch-agnostic:
# it builds the venv with uv and selects wheels via --torch-backend, so nothing in
# it is x86-specific. Upstream's scripts/setup_venv.sh arch guard is never invoked.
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
    # resolved, so assert the package set is still internally consistent
    # rather than assuming upstream's pin held.
    #
    # ONE complaint is tolerated here and nowhere else: `uv pip check` reports
    # `nvidia-cusparselt-cu13 was built for a different platform` on aarch64.
    # That is a FALSE POSITIVE, verified on GB10 2026-10-29. torch pins
    # nvidia-cusparselt-cu13==0.8.1, and the wheel that PyTorch's cu130 index
    # serves for ARM is tagged `py3-none-manylinux2014_sbsa` — NVIDIA's
    # ARM-server tag, which uv's platform matcher does not map to aarch64. The
    # shipped libcusparseLt.so.0 is `ELF64 / AArch64` by readelf, torch reports
    # cuda_available True on NVIDIA GB10, and a 512x512 GPU matmul returns.
    # So the binary is right and only the tag is unrecognised.
    # Any OTHER incompatibility, or more than this one, still fails: the check
    # is narrowed, not disabled.
    _rfd4_deps_consistent() {
        local out
        out="$(env -u CONDA_PREFIX -u VIRTUAL_ENV \
                 "${RFD4_DIR}/.venv/bin/uv" pip check \
                 --python "${RFD4_DIR}/.venv/bin/python" 2>&1)" && return 0
        # Exactly one incompatibility, and it is the known sbsa-tag false positive.
        if [[ "$(grep -c 'incompatib' <<< "${out}")" -eq 1 ]] \
           && grep -q 'nvidia-cusparselt-cu13' <<< "${out}" \
           && grep -q 'built for a different platform' <<< "${out}"; then
            print_warn "  tolerated: nvidia-cusparselt-cu13 sbsa tag (binary verified AArch64)"
            return 0
        fi
        printf '%s\n' "${out}"
        return 1
    }
    smoke_test "RFD4 dependency set is consistent (uv pip check)" \
        _rfd4_deps_consistent \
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

install_esmfold2() {
    print_step "Installing ESMFold2 refolder (binder-eval-esmfold2 env)"
    ensure_conda_in_path

    if [[ ! -d "${EVALUATOR_DIR}" ]]; then
        print_fail "Evaluator directory not found at ${EVALUATOR_DIR}"
        return 1
    fi
    if [[ ! -f "${EVALUATOR_DIR}/envs/binder-eval-esmfold2.yml" ]]; then
        print_fail "Env spec not found at ${EVALUATOR_DIR}/envs/binder-eval-esmfold2.yml"
        return 1
    fi

    print_step "Creating binder-eval-esmfold2 conda environment"
    if env_exists binder-eval-esmfold2; then
        print_warn "Conda environment 'binder-eval-esmfold2' already exists — skipping creation."
    else
        run_logged "Creating binder-eval-esmfold2 conda env" \
            "${CONDA_CMD}" env create -f "${EVALUATOR_DIR}/envs/binder-eval-esmfold2.yml" -y \
            || { print_fail "Failed to create binder-eval-esmfold2 conda env"; return 1; }
    fi

    # NOTE: there is NO `esmfold` PyPI package — this used to pip install one, which
    # either hard-failed or produced an env with no torch, no transformers and no
    # biohub `esm`, so `binder-compare refold-esmfold2` died at import while the
    # --help-only smoke test below still passed. The runtime is transformers'
    # ESMFold2Model + biohub's `esm` SDK (ESMFold2InputBuilder + the ProteinInput /
    # StructurePredictionInput dataclasses) + gemmi for CIF->PDB. refold_esmfold2.py
    # imports exactly these. Kept in sync with install.sh's install_esmfold2().
    run_logged "Installing torch (cu130) into binder-eval-esmfold2" \
        "${CONDA_CMD}" run -n binder-eval-esmfold2 \
        pip install -q --index-url https://download.pytorch.org/whl/cu130 torch \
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
    # biohub/esm: pinned commit per the HuggingFace model card (no PyPI release yet).
    #
    # --no-deps is load-bearing, not an optimisation, and this file was missing it:
    # biohub/esm's pyproject depends on git+https://github.com/biohub/transformers,
    # which 404s, so pip hands the clone to git, git prompts for a username, finds
    # no TTY, and the install dies with "could not read Username for
    # 'https://github.com'". That took out the DEFAULT refold engine on x86 on
    # 2026-09-23 and was fixed there; the comment below claimed this function was
    # "kept in sync with install.sh" while the flag was absent here (2026-09-27).
    run_logged --retries 3 "Installing biohub esm SDK into binder-eval-esmfold2" \
        "${CONDA_CMD}" run -n binder-eval-esmfold2 \
        pip install -q --no-deps 'esm @ git+https://github.com/Biohub/esm.git@c94ed8d' \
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

    run_logged "Installing binder-compare into binder-eval-esmfold2" \
        "${CONDA_CMD}" run -n binder-eval-esmfold2 pip install -q -e "${EVALUATOR_DIR}[report]" \
        || { print_fail "Failed to install binder-compare into binder-eval-esmfold2"; return 1; }

    smoke_test "binder-compare refold-esmfold2 --help" \
        "${CONDA_CMD}" run -n binder-eval-esmfold2 binder-compare refold-esmfold2 --help \
        || return 1

    print_step "Installing esmfold2 shortcut"
    _write_esmfold2_shortcut
    print_ok "Shortcut installed at ${SHORTCUTS_DIR}/esmfold2"

    echo ""
    print_ok "ESMFold2 weights are open-source and download on first use via the HuggingFace cache."
    print_ok "  Default model: ${BOLD}fast${RESET} (~1 GB)"
    print_ok "  Switch via:    --esmfold2-model full  (larger, MSA-capable; ~3-5 GB)"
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
            [[ -d "${PROTEINA_COMPLEXA_DIR}" ]] && { rm -rf "${PROTEINA_COMPLEXA_DIR}"; print_ok "Removed ${PROTEINA_COMPLEXA_DIR}"; }
            print_ok "Proteina-Complexa uninstalled"
            ;;
        rfd3|foundry)
            print_step "Uninstalling RFD3 (foundry)"
            env_exists binderscout_rfd3 && run_logged "Removing binderscout_rfd3 conda env" \
                "${CONDA_CMD}" env remove -n binderscout_rfd3 -y
            _remove_legacy_env bindmaster_rfd3 || return 1
            rm -f "${SHORTCUTS_DIR}/rfd3"
            [[ -d "${FOUNDRY_WEIGHTS_DIR}" ]] && { rm -rf "${FOUNDRY_WEIGHTS_DIR}"; print_ok "Removed ${FOUNDRY_WEIGHTS_DIR}"; }
            print_ok "RFD3 uninstalled"
            ;;
        rfd4|rfd4-proteina|rfd4_proteina)
            # install_rfd4 refuses on this platform, so normally there is nothing
            # here — but a tree synced from an x86 box carries both, and an
            # "uninstall everything" that leaves 9.3 GB behind is the failure
            # this table was rewritten to stop.
            print_step "Uninstalling RFD4-Proteina"
            rm -f "${SHORTCUTS_DIR}/rfd4"
            [[ -d "${RFD4_DIR}" ]] && { rm -rf "${RFD4_DIR}"; print_ok "Removed ${RFD4_DIR}"; }
            [[ -d "${RFD4_WEIGHTS_DIR}" ]] && { rm -rf "${RFD4_WEIGHTS_DIR}"; print_ok "Removed ${RFD4_WEIGHTS_DIR}"; }
            print_ok "RFD4-Proteina uninstalled"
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
        bindcraft2|bc2)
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
        soluprot|solu|solubility)
            print_step "Uninstalling SoluProt solubility screen"
            env_exists binder-eval-soluprot && run_logged "Removing binder-eval-soluprot conda env" \
                "${CONDA_CMD}" env remove -n binder-eval-soluprot -y
            rm -f "${SHORTCUTS_DIR}/soluprot"
            local _solu_dir="${EVALUATOR_DIR}/tools/soluprot"
            if [[ -d "${_solu_dir}" ]]; then
                rm -rf "${_solu_dir}"
                print_ok "Removed ${_solu_dir}"
            fi
            print_ok "SoluProt solubility screen uninstalled"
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
        *)
            print_fail "Unknown tool: ${tool}"
            return 1
            ;;
    esac
}

# ─── SoluProt (sequence-only solubility screen) — aarch64 enabled ─────────────
#
# SoluProt's pinned environment is unsatisfiable on aarch64 and its external
# tools ship x86-only binaries; this installer works around all four blockers:
#   1. USEARCH (identity feature) — x86 binary, and vsearch can't substitute
#      (nucleotide-only). We compile open-source USEARCH v12 (rcedgar/usearch12,
#      GPLv3, portable C++11, no x86 intrinsics) from source.
#   2. TMHMM (3 of 96 features) — x86-only binary, no source. We use SoluProt's
#      shipped --no_tmhmm model (grad_clf_v1_tc_notmhmm.pkl, ~-0.5% accuracy).
#   3. scikit-learn 0.20.1 — no aarch64 build, and the model pickle won't
#      predict() under any aarch64-available sklearn (0.21/0.22 raise
#      'get_init_raw_predictions'). We pip-build scikit-learn 0.20.4 from source
#      (same minor series as the pickle; <0.23 so sklearn.externals.joblib still
#      imports).
#   4. biopython 1.74 — no aarch64 build; the oldest (1.78) removed Bio.Alphabet
#      that soluprot.py imports. We patch the SoluProt source.
# Validated on DGX Spark: end-to-end agreement r~0.96 / 90% pass-fail vs the x86
# reference output (the residual is the --no_tmhmm model swap).
SOLUPROT_DIR="${EVALUATOR_DIR}/tools/soluprot"
SOLUPROT_ZIP_URL="https://loschmidt.chemi.muni.cz/soluprot/?page=download&f=soluprot.zip"
USEARCH12_REPO="https://github.com/rcedgar/usearch12"
# Pinned: upstream HEAD is a rolling "daily_git" snapshot. The 2026-11-22 one added clustercirc.cpp and
# references it from the command table but not from its generated Makefile, so `main` fails to link
# ("undefined reference to cmd_cluster_circ()") and a fresh install cannot build USEARCH. This is the last
# commit before that (2026-09-23), built and run on aarch64.
USEARCH12_COMMIT="328c59e9969da03758bff254d1c60d57272f9e47"

# Patch the downloaded SoluProt source for aarch64: biopython>=1.78 (removed
# Bio.Alphabet/IUPAC) and the USEARCH command spelling (usearch_global).
_patch_soluprot_source() {
    local patch_py
    patch_py="$(mktemp)"
    cat > "${patch_py}" <<'PYEOF'
import re, sys, pathlib
root = pathlib.Path(sys.argv[1])
AA = '"ACDEFGHIKLMNPQRSTVWY"'
changed = []
for f in root.rglob("*.py"):
    s = f.read_text(); o = s
    s = s.replace("from Bio.Alphabet.IUPAC import IUPACProtein\n", "")
    s = s.replace("from Bio.Alphabet import IUPAC\n", "")
    s = s.replace("IUPAC.protein.letters", AA)
    s = s.replace("IUPACProtein.letters", AA)
    s = re.sub(r"Seq\(([^,()]+),\s*IUPAC\.protein\)", r"Seq(\1)", s)
    s = s.replace("'-search_global'", "'-usearch_global'")
    if s != o:
        f.write_text(s); changed.append(f.name)
print("[soluprot-patch] " + ("patched: " + ", ".join(sorted(changed)) if changed else "nothing to patch"))
PYEOF
    run_logged "Patching SoluProt source (biopython>=1.78, usearch_global)" \
        "${CONDA_CMD}" run -n binder-eval-soluprot python "${patch_py}" "${SOLUPROT_DIR}"
    local rc=$?
    rm -f "${patch_py}"
    return $rc
}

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

# Compile open-source USEARCH v12 for the identity feature. The bioconda
# usearch 12.0_beta build crashes at startup on aarch64, so we build from
# source (clean on GB10/Grace-Hopper with gcc 13). TMHMM is sidestepped via
# the --no_tmhmm model, so no second binary is needed.
_build_usearch_v12() {
    print_step "Building open-source USEARCH v12 for the identity feature (aarch64)"
    local t _cc _cxx _missing=()
    for t in git make; do
        command -v "${t}" >/dev/null 2>&1 || _missing+=("${t}")
    done
    _cc="$(_resolve_compiler cc)"   || { _cc=""; _missing+=("gcc"); }
    _cxx="$(_resolve_compiler cxx)" || { _cxx=""; _missing+=("g++"); }
    if (( ${#_missing[@]} )); then
        print_warn "USEARCH build needs git + make + gcc/g++ (missing: ${_missing[*]})."
        print_warn "  Install a toolchain and re-run, or drop a 'usearch.aarch64' binary at ${SOLUPROT_DIR}/usearch.aarch64."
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
    # The generated Makefile hardcodes 'ccache g++'; override CC/CXX. -march=native
    # is valid on aarch64 and the source carries no x86 intrinsics. Static link
    # works on Spark; fall back to dynamic if static libs are unavailable.
    if ! run_logged "Compiling usearch12 (static)" \
        make -C "${src_dir}/src" -j"$(nproc)" CC="${_cc}" CXX="${_cxx}"; then
        print_warn "Static build failed; retrying without -static"
        # NB: the Makefile appends '-static' to LDFLAGS, and a command-line
        # LDFLAGS= override does NOT win against that '+=' here — so strip it
        # from the Makefile directly, then re-link (objects are already built).
        sed -i 's/[[:space:]]*-static//g' "${src_dir}/src/Makefile"
        run_logged "Compiling usearch12 (dynamic)" \
            make -C "${src_dir}/src" -j"$(nproc)" CC="${_cc}" CXX="${_cxx}" \
            || { print_warn "USEARCH v12 build failed"; return 1; }
    fi
    if [[ -x "${src_dir}/bin/usearch12" ]]; then
        cp "${src_dir}/bin/usearch12" "${SOLUPROT_DIR}/usearch.aarch64"
        chmod +x "${SOLUPROT_DIR}/usearch.aarch64"
        rm -rf "${src_dir}"
        print_ok "USEARCH v12 built → ${SOLUPROT_DIR}/usearch.aarch64"
        return 0
    fi
    print_warn "USEARCH v12 binary not found after build (${src_dir}/bin/usearch12)"
    return 1
}

# Pin dm-haiku in Proteina-Complexa's venv and prove it by IMPORTING colabdesign. Same
# treatment as atomworks, for a different reason (see HAIKU_VERSION): upstream's build
# pulls haiku unpinned and then pins jax DOWN, leaving a pair that resolves and cannot
# import. A version comparison would pass; what has to hold is the import `complexa
# generate` performs, so that is the assertion. Idempotent. Shared byte-for-byte with
# install.sh, which differs only in the value of HAIKU_VERSION.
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
    print_step "Installing Proteina-Complexa — aarch64 (GB10 / sm_121)"

    # WHY THIS EXISTS, AND WHAT IS AND IS NOT PROVEN.
    #
    # PC was deprecated here on 2026-07-29 with the reason "no CUDA jaxlib for
    # aarch64". That reason was disproved on 2026-09-18 (96a1f02): the CUDA
    # plugin does exist and gives `backend: gpu` on jax 0.4.29. The REAL blocker
    # was identified there instead -- jax 0.4.x cannot compile an AF2-class graph
    # for sm_121, aborting with `LLVM ERROR: Unsupported rounding mode for
    # conversion`.
    #
    # That blocker is now gone, twice over on this hardware: BindCraft 1 runs AF2
    # on the GPU here on jax[cuda12]==0.6.2 (9c29729), and BindCraft 2 runs on
    # jax-cuda13 0.11.1. PC's AF2 reward IS ColabDesign -- the same library -- so
    # it inherits the same fix. Hence jax 0.6.2 below instead of the jax[cpu]
    # 0.4.29 the manual Blackwell port used.
    #
    # NOT PROVEN: nobody has run this. It is assembled from the documented
    # five-blocker recipe plus the jax that works, and the smoke test at the end
    # is written to FAIL rather than flatter -- it runs a real AF2 forward pass,
    # because this repo has already once declared aarch64 support on the strength
    # of `jax reports gpu` plus a successful import, and been wrong.
    if ! command -v uv &>/dev/null && [[ ! -x "${HOME}/.local/bin/uv" ]]; then
        run_logged --retries 3 "Installing uv ${UV_VERSION}" bash -c "curl -fsSL https://astral.sh/uv/${UV_VERSION}/install.sh | sh" \
            || { print_fail "uv install failed"; return 1; }
    fi
    local UV="${HOME}/.local/bin/uv"
    command -v uv &>/dev/null && UV="$(command -v uv)"

    if [[ ! -d "${PROTEINA_COMPLEXA_DIR}" ]]; then
        run_logged --retries 3 "Cloning Proteina-Complexa" \
            git clone --depth 50 "${PROTEINA_COMPLEXA_REPO}" "${PROTEINA_COMPLEXA_DIR}" \
            || { print_fail "Clone failed"; return 1; }
        if [[ "${PROTEINA_COMPLEXA_COMMIT}" != "HEAD" ]]; then
            git -C "${PROTEINA_COMPLEXA_DIR}" checkout "${PROTEINA_COMPLEXA_COMMIT}" --quiet \
                || print_warn "Could not pin to ${PROTEINA_COMPLEXA_COMMIT} — using latest"
        fi
    fi

    # Three edits found as UNCOMMITTED state in a PC checkout on 2026-10-04, now
    # reproducible: the cu130 torch index (no aarch64 build on cu126), the apoe4_ntd target,
    # and the REMOVAL of a try/except that silently moved the AF2 reward to the CPU -- which
    # is the ~130x slowdown the tool's deprecation rests on, made invisible. See the patch's
    # docstring. Verified: wiping all three and re-running the patches reproduces them
    # byte-identically.
    print_step "Patching PC: torch index, apoe4_ntd target, no silent CPU reward"
    if python3 "${BINDERSCOUT_DIR}/install/patches/pc_targets_index_and_no_cpu_fallback.py" \
            "${PROTEINA_COMPLEXA_DIR}" --torch-index cu130; then
        print_ok "PC checkout patches applied (aarch64)"
    else
        print_warn "PC checkout patch reported a problem — inspect before trusting a PC run"
    fi


    # Upstream env/build_uv_env.sh is x86/cu126-pinned, so the venv is built here.
    #
    # --clear is load-bearing: without it `uv venv` REFUSES when a .venv already
    # exists ("A virtual environment already exists at `.venv`. Use --clear to
    # replace it") and the whole tool install fails at its first step. Measured on
    # a GB10 on 2026-10-03, where a venv from the pre-0.6.2 era was present: the installer
    # exited with "Proteina-Complexa failed to install" and the stale CPU-only
    # jax 0.4.29 venv was left in place. So "installable on aarch64 since
    # 2026-09-26" was only ever true of a box with NO prior PC venv -- i.e. never
    # re-installable, which is how the jax 0.6.2 fix failed to reach the one machine
    # it was written for. Reinstall means rebuild, matching every other tool here.
    run_logged "Creating uv venv (python 3.12)" \
        bash -c "cd '${PROTEINA_COMPLEXA_DIR}' && '${UV}' venv --clear --python 3.12 .venv" \
        || { print_fail "uv venv failed"; return 1; }

    local PCPIP=("${UV}" pip install --python "${PROTEINA_COMPLEXA_DIR}/.venv/bin/python" -q)

    # Blocker 1: torch. cu126 has no aarch64 build; cu130 is what this box runs.
    run_logged "Installing PyTorch (cu130, aarch64)" \
        "${PCPIP[@]}" torch torchvision --index-url https://download.pytorch.org/whl/cu130 \
        || { print_fail "PyTorch install failed"; return 1; }

    # --index-strategy unsafe-best-match is required, and the name overstates the risk.
    # PC's own pyproject carries `[tool.uv] extra-index-url = [download.pytorch.org/...]`,
    # and uv's default `first-index` strategy stops at the first index holding a package.
    # The torch index holds *some* tqdm but not the `tqdm==4.66.4` that proteinfoundation
    # pins, so resolution fails outright:
    #
    #   Because there is no version of tqdm==4.66.4 and proteinfoundation==1.1.0 depends
    #   on tqdm==4.66.4, we can conclude that proteinfoundation==1.1.0 cannot be used.
    #
    # uv's own hint names this flag. It lets a *subsequent* index (PyPI) supply the pinned
    # version instead of failing; both indexes here are ones we already install from, so
    # the dependency-confusion surface the default guards against is not widened.
    # Measured on a GB10 2026-10-03: without it the editable step is the second of two
    # independent reasons PC had never actually installed on this platform.
    run_logged "Installing Proteina-Complexa (editable)" \
        bash -c "cd '${PROTEINA_COMPLEXA_DIR}' && '${UV}' pip install --python .venv/bin/python -q --index-strategy unsafe-best-match -e ." \
        || { print_fail "PC editable install failed"; return 1; }

    # Blocker 2: torch_scatter has no aarch64 wheel and needs no compile here --
    # PC's only use is scatter_mean, which torch itself can do. A 2 KB shim beats
    # a source build of the whole package.
    local SHIM="${PROTEINA_COMPLEXA_DIR}/.venv/lib/python3.12/site-packages/torch_scatter.py"
    if [[ ! -f "${SHIM}" ]]; then
        cat > "${SHIM}" <<'SHIMPY'
"""Minimal torch_scatter stand-in — scatter_mean only.

Proteina-Complexa's sole torch_scatter reference is scatter_mean, and the real
package has no aarch64 wheel. torch's own scatter_add_ expresses it exactly, so
this avoids a source build of a CUDA extension for one function.
"""

import torch


def scatter_mean(src, index, dim=0, out=None, dim_size=None):
    if dim_size is None:
        dim_size = int(index.max()) + 1 if index.numel() else 0
    shape = list(src.shape)
    shape[dim] = dim_size
    total = torch.zeros(shape, dtype=src.dtype, device=src.device)
    count = torch.zeros(dim_size, dtype=src.dtype, device=src.device)
    idx = index
    while idx.dim() < src.dim():
        idx = idx.unsqueeze(-1)
    total.scatter_add_(dim, idx.expand_as(src), src)
    count.scatter_add_(0, index, torch.ones_like(index, dtype=src.dtype))
    count = count.clamp(min=1)
    while count.dim() < total.dim():
        count = count.unsqueeze(-1)
    result = total / count
    return result if out is None else out.copy_(result)
SHIMPY
        print_ok "torch_scatter shim written (scatter_mean only)"
    fi

    # Blocker 3, and the whole point of this function: the AF2 reward's JAX.
    # jax[cpu]==0.4.29 was the manual port's answer because 0.4.x cannot compile
    # AF2 for sm_121 at all. 0.6.2 can, and is the version BindCraft 1 uses here.
    #
    # DO NOT add upstream ColabDesign here. PC vendors its OWN fork and maps it in
    # pyproject.toml (`"community_models/colabdesign" = "colabdesign"`), so the editable
    # install above already provides `colabdesign`. That fork supports a `device` kwarg
    # (`community_models/colabdesign/af/model.py:35` does
    # `self._device = kwargs.pop("device", None)`) and PC's reward calls
    # `mk_afdesign_model(..., device=self.device)`. Upstream has no such parameter, so
    # installing it here SHADOWS the vendored fork and every `complexa generate` dies on
    # config instantiation with
    #   AssertionError("ERROR: the following inputs were not set: {'device': CudaDevice(id=0)}")
    # Measured on a GB10 2026-10-04: this step was installing upstream 1.1.3 over the fork,
    # which is why PC failed in 25-33 s no matter what else was fixed.
    run_logged "Installing jax[cuda12]==0.6.2 (AF2 reward)" \
        "${PCPIP[@]}" "jax[cuda12]==0.6.2" \
        || { print_fail "jax install failed"; return 1; }

    # The import must resolve INSIDE the checkout, not into site-packages. Anything that
    # pulls upstream colabdesign in as a transitive dependency reintroduces the shadowing
    # silently, and the symptom is a hydra error that names the dataloader instead.
    print_step "Checking colabdesign resolves to PC's vendored fork"
    PC_CD=$("${PROTEINA_COMPLEXA_DIR}/.venv/bin/python" -c \
        "import colabdesign,os;print(os.path.dirname(colabdesign.__file__))" 2>/dev/null) || PC_CD=""
    if [[ "${PC_CD}" == "${PROTEINA_COMPLEXA_DIR}"* ]]; then
        print_ok "colabdesign -> ${PC_CD}"
    else
        print_fail "colabdesign resolves to '${PC_CD:-<import failed>}', not PC's vendored fork."
        print_warn "Upstream ColabDesign has no 'device' kwarg; PC's reward passes one. Reinstall PC editable."
        return 1
    fi

    # After jax is in place: haiku's compatibility is with the jax that is installed NOW.
    _pin_complexa_haiku || return 1

    # Make the composite reward REFUSE rather than silently score 0.0 when a reward model
    # cannot execute. See the patch's own docstring: PC catches every reward exception,
    # reports it with warnings.warn, and its CLI runs python with -W ignore -- so an
    # unusable AF2 reward produces a completed search full of zeros that exits 0. Measured
    # on a GB10 2026-10-04, where that cost a retracted throughput result.
    print_step "Patching PC: a reward that cannot be computed must not be 0.0"
    if python3 "${BINDERSCOUT_DIR}/install/patches/pc_reward_refuses_when_every_model_fails.py" \
            "${PROTEINA_COMPLEXA_DIR}"; then
        print_ok "PC composite reward now refuses on total failure"
    else
        print_warn "Could not patch PC's composite reward — an unusable reward model will score 0.0 silently"
    fi

    # jax 0.6.2 is what lets AF2 compile for sm_121, and it removed what PC's VENDORED ColabDesign
    # (1.1.1.1) still calls: the jax.tree_* aliases and jax.clear_backends. Without this the AF2
    # reward raises on its first score. See the patch's own docstring.
    print_step "Patching PC: vendored ColabDesign and the AF2 reward on jax 0.6"
    if python3 "${BINDERSCOUT_DIR}/install/patches/pc_jax_compat.py" "${PROTEINA_COMPLEXA_DIR}"; then
        print_ok "PC's AF2 reward is compatible with jax 0.6"
    else
        print_warn "Could not patch PC for jax 0.6 — its AF2 reward will fail (and the composite reward will refuse)"
    fi

    # Blocker 4/5 and the rest of the manual recipe.
    run_logged "Installing biotite 1.6.0 + graphein" \
        "${PCPIP[@]}" "biotite==1.6.0" graphein \
        || print_warn "biotite/graphein install failed — some PC paths may not import"

    # atomworks is PINNED and its failure is FATAL, unlike the two above. It used to be
    # installed unpinned on this line with only a print_warn, and atomworks 3.0.0
    # (2026-10-05) deleted AtomSelectionStack, which
    # src/proteinfoundation/utils/pdb_utils.py imports at module level -- so every fresh
    # install from that date died at the first generate step with
    # `ImportError: cannot import name 'AtomSelectionStack'`, having reported success.
    # No extras, exactly as the unpinned line had none: `atomworks[openbabel]` would
    # resolve the plain `openbabel` sdist and compile the whole C++ toolkit here, which
    # is what the openbabel-wheel step below exists to avoid.
    run_logged "Installing atomworks==${ATOMWORKS_VERSION}" \
        "${PCPIP[@]}" "atomworks==${ATOMWORKS_VERSION}" \
        || { print_fail "Could not install atomworks==${ATOMWORKS_VERSION} — Proteina-Complexa cannot generate"; return 1; }
    # Assert the SYMBOL, not the version number — the symbol is what disappeared, and a
    # version check would pass on any future release that drops it again.
    "${PROTEINA_COMPLEXA_DIR}/.venv/bin/python" -c \
        "from atomworks.io.utils.selection import AtomSelectionStack" 2>/dev/null \
        || { print_fail "atomworks ${ATOMWORKS_VERSION} has no AtomSelectionStack — Proteina-Complexa cannot generate"; return 1; }
    print_ok "atomworks ${ATOMWORKS_VERSION} provides AtomSelectionStack"

    # openbabel is a HARD requirement even for protein-only binder design, despite the
    # name of the module that pulls it in. `gen_dataset.py:15` imports
    # `atomworks_ligand_transforms`, which imports
    # `atomworks.ml.transforms.openbabel_utils`, which does a top-level
    # `from openbabel import openbabel, pybel`. There is no ligand in a binder run and no
    # guard on the import, so without openbabel every `complexa generate` dies on config
    # instantiation with hydra's unhelpful
    #   Error locating target 'proteinfoundation.datasets.gen_dataset.collate_fn'
    # which names a symbol that exists and says nothing about the missing module.
    #
    # `openbabel-wheel` is the prebuilt distribution (3.1.1.23 has an aarch64 cp312 wheel);
    # plain `openbabel` resolves to an sdist that would compile the whole C++ toolkit.
    run_logged "Installing openbabel-wheel (atomworks imports it unconditionally)" \
        "${PCPIP[@]}" openbabel-wheel \
        || { print_fail "openbabel-wheel install failed — complexa generate cannot instantiate its dataloader"; return 1; }

    # THE SMOKE TEST, and it is deliberately narrow.
    #
    # `jax.devices("gpu")` succeeding proves nothing -- that check plus a clean
    # import is exactly what made this repo claim BindCraft ran on aarch64 when it
    # did not. What actually failed on jax 0.4.x was XLA's LOWERING of a bf16
    # conversion for sm_121 ("Unsupported conversion from bf16 to f16" /
    # "Unsupported rounding mode for conversion"), and ColabDesign runs AF2 in
    # bf16 by default. So this compiles and runs a jitted bf16 graph, which
    # exercises that path without needing the ~4 GB of AF2 parameters.
    #
    # It does NOT prove a full AF2 pass, let alone throughput. Both remain to be
    # confirmed on the box -- see the closing note.
    print_step "Smoke test: compiling a jitted bf16 graph on this GPU"
    # XLA_PYTHON_CLIENT_PREALLOCATE=false is NOT a tuning nicety here -- without it this
    # smoke test reports a false XLA/LLVM failure on the exact platform it was written for.
    # On GB10 the GPU pool IS system RAM (121.7 GiB), and jax takes its 0.75 default
    # fraction as a reservation at import, so a test needing a few MB reserves ~91 GiB and
    # the kernel OOM-killer takes the process. Measured on a GB10 2026-10-03: the script
    # printed "jax 0.6.2 | backend gpu", "bf16 graph compiled and ran: 128.000" and
    # "colabdesign imports", then exited **137** (SIGKILL) at shutdown -- and the installer,
    # seeing non-zero, declared "the XLA/LLVM blocker is NOT resolved here". With
    # preallocation off the identical script exits 0. So this guard, written to stop us
    # overclaiming aarch64 support, was instead attributing an out-of-memory kill to the
    # bf16 lowering, and would have kept Proteina-Complexa deprecated on a false diagnosis.
    if XLA_PYTHON_CLIENT_PREALLOCATE=false "${PROTEINA_COMPLEXA_DIR}/.venv/bin/python" - <<'SMOKE'
import sys

import jax
import jax.numpy as jnp

print(f"  jax {jax.__version__} | backend {jax.default_backend()}")
if jax.default_backend() != "gpu":
    print("  FAIL: jax has no GPU backend", file=sys.stderr)
    sys.exit(1)
print(f"  device: {jax.devices()[0]}")


@jax.jit
def _bf16_graph(x):
    # A convert + matmul + reduction in bf16 -- the lowering that aborted on 0.4.x.
    y = x.astype(jnp.bfloat16)
    z = jnp.einsum("ij,jk->ik", y, y.T)
    return jax.nn.softmax(z.astype(jnp.float32), axis=-1).sum()

out = float(_bf16_graph(jnp.ones((128, 128), dtype=jnp.float32)))
print(f"  bf16 graph compiled and ran: {out:.3f}")

try:
    import colabdesign  # noqa: F401

    print("  colabdesign imports")
except Exception as exc:  # pragma: no cover
    print(f"  FAIL: colabdesign does not import: {exc}", file=sys.stderr)
    sys.exit(1)

# `import proteinfoundation` is NOT a check: that package's __init__ imports nothing, so
# it stayed green through the whole atomworks 3.x breakage. pdb_utils is the module that
# actually broke -- it imports AtomSelectionStack at module level and uses it for every
# contig -- so import THAT.
try:
    import proteinfoundation.utils.pdb_utils  # noqa: F401

    print("  proteinfoundation.utils.pdb_utils imports")
except Exception as exc:  # pragma: no cover
    print(f"  FAIL: proteinfoundation.utils.pdb_utils does not import: {exc}", file=sys.stderr)
    sys.exit(1)
SMOKE
    then
        print_ok "bf16 lowering works on this GPU — the jax 0.4.x blocker is gone"
    else
        print_fail "The bf16 graph FAILED to compile — the XLA/LLVM blocker is NOT resolved here."
        print_warn "Do NOT treat PC as operable. Capture the error and reopen docs/plans.md."
        return 1
    fi

    print_ok "Proteina-Complexa installed (aarch64) — UNVALIDATED end-to-end; run a short MCTS to confirm throughput"
}


install_tmprot() {
    print_step "Installing TmProt 1.0 melting-temperature screen (binder-eval-tmprot env) — aarch64"

    # PORTED FROM install.sh VERBATIM, and it needs no aarch64 deltas -- which is
    # why its absence here was an oversight rather than a decision. The env spec
    # says "Platform: any. Sequence-only -- no GPU required", and torch comes from
    # upstream's own pyproject via pip.
    #
    # The usual aarch64 trap does NOT bite: plain PyPI torch is CPU-only here, and
    # for TmProt that is fine. It is the opposite of the BoltzGen case, where CPU
    # torch was a silent regression -- this screen is CPU-capable by design, and
    # advisory besides.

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
    print_step "Installing SoluProt 1.0 solubility screen (aarch64 — binder-eval-soluprot env)"
    ensure_conda_in_path

    if [[ ! -d "${EVALUATOR_DIR}" ]]; then
        print_fail "Evaluator directory not found at ${EVALUATOR_DIR}"
        return 1
    fi

    # 1. Create the env imperatively (the pinned soluprot_environment.yml is
    #    unsatisfiable on aarch64). scikit-learn 0.20.4 is built from source so
    #    the 0.20.1 model pickle predicts correctly; numpy is held at 1.17.5
    #    (build-compatible with that sklearn) across the runtime-dep install.
    # Treat the env as ready only if it imports the full SoluProt stack; an
    # interrupted earlier run can leave the env created but without sklearn /
    # biopython, which the bare env_exists check would wrongly skip past.
    if env_exists binder-eval-soluprot \
        && "${CONDA_CMD}" run -n binder-eval-soluprot python -c "import sklearn, Bio, pandas" >/dev/null 2>&1; then
        print_warn "Conda environment 'binder-eval-soluprot' already complete — skipping creation."
    else
        if env_exists binder-eval-soluprot; then
            print_warn "Existing 'binder-eval-soluprot' env is incomplete (interrupted install?) — rebuilding."
            run_logged "Removing incomplete binder-eval-soluprot env" \
                "${CONDA_CMD}" env remove -n binder-eval-soluprot -y || true
        fi
        print_step "Creating binder-eval-soluprot conda env (Python 3.7, aarch64 pins)"
        run_logged "Creating binder-eval-soluprot conda env" \
            "${CONDA_CMD}" create -n binder-eval-soluprot -y -c conda-forge \
            python=3.7 numpy=1.17.5 scipy cython joblib pip \
            || { print_fail "Failed to create binder-eval-soluprot conda env"; return 1; }
        run_logged "Building scikit-learn 0.20.4 from source (matches model pickle)" \
            "${CONDA_CMD}" run -n binder-eval-soluprot \
            pip install --no-build-isolation "scikit-learn==0.20.4" \
            || { print_fail "Failed to build scikit-learn 0.20.4 (needs a C/C++ toolchain)"; return 1; }
        run_logged "Installing SoluProt runtime deps (biopython 1.78, pandas<1.4, blast)" \
            "${CONDA_CMD}" install -n binder-eval-soluprot -y -c conda-forge -c bioconda \
            numpy=1.17.5 "pandas<1.4" biopython=1.78 tqdm blast \
            || { print_fail "Failed to install SoluProt runtime deps"; return 1; }
    fi

    # 2. Fetch and unpack SoluProt's distribution.
    mkdir -p "${SOLUPROT_DIR}"
    local zip_path="${SOLUPROT_DIR}/soluprot.zip"
    if [[ -f "${SOLUPROT_DIR}/soluprot.py" ]]; then
        print_ok "SoluProt distribution already present at ${SOLUPROT_DIR}"
    else
        print_step "Downloading SoluProt 1.0 from Loschmidt Lab"
        if ! run_logged --retries 3 "Downloading soluprot.zip" \
            curl -fsSL -o "${zip_path}" "${SOLUPROT_ZIP_URL}"; then
            print_fail "Failed to download SoluProt from Loschmidt Lab."
            print_warn "  Manual download: https://loschmidt.chemi.muni.cz/soluprot/?page=download"
            print_warn "  Unpack into:     ${SOLUPROT_DIR}"
            return 1
        fi
        if ! run_logged "Unpacking soluprot.zip" \
            unzip -q -o "${zip_path}" -d "${SOLUPROT_DIR}"; then
            print_fail "Failed to unpack soluprot.zip — is 'unzip' installed?"
            return 1
        fi
        local nested
        nested="$(find "${SOLUPROT_DIR}" -mindepth 1 -maxdepth 1 -type d | head -1)"
        if [[ -n "${nested}" ]] && [[ -f "${nested}/soluprot.py" ]]; then
            mv "${nested}"/* "${SOLUPROT_DIR}/"
            rmdir "${nested}" 2>/dev/null || true
        fi
        rm -f "${zip_path}"
    fi

    # 3. Patch SoluProt's source for biopython>=1.78 and the usearch_global
    #    command spelling.
    _patch_soluprot_source || { print_fail "Failed to patch SoluProt source for aarch64"; return 1; }

    # Sanity-check the bundle actually contains the model we use (the --help
    # smoke test below loads no model, so verify it here).
    if [[ ! -f "${SOLUPROT_DIR}/data/grad_clf_v1_tc_notmhmm.pkl" ]]; then
        print_fail "SoluProt model missing at ${SOLUPROT_DIR}/data/grad_clf_v1_tc_notmhmm.pkl — incomplete download?"
        return 1
    fi

    # 4. Build USEARCH v12 for the identity feature. SoluProt cannot score
    #    without it (it aborts on a USEARCH failure), so a missing binary is a
    #    hard install failure — the --help smoke test below would NOT catch it
    #    (argparse exits before the USEARCH path runs).
    if _resolve_usearch >/dev/null; then
        print_ok "USEARCH binary present ($(_resolve_usearch))"
    else
        _build_usearch_v12 || true
        if ! _resolve_usearch >/dev/null; then
            print_fail "USEARCH is required for SoluProt's identity feature and could not be built."
            print_warn "  Install a C/C++ toolchain (git make g++) and re-run, or place a 'usearch.aarch64'"
            print_warn "  binary at ${SOLUPROT_DIR}/usearch.aarch64 (or on PATH), then re-run --tool soluprot."
            print_warn "  Source: ${USEARCH12_REPO} (GPLv3)."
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
        print_warn "  Install it with: bash install/install_aarch.sh --tool evaluator   (or --tool all)"
    fi

    # 6. Smoke test: SoluProt's own (patched) entry script imports cleanly here.
    smoke_test "soluprot.py --help" \
        "${CONDA_CMD}" run -n binder-eval-soluprot python "${SOLUPROT_DIR}/soluprot.py" --help \
        || return 1

    # 7. Shortcut.
    print_step "Installing soluprot shortcut"
    _write_soluprot_shortcut
    print_ok "Shortcut installed at ${SHORTCUTS_DIR}/soluprot"

    echo ""
    print_ok "SoluProt (aarch64) ready: scikit-learn 0.20.4 (source build), biopython 1.78 (patched), --no_tmhmm model"
    print_ok "  Citation:  Hon et al. 2021, Bioinformatics 37(1):23-28 | License: academic (commercial via Enantis)"
    print_ok "  USEARCH:   open-source v12 ${USEARCH12_REPO} (GPLv3) | Threshold: 0.5 (paper default)"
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

if [[ $# -eq 0 ]]; then
    echo "SoluProt: binder-compare runs in 'binder-eval'; soluprot.py runs in 'binder-eval-soluprot'."
    echo "Usage:"
    echo "  soluprot --sequences seqs.fasta -o soluprot.csv [--threshold 0.5]"
    echo "  (aarch64: uses the --no_tmhmm model + open-source USEARCH v12 automatically.)"
    exec "${CONDA_CMD}" run --live-stream -n binder-eval-soluprot bash
fi
exec "${CONDA_CMD}" run --live-stream -n binder-eval binder-compare filter-soluprot "$@"
SOLUPROTEOF
    chmod +x "${SHORTCUTS_DIR}/soluprot"
}

# ─── Main ─────────────────────────────────────────────────────────────────────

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
# aarch64 has two more than x86_64, because PyPI publishes fewer wheels for it --
# which is the whole reason this list is per-installer rather than shared.
TOOLCHAIN_TOOLS=(
    "DO_SOLUPROT|SoluProt|source-builds scikit-learn 0.20.4 AND open-source USEARCH v12"
    "DO_AF3|AlphaFold 3|pip-builds alphafold3 from the pinned clone, including its C++ extension"
    "DO_PROTEINA_COMPLEXA|Proteina-Complexa|builds cpdb-protein in its uv venv"
    "DO_PROTEIN_HUNTER|Protein-Hunter|gemmi 0.6.5 has no aarch64 wheel and builds from its sdist"
    "DO_BINDCRAFT2|BindCraft 2|biotraj has no aarch64 wheel and compiles here"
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
# remedy it prints -- gxx_linux-aarch64 into a throwaway build env -- provides
# ONLY those. The USEARCH build then demanded a literal `g++` and refused, so a
# box that followed the installer's own advice passed preflight and failed at the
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
    [[ "${DO_BINDCRAFT2}" == true ]]        && need=$(( need + 12 ))  # jax+cuda wheels; AF2 params reused
    [[ "${DO_PROTEIN_HUNTER}" == true ]]    && need=$(( need + 14 ))  # torch + vendored Boltz-2 + PyRosetta (1.5 GB conda pkg)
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

# ── Verification (ported from install.sh) ────────────────────────────────────
# This file had NO --verify at all until 2026-09-27: `binderscout install --tool
# all --verify` dispatches here on aarch64 (binderscout.py:124) and died with
# "Unknown option: --verify", so Spark -- the platform where installs are most
# fragile -- was the one platform with no way to audit an install. A comment
# further up already pointed the reader at verify_tool() that did not exist here.
#
# The functions below are byte-identical copies of install.sh's, and
# tests/test_installers_do_not_drift.py asserts they stay identical. Every path
# they touch (BINDCRAFT_DIR, MOSAIC_DIR, FOUNDRY_WEIGHTS_DIR, the conda env
# names) is already defined in this file with the same meaning, so there is
# nothing platform-specific to fork -- and forking them is exactly how the
# aarch64 copy of a check rots, which is the defect this file keeps producing.
#
# NOTE: unvalidated on aarch64 hardware. It installs nothing and is opt-in, so
# the risk is a wrong verdict, not a broken install.
#
# VERIFY_REASON carries the explanation for the caller to print.
VERIFY_REASON=""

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
_env_refold_cli_ok() {
    local env="$1" sub="$2"
    bs_env_lookup "${CONDA_BASE}" "${env}" || return 1
    ( cd / && "${BS_ENV_PREFIX}/bin/binder-compare" "${sub}" --help ) >/dev/null 2>&1
}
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
    local spec tool flag _fn mkey unselected
    for spec in "${TOOL_REGISTRY[@]}"; do
        IFS='|' read -r flag tool _fn _dflt _desc <<< "${spec}"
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
# Ported from install.sh so that `--repair` means the same thing on both
# platforms: the README and CLAUDE.md document the flag without an arch caveat,
# and before this that documented command hit this file's catch-all arm and
# exited 1 on every DGX Spark.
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

# _write_cli_shortcut
# The top-level CLI shim. The installer wrote eleven per-tool shortcuts and never
# this one, so after the 2.0 rename a pre-rename `bindmaster` on PATH execs the
# deleted bindmaster.py (exit 2, which reads like a broken checkout rather than a
# rename) and re-running the installer could not repair it.
_write_cli_shortcut() {
    mkdir -p "${SHORTCUTS_DIR}"
    cat > "${SHORTCUTS_DIR}/binderscout" <<CLIEOF
#!/bin/bash
# BinderScout CLI shortcut
exec python3 "${BINDERSCOUT_DIR}/binderscout.py" "\$@"
CLIEOF
    chmod +x "${SHORTCUTS_DIR}/binderscout"
    print_ok "CLI shortcut installed at ${SHORTCUTS_DIR}/binderscout"
    # Remove the pre-rename shim only when it is ours: a shortcut of that name
    # pointing anywhere else is not this installer's to delete.
    if [[ -f "${SHORTCUTS_DIR}/bindmaster" ]] \
       && grep -q "bindmaster.py" "${SHORTCUTS_DIR}/bindmaster" 2>/dev/null; then
        rm -f "${SHORTCUTS_DIR}/bindmaster"
        print_ok "Removed stale ${SHORTCUTS_DIR}/bindmaster (it execs the deleted bindmaster.py)"
    fi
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
    echo -e "${BOLD}=== BinderScout Installer — DGX Spark (aarch64) — $(date) ===${RESET}"
    echo -e "Platform: ${ARCH} | CUDA: ${CUDA_VERSION} | Standalone: ${STANDALONE}"

    check_arch
    # Everything that can refuse -- a missing C compiler, a licence not shown or not accepted --
    # refuses here, before conda is detected (which may fetch a Miniforge) or anything is created.
    # After check_arch (which fetches nothing), so a wrong-architecture run is refused before it
    # shows a licence.
    protenix_early_gate || exit 1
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
        local _name _ver
        _name="$(basename "${CONDA_CMD}")"; _ver="$("${CONDA_CMD}" --version 2>/dev/null | awk '{print $2}')"
        print_ok "${_name} ${_ver} at: ${CONDA_BASE}"
        if [[ "${CONDA_BASE}" == "${LOCAL_CONDA_DIR}" ]]; then
            print_ok "Standalone mode — all environments local to ${BINDERSCOUT_DIR}"
        fi
        resolve_env_names
    fi
    check_tools_dir

    print_tool_status

    if [[ "${TOOL_SPECIFIED}" == false ]]; then
        if [[ "${UNINSTALL_MODE}" == true ]]; then
            print_fail "--uninstall requires --tool <tool|all>"
            exit 1
        fi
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
        # `all` now covers AF3 and SoluProt, but once left them out, and then their
        # envs — plus alphafold3/ and Evaluator/tools/soluprot — survived an
        # "uninstall everything" while the script still said it was complete; so they
        # stay re-asserted here.
        if [[ "${TOOL_ALL}" == true ]]; then
            DO_AF3=true
            DO_ESMFOLD2=true
            DO_SOLUPROT=true
            # …and the five opt-in tools, which `--tool all` never installs on this
            # platform but which an "uninstall everything" must still reach: without
            # these, BindCraft2/, the RFD3 and Protein-Hunter envs, the Complexa venv
            # and the TmProt env all survived and the script still said it was done.
            DO_RFD3=true
            DO_RFD4=true
            DO_PROTEINA_COMPLEXA=true
            DO_BINDCRAFT2=true
            DO_PROTEIN_HUNTER=true
            DO_TMPROT=true
            DO_PROTENIX=true
        fi

        # Driven from a flag|tool|label table rather than one `&&` line per tool:
        # the per-tool lines silently omitted five of the thirteen, and a flag whose
        # tool name uninstall_tool does not know now lands in failed_uninstalls via
        # its `*)` arm instead of passing for success.
        local failed_uninstalls=() spec flag tool label
        for spec in \
            "DO_BINDCRAFT|bindcraft|BindCraft" \
            "DO_BOLTZGEN|boltzgen|BoltzGen" \
            "DO_MOSAIC|mosaic|Mosaic" \
            "DO_EVALUATOR|evaluator|Evaluator" \
            "DO_PXDESIGN|pxdesign|PXDesign" \
            "DO_RFD3|rfd3|RFD3" \
            "DO_RFD4|rfd4|RFD4-Proteina" \
            "DO_PROTEINA_COMPLEXA|proteina-complexa|Proteina-Complexa" \
            "DO_BINDCRAFT2|bindcraft2|BindCraft 2" \
            "DO_PROTEIN_HUNTER|protein-hunter|Protein-Hunter" \
            "DO_AF3|af3|AF3" \
            "DO_ESMFOLD2|esmfold2|ESMFold2" \
            "DO_SOLUPROT|soluprot|SoluProt" \
            "DO_TMPROT|tmprot|TmProt" \
            "DO_PROTENIX|protenix|Protenix"
        do
            IFS='|' read -r flag tool label <<< "${spec}"
            [[ "${!flag}" == true ]] || continue
            # Without conda a conda-backed tool's env can be neither found nor removed:
            # nothing was touched, so its marker stays and the tool is reported as failed.
            if [[ "${NO_CONDA}" == true ]] && _tool_needs_conda "${tool}"; then
                print_fail "${label}: conda not found, so its conda env was not removed (nothing of it was changed)."
                failed_uninstalls+=("${label}")
                continue
            fi
            # Clear the marker whether or not the removal reported success: the env
            # is gone or damaged either way, so leaving a success marker behind
            # would make `--uninstall --tool rfd3` the new way to get a tool that
            # claims to be installed and is not.
            local _key="${flag#DO_}"
            clear_tool_mark "${_key,,}"
            uninstall_tool "${tool}" || failed_uninstalls+=("${label}")
        done

        # The CLI shim belongs to no tool, so no arm owns it. Remove it only when
        # everything is going, along with a stale pre-rename `bindmaster` — which
        # execs the deleted bindmaster.py and would otherwise stay on PATH forever.
        if [[ "${TOOL_ALL}" == true ]]; then
            rm -f "${SHORTCUTS_DIR}/binderscout"
            if [[ -f "${SHORTCUTS_DIR}/bindmaster" ]] \
               && grep -q "bindmaster.py" "${SHORTCUTS_DIR}/bindmaster" 2>/dev/null; then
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
        # Pre-rename envs (2.0 renamed bindmaster_* -> binderscout_*). Nothing in
        # the 2.0 tree names them any more, so an operator reclaiming space had no
        # pointer to them at all — name them with their size.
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
    [[ "${DO_RFD3}"      == true ]] && (( total++ ))
    [[ "${DO_RFD4}"      == true ]] && (( total++ ))
    [[ "${DO_PROTEINA_COMPLEXA}" == true ]] && (( total++ ))
    [[ "${DO_BINDCRAFT2}" == true ]] && (( total++ ))
    [[ "${DO_PROTEIN_HUNTER}" == true ]] && (( total++ ))
    [[ "${DO_AF3}"       == true ]] && (( total++ ))
    [[ "${DO_ESMFOLD2}"  == true ]] && (( total++ ))
    [[ "${DO_SOLUPROT}"  == true ]] && (( total++ ))
    [[ "${DO_TMPROT}"    == true ]] && (( total++ ))
    [[ "${DO_PROTENIX}"  == true ]] && (( total++ ))

    local failed_tools=()
    FAILED_EXAMPLES=()   # populated by install functions on example failure

    [[ "${DO_BINDCRAFT}" == true ]] && { (( step++ )); echo -e "\n${BOLD}[${step}/${total}] BindCraft${RESET}"; run_install_step bindcraft install_bindcraft || failed_tools+=("BindCraft"); }
    [[ "${DO_BOLTZGEN}"  == true ]] && { (( step++ )); echo -e "\n${BOLD}[${step}/${total}] BoltzGen${RESET}";  run_install_step boltzgen install_boltzgen  || failed_tools+=("BoltzGen");  }
    [[ "${DO_MOSAIC}"    == true ]] && { (( step++ )); echo -e "\n${BOLD}[${step}/${total}] Mosaic${RESET}";    run_install_step mosaic install_mosaic    || failed_tools+=("Mosaic");    }
    [[ "${DO_EVALUATOR}" == true ]] && { (( step++ )); echo -e "\n${BOLD}[${step}/${total}] Evaluator${RESET}"; run_install_step evaluator install_evaluator || failed_tools+=("Evaluator"); }
    [[ "${DO_PXDESIGN}"  == true ]] && { (( step++ )); echo -e "\n${BOLD}[${step}/${total}] PXDesign${RESET}";  run_install_step pxdesign install_pxdesign  || failed_tools+=("PXDesign"); }
    [[ "${DO_RFD3}"      == true ]] && { (( step++ )); echo -e "\n${BOLD}[${step}/${total}] RFD3${RESET}"; run_install_step rfd3 install_rfd3 || failed_tools+=("RFD3"); }
    # Always a refusal on this platform (see install_rfd4): it is reached only by
    # an explicit --tool rfd4, and it lands in failed_tools so the run exits non-zero.
    [[ "${DO_RFD4}"      == true ]] && { (( step++ )); echo -e "\n${BOLD}[${step}/${total}] RFD4-Proteina${RESET}"; run_install_step rfd4 install_rfd4 || failed_tools+=("RFD4-Proteina"); }
    [[ "${DO_PROTEINA_COMPLEXA}" == true ]] && { (( step++ )); echo -e "\n${BOLD}[${step}/${total}] Proteina-Complexa${RESET}"; run_install_step proteina_complexa install_proteina_complexa || failed_tools+=("Proteina-Complexa"); }
    # Opt-in on this platform, so an unresolvable source is always a hard failure:
    # nothing reaches this line without an explicit --tool bindcraft2.
    [[ "${DO_BINDCRAFT2}" == true ]] && { (( step++ )); echo -e "\n${BOLD}[${step}/${total}] BindCraft 2${RESET}"; run_install_step bindcraft2 install_bindcraft2 || failed_tools+=("BindCraft 2"); }
    [[ "${DO_PROTEIN_HUNTER}" == true ]] && { (( step++ )); echo -e "\n${BOLD}[${step}/${total}] Protein-Hunter${RESET}"; run_install_step protein_hunter install_protein_hunter || failed_tools+=("Protein-Hunter"); }
    [[ "${DO_AF3}"       == true ]] && { (( step++ )); echo -e "\n${BOLD}[${step}/${total}] AlphaFold 3${RESET}"; run_install_step af3 install_af3 || failed_tools+=("AF3"); }
    [[ "${DO_ESMFOLD2}"  == true ]] && { (( step++ )); echo -e "\n${BOLD}[${step}/${total}] ESMFold2${RESET}"; run_install_step esmfold2 install_esmfold2 || failed_tools+=("ESMFold2"); }
    [[ "${DO_SOLUPROT}"  == true ]] && { (( step++ )); echo -e "\n${BOLD}[${step}/${total}] SoluProt 1.0${RESET}"; run_install_step soluprot install_soluprot || failed_tools+=("SoluProt"); }
    [[ "${DO_TMPROT}"    == true ]] && { (( step++ )); echo -e "\n${BOLD}[${step}/${total}] TmProt 1.0${RESET}"; run_install_step tmprot install_tmprot || failed_tools+=("TmProt"); }
    [[ "${DO_PROTENIX}"  == true ]] && { (( step++ )); echo -e "\n${BOLD}[${step}/${total}] Protenix ${PROTENIX_VERSION}${RESET}"; run_install_step protenix install_protenix || failed_tools+=("Protenix"); }

    echo ""
    echo -e "${BOLD}=== Installation Summary ===${RESET}"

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
    _write_cli_shortcut
    echo ""
    echo -e "Shortcuts available in ${SHORTCUTS_DIR}:"
    echo -e "  ${GREEN}binderscout${RESET} — the BinderScout CLI (install / configure / evaluate)"
    [[ "${DO_BINDCRAFT}" == true ]] && echo -e "  ${GREEN}bindcraft${RESET}  — open BindCraft shell"
    [[ "${DO_BOLTZGEN}"  == true ]] && echo -e "  ${GREEN}boltzgen${RESET}   — open BoltzGen shell"
    [[ "${DO_MOSAIC}"    == true ]] && echo -e "  ${GREEN}mosaic${RESET}     — open Mosaic shell"
    [[ "${DO_EVALUATOR}" == true ]] && echo -e "  ${GREEN}evaluate${RESET}   — launch evaluation wizard"
    [[ "${DO_PXDESIGN}"  == true ]] && echo -e "  ${GREEN}pxdesign${RESET}   — open PXDesign shell"
    # Shortcuts dir on PATH: ~/.bashrc only for an interactive install or --add-to-path
    _persist_shortcuts_path
    echo ""
    echo -e "Full log: ${LOG_FILE}"

    [[ ${#failed_tools[@]} -gt 0 ]] && exit 1 || exit 0
}

main
