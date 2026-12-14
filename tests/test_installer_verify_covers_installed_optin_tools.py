"""`--verify` must check an OPT-IN tool that is installed, not just the selected ones.

`verify_selected_tools` looped over `TOOL_REGISTRY` and skipped every row whose `DO_` flag was
false. RFD4-Proteina and Protenix are deliberately absent from `--tool all` (opt-in), so on a box
where one of them IS installed the audit never ran its verifier -- and the skip was invisible,
because `print_tool_status` probes every row and had already printed "installed" above. RFD4's
verifier reads its venv entry point, its weights file and that file's exact byte count; none of it
ran under `--verify --tool all`, so a truncated `model.safetensors` was reported as an installed
tool and nothing looked at it until a design run.

Measured on an x86_64 box on 2026-12-14: twelve tools verified, RFD4-Proteina installed and absent
from the verify block entirely.

The marker under `.install_state/` is the presence signal, because it is written only after that
tool's own install returned 0 -- without one, a verify failure means "absent", which is not a
fault to report. An unselected tool is reported but never queued for repair: `--repair` acts on
what `--tool` asked for, and rebuilding an opt-in tool under `--tool all` would install something
the operator deliberately did not choose.
"""

from __future__ import annotations

import shutil
import sys
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from tests.shell_helpers import INSTALLERS, fake_base, run_bash, system_conda_present

pytestmark = pytest.mark.skipif(bool(system_conda_present()), reason="a conda under /opt would be found")

# Mirrors install.sh:163-166. Asserted against the installer below so a pin bump fails here
# rather than silently making this test build weights the verifier does not look for.
_HF_REPO = "nvidia/RFD4-Proteina"
_REVISION = "a06e2509c7033b010fc43614e9fd840303588502"
_BYTES = 1742660596


def _sandbox(tmp_path: Path, platform: str):
    repo = tmp_path / "checkout"
    (repo / "install").mkdir(parents=True)
    script = repo / "install" / INSTALLERS[platform].name
    shutil.copy(INSTALLERS[platform], script)
    base = fake_base(tmp_path / "conda-base")
    home = tmp_path / "home"
    home.mkdir()
    env = {"HOME": str(home), "PATH": "/usr/bin:/bin", "LC_ALL": "C", "BINDERSCOUT_CONDA": str(base)}
    return repo, script, env


def _install_rfd4(repo: Path, *, weights_bytes: int | None = _BYTES, marker: bool = True) -> None:
    """Everything rfd4's verifier reads: the venv entry point, the weights file, its byte count."""
    bin_dir = repo / "RFD4-Proteina" / ".venv" / "bin"
    bin_dir.mkdir(parents=True)
    for name in ("python", "rfd4-generate"):
        f = bin_dir / name
        f.write_text("#!/bin/sh\nexit 0\n")
        f.chmod(0o755)
    (bin_dir / "activate").write_text(f"# uv\nVIRTUAL_ENV='{repo}/RFD4-Proteina/.venv'\nexport VIRTUAL_ENV\n")
    if weights_bytes is not None:
        snap = repo / "weights" / "rfd4" / "hub" / f"models--{_HF_REPO.replace('/', '--')}" / "snapshots" / _REVISION
        snap.mkdir(parents=True)
        with (snap / "model.safetensors").open("wb") as fh:
            fh.truncate(weights_bytes)
    if marker:
        state = repo / ".install_state"
        state.mkdir(exist_ok=True)
        (state / "rfd4").write_text("2026-12-14T00:00:00+01:00\tunknown\n")


def _verify_all(script: Path, repo: Path, env: dict[str, str]):
    r = run_bash(f'bash "{script}" --verify --tool all --yes </dev/null', env, repo)
    return r.returncode, r.stdout + r.stderr


def _verify_block(out: str) -> str:
    """Only the per-tool verify section -- print_tool_status above it names every tool anyway."""
    head = "=== Verifying installed tools ==="
    assert head in out, out
    return out.split(head, 1)[1].split("=== ", 1)[0]


@pytest.mark.parametrize("platform", sorted(INSTALLERS))
def test_the_pins_this_test_builds_against_are_the_installers_own(platform):
    text = INSTALLERS[platform].read_text()
    assert f'RFD4_HF_REPO="{_HF_REPO}"' in text
    assert f'RFD4_HF_REVISION="{_REVISION}"' in text
    assert f"RFD4_WEIGHTS_BYTES={_BYTES}" in text


@pytest.mark.parametrize("platform", sorted(INSTALLERS))
def test_an_installed_optin_tool_is_verified_under_tool_all(platform, tmp_path):
    repo, script, env = _sandbox(tmp_path, platform)
    _install_rfd4(repo)

    _rc, out = _verify_all(script, repo, env)

    block = _verify_block(out)
    assert "RFD4-Proteina" in block, "an installed opt-in tool was not verified at all"
    assert "not selected" in block, "the report does not say it was verified despite not being selected"


@pytest.mark.parametrize("platform", sorted(INSTALLERS))
def test_a_truncated_weights_file_is_reported_rather_than_skipped(platform, tmp_path):
    """The mutation this exists for: the verifier RUNS, so a short download is named."""
    repo, script, env = _sandbox(tmp_path, platform)
    _install_rfd4(repo, weights_bytes=_BYTES - 1024)

    _rc, out = _verify_all(script, repo, env)

    block = _verify_block(out)
    assert "RFD4-Proteina" in block, "a broken opt-in tool vanished from the audit"
    assert str(_BYTES) in block, "the report does not name the byte count it expected"
    assert "--repair --tool rfd4" in block, "no remedy naming the tool's own repair"


@pytest.mark.parametrize("platform", sorted(INSTALLERS))
def test_an_unselected_tool_never_enters_the_repair_queue(platform, tmp_path):
    """`--repair` acts on the selection: a broken opt-in tool must not change the exit status."""
    repo, script, env = _sandbox(tmp_path, platform)
    _install_rfd4(repo, weights_bytes=_BYTES - 1024)
    broken_rc, _ = _verify_all(script, repo, env)

    repo2, script2, env2 = _sandbox(tmp_path / "second", platform)
    _install_rfd4(repo2)
    healthy_rc, _ = _verify_all(script2, repo2, env2)

    assert broken_rc == healthy_rc, "an unselected tool's state leaked into --verify's exit status"


@pytest.mark.parametrize("platform", sorted(INSTALLERS))
def test_an_unmarked_tool_is_not_reported_as_broken(platform, tmp_path):
    """No marker means absent, and absence is not a fault the audit should narrate."""
    repo, script, env = _sandbox(tmp_path, platform)
    _install_rfd4(repo, weights_bytes=None, marker=False)

    _rc, out = _verify_all(script, repo, env)

    assert "RFD4-Proteina" not in _verify_block(out), "an uninstalled opt-in tool was reported"
