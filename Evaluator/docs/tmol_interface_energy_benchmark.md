# tmol (Rosetta-on-GPU) interface energy vs PyRosetta: verdict

**Verdict (measured 2026-11-23): not adopted.** tmol's relaxed cross-chain energy matches PyRosetta's
interface dG within noise and does not beat it, and neither beats Boltz-2 ipTM. Nothing was added to the
pipeline. Two targets, one pool: a single-pool hypothesis, not a result.

## Question

Does tmol 0.2.0 (`beta2016`, a PyTorch reimplementation of Rosetta's energy function) give a
binder-vs-non-binder or affinity signal at least as good as the PyRosetta interface dG already used by
`binder-compare affinity`, so that it would be worth an opt-in subcommand? Rule fixed beforehand: keep tmol
only if its AUC is not clearly below PyRosetta's and it tracks PyRosetta dG (Spearman >= 0.5); adopt it only
if it also beats PyRosetta.

## Method

- Pool: the curated Adaptyv/ProteinBase set, PD-L1 (66 designs, 32 binders) and IL7R (96 designs, 60 binders).
  The original complexes were not archived, so every design was re-folded with Boltz-2 at `--num-samples 1`.
- PyRosetta arm: `Evaluator/scripts/interface_energy.py` (constrained FastRelax, then `InterfaceAnalyzerMover`
  pack-separated dG). Score = -interface_dG.
- tmol arm: `fast_relax` (2 repeats, unconstrained) on the same Boltz-2 complex, then the sum of block-pair
  energies over binder x target residue pairs. Score = -(cross-chain energy). An unrelaxed variant was kept as a control.
- Labels: replicated binding calls (AUC) and -log10 Kd among binders (strength).
- Statistics: rank-based AUC per target, macro mean over the two targets, paired bootstrap of the macro
  difference (2000 resamples, seed 0). The scratch scripts (`analyze.py`, `tmol_interface.py`) are not in the repo.

## Result

| Score (relaxed) | PD-L1 AUC | IL7R AUC | Macro AUC |
|---|---|---|---|
| Boltz-2 ipTM | 0.803 | 0.659 | 0.731 |
| PyRosetta -dG | 0.808 | 0.551 | 0.680 |
| PyRosetta \|dG/dSASA\| | 0.712 | 0.645 | 0.679 |
| tmol cross-chain energy | 0.794 | 0.510 | 0.652 |
| tmol, unrelaxed | 0.629 | 0.617 | 0.623 |

- tmol minus PyRosetta -dG: -0.028 macro AUC, 95% interval [-0.074, +0.018].
- tmol minus Boltz-2 ipTM: -0.079 [-0.168, +0.010]. PyRosetta -dG minus ipTM: -0.052 [-0.140, +0.036].
- Agreement of tmol with PyRosetta dG: Spearman 0.94 (PD-L1), 0.79 (IL7R).
- On IL7R both energies are near chance (0.51 and 0.55); only ipTM shows some signal.
- Binders with no histidine (PD-L1 n=49, IL7R n=75) order the scores the same way; on IL7R tmol (0.457) and
  PyRosetta -dG (0.47) fall below chance.
- Strength among binders (Spearman vs -log10 Kd; n=31 and 41): no score ranks affinity consistently, and the
  sign flips between targets (tmol -0.19 on PD-L1, +0.17 on IL7R; PyRosetta -dG -0.31 and +0.27). This repeats Part N.
- Relaxation is required: unrelaxed tmol is far worse on PD-L1 (0.629 against 0.794).

## Cost

About 140 s per relax on a ~300-residue complex on a GB10 (an earlier 8.9 s figure was a 96-residue case).
PyRosetta scored all 66 PD-L1 designs in about 15 minutes on 8 CPU cores, so tmol was not faster at this size.

## Caveats

- Two targets, one pool, Boltz-2 at 1 sample.
- The PyRosetta relax is constrained to the start coordinates; the tmol relax is not.
- Histidine protonation was not matched between the two arms (the no-histidine subset is the control).
- tmol licence is unresolved: the wheel metadata says Apache-2.0, upstream says BSD-3, and the terms of the
  Rosetta-derived parameter files were not verified. Not legal advice.

## Decision

No `tmol_cross_chain_energy` subcommand. Reopen only if a GPU-side Rosetta energy is needed for a case where
running PyRosetta is impractical, and then as an advisory column that never touches `interface_dG`,
`passes_affinity_gate` or `rank`.
