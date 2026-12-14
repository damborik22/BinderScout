"""The USEARCH build must accept the compiler the preflight told the operator to install.

`check_build_toolchain` deliberately accepts conda-forge's prefixed compilers
(`x86_64-conda-linux-gnu-g++`, `aarch64-conda-linux-gnu-g++`) because the no-root remedy it
PRINTS -- `mamba create -n build-tools -c conda-forge make gxx_linux-64` -- provides only those.
`_build_usearch12` then looped over a literal `git make g++ gcc` and refused with
"missing: g++", and passed `CXX=g++` to make even where a prefixed compiler existed.

So a box with no system gcc could follow the installer's own instructions, clear preflight, and
still fail at the compile. Measured on an x86_64 workstation on 2026-12-14: preflight printed the
gxx_linux-64 remedy, the operator built that env, and the SoluProt install died on "missing: g++"
with a working `x86_64-conda-linux-gnu-g++` on PATH. SoluProt installed on the first attempt once
both read the same candidate list.

The names are asserted against both installers' own `check_build_toolchain`, so the two cannot
drift apart again without failing here.
"""

from __future__ import annotations

import re
import sys
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from tests.shell_helpers import INSTALLERS, extract_functions, run_bash

_ARCH = {"x86": "x86_64", "aarch64": "aarch64"}


def _usearch_builder(platform: str) -> str:
    text = INSTALLERS[platform].read_text()
    i = text.index("Building open-source USEARCH v12")
    return text[text.rindex("\n", 0, text.rindex("() {", 0, i)) : text.index("\n}\n", i)]


@pytest.mark.parametrize("platform", sorted(INSTALLERS))
def test_the_builder_does_not_hardcode_a_bare_compiler_name(platform):
    body = _usearch_builder(platform)
    assert "for t in git make g++ gcc" not in body, "the toolchain check is back to literal names"
    assert "CC=gcc CXX=g++" not in body, "make is still told to use the unprefixed compiler"
    assert "_resolve_compiler" in body, "the builder does not consult the shared resolver"


@pytest.mark.parametrize("platform", sorted(INSTALLERS))
def test_the_resolver_accepts_the_names_the_preflight_accepts(platform, tmp_path):
    """Both must answer the same question the same way, or one of them is lying to the operator."""
    arch = _ARCH[platform]
    script = extract_functions(INSTALLERS[platform], "_resolve_compiler")
    fake = tmp_path / "bin"
    fake.mkdir()
    for name in (f"{arch}-conda-linux-gnu-gcc", f"{arch}-conda-linux-gnu-g++"):
        f = fake / name
        f.write_text("#!/bin/sh\nexit 0\n")
        f.chmod(0o755)

    # PATH is narrowed on the CALLS, not on the shell: bash itself must stay findable, and the
    # point of this test is a box where ONLY the prefixed compilers exist. Leaving /usr/bin on
    # the function's own PATH made it depend on the host -- it passed on a box with no system
    # gcc and failed the moment build-essential was installed there (2026-12-14), which is the
    # host telling the truth, not the resolver changing.
    probe = f'{script}\nARCH={arch}\nPATH="{fake}" _resolve_compiler cc\nPATH="{fake}" _resolve_compiler cxx\n'
    r = run_bash(probe, {"PATH": "/usr/bin:/bin", "LC_ALL": "C"}, tmp_path)

    assert r.returncode == 0, r.stdout + r.stderr
    assert r.stdout.split() == [f"{arch}-conda-linux-gnu-gcc", f"{arch}-conda-linux-gnu-g++"], r.stdout


@pytest.mark.parametrize("platform", sorted(INSTALLERS))
def test_the_resolver_prefers_the_system_compiler_when_there_is_one(platform, tmp_path):
    arch = _ARCH[platform]
    script = extract_functions(INSTALLERS[platform], "_resolve_compiler")
    fake = tmp_path / "bin"
    fake.mkdir()
    for name in ("gcc", "g++", f"{arch}-conda-linux-gnu-gcc", f"{arch}-conda-linux-gnu-g++"):
        f = fake / name
        f.write_text("#!/bin/sh\nexit 0\n")
        f.chmod(0o755)

    # Narrowed for the same reason: the preference must be shown against THIS fake PATH, where
    # both shapes exist, not against whatever the host happens to have in /usr/bin.
    probe = f'{script}\nARCH={arch}\nPATH="{fake}" _resolve_compiler cc\nPATH="{fake}" _resolve_compiler cxx\n'
    r = run_bash(probe, {"PATH": "/usr/bin:/bin", "LC_ALL": "C"}, tmp_path)

    assert r.stdout.split() == ["gcc", "g++"], r.stdout


@pytest.mark.parametrize("platform", sorted(INSTALLERS))
def test_the_resolver_fails_when_there_is_no_compiler_at_all(platform, tmp_path):
    """A missing toolchain must still be a refusal, not an empty CXX silently handed to make."""
    script = extract_functions(INSTALLERS[platform], "_resolve_compiler")
    empty = tmp_path / "empty"
    empty.mkdir()

    # PATH is narrowed on the CALL, not on the shell: bash itself must stay findable, and a
    # host that happens to have no system gcc would otherwise make this pass for the wrong reason.
    probe = f'{script}\nARCH={_ARCH[platform]}\nPATH="{empty}" _resolve_compiler cxx && echo UNEXPECTED\n'
    r = run_bash(probe, {"PATH": "/usr/bin:/bin", "LC_ALL": "C"}, tmp_path)

    assert "UNEXPECTED" not in r.stdout, r.stdout
    assert r.stdout.strip() == "", r.stdout


@pytest.mark.parametrize("platform", sorted(INSTALLERS))
def test_the_preflight_candidate_list_still_matches_the_resolvers(platform):
    """Mutation guard: the preflight's own list is where these names came from."""
    text = INSTALLERS[platform].read_text()
    preflight = text[text.index("check_build_toolchain() {") :]
    preflight = preflight[: preflight.index("\n}\n")]
    for pattern in (
        r'for bin in gcc "\$\{ARCH\}-linux-gnu-gcc" "\$\{ARCH\}-conda-linux-gnu-gcc"',
        r'for bin in g\+\+ "\$\{ARCH\}-linux-gnu-g\+\+" "\$\{ARCH\}-conda-linux-gnu-g\+\+"',
    ):
        assert re.search(pattern, preflight), f"preflight no longer accepts the prefixed names: {pattern}"
