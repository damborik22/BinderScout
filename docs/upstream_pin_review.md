# Upstream pin review — every pinned tool, 2026-12-13

A survey of what upstream changed since each pin in `install/install.sh` and
`install/install_aarch.sh`, and whether any of it is worth taking. Eight reviewers, one per
component group, with every non-skip finding re-checked by a second reader against primary
sources (upstream git history, PyPI and HF metadata, and our own code).

**Nothing was installed, nothing was bumped and no GPU ran.** Claims are about source,
signatures and declared dependencies. Where a reviewer could not reach a primary source it is
marked unverified, and those marks are load-bearing: an upstream commit message is not a
measurement on our hardware.

The Mosaic pin has its own document, `docs/mosaic_upstream_review.md` (verdict: do not bump in
place; it is a port, not a bump). The two are coupled through `esm2quinox` — see §9.

---

## Summary table

| Component | Our pin | Upstream now | Behind | Verdict |
|---|---|---|---|---|
| ESMFold2 (biohub `esm`) | v3.3.0 + forked transformers | **v3.5.1**, 2026-12-04 | 36 commits | **Port it** — removes the forked dependency |
| BindCraft 2 | `v1.0.1` (`5342aef`) | **v1.0.4**, head 2026-11-22 | 145 commits | **Bump** — fixes our GB10 crash by name |
| BoltzGen | `da0f092`, 2026-02-17 | v0.3.2 (+153 more to head) | 165 commits | **Bump to v0.3.2 only** |
| Protein-Hunter | `d4bd951`, 2025-12-20 | `a3e048e`, 2026-06-15 | 4 commits | **Bump** — one real fix |
| RFD4-Proteina | `aaccdd2`, 2026-10-22 | head +11 | 11 commits | Hold the pin; **fix two docs/constraints** |
| RFD3 (`rc-foundry`) | 0.1.9 | 1.0.0, 2026-11-25 | 102 commits | Hold; plan 1.0.0 as its own job |
| AlphaFold 3 | `fd39d2c` (v3.0.3.dev) | v3.0.5, 2026-10-30 | 189 commits | Hold; one commit worth testing |
| BindCraft 1 | `7cd4ace`, 2026-04-17 | `7713aa0`, 2026-09-21 | 6 commits | **Hold** — dormant, we already patch it |
| PXDesign | `f788441` | identical | **0** | No change exists |
| Protenix (2nd engine) | 1.1.0 | 2.0.0 | 1 release | **Excluded on licence** |
| Proteina-Complexa | `32b71ae`, 2026-03-23 | `618a5a0`, 2026-11-11 | 44 commits | Hold — none of our blockers moved |
| TmProt | `v1.0.1` | `v1.0.1` | 0 | No change |
| usearch12 | `328c59e` | +1 commit | 1 | No change worth taking |
| `esm2quinox` | 0.1.0 | 0.2.0 | — | Blocked on the Mosaic pin |
| `uv` | 0.11.7 | 0.13.15 | — | No forcing function |
| PyRosetta | 2026.29 quarterly | 2026.29 | 0 | Already the newest |

---

## 1. ESMFold2: the biohub fork dependency is gone upstream

**The most valuable finding in this survey.** Biohub `esm` **v3.5.1** (2026-12-04) deletes the
dependency on the biohub `transformers` fork — the git URL that 404s, and the reason one of our
three x86_64 machines cannot run this engine at all. It replaces it with mainline
`transformers>=5.16.0` and vendors the ESMFold2 implementation inside the SDK
(`esm/models/esmfold2/`).

Our call shape survives: `EsmFold2Model`, `ESMFold2InputBuilder`, `ProteinInput` are all
exported and `from_pretrained(..., load_esmc=False)` still exists.

This also explains the three-box discrepancy exactly: mainline `transformers` gained
`models/esmfold2` in PR #46419 (2026-08-20), first shipped in **v5.16.0**, and the boxes that
"have it" report 4.57.6 — which predates the port. Mainline's class has no `load_esmc`, so the
`esm` SDK is the only viable route, not plain mainline transformers.

**Cost: it is a port, not a pin bump.** `Evaluator/scripts/refold_esmfold2.py` imports the
classes from the fork's module path, and the env spec changes. Verdict **adopt**, effort large.

Also upstream, and separate from the port: fp8 ESMC storage (~6 GB against our measured 11.8 GiB
resident), post-forward offload, `set_memory_mode('big')` and fused kernels. These are levers,
not a solved problem — upstream's own cookbook still measures 19,682 MB peak for a 644-residue
fold at default settings, and 19,795 MB with `fused`. Four ESMFold2 bug fixes on the
transformers side (ligand iPLDDT, `distogram_head` fp32, MSA-encoder) are 5.x-only and therefore
unreachable until the port happens; whether the vendored copy in v3.5.1 carries equivalents is
unverified.

## 2. BindCraft 2: upstream fixed our GB10 blocker, by name

First, the discrepancy flagged before the survey **does not exist**: `git tag --points-at HEAD`
and `git ls-remote --tags` both put `v1.0.1` at `5342aef`. The installed tree is the pinned tag;
the 2026-09-21 date is just that tag's commit date.

Commit `3a84a6b` (2026-10-05, "Let one unreadable card not end the campaign") rewrites
`design_gpu_memory_gb()` in `bindcraft/design_workers.py` behind a new `card_memory_gb(row)`
helper with a `try/except ValueError`. Its message states the case explicitly: `nvidia-smi`
prints `[N/A]` on a unified-memory board, `float('[N/A]')` raised `ValueError` past the `OSError`
guard, and "a DGX Spark GB10 could not start a run at all" (their issue #23).

That is precisely the crash our aarch64 guard works around. Related: `campaign_subbatch_size()`
is removed in favour of a residue-count and memory-aware ladder, which addresses the *other* half
of the guard **and** the 24 GB CBG OOM recorded in `CLAUDE.local.md` §6.5.

Also in the 145 commits: setting renames (`initial_guess` → `hard_target`, `bigbang` →
`large_complex` — our tree's only mention of the old spellings is a stale comment, fix it in the
same change), XLA autotuning no longer disabled (a measured worker-crash fix, which makes the
~7.4 min/trajectory aarch64 figure stale rather than confirmed), CPU affinity and cgroup-quota
handling, multi-node campaign-state robustness, `use_remat` and an unquantified peak-memory
reduction (do not quote a number), and a `biotite>=2.0` floor resolved by `uv` inside
`BindCraft2/.venv`, so it cannot disturb another env.

**Verdict: bump, and expect to simplify the aarch64 guard rather than delete it** — keep the
settings until a GB10 campaign confirms the fix. A coverage gap worth closing in the same change:
nothing in `tests/test_pinned_versions.py` pins the BindCraft 2 commit or installer parity.

## 3. BoltzGen: take v0.3.2, not head

The history splits cleanly, and the split *is* the recommendation.

**`da0f092..v0.3.2`, 12 commits (adopt).** `f5d3c46` fixes a silent-wrong: `binding` was in an `elif` after
`not_binding`, so a chain declaring both got only `not_binding` and its epitope was discarded.
**Corrected after the survey:** our configurator emits `binding:` under `binding_types:`
(`configurator/configurator.py:1967`) and never emits `not_binding`, so a
configurator-generated YAML does **not** hit this. It bites a hand-written specificity YAML,
which is the one place we would write both. Plus range-token validation (`e7717ae`), a
refold-RMSD alignment-weight bug (`c57461e`, `target_mask` passed where `align_weights` belonged;
magnitude on a real pool unverified), and gemmi 0.6/0.7 compatibility — our `gemmi==0.6.5` pin is
the reason that one matters. No new config surface, no new dependency, no new weights.

One judgement call inside it: upstream's own example switches its recommended nanobody
scaffold set away from 8coh and 8z8v — two of the four our configurator hardcodes — to
gontivimab/isecarosmab/sonelokimab, whose scaffold structures are *predicted* rather than
experimental. **Corrected after the survey:** the 8coh and 8z8v files are **not** deleted at
v0.3.2 (verified with `git ls-tree`), only the example's `path:` list changes, so
`copy_nanobody_scaffolds` and `NANOBODY_SCAFFOLD_NAMES` keep working untouched. What changed is
a recommendation, not an interface. Surface the tradeoff; do not switch silently.

**`v0.3.2..head`, 153 commits in five weeks (blocker for a wholesale bump).** For every
`*-anything` polymer protocol, interface iPTM and min-interface-PAE ranking are **replaced** by
ESMFold2 2021 ipSAE (`src/boltzgen/task/esmfold2/`), with `esmfold2_metrics: true` shipped as the
default. Cost, read from `docs/esmfold2.md`: ~33 GB additional disk and network access on first
use. It also colon-joins multi-chain sequences in `designed_sequence`/`designed_chain_sequence`
(single-chain-safe today, but it is the schema change any F6 multi-chain work must handle and it
changes our extractor contract), makes SolubleMPNN the default inverse-folding model, lowers the
analysis `num_processes` default 32 → 4 (measured by the contributor with a control arm), loosens
dependency bounds while adding `uv` as a runtime dependency, tightens YAML validation, and
carries ~35 resume/merge/distributed integrity fixes.

**On a head bump, `_patch_boltzgen` becomes redundant** (fixed upstream at `a3149cf`) and should
be deleted rather than left as a no-op. **On a v0.3.2 bump, keep it** — `a3149cf` is later.

## 4. Protein-Hunter: one real change in a year

Four commits on `main`, three of them merges or notebooks. The only source change is `19c9ed4`:
the symmetrised interface ipTM `(pair_chains[b][i] + pair_chains[i][b]) / 2` becomes `max(...)`
at two sites in `boltz_ph/pipeline.py`. The optimistic direction is the standard reading and the
two PAE directions are genuinely asymmetric, so this is a fix.

It **does** change output we consume: the per-cycle value selects the best design per run and
decides which rows reach `summary_high_iptm.csv` against `--high_iptm_threshold` (default 0.8).
Since `max >= mean`, values rise and that fixed gate becomes more permissive, so pool composition
changes. It does **not** touch our ranking — PH's native ipTM never enters
`consensus_iptm_mean`. **Verdict: bump, and record that PH's native interface ipTM changed
definition at that commit** so native-score comparisons do not cross the bump.

An active `origin/beta` line carries a bf16 autocast around `boltz_model.predict_step` worth a
later look; it cannot be cherry-picked (rewritten history). Also noted: **the repository has no
LICENSE file** — the README's MIT assertion points at a file that does not exist, so the grant is
unverified. That is status quo, not an upstream change, but it belongs in the per-tool record.

## 5. RFD4 and RFD3

**RFD4 weights are BSD-3, verified — `CLAUDE.md` is stale.**
`huggingface.co/nvidia/RFD4-Proteina/raw/main/LICENSE` is plain BSD 3-Clause ("Copyright (c)
2026, Institute for Protein Design, University of Washington") and is byte-identical at our
pinned weights revision (`a06e2509`, md5 `eaf2dca47abd1146e8be68c2e7fa2006` both). The model card
scopes the third-party exception to `alphafold2/runtime/`, `openfold3/runtime/` and
`openfold3/weights/` — none of which the installer fetches; it takes only the 1.74 GB native
bundle. Correct `install/install.sh:135-142` and the RFD4 entries in `CLAUDE.md`.

**RFD4: upstream's `atomworks` upper bound now excludes 3.1 and our pin does not** — so a *new*
install of a pin we already validated can break. Cheap fix: add `atomworks<3.1` to the build
constraints in `install_rfd4()`.

**RFD3: resume was broken in 0.1.9 and is fixed from 0.1.10.** That removes a documented
limitation that costs whole runs (an x86_64 2VDY run took 23 h; a crash at batch 7 meant redoing
1-6). But **1.0.0 is a breaking repackage** (torch>=2.11, atomworks 3.0.x, new wheels) and brings
an `inference_mode: fast` default that changes inference numerics — if we ever take it, pin
`inference_mode` explicitly and record it in `settings.json`. 1.0.0 also makes the weights licence
explicitly cover the model weights, which strengthens the commercial-use position at no cost.
Treat the 1.0.0 bump as its own job, not a side effect. Separately, the `rc-foundry[mpnn]` extra
**does not exist and never did**; that install step is dead and reads as if it installed something.

## 6. AlphaFold 3

189 commits and two releases (v3.0.4, v3.0.5) since our pin, and most of it does not reach us: we
feed a cached ColabFold a3m rather than running AF3's MSA pipeline, so the Jackhmmer and
featurisation work is moot. The one commit worth testing is `a3b8355` — jax 0.10.2 + tokamax
0.0.12, "to fix unified memory on Blackwell", which is the GB10 failure mode we size around. That
is upstream's commit message, not a measurement here; the diff is a version bump. It is the
strongest argument for taking v3.0.5, and it needs a GB10 run to become a reason. Our
`AF3_MIN_BUCKET = 256` floor is still required.

## 7. PXDesign, Protenix and Proteina-Complexa: nothing to take

**PXDesign: zero upstream commits** — our pin *is* `origin/HEAD`, unchanged for 11.5 months, no
tags, Apache-2.0 unchanged, and `configs_infer.py` still has `"num_workers": 16`, so that sed
patch is still required. PXDesign is insulated from Protenix releases: it hard-pins the fork tag
`v0.5.0+pxd`. **Our LayerNorm patch is specific to that fork** (modern Protenix renamed the
extension and does its own compile/fallback) and must not be carried to a 1.x/2.x Protenix. One
useful upstream change exists, in `PXDesignBench` (`633f5d156`): ProteinMPNN
`bias_aa_json`/`bias_matrix_json`, a real design-time knob.

**Protenix 2.0.0 is excluded on licence, not on merit** — `protenix-v2` weights appear in
`dependency_url.py`, but our own record in `Evaluator/docs/second_engine_licences.md` is the
binding constraint. An unreleased `main` commit (`4c355be45`) fixes a C-terminal carboxyl-oxygen
substructure-symmetry issue, worth knowing about.

**Proteina-Complexa: upstream has not moved on anything that makes it deprecated here.**
Verified byte-identical between our pin and `origin/dev`: all of `src/proteinfoundation/rewards/`
(so `AF2RewardModel.score`, `_cleanup_jax_state` and all three of our `pc_*` patches still
apply), all of `configs/` (the `rf3folding` reward is still commented out, so the stated reopen
condition for a GPU-native reward is **not** met), and the vendored ColabDesign 1.1.1.1. jax is
still 0.4.29. **So no, we cannot drop `install/patches/pc_jax_compat.py`.** The search algorithms
are untouched, so the unmeasured-MCTS basis for the deprecation stands. Upstream's `atomworks`
move to 3.0.4 relocates `AtomSelectionStack`, so `origin/dev` cannot run under our
`ATOMWORKS_VERSION=2.2.1` — a blocker *against* bumping. Their new `env/smoke_test.py` is
attractive but hard-asserts `torch==2.7.0+cu126` and `jax==0.4.29`, so it fails by construction on
our aarch64 venv.

## 8. BindCraft 1: hold

Dormant. Six commits touch one non-notebook file, and that change is the `DockingPartners`
migration of `iam.set_interface("A_B")` — **the same fix we already apply ourselves** from both
installers (`_patch_bindcraft_pyrosetta`, pinned by `tests/test_pinned_versions.py`). Adopting it
would only let us delete our patch, which would *lose* coverage, because the patch also protects a
clone made at an older commit. No change to the ColabDesign pin, any jax floor, the output CSV
schema or the MIT licence. PyRosetta 2026.29 is already the newest quarterly; the aarch64 graylab
channel tops out at 2023.11, which is why that installer leaves it unpinned.

Noted for the owner, not adopted: upstream's new notebook points at `cytokineking/FreeBindCraft`,
a very active PyRosetta-optional fork — relevant to the commercial-use goal, except that it
relicensed to the Ariax Bio Source-Available License 1.0, trading one restriction for another
rather than removing it.

## 9. The coupled pins

`esm2quinox` **0.1.0 → 0.2.0 cannot move alone, and neither can `MOSAIC_COMMIT`.** Bumping
`esm2quinox` against our Mosaic pin breaks Mosaic design *and* the Boltz-2 refold (one of the
three ranking engines, since it runs in the Mosaic venv); bumping `MOSAIC_COMMIT` without it
leaves the ESM2 prior silently off. They are one change. See `docs/mosaic_upstream_review.md` §2.

`uv` 0.11.7 → 0.13.15 has no forcing function. `CUDA_VERSION` should not move for its own sake:
it is entangled with BindCraft's installer and PXDesign's pinned torch 2.3.1 and CUDA-arch
patches, and live x86 envs already run `torch 2.11.0+cu130` regardless. TmProt `v1.0.1` is still
the latest tag and its tab-separated CRLF output is unchanged. usearch12 has one upstream commit
and still no tagged release, so the commit pin stays right.

## 10. Two observations about our own installed state

Not upstream findings, but they came out of the reads and both suggest an installed tree that
does not match its pin:

1. This box's `BindCraft` env has **pyrosetta 2026.3**, not the pinned 2026.29, and the
   checkout's `set_interface` is unpatched. Self-consistent (2026.3 has no `DockingPartners`),
   but it means the 2026.29 code path is not what runs here.
2. The live x86 Proteina-Complexa venv has **dm-haiku 0.0.16**, not the pinned 0.0.13 — so either
   the pin never ran on this box, or the breakage is not reachable at import time, in which case
   `_pin_complexa_haiku`'s import-based gate would not catch it.

## 11. Suggested order, if any of this is taken

1. **Protein-Hunter** → `a3e048e`. One file, 6 insertions. Record the ipTM definition change.
2. **RFD4 doc and constraint fix.** No pin move: correct the weights licence text, add
   `atomworks<3.1`.
3. **BoltzGen** → `v0.3.2`. Keep `_patch_boltzgen`. Surface the scaffold-set change.
4. **BindCraft 2** → `v1.0.4`. Add the missing pin test. Keep the aarch64 guard until a GB10
   campaign confirms the fix, then simplify it.
5. **ESMFold2 port** to biohub `esm` v3.5.1. The biggest win and the most work; it is the one
   that makes the panel reproducible on every box.
6. Everything else: hold.

Each of 1-4 is small and independent. 5 is a project. Nothing here is a reason to touch the
Mosaic, AF3, RFD3, Protenix, PXDesign, Proteina-Complexa or BindCraft 1 pins today.
