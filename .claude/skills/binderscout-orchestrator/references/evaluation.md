# Cross-Engine Refold + iPSAE Merge — aarch64-Host-Local Evaluation Recipe

**When to read this:** at the start of campaign Phase 3' — when enough tarballs have returned to RESULTS/ to constitute a pool worth merging. Typically when at least 3 design tools have completed and the orchestrator is starting to consolidate into a top-N for wet-lab handoff.

**What this is:** the orchestrator-side recipe for running cross-engine refolding locally on the aarch64 (GB10) host, computing iPSAE under the uniform 10 Å PAE cutoff (DunbrackLab 2025 `d0_res` variant), merging into a unified `summary.csv`, and ranking.

**What this is NOT:** the implementation. The BinderScout `Evaluator/` package already implements these steps. This file is the orchestrator's mental model — what happens, why, and how to invoke it without surprises.

---

## 1. Mental model

Three refolders run as **library code, not jobs**, all locally on the aarch64 (GB10) host:

| Refolder | Env | Status | Notes |
|---|---|---|---|
| Boltz-2 | `Mosaic/.venv` | stable, default | Native [binder\|target] ordering, pLDDT [0,1] |
| ESMFold2 | `binder-eval-esmfold2` | live; lightweight, no gated weights | Target-first PAE → transposed; pLDDT [0,1]. Also feeds `chain_iptm_interface` (the autosize gate) |
| AlphaFold 3 (v3.0.2) | `binder-eval-af3` | Part K, live; canonical 2nd engine | Cross-platform (x86_64 + aarch64) and runs on 24 GB consumer GPUs too — measured 4,430 MiB peak for a 258-token complex on an RTX 3090 (2026-08-14); the old ">100 GB" note was preallocation misread as working set. Target-first PAE → transposed; pLDDT [0,100] → rescaled to [0,1] |

**Second slot.** The panel is exactly three engines: Boltz-2, ESMFold2 and one second engine. AF3 holds that slot by default; `evaluate.sh --second-engine protenix` (opt-in, env `binder-eval-protenix`, Apache-2.0 v1.x, columns `protenix_*`, peak about 20.4-20.8 GiB card-wide on the largest (~780-token) complexes (nvidia-smi sampled; 24 GB RTX 3090 and a 46 GiB L40S), so a 24 GB card fits with about 3 GiB to spare, less if the card also drives a display) puts Protenix there instead — never both. The panel is recorded in `metrics.csv` (`panel`, `second_engine`) and the HTML; scores from different panels are **not on one scale**. On the 4-target labelled benchmark the Protenix panel scored macro AUC 0.7044 vs 0.7231 (AF3 panel) and 0.7279 (Boltz-2 + ESMFold2) — a hypothesis from one small pool, not a result.

Each refolder takes a (binder sequence + target structure + chain assignment) tuple and produces a (`.cif` structure + PAE matrix `.npz`). The evaluator then computes iPSAE on each PAE matrix and merges results.

Because all three envs co-exist on the aarch64 host, the evaluation pipeline is a single Python orchestration:

```
for design in pool:
    boltz_out    = refold_boltz2(design)      # Mosaic venv
    af3_out      = refold_af3(design)         # binder-eval-af3 (runs on 24 GB GPUs)
    esmfold2_out = refold_esmfold2(design)    # binder-eval-esmfold2

    boltz_ipsae    = compute_ipsae(boltz_out.pae, cutoff=10.0, d0='d0_res')
    af3_ipsae      = compute_ipsae(af3_out.pae_transposed, cutoff=10.0, d0='d0_res')
    esmfold2_ipsae = compute_ipsae(esmfold2_out.pae_transposed, cutoff=10.0, d0='d0_res')

    merged[design] = {
        'boltz_*': boltz_ipsae | boltz_out.confidence,
        'af3_*': af3_ipsae | af3_out.confidence,
        'esmfold2_*': esmfold2_ipsae | esmfold2_out.confidence,
        'agreement_count': sum(e.ipsae_min > 0.61 for e in [boltz, af3, esmfold2] if e),
        'ipsae_min_avg': mean(e.ipsae_min for e in [boltz, af3, esmfold2] if e),
    }
```

Conceptually three sequential refold passes per design, but in practice they're batched by tool and pipelined on the single aarch64-host GPU.

---

## 2. Pre-flight before launching evaluation

Before running, verify:

1. **All target tarballs are in `RESULTS/`** and untarred (or stage them to `~/eval_workdir/<TARGET>/`).
2. **Each tool's source-of-truth CSV is parseable.** Specifically:
   - BindCraft: `final_design_stats.csv` (NOT `Accepted/` directory listing — see worker tools/bindcraft.md)
   - BoltzGen: `final_designs_metrics_<budget>.csv` or `all_designs_metrics.csv`
   - Mosaic: `designs.csv` (handle both 11-col and 13-col formats; check for `is_top=1` filter)
   - Protein-Hunter: `summary_high_iptm.csv` or `summary_all_runs.csv`
   - PXDesign: `design_outputs/<task_name>/summary.csv`
   - Proteina-Complexa: analysis CSVs in the `analyze/` output dir
   - RFD3 + MPNN: `out_dir/*.cif.gz` paired with MPNN `.fa` (post-process to pick best-of-N per backbone, strip target prefix)
3. **Boltz-2 cache** at `~/.boltz/` populated (the `mols/` directory with ~45k CCD `.pkl` files in particular). If missing, bootstrap:
   ```python
   from boltz.main import download_boltz2
   from pathlib import Path

   download_boltz2(cache=Path.home() / ".boltz")  # positional Path arg, not str
   ```
4. **GPU memory available** for the refold pass. Cross-engine refold can stack peak memory if not pipelined carefully. The evaluator's default sequential mode is safe on a single H200 / GH200.
5. **`expandable_segments:True`** if running on Ampere-class card with mixed batch sizes:
   ```bash
   export PYTORCH_CUDA_ALLOC_CONF=expandable_segments:True
   ```
6. **AF3 env vars** for `binder-eval-af3` if aarch64 is available (database paths, model paths). See `Evaluator/docs/pipeline_reference.md`.

If AF3 isn't available (x86 environments), proceed with 2-engine evaluation — `agreement_count` denominator becomes 2 instead of 3. The orchestrator must note this in the final ranking (a design with `agreement_count = 2` out of 2 engines is *not* the same signal as `2 out of 3`).

---

## 3. The iPSAE computation

iPSAE is the inter-chain Predicted Aligned Error score per DunbrackLab 2025 (`d0_res` variant). Two directional scores per refolded complex:

- **`bt_ipsae`** — for each binder residue `i`, take the mean over all target residues `j` of `1/(1 + (PAE_ij / d0_res(i))²)` (where `d0_res(i)` depends on the chain-i length post-cutoff), then take the max over `i`. Captures "best-positioned binder residue's view of the target."
- **`tb_ipsae`** — symmetric, max over target residue `j`'s mean over binder residues `i`.
- **`ipsae_min = min(bt_ipsae, tb_ipsae)`** — the "weakest link" of the two directional scores. Per Overath 2025's 3,766-binder meta-analysis, this is the single best in-silico predictor of experimental binding affinity.

**Uniform 10 Å PAE cutoff** across all engines. PAE values above 10 Å are clamped (or contribute negligibly given the formula's `1/(1 + (PAE/d0)²)` falloff). This unification matters because each engine has its own PAE distribution; the cutoff normalizes.

**Critical: native vs. transposed PAE ordering.**

- Boltz-2 emits PAE in `[binder | target]` chain ordering natively. Used as-is.
- AF3 and ESMFold2 emit PAE in `[target | binder]` ordering (target chain first). The evaluator **transposes** these into `[binder | target]` before computing iPSAE. Manual readers of raw AF3/ESMFold2 output must apply this transpose themselves.

**pLDDT scale unification:**

- Boltz-2 native: `[0, 1]`
- ESMFold2 native: `[0, 1]`
- AF3 native: `[0, 100]` — evaluator **divides by 100** to match.

After unification, all three engines' confidence numbers are on the same scale and can be compared cell-by-cell across columns.

---

## 4. agreement_count and the four-tier classification

Per design, after all available refolders run:

```python
ipsae_threshold = 0.61  # the agreement threshold
agreement_count = sum(1 for engine in available_engines if engine.ipsae_min > ipsae_threshold)
```

**Quality tiers** (applied to the best of {boltz_pae_ipsae_min, af3_ipsae_min, esmfold2_ipsae_min}, *or* a campaign-defined function — typically `mean` or `min`; orchestrator decides):

| Tier | `ipsae_min` |
|---|---|
| **High** | > 0.80 |
| **Medium** | 0.61–0.80 |
| **Low** | 0.40–0.61 |
| **Reject** | ≤ 0.40 |

Threshold 0.61 is the per-engine "pass" cutoff (and the same number that goes into `agreement_count`).

> **These tiers did NOT hold up against our own experimental results** (two targets with
> measured Kd, 2026-09-28): the designs the 0.61 cut *rejected* bound tighter than the ones
> it kept, and on one target the "Reject" tier held most of the confirmed binders while
> "High" was empty. They are absolute values calibrated elsewhere and do not transfer to a
> short-helix target. **Never present a tier as evidence a design will bind.**

**The ranking — `agreement_count` is NOT it, and there is nothing to choose.**

This section used to instruct a primary sort on `agreement_count` and a campaign-chosen
ipSAE aggregator. Both were removed in Part U. There is **ONE** ranking, it is not
selectable, and `rank_designs()` in `scoring.py` is its only implementation:

1. **Gate:** a design must have been scored by at least `--min-engines` independent
   engines (default **3** = Boltz-2 / AF3 / ESMFold2; floor 2). Recorded in
   `passes_engine_gate`. Failures are ranked **last, not dropped**.
2. **Sort:** `consensus_iptm_mean` **descending** — the mean of the three engines'
   **PAE-recomputed** ipTM (`boltz_pae_iptm`, `af3_pae_iptm`, `esmfold2_pae_iptm`), not
   the engines' self-reported `*_iptm`.
3. **Ties:** `consensus_iptm_n` desc (more engines behind an equal mean wins), then
   `consensus_iptm` (the max) desc, then binder pLDDT desc.

`agreement_count` does not enter that sort at any position, and no aggregator is a
campaign choice. **Do not re-derive a ranking in the orchestrator** — read the `rank`
column the report writes. Searching for a better metric on labelled data measured
*worse*: honest nested selection over 72 metrics scored 0.5170 against 0.5552 for
`consensus_iptm_mean` alone (p=0.0014).

**What `agreement_count` is for.** It is a **warning flag for a human**, and it reads a
*different quantity* from the one the rank averages: the rank averages **ipTM**, while
`agreement_count` counts engines over an absolute **ipSAE** threshold. The useful reading
is the disagreement between the two — a high ipTM mean with only two engines calling the
ipSAE high is worth a second look. As of 2026-10-03 it is reported in `wetlab_reason` as a
note that **cannot** withhold `wetlab_recommended`. Do not gate, stratify or rank on it.
As a pool-wide screen it was a flat null (macro-AUC 0.532, 87.2 % of designs tied at zero).

---

## 5. Output schema (`summary.csv`)

The merged file has one row per design and these columns (subset shown):

```
design_id, source_tool, source_machine, binder_seq, binder_length, target,

# Native per-tool metrics (preserved alongside cross-method)
mosaic_ranking_loss, mosaic_iptm, ...
boltz_design_iptm, boltz_design_plddt, ...    # design-time Boltz-2 confidence (Mosaic / BoltzGen / PH)
bindcraft_iptm, bindcraft_iPAE, bindcraft_dG, bindcraft_ShapeComplementarity, ...
rfd3_n_clashing, rfd3_n_chainbreaks, ...
pxdesign_composite, pxdesign_af2ig_iptm, ...
proteina_reward_af2, proteina_reward_rf3, ...

# Evaluator outputs (cross-method comparator)
boltz_bt_ipsae, boltz_tb_ipsae, boltz_ipsae_min, boltz_iptm_refold, boltz_plddt_complex, ...
esmfold2_bt_ipsae, esmfold2_tb_ipsae, esmfold2_ipsae_min, esmfold2_pae_iptm, ...
af3_bt_ipsae, af3_tb_ipsae, af3_ipsae_min, af3_iptm_refold, ...   # if aarch64

# Cross-method rollup
agreement_count, ipsae_min_mean, ipsae_min_min, tier   # tier ∈ {High, Medium, Low, Reject}
```

**Column prefixing is load-bearing.** `boltz_*`, `af3_*`, `esmfold2_*` distinguish refolder-source. `mosaic_*`, `bindcraft_*`, `rfd3_*`, etc. distinguish design-tool-source. Don't collapse these — the orchestrator needs the source labels to interpret signal correctly (e.g., `boltz_ipsae_min` on a Mosaic-designed sequence has Boltz-2 self-judging bias; same column on a BindCraft-designed sequence is clean).

See `tools/README.md` cross-method bias matrix for which combinations are correlated.

---

## 6. Invoking the evaluator

The BinderScout `Evaluator/` package provides the entry points. Pseudocode (actual CLI in the repo):

```bash
# Stage all returned tarballs to local scratch
mkdir -p ~/eval_workdir/<TARGET>
cd ~/eval_workdir/<TARGET>
for tar in /path/to/RESULTS/<TARGET>_*.tar.gz; do
    tar xf "$tar"
done

# Activate the evaluator env (Mosaic venv hosts the Boltz-2 refolder and the merge code)
source ~/dev/BindMaster/Mosaic/.venv/bin/activate 2>/dev/null \
    || source ~/dev/BinderScout/Mosaic/.venv/bin/activate   # checkout name is machine-local

# Run cross-engine evaluation
python -m binderscout.evaluator \
    --target-cif /path/to/<TARGET>/PDB/target.cif \
    --inputs ~/eval_workdir/<TARGET>/ \
    --engines boltz2,af3,esmfold2 \
    --pae-cutoff 10.0 \
    --d0-variant d0_res \
    --output ~/eval_workdir/<TARGET>/summary.csv

# If aarch64 isn't available, drop af3:
#   --engines boltz2,af3
```

The evaluator handles env switching (it shells out to the AF3 and ESMFold2 envs as subprocesses), PAE transposition, pLDDT rescaling, iPSAE computation, and the merge. Output is the canonical `summary.csv`.

Wall time on the aarch64 host (rough budget):
- Boltz-2 refold: ~30-60 s per design
- AF3 refold: ~3-5 min per design (slowest; the inference-time scaling is significant)

For a 500-design pool, full 3-engine evaluation is ~30 GPU-hours. For a 5000-design pool, plan a multi-day run with kill checkpoints.

---

## 7. Common failure modes during evaluation

**Boltz-2 cache missing or stale.**
Symptom: `ValueError: CCD component ALA not found!` at startup.
Fix: bootstrap `~/.boltz/` per §2; verify `mols/ALA.pkl` exists.

**PXDesign's Protenix CUDA arch patches reverted.**
Symptom: PTX compilation errors on Blackwell sm_120 when running PXDesign (a *design* tool — Protenix is not a refold engine).
Fix: rerun `bash install/install.sh --tool pxdesign` to reapply the post-install patches (protenix CUDA arch, `pxdbench` NumpyEncoder, `configs_infer.py` num_workers).

**PAE matrix shape mismatch on AF3 / ESMFold2 output.**
Symptom: `IndexError` or wrong-direction iPSAE values that don't make sense.
Cause: forgot to transpose target-first → `[binder|target]`. Should be handled by the evaluator automatically — if reading raw AF3/ESMFold2 output, transpose first.

**pLDDT values >1 on AF3 outputs in the merged CSV.**
Symptom: tier classification looks wrong, pLDDT cells in the 70-99 range instead of 0.7-0.99.
Cause: AF3 [0,100] not rescaled. Should be handled by the evaluator automatically; manual readers must `/100`.

**agreement_count = 2 mixed with 3-engine designs in the same ranking.**
Cause: AF3 ran on some designs but not all (e.g. aarch64 went down mid-run).
Fix: rerun missing AF3 refolds, or annotate the ranking with `available_engines` and treat denominators correctly.

**Append-mode CSV with duplicate `run_id`.**
Symptom: same design appears twice in `summary.csv`.
Cause: evaluator was rerun after partial failure; the second run appended instead of replacing.
Fix: dedupe by `run_id` keeping the later row, or rerun with `--overwrite` if the evaluator supports it.

**Mosaic mixed 11/13-column `designs.csv`.**
Symptom: rows misalign in the parser; some designs have target_sequence in the wrong column.
Cause: documented in `Evaluator/docs/pipeline_reference.md`. Multiple workers wrote concurrently with different schema versions.
Fix: the evaluator's Mosaic parser auto-detects column count per row.

**`REPLACE_ME` in target_sequence column.**
Symptom: evaluator silently skips rows.
Cause: Mosaic run script wasn't fully configured before launch.
Fix: re-run the Mosaic worker with target_sequence properly populated, or post-edit the CSV.

---

## 8. After the merge — what the orchestrator does with `summary.csv`

The merged file is the input to the campaign's final selection. Typical orchestrator workflow:

1. **Top-tier sanity check.** Pull the top 30 by ranking. Inspect by hand — do they look diverse (binder length range, secondary-structure mix, hotspot coverage)? Are any obviously pathological (all-helix, all-ALA, RMSD outliers)?
2. **Tool diversity audit.** What fraction of the top 30 come from each design tool? If all 30 are BindCraft, the pool is under-explored — note this and consider expanding before wet-lab handoff.
3. **Bias check via the matrix.** For each top design, look at which refolders it agrees with. A BoltzGen design with only `boltz_pae_ipsae_min > 0.61` and AF3/ESMFold2 disagreeing is a same-model self-judging artifact; tier-down or drop.
4. **Length check.** Binder length is a variable to control for, not a driver to assume (CLAUDE.md `Critical domain facts`: the earlier r ≈ -0.78 did not reproduce). `rank` stays on the per-design d0; read `consensus_iptm_mean_pinned` beside it to see how much a design's rank leans on its length. If the top-30 sits in one length band, say so when handing over the shortlist.
5. **Final selection for wet-lab.** Hand-pick the top 20-30 with the user, balancing rank, diversity, and any campaign-specific priorities (e.g., specific hotspot coverage, preferred fold class).
6. **Archive the ranking.** `summary.csv` + the selection list go to RESULTS/ alongside the source tarballs.

The orchestrator does not silently apply a threshold and ship — selection is always confirmed with the user. The evaluator produces the ranking; the user picks.

---

## 9. References

- `tools/` — engine-level reference per refold engine (`boltz2.md`, `alphafold3.md`; `protenix.md` covers PXDesign's internal Protenix and, in its "Refold-engine use" section, the opt-in second engine) and per design tool
- `tools/README.md` — cross-method bias matrix (which design tools have correlated bias with which refolders)
- `learnings.md` §5 — "Scoring engines are not comparable" and the cross-engine refold rationale
- `Evaluator/docs/pipeline_reference.md` (BinderScout repo) — implementation reference for the evaluator package
- `CLAUDE.md` `Evaluation metrics` section — iPSAE formula and 4-tier definitions, ranking rule
- DunbrackLab 2025 iPSAE paper — `d0_res` variant derivation
- Overath et al. 2025 — 3,766-binder meta-analysis identifying `ipsae_min` as the strongest in-silico predictor of experimental binding
