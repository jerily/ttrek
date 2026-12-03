"""Alternate the v1 and Tcl CLIs against the same installation."""
import json
import os
from pathlib import Path
from select import select
import subprocess
import sys
import tempfile
import time

v1, v2 = [str(Path(arg).resolve()) for arg in sys.argv[1:]]
with tempfile.TemporaryDirectory(prefix="ttrek-state-interop-") as directory:
    root = Path(directory)
    project = root / "project"
    project.mkdir()
    home = root / "home"
    home.mkdir()
    registry = root / "registry"
    manifest = project / "ttrek-venv/ttrek-manifest.json"
    env = dict(os.environ, HOME=str(home), SHELL="/bin/sh", TTREK_NO_UPDATE_CHECK="1", TTREK_TELEMETRY="0")
    env.pop("TTREK_DEBUG", None)

    def run(binary, *args, ok=True, input_text=None):
        result = subprocess.run([binary, *args], cwd=project, env=env, capture_output=True,
                                text=True, input=input_text, timeout=30)
        assert result.returncode >= 0 and (result.returncode == 0) == ok, (args, result)
        return result.stdout

    def recipe(name, version, dependencies):
        path = registry / name / version
        path.mkdir(parents=True)
        (path / "ttrek.json").write_text(json.dumps({
            "dependencies": dependencies, "iuse": ["ssl"], "languages": ["Tcl"], "build": {"default": []}
        }))

    def check_lock(holder, writer):
        # An interactive install has the ordinary OS lock when it displays its plan.
        with subprocess.Popen([holder, "install", "-force", "app"], cwd=project, env=env,
                              stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE) as process:
            try:
                data = b""
                deadline = time.monotonic() + 10
                while b"[y/N]" not in data:
                    remaining = deadline - time.monotonic()
                    assert remaining > 0 and select([process.stdout], [], [], remaining)[0], data
                    part = os.read(process.stdout.fileno(), 4096)
                    assert part, data
                    data += part
                before = manifest.read_bytes()
                run(writer, "use-flags", "set", "+contending", ok=False)
                assert manifest.read_bytes() == before
            finally:
                process.communicate(b"n\n", timeout=5)
            assert process.returncode == 0

    recipe("lib", "1.0.0", {})
    recipe("app", "1.0.0", {"lib": "^1.0.0"})
    run(v1, "init", "-y", "-registry", str(registry))
    run(v1, "install", "-y", "app")
    assert run(v2, "pretend") == run(v1, "pretend") == "Nothing to install!\n"
    run(v2, "use-flags", "set", "+ssl")
    assert run(v1, "use-flags", "ls") == "+ssl\n"
    previous_plan = run(v1, "pretend")
    assert run(v2, "pretend") == previous_plan.replace(" (USE flags changed)", " (from 1.0.0) (USE flags changed)")
    run(v2, "install", "-y")
    assert run(v1, "pretend") == "Nothing to install!\n"
    recipe("lib", "1.1.0", {})
    run(v1, "update", "-y", "lib")
    assert run(v2, "ls") == run(v1, "ls")
    assert run(v2, "pretend") == "Nothing to install!\n"
    check_lock(v1, v2)
    check_lock(v2, v1)
    run(v2, "use-flags", "set")
    run(v1, "install", "-y")
    assert run(v2, "pretend") == "Nothing to install!\n"

    # A snapshot amended by either program can be restored by the other.
    venv = manifest.parent
    gitdir = venv / ".ttrek-git"
    def git(*args):
        return subprocess.check_output(["git", "--git-dir", str(gitdir), *args], env=env)

    identity = git("show", "-s", "--format=%an <%ae>%n%cn <%ce>%n%s%n%P", "HEAD")
    tracked = venv / "tracked é 🌲 file"
    survivor = root / "outside"
    survivor.write_text("keep me")
    exclude = gitdir / "info/exclude"
    with exclude.open("a") as rules:
        rules.write("\n/personal-cache\n")
    ignored = venv / "personal-cache"
    ignored.write_text("local cache")
    for writer, reader in ((v2, v1), (v1, v2)):
        tracked.write_text(writer)
        run(writer, "install", "-y", "-force", "app")
        assert git("show", "HEAD:" + tracked.name).decode() == writer
        assert git("show", "-s", "--format=%an <%ae>%n%cn <%ce>%n%s%n%P", "HEAD") == identity
        assert git("rev-list", "--count", "HEAD").strip() == b"1"
        assert b"personal-cache" not in git("ls-tree", "-r", "--name-only", "HEAD")
        tracked.write_text("interrupted")
        orphan = venv / "orphan-link"
        orphan.symlink_to(survivor)
        (venv / ".dirty").touch()
        run(reader, "install", "-y", "app")
        assert tracked.read_text() == writer and ignored.read_text() == "local cache"
        assert not orphan.is_symlink() and survivor.read_text() == "keep me"

    # Match v1's first named field lookup and keep every unknown member when
    # either binary edits files created by the other. Include escaped aliases,
    # Unicode, nulls and numeric-looking strings in nested objects and arrays.
    spec = project / "ttrek.json"
    unknown = r'"metadata":{"x":"001","\u0078":null,"list":[{},[],true,12.5,"🌲"]}'
    for writer, reader in ((v1, v2), (v2, v1)):
        spec.write_text('{"dependencies":{},"scripts":{"probe":"first","probe":"last"},' + unknown + '}')
        run(writer, "scripts", "add", "new", "echo hello")
        assert run(reader, "scripts", "describe", "probe") == "first\n"
        run(writer, "scripts", "add", "É", "upper")
        run(writer, "scripts", "add", "é", "lower")
        assert run(reader, "scripts", "describe", "É") == "upper\n"
        assert run(reader, "scripts", "describe", "é") == "lower\n"
        fields = dict(json.loads(spec.read_text(), object_pairs_hook=list))
        assert fields["metadata"] == [("x", "001"), ("x", None), ("list", [[], [], True, 12.5, "🌲"])]
        assert json.loads(spec.read_text())["metadata"]["list"] == [{}, [], True, 12.5, "🌲"]
    before = manifest.read_bytes()
    try:
        manifest.write_text('{"useFlags":["+first"],"useFlags":["+second"]}\ntrailing')
        assert run(v2, "use-flags", "ls") == run(v1, "use-flags", "ls") == "+first\n"
        for writer in (v1, v2):
            manifest.write_text('{"useFlags":["+first"],"useFlags":["+second"]}')
            run(writer, "use-flags", "set", "+new")
            assert json.loads(manifest.read_text(), object_pairs_hook=list) == [
                ("useFlags", ["+second"]), ("useFlags", ["+new"])]
        manifest.write_text('{"useFlags":')
        for binary in (v1, v2):
            run(binary, "use-flags", "add", "+x", ok=False)
            assert manifest.read_text() == '{"useFlags":'
    finally:
        manifest.write_bytes(before)

    # cJSON-based v1 projects may contain escaped NULs or JSON numeric
    # literals outside the double range. Both writers must normalize these
    # the same way, while preserving unrelated fields at full parser depth.
    legacy = (r'{"escaped":"head\u0000tail","overflow":1e999,"long":' + "9" * 64 +
              ',"overflowLong":' + "9" * 400 + '}')
    deep = "[" * 999 + "null" + "]" * 999
    lock = project / "ttrek-lock.json"
    snapshots = []
    for binary in (v1, v2):
        spec.write_text('{"dependencies":{},"legacy":' + legacy + ',"deep":' + deep + '}')
        lock.write_text('{"packages":{},"dependencies":{},"registry":' + json.dumps(str(registry)) +
                        ',"legacy":' + legacy + '}')
        manifest.write_text('{"useFlags":[],"orphan":{"version":"1.0.0","use":[],"iuse":[],'
                            '"requires":{},"files":[],"legacy":' + legacy + '}}')
        assert run(binary, "pretend") == "Nothing to install!\n"
        run(binary, "install", "-y")
        snapshot = [path.read_bytes() for path in (spec, lock, manifest)]
        for contents in snapshot:
            assert b'"escaped": "head"' in contents and b'"overflow": null' in contents
            assert b'"overflowLong": null' in contents
        snapshots.append(snapshot)
    assert snapshots[1] == snapshots[0], "v2 changed the serialized legacy state"

    # An unreadable spec or lock must fail before any command writes another
    # part of the snapshot, including commands that otherwise edit only one file.
    documents = (spec, lock, manifest)
    for broken in (spec, lock):
        original = broken.read_bytes()
        try:
            broken.write_text('{"partial":')
            before = [path.read_bytes() for path in documents]
            for args in (("scripts", "add", "ignored", "echo changed"), ("install", "-y"),
                         ("use-flags", "set", "+changed")):
                run(v2, *args, ok=False)
                assert [path.read_bytes() for path in documents] == before
        finally:
            broken.write_bytes(original)

    # The rendered removal plan has historically used a native string set's
    # iteration order; it matters even when two graphs have the same members.
    graph = {"leaf": [], "middle-a": ["leaf"], "middle-b": ["leaf"],
             "app": ["middle-a", "middle-b"], "other": ["middle-b"]}
    records = {name: {"version": "1.0.0", "requires": dict.fromkeys(deps, "1.0.0"),
                      "files": [], "iuse": [], "use": []} for name, deps in graph.items()}
    direct = {"app": "1.0.0", "other": "1.0.0"}
    (project / "ttrek.json").write_text(json.dumps({"dependencies": direct}))
    (project / "ttrek-lock.json").write_text(json.dumps({"packages": records, "dependencies": direct}))
    manifest.write_text(json.dumps(records))
    for args in (("leaf",), ("-autoremove", "app"), ("-autoremove", "app", "other")):
        expected = run(v1, "uninstall", *args, input_text="n\n")
        actual = run(v2, "uninstall", *args, input_text="n\n")
        assert actual == expected, f"uninstall {args!r}\nv1: {expected!r}\nv2: {actual!r}"

print("v1/v2 installation round trip and two-way lock contention passed")
