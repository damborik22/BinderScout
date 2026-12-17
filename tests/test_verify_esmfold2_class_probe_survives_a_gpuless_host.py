"""The ESMFold2 class check must not call a good install broken on a GPU-less host.

`--verify`'s esmfold2 arm imports `transformers.models.esmfold2.modeling_esmfold2` and asks
whether the model class is there. That import initialises a Triton GPU driver, which raises

    RuntimeError: 0 active drivers ([]). There should only be one.

on any machine with no GPU -- which every cluster LOGIN node is. Measured 2026-12-17 on a
login node whose install was fine: `torch.cuda.is_available()` was correctly False, the
`esm.models.esmfold2` check above it passed, and `--verify` reported

    ESMFold2  transformers in binder-eval-esmfold2 has no ESMFold2 model class

for the DEFAULT refold engine. The class was present the whole time -- `class ESMFold2Model`
is defined at line 490 of that file on a box where the engine runs.

So the probe falls back to the SOURCE when the import fails for a reason other than
ImportError. A genuinely absent module or a genuinely missing dependency still raises
ImportError and still fails, which is what keeps this from being a blanket pass.
"""

from __future__ import annotations

import sys
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from tests.shell_helpers import INSTALLERS, extract_functions, run_bash

_PROBE_FN = "_esmfold2_class_probe"


def _fake_tree(root: Path, *, body: str) -> Path:
    """A stand-in transformers package whose modeling_esmfold2.py holds *body*."""
    pkg = root / "transformers" / "models" / "esmfold2"
    pkg.mkdir(parents=True)
    for marker in (root / "transformers", root / "transformers" / "models", pkg):
        (marker / "__init__.py").write_text("")
    (pkg / "modeling_esmfold2.py").write_text(body)
    return root


def _run_probe(platform: str, tmp_path: Path, sitedir: Path | None) -> int:
    """Run the installer's own probe text under a PYTHONPATH of our choosing."""
    script = extract_functions(INSTALLERS[platform], _PROBE_FN)
    program = f'{script}\n{_PROBE_FN} > "{tmp_path}/probe.py"\n'
    program += f'PYTHONPATH="{sitedir or tmp_path / "empty"}" "{sys.executable}" "{tmp_path}/probe.py"\n'
    return run_bash(program, {"PATH": "/usr/bin:/bin", "LC_ALL": "C"}, tmp_path).returncode


@pytest.mark.parametrize("platform", sorted(INSTALLERS))
def test_both_installers_carry_the_probe_as_a_function(platform):
    """It is factored out so this test can run the real text, not a copy of it."""
    text = INSTALLERS[platform].read_text()
    assert f"{_PROBE_FN}()" in text, f"{_PROBE_FN} is not defined in {INSTALLERS[platform].name}"
    assert f'_env_python_ok binder-eval-esmfold2 "$({_PROBE_FN})"' in text, "the esmfold2 arm does not call it"


@pytest.mark.parametrize("platform", sorted(INSTALLERS))
def test_a_driver_error_at_import_does_not_mean_the_class_is_missing(platform, tmp_path):
    """The GPU-less login-node case: the class is right there, the import just cannot run."""
    tree = _fake_tree(
        tmp_path / "gpuless",
        body='raise RuntimeError("0 active drivers ([]). There should only be one.")\n\n'
        "class ESMFold2Model:\n    pass\n",
    )
    assert _run_probe(platform, tmp_path, tree) == 0


@pytest.mark.parametrize("platform", sorted(INSTALLERS))
def test_the_newer_transformers_spelling_is_accepted_through_the_fallback(platform, tmp_path):
    """transformers renamed it to EsmFold2Model in 5.x; the source fallback must accept both."""
    tree = _fake_tree(
        tmp_path / "newname",
        body='raise RuntimeError("0 active drivers ([]).")\n\nclass EsmFold2Model:\n    pass\n',
    )
    assert _run_probe(platform, tmp_path, tree) == 0


@pytest.mark.parametrize("platform", sorted(INSTALLERS))
def test_a_driver_error_with_no_class_in_the_source_still_fails(platform, tmp_path):
    """The fallback reads the source -- it does not assume the class is there."""
    tree = _fake_tree(
        tmp_path / "noclass",
        body='raise RuntimeError("0 active drivers ([]).")\n\nclass SomethingElse:\n    pass\n',
    )
    assert _run_probe(platform, tmp_path, tree) == 1


@pytest.mark.parametrize("platform", sorted(INSTALLERS))
def test_a_missing_module_still_fails(platform, tmp_path):
    """An absent transformers.esmfold2 is the real failure this check exists to catch."""
    (tmp_path / "empty").mkdir(exist_ok=True)
    assert _run_probe(platform, tmp_path, None) == 1


@pytest.mark.parametrize("platform", sorted(INSTALLERS))
def test_a_missing_dependency_still_fails(platform, tmp_path):
    """ImportError is NOT forgiven: that is a broken install, not a GPU-less host."""
    tree = _fake_tree(
        tmp_path / "missingdep",
        body="import a_dependency_that_is_not_installed\n\nclass ESMFold2Model:\n    pass\n",
    )
    assert _run_probe(platform, tmp_path, tree) == 1


@pytest.mark.parametrize("platform", sorted(INSTALLERS))
def test_a_healthy_module_passes_without_the_fallback(platform, tmp_path):
    """The ordinary case on a box with a GPU: the import works and the attribute is there."""
    tree = _fake_tree(tmp_path / "healthy", body="class ESMFold2Model:\n    pass\n")
    assert _run_probe(platform, tmp_path, tree) == 0
