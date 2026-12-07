"""The aarch64 BindCraft JAX smoke test must not reserve the machine.

On a GB10 the GPU pool IS system RAM, and jax's default (preallocate, 75%) reserves ~91 GiB at import. A 2x2
matmul then prints the right answer and exits non-zero when the kernel kills the process, so the installer
reports "Smoke test FAILED" for a healthy env (seen on a clean `--tool all` install, 2026-12-07). The fix is
``XLA_PYTHON_CLIENT_PREALLOCATE=false`` on that one command. The test runs the real function body against a
stub ``smoke_test`` and reads the variable the stub sees, so it pins the effect and not the spelling.
"""

import re
import shutil
import subprocess
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parent.parent
INSTALLER = ROOT / "install" / "install_aarch.sh"

pytestmark = pytest.mark.skipif(shutil.which("bash") is None, reason="bash not available")


def _function_body() -> str:
    text = INSTALLER.read_text()
    m = re.search(r"^_bindcraft_smoke_test\(\) \{\n.*?^\}\n", text, re.S | re.M)
    assert m, "_bindcraft_smoke_test not found in install_aarch.sh"
    return m.group(0)


def test_the_jax_matmul_smoke_test_runs_with_preallocation_off():
    script = (
        "set -u\n"
        'CONDA_CMD=true\nsmoke_test() { echo "$1|${XLA_PYTHON_CLIENT_PREALLOCATE-unset}"; }\n'
        + _function_body()
        + "unset XLA_PYTHON_CLIENT_PREALLOCATE\n_bindcraft_smoke_test\n"
    )
    out = subprocess.run(["bash", "-c", script], capture_output=True, text=True, check=True).stdout.splitlines()
    assert "JAX GPU matmul|false" in out, out
