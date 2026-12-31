#!/usr/bin/env python3
"""Exercise a local migration inside an isolated fixture tree. Never register test copies."""
from contextlib import ExitStack, redirect_stdout
import importlib.util
import io
import json
from pathlib import Path
import tempfile
from unittest.mock import patch

root = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location("installer", root / "Scripts/install-local.py")
install = importlib.util.module_from_spec(spec)
spec.loader.exec_module(install)


def check(ok, label):
    if not ok:
        raise AssertionError(label)


def rejected(action):
    try:
        action()
    except ValueError:
        return
    raise AssertionError("Unsafe operation was accepted")


def run(folder, mocks):
    build = folder / ".build"
    output = folder / "dist"
    apps = folder / "Applications"
    target = apps / "MLX Pro.app"
    recovery = build / "Recovery.noindex"
    for path in (apps, output, recovery):
        path.mkdir(parents=True)
    mocks.enter_context(patch.multiple(install, BUILD=build, OUTPUT=output, RECOVERY=recovery,
                                       TARGET=target, APPS=apps, ROOT=folder))
    running = set()
    mocks.enter_context(patch.object(install, "running", return_value=running))
    mocks.enter_context(patch.object(install, "register"))
    releases = sorted((root / "dist").glob("MLX Pro *"),
                      key=lambda p: tuple(map(int, p.name.split()[-1].split(".")))
                      if all(part.isdigit() for part in p.name.split()[-1].split(".")) else ())
    releases = [p for p in releases if (p / "MLX Pro-Mac-arm64.zip").is_file()]
    check(len(releases) >= 2, "Need two local release ZIPs for an isolated upgrade")
    old, new = releases[-2:]
    latest = output / new.name
    latest.mkdir()
    for filename in ("MLX Pro-Mac-arm64.zip", "SHA256SUMS"):
        (latest / filename).write_bytes((new / filename).read_bytes())
    packaged = install.extract(latest, "MLX Pro", latest)
    install.extract(old, "MLX Pro", apps)
    legacy = root / "dist/Brasswing-0.1.0"
    if legacy.exists():
        install.extract(legacy, "Brasswing", apps)
    original = install.verify(target)
    intended = install.verify(packaged)
    data = folder / "Library/Application Support/Brasswing/Models/example"
    data.mkdir(parents=True)
    (data / "weights").write_text("keep")
    unrelated = apps / "Other.app"
    unrelated.mkdir()
    (unrelated / "untouched").write_text("keep")
    running.update(str(p / "Contents/MacOS/MLX Pro") for p in (target, packaged))
    plan = install.inspect(latest)
    check(install.verify(target) == original, "Dry-run mutated target")
    plan["zip_only"] = True
    check(not install.execute(plan) and install.verify(target) == original, "Busy target replaced")
    check(not (apps / "Brasswing.app").exists() and packaged.exists(), "Idle duplicate cleanup affected a busy copy")
    running.remove(str(target / "Contents/MacOS/MLX Pro"))
    check(not install.execute(plan) and packaged.exists(), "Busy package removed")
    check(install.verify(target) == intended, "New installation mismatch")
    check(not (apps / "Brasswing.app").exists(), "Obsolete name still installed")
    plan["old"] = plan["new"]
    pending = recovery / "wait-test"
    pending.mkdir()
    (pending / "plan.json").write_text(json.dumps(plan))
    # Advance the watcher without a live process or a wall-clock delay.
    with patch.object(install.time, "sleep", side_effect=lambda _: running.clear()):
        install.wait_once(pending)
    check((pending / "status").read_text() == "complete", "Failed to finish deferred cleanup")
    check(not packaged.exists() and (latest / "MLX Pro-Mac-arm64.zip").exists(), "Release ZIP was lost")
    check(install.verify(target) == intended, "Wrong installed copy after cleanup")
    check((unrelated / "untouched").read_text() == (data / "weights").read_text() == "keep", "Lost user data")
    check(any(recovery.rglob("*.zip")), "No recovery ZIP")
    check(not list(recovery.rglob("*.app")) and not list(recovery.rglob("*.saved")), "Unexpected duplicate backup")
    check(install.execute(plan), "Repeat invocation failed")
    old_folder = output / old.name
    old_folder.mkdir()
    for filename in ("MLX Pro-Mac-arm64.zip", "SHA256SUMS"):
        (old_folder / filename).write_bytes((old / filename).read_bytes())
    rejected(lambda: install.inspect(old_folder))
    (latest / "SHA256SUMS").write_text("tampered")
    rejected(lambda: install.inspect(latest))
    link = apps / "Brasswing.app"
    link.symlink_to(target, target_is_directory=True)
    rejected(lambda: install.verify(link))
    check(install.verify(target) == intended, "Rejected downgrade changed target")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as temp, ExitStack() as mocks, redirect_stdout(io.StringIO()):
        run(Path(temp).resolve(), mocks)
    print("PASS isolated signed ZIP checks, busy apps, upgrade, legacy migration, archive recovery, repeat install, downgrade and symlink refusal")
