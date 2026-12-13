# Mosaic upstream review — pin `82593a8` against upstream `42724be`

**Date:** 2026-12-12. **Verdict: do not bump `MOSAIC_COMMIT` in place.** The upgrade is a
port, not a version bump: upstream replaced the Boltz-2 backend, and that backend is both our
Mosaic design tool *and* the Boltz-2 slot of the three-engine refold panel.

**Scope and method.** A static read of the 29 commits between our pin and upstream
`42724be` (124 files, +22,957/-9,717), split across six themes, with every non-skip finding
re-checked by a second reader against the source. **Nothing was installed and nothing ran on a
GPU**, so every claim here is about source, signatures and declared dependencies. jfold's own
internals were not read (it is an external repository); what this document says about jfold is
inferred from how Mosaic calls it, and is marked where it matters.

The pin is `MOSAIC_COMMIT` in `install/install.sh` and `install/install_aarch.sh`.

---

## 1. Why it is a port and not a bump

`6349d9e` (upstream #99, "jfold backend + torch-free install") re-implements every structure
model, Boltz-2 included, on `jfold` (`escalante-bio/jfold`), a JAX/Equinox port that needs no
torch at run time. `64faf71` (#97) then changed the structure-model contract and the default
sampler. Between them:

| What | At our pin | At `42724be` |
|---|---|---|
| Boltz-2 backend | joltz + the torch Boltz featurizer | `jfold` (`jfold.featurize.views.boltz2`) |
| `target_only_features` / `binder_features` | returns `(features, writer)` | requires `key=`, returns features only |
| `predict()` | takes `writer=` | no `writer=`; `prediction.st` rebuilt from atom37 |
| loss builder | `build_multisample_loss(...)` | `build_loss(..., num_samples=N)` |
| offline MSA | our patch's `TargetChain.msa_path` (a path) | upstream `TargetChain.msa` (a3m **text**) |
| default sampler | Boltz 25-step Karras Euler | 8-step exponential-update, geometric schedule |
| Boltz-2 checkpoint | `~/.boltz` | `~/.cache/mosaic/boltz` (`mosaic.cache`, `$MOSAIC_CACHE_DIR`) |
| MSA fetch | our `run_mmseqs2` monkeypatch on `boltz.main` | `mosaic.msa` (its own ColabFold client and cache) |
| `boltz`, `torch`, `esm2quinox`, `fair-esm` | core dependencies | moved to the `all` extra |
| jax floor | the venv has 0.10.1 | `jax>=0.11.1` |

### Call sites that break

Four files, all loudly (`TypeError` on the missing `key=`/`writer=`, a tuple-unpack error on the
feature builders):

- `Evaluator/scripts/refold_boltz2.py` — the Boltz-2 refold engine
- `binderscout_examples/hallucinate_binderscout.py` — the Mosaic design template
- `configurator/predict_structure.py`
- `evaluator_legacy/evaluator.py` (retired and not dispatched; it can be left or deleted)

Plus `install/patches/mosaic-offline-msa.patch`, which `git apply --check` rejects on both of its
files, and the `boltz.main` import and `~/.boltz` `mols/` preflight in `refold_boltz2.py`, which
become dead code once `boltz` leaves the core dependency set.

The loudness matters: on the API axis nothing fails silently, and `refold_boltz2.py` already
raises when every design fails its feature build.

### What stayed the same

Every loss term the design template and the refold's metrics loss import is present with
unchanged fields — all 15 `sp.*` classes (`IPTMLoss`, `BinderTargetIPSAE`, `IPSAE_min`,
`PLDDTLoss`, `BinderTargetContact` with `epitope_idx`/`paratope_idx`, `HelixLoss`,
`DistogramRadiusOfGyration` and the rest), `mosaic.common.TOKENS` in the same order (so the
`TOKENS.index` mapping stays valid), `optimizers.batched_simplex_APGM` with an identical
signature, `ClippedLoss`, `NoCys`, `InverseFoldingSequenceRecovery`,
`proteinmpnn.mpnn.load_mpnn_sol` (byte-identical source weights, now converted to safetensors),
and `losses.esm.ESM2PseudoLikelihood`. No scoring formula changed: the ipTM, PAE and pLDDT
kernels gained only `token_mask` handling.

---

## 2. The silent risks

These are the reasons the bump needs an A/B and not a smoke test.

1. **The sampler default changes** in both `predict` and the design loop, from 25 steps to 8.
   Every Boltz-2 number moves and nothing raises. Hold it constant explicitly
   (`sampler=folder.upstream_sampler(25)`), passed identically to `build_loss`, `predict` and the
   `model_output()` call in `--save-pae-bins`, or the stored PAE bins stop matching the fold.
2. **jfold's Boltz-2 fidelity is not established in the Mosaic repository.** Its tests assert
   *featurization* equality against upstream Boltz and exercise synthetic samplers; there is no
   head-to-head accuracy comparison. The formulas are ours and unchanged, so any difference would
   come from the model forward, the sampler, the recycling key stream or the features — none of
   which this review could verify as equal.
3. **The ESM2 expressibility prior turns off** under our `ESM2QUINOX_VERSION="0.1.0"` pin:
   upstream's rewritten `losses/esm.py` indexes the 0.2.0 token table (32 entries keyed `'^'`,
   `'$'`, `'#'`). The installer pin, its smoke test, `--verify` and two test files have to flip
   together.
4. **aarch64 is unproven.** The new stack (`jax>=0.11.1`, `jfold`, `tinyprot`,
   `kalign-python` — which has no aarch64 wheel and builds from sdist) has not been resolved,
   built or compiled on a GB10, and the cu12 pins sit against our cu13 driver stack. Treat the
   bump as x86_64-first.
5. **`jfold` is a floating git dependency** and `MOSAIC_COMMIT` does not pin it. Resolve once and
   record the `jfold` and `tinyprot` commits next to `MOSAIC_COMMIT`, or the pin buys no
   reproducibility.

---

## 3. Worth taking

| # | Item | Commit | Effort | Note |
|---|---|---|---|---|
| 1 | **Per-residue `d0` broadcasting fix in `interaction_prediction_score`** | `64b373e` (#101) | trivial | A real bug, in a term the design script pre-ranks on Stage 1. It touches **Mosaic's own ipSAE columns only**, never `rank` (which derives from the PAE files). Cherry-pickable as a one-line patch without bumping. **Do not pool Mosaic-native ipSAE columns from before and after.** |
| 2 | **Native `TargetChain.msa`** replaces our offline-MSA patch | `6349d9e` | small | Delete the patch, both installer apply blocks and the `grep -q msa_path` guard; pass the a3m *text* (`prepare_target_msa` already has it). Also removes the `run_mmseqs2` monkeypatch and the `~/.boltz` `mols/` preflight. |
| 3 | **RFD4-Proteina weights are BSD-3** | — | trivial | Verified in the HF repo by a reviewer, *not* independently confirmed here. `CLAUDE.md` and the tool table still say "unverified". The optional oracle images are separate and we do not pull them. |
| 4 | **Torch-free core install** | `6349d9e` | medium | Smaller, fewer CUDA conflicts, no torch data loader — helpful where `torchtext`/`esmj` were fragile. Blocked on item 4 of §2. |
| 5 | **`abmpnn` weights (CC BY 4.0)** | — | none today | A candidate for an eventual Mosaic nanobody mode; commercially usable with attribution. |

`prediction.model_output` (pae logits and bins on the predict result) would also remove the
second forward pass in `--save-pae-bins`; the fields are verified present, the saving path is
inferred.

---

## 4. Candidates that need the benchmark first

Each would change a column that feeds `consensus_iptm_mean`, so each needs the same curated
563-design, 4-target run and the pass rule in `Evaluator/docs/second_engine_benchmark.md`:

- **Mol-1** (`mosaic.models.mol1`, Apache-2.0) — the most plausible new second-engine candidate
  by licence and method, a fresh open AF3 reproduction. Unbenchmarked.
- **Protenix on jfold** (`Protenix.base()` = `protenix_base_default_v1.0.0`) — would put the
  opt-in second slot inside the Mosaic venv with no C compiler and no cuEquivariance, and might
  remove the 1-sample OOM fallback. The current Protenix pass is already the thinnest of the
  passes, so this is a swap of one thin result for an unmeasured one.
- **JAX ESMFold2** (`mosaic.models.esmfold2`) — would close the "biohub fork is not on every box"
  gap and remove an env. It needs a host-bf16 load that fits 24 GB first.
- **ProMERA** — permissive and built for binder filtering, but lower priority (extra `tinyprot`
  taxonomy dependency).

## 5. Pilot only, with no claim they help

- **`bindcraft_design` / `colabdesign_stage`** (#73) and **`biohub_optimizer`** — optional
  configurator arms behind one pilot on an already-run target. Neither addresses the known
  failure mode (Mosaic games Boltz-2 ipTM by construction).
- **`AllResiduePLLLoss`** (MPNN pseudo-log-likelihood) — screen on CPU with `tools/loss_screen.py`
  first; our own record has composition-style terms coming out with the wrong shape.
- **8-step sampler** as a design speed-up, and **`.accelerate()`** (bf16 plus fused
  Hopper/Blackwell kernels) — both unmeasured anywhere in the Mosaic repository; `.accelerate()`
  has no benchmark numbers and sm_86 has no fused kernels, so only bf16 would apply there. Keep
  the refold in the default precision for panel comparability.
- **`DistogramIPTMProxy`**, **`ESMFoldInterContact`**, **`ESMFoldGlobularity`** — new loss terms.
  The proxy could cut hallucination cost (no diffusion pass) but is an unproven objective;
  Boltz-2's distogram tops out at 22 Å, which collides with `ESMFoldInterContact`'s default.
- **`inverse_fold`** (renamed from `jacobi_inverse_fold`, now `lax.scan` with split keys) — comes
  with the bump, no template change. Re-time the first compile rather than assuming.

## 6. Not useful to us

BioEmu2 (no confidence heads; our BioEmu2 work lives outside this repo), OpenDDE v1/v2, AtlasFold,
BoltzGen-in-Mosaic, the removed Boltz1 backend, RFD4-Proteina *inside* Mosaic (a separate
experimental arm, not a replacement for our RFD4 tool), and
`mosaic.models.upstream.boltz2.features` (expert mode for ligand/DNA/RNA, which needs the `all`
extra and so drags torch back in; Protein-Hunter covers those modalities).

## 7. Licences

Mosaic's own posture is unchanged: `LICENSE` is byte-identical at both commits (MIT), and
`CITATION.cff` declares MIT. `b26c2c1` makes attribution explicit with four NOTICE files plus the
retained Apache-2.0 licence for the pruned AlphaFold2 tree. Worth mirroring as a short
third-party table for the Mosaic arm: ProteinMPNN (MIT), SolubleMPNN, AbMPNN (CC BY 4.0), the
UniRef50 trigram and Mega-scale stability data (CC BY 4.0), AF2 params (CC BY 4.0).

**The one licence event in a bump is `jfold`.** The whole structure-model stack now depends on an
external repository that hosts *converted* weights on HF (`escalante-bio/jfold`, repo licence
"other"), and the Mosaic repository does not state what that covers. Of the 10+ new backends it
states a licence for one. Boltz-2's own weight source is unchanged, so the engine itself is
licence-neutral **provided** jfold's conversion is a local derivative. Before any bump, read
jfold's `LICENSE` and its `pretrained.py` registry URLs, and check the Biohub ESMC and ESMFold2
model cards. Everything else here is "unverified" in the strict sense.

---

## 8. If we do bump: the gate

1. Port in a **scratch venv** outside the checkout; touch neither the live `Mosaic/` tree nor the
   installers until it works.
2. Pin `sampler=folder.upstream_sampler(25)` in the refold, passed identically to `build_loss`,
   `predict` and `model_output`.
3. **A/B against a stored PAE pool** before swapping the instrument: same designs, same target,
   old pin vs new, comparing the `boltz_*` columns the panel consumes.
4. Only then: `MOSAIC_COMMIT` in both installers, the `esm2quinox` pin and its smoke test, the
   `--all-extras` vs `--extra all` decision, the cache path, the patch removal, and the Mosaic
   module stubs in `tests/test_boltz2_fully_resumed_pool_loads_no_model.py`,
   `tests/binder_comparison/test_pae_bins.py` and `tests/test_pinned_versions.py`.
5. Validate on one x86_64 24 GB card **and** one GB10: the bf16 compile, one Boltz-2 refold, one
   short hallucination.

A pool refolded before the bump and one refolded after are not on the same scale until step 3
says they are.
