# SPDX-License-Identifier: BSD-3-Clause
"""Exercise the embedded runtime with only the relocated CLI on the command path."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import zipfile

with tempfile.TemporaryDirectory(prefix="ttrek-standalone-") as directory:
    root = Path(directory)
    bin_dir = root / "bin"
    bin_dir.mkdir()
    binary = shutil.copy2(sys.argv[1], bin_dir / "ttrek")
    fake_tcl = root / "tcl"
    fake_tcl.mkdir()
    (fake_tcl / "init.tcl").write_text(
        "close [open [file join $::env(HOME) external-tcl-loaded] w]\n"
        "error {loaded external Tcl library}\n")
    env = dict(os.environ, HOME=directory, PATH=str(bin_dir), TCL_LIBRARY=str(fake_tcl),
               TCLLIBPATH=str(fake_tcl), TTREK_NO_UPDATE_CHECK="1", TTREK_TELEMETRY="0")
    registry = root / "registry"
    package = registry / "sample" / "1.0.0"
    package.mkdir(parents=True)
    recipe = {"name": "sample", "version": "1.0.0", "dependencies": {}, "build": {"default": []}}
    (package / "ttrek.json").write_text(json.dumps(recipe))
    project = root / "project"
    project.mkdir()

    def run(*args, ok=True):
        result = subprocess.run([binary, *args], env=env, cwd=project, capture_output=True,
                                text=True, timeout=20)
        assert (result.returncode == 0) == ok, (args, result.stdout, result.stderr)
        return result

    assert run("version").stdout.startswith("ttrek ")
    run("init", "-y", "-registry", str(registry))
    assert (project / "ttrek-venv/.ttrek-git/HEAD").is_file()
    assert "sample@1.0.0" in run("pretend", "sample").stdout
    rejected = run("pretend", "sample@>2.0.0,<1.0.0", ok=False)
    assert "sample" in rejected.stderr and not rejected.stdout, rejected
    archive = root / "source.zip"
    with zipfile.ZipFile(archive, "w", compression=zipfile.ZIP_DEFLATED) as output:
        output.writestr("wrapper/payload", b"standalone\x00archive")
    run("download", archive.as_uri(), "copy.zip")
    run("unpack", "copy.zip", "unpacked")
    assert (project / "unpacked/payload").read_bytes() == b"standalone\x00archive"
    assert not (root / "external-tcl-loaded").exists()
