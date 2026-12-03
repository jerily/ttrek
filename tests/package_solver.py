# SPDX-License-Identifier: BSD-3-Clause
"""Drive the production provider and solver with the registry backtracking fixture."""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile

binary = Path(sys.argv[1]).resolve()
catalog = json.loads(Path(sys.argv[2]).read_text())
with tempfile.TemporaryDirectory() as temporary:
    root = Path(temporary)
    registry = root / "registry"
    for name, versions in catalog.items():
        (registry / name).mkdir(parents=True)
        for version, deps in versions.items():
            directory = registry / name / version
            directory.mkdir()
            (directory / "ttrek.json").write_text(json.dumps({"dependencies": deps, "build": {"default": []}}))

    (root / "ttrek.json").write_text('{"dependencies": {}}')
    env = dict(os.environ, HOME=str(root), TTREK_TELEMETRY="0", TTREK_NO_UPDATE_CHECK="1")

    def pretend(*args, ok=True):
        run = subprocess.run([binary, "pretend", "-registry", registry, *args], cwd=root, env=env,
                             text=True, capture_output=True, timeout=30)
        assert (run.returncode == 0) == ok, (args, run.stdout, run.stderr)
        return run.stdout if ok else run.stderr

    plan = pretend("app")
    assert plan.index("lib@1.2.0") < plan.index("app@1.0.0") and "missing" not in plan
    assert "lib@1.0.0" in pretend("app", "lib@<1.2.0")
    for range_ in ("<2,==1", "==1,<2"):
        assert "lib@1.0.0" in pretend("lib@" + range_)
    (root / "ttrek-lock.json").write_text('{"packages": {"lib": {"version": "1.0.0"}}}')
    for strategy, version in (("favored", "1.0.0"), ("locked", "1.0.0"), ("latest", "2.0.0")):
        assert "lib@" + version in pretend("-strategy", strategy, "lib")
    assert "lib@2.0.0" in pretend("-strategy", "favored", "lib@>=1.2.0")
    assert pretend("-strategy", "locked", "lib@>=1.2.0", ok=False).count("is locked") == 1
    (root / "ttrek-lock.json").unlink()

    assert "lib@" not in pretend("feature")
    venv = root / "ttrek-venv"
    venv.mkdir(exist_ok=True)
    for flags in (["+threads"], ["+threads", "-debug"]):
        (venv / "ttrek-manifest.json").write_text(json.dumps({"useFlags": flags}))
        plan = pretend("feature")
        assert plan.index("lib@1.2.0") < plan.index("feature@1.0.0")
    conflict = pretend("distinct-requirements", ok=False)
    assert "missing 1.0.0" in conflict and "missing 2.0.0" in conflict
    assert "Invalid dependency lib for broken" in pretend("broken", ok=False)
    assert "unknown-package" in pretend("unknown-package", ok=False)
