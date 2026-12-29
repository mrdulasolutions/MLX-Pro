#!/usr/bin/env python3
"""One user installation of this project's ad-hoc MLX Pro build. Dry-run by default."""
import argparse
import ctypes
import fcntl
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import stat
import subprocess
import sys
import tempfile
import time
import zipfile

ROOT = Path(__file__).resolve().parents[1]
OUTPUT = ROOT / "dist"
BUILD = ROOT / ".build"
RECOVERY = BUILD / "Recovery.noindex"
APPS = Path.home() / "Applications"
TARGET = APPS / "MLX Pro.app"
BUNDLE = "com.matthewdula.MLXPRO"
LEGACY_BUNDLE = "local.brasswing.mac"
NAMES = ("MLX Pro", "Brasswing")
LS = Path("/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister")
VERSION = r"[0-9]+\.[0-9]+\.[0-9]+"


def require(ok, reason):
    if not ok:
        raise ValueError(reason)


def run(*args):
    return subprocess.run(args, check=True, capture_output=True, text=True).stdout


def owned(path):
    return path.is_absolute() and path.resolve() == path and path.stat().st_uid == os.getuid()


def metadata(app):
    require(app.is_dir() and owned(app) and app.stem in NAMES, f"Unexpected app path {app}")
    with (app / "Contents/Info.plist").open("rb") as file:
        meta = plistlib.load(file)
    require(meta["CFBundleIdentifier"] in (BUNDLE, LEGACY_BUNDLE) and meta["CFBundleExecutable"] == app.stem
            and meta["CFBundleName"] == app.stem, f"Unrelated bundle {app}")
    version, build = meta["CFBundleShortVersionString"], meta["CFBundleVersion"]
    require(re.fullmatch(VERSION, version) and build.isdecimal(), f"Unknown version {app}")
    require((meta["CFBundleIdentifier"] == LEGACY_BUNDLE) == (int(build) <= 9),
            f"Unexpected identifier for build {build} at {app}")
    return version, int(build)


def digest(path):
    sha = hashlib.sha256()
    with path.open("rb") as file:
        for block in iter(lambda: file.read(1024 * 1024), b""):
            sha.update(block)
    return sha.hexdigest()


def fingerprint(app):
    sha = hashlib.sha256()
    for path in sorted(app.rglob("*")):
        require(not path.is_symlink() and (path.is_dir() or path.is_file()), f"Unexpected entry {path}")
        data = (str(path.relative_to(app)), path.stat().st_mode & 0o111, digest(path) if path.is_file() else None)
        sha.update(json.dumps(data).encode())
    return sha.hexdigest()


def verify(app):
    info = metadata(app)
    run("/usr/bin/codesign", "--verify", "--deep", "--strict", app)
    identity = subprocess.run(["/usr/bin/codesign", "-dv", app], capture_output=True, text=True, check=True).stderr
    identifier = LEGACY_BUNDLE if info[1] <= 9 else BUNDLE
    require("Signature=adhoc" in identity and f"Identifier={identifier}\n" in identity,
            f"Refusing non-project signature {app}")
    return info, fingerprint(app)


def extract(folder, name, directory):
    archive = folder / f"{name}-Mac-arm64.zip"
    sums = folder / "SHA256SUMS"
    require(owned(archive) and owned(sums), f"Untrusted archive location {folder}")
    checksum = sums.read_text().strip().split(maxsplit=1)
    require(checksum == [digest(archive), archive.name], f"Checksum mismatch in {folder}")
    with zipfile.ZipFile(archive) as z:
        for item in z.infolist():
            path = Path(item.filename)
            require(path.parts and path.parts[0] in (f"{name}.app", "__MACOSX", f"._{name}.app")
                    and ".." not in path.parts and not stat.S_ISLNK(item.external_attr >> 16),
                    f"Unexpected ZIP entry {item.filename}")
    run("/usr/bin/ditto", "-x", "-k", archive, directory)
    return directory / f"{name}.app"


def backup(app, info, key):
    # Reuse an existing package only after a verified extraction and full byte comparison.
    version, build = info
    original = OUTPUT / (f"MLX Pro {version}" if app.stem == "MLX Pro" else f"Brasswing-{version}")
    for location in dict.fromkeys((app.parent, original)):
        if location == APPS or not (location / f"{app.stem}-Mac-arm64.zip").is_file():
            continue
        with tempfile.TemporaryDirectory(dir=RECOVERY) as temp:
            if verify(extract(location, app.stem, Path(temp))) == (info, key):
                return location
    folder = Path(tempfile.mkdtemp(prefix=f"{app.stem}-{version}-{build}-", dir=RECOVERY))
    archive = folder / f"{app.stem}-Mac-arm64.zip"
    run("/usr/bin/ditto", "-c", "-k", "--keepParent", app, archive)
    (folder / "SHA256SUMS").write_text(f"{digest(archive)}  {archive.name}\n")
    with tempfile.TemporaryDirectory(dir=RECOVERY) as temp:
        require(verify(extract(folder, app.stem, Path(temp))) == (info, key), f"Recovery mismatch {app}")
    return folder


def candidates():
    # Never traverse arbitrary folders or manage other projects' builds.
    yield APPS / "Brasswing.app"
    for root in sorted(OUTPUT.glob("*")):
        if re.fullmatch("MLX Pro " + VERSION, root.name):
            yield root / "MLX Pro.app"
        if re.fullmatch("Brasswing-" + VERSION, root.name):
            yield root / "Brasswing.app"
    for root in sorted(BUILD.glob("*")):
        if re.fullmatch(r"install\.[a-zA-Z0-9]+|pre-wrapper|pre-media-followup", root.name):
            yield root / "MLX Pro.app"
    for variant in ("Debug", "Release"):
        for name in NAMES:
            yield BUILD / "Derived/Build/Products" / variant / (name + ".app")


def running():
    return set(run("/bin/ps", "-axwwo", "comm=").splitlines())


def busy(app, commands):
    return any(line.startswith(str(app) + "/Contents/") for line in commands)


def register(app, operation):
    if LS.is_file():
        result = subprocess.run([LS, operation, app], capture_output=True)
        if result.returncode and operation == "-f":
            print(f"Launch Services could not refresh {app}. Open the installed bundle directly.")


def exchange(src, dest, flag):
    # macOS RENAME_SWAP or RENAME_EXCL, so no unrelated file can be overwritten.
    fn = ctypes.CDLL(None, use_errno=True).renamex_np
    fn.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_uint]
    if fn(os.fsencode(src), os.fsencode(dest), flag):
        err = ctypes.get_errno()
        raise OSError(err, os.strerror(err))


def retain_or_prune(saved, key, zip_only):
    require(saved.parent.parent == RECOVERY and saved.suffix == ".saved" and owned(saved),
            f"Unexpected recovery path {saved}")
    require(fingerprint(saved) == key, f"Backup changed, leaving {saved} intact")
    if zip_only:
        # Only the current operation's moved, rechecked copy has an equivalent verified ZIP.
        shutil.rmtree(saved)
    else:
        print(f"Retained inert backup {saved}")


def replace(stage, new, old, zip_only):
    if old == new:
        return
    if old:
        archive = backup(TARGET, *old)
        print(f"Previous installation preserved in {archive}")
        require(verify(TARGET) == old, "Installed copy changed during staging")
    require(not busy(TARGET, running()), "Installed app started during staging. Retry after quitting.")
    exchange(stage, TARGET, 2 if old else 4)
    try:
        require(verify(TARGET) == new, "Replacement failed verification")
        if old:
            require(verify(stage) == old, "Displaced copy changed during installation")
    except BaseException:
        exchange(TARGET, stage, 2 if old else 4)
        raise
    if old:
        saved = stage.with_suffix(".saved")
        exchange(stage, saved, 4)
        retain_or_prune(saved, old[1], zip_only)
    print(f"Installed {new[0]} at {TARGET}")


def archive_copy(app, entry, zip_only):
    archive = backup(app, *entry)
    require(verify(app) == entry, f"Bundle changed during staging {app}")
    if busy(app, running()):
        return False
    dest = Path(tempfile.mkdtemp(prefix="retired-", dir=RECOVERY)) / (app.stem + ".saved")
    register(app, "-u")
    exchange(app, dest, 4)
    retain_or_prune(dest, entry[1], zip_only)
    if zip_only:
        dest.parent.rmdir()
    print(f"Retired {app} · ZIP {archive}")
    return True


def audit():
    seen = set()
    for app in [TARGET, *candidates(), *Path("/Applications").glob("*.app"), *APPS.glob("*.app")]:
        if app in seen or not app.exists():
            continue
        seen.add(app)
        try:
            meta = plistlib.loads((app / "Contents/Info.plist").read_bytes())
        except (OSError, plistlib.InvalidFileException):
            continue
        if meta.get("CFBundleIdentifier") in (BUNDLE, LEGACY_BUNDLE):
            print(f"{meta['CFBundleShortVersionString']} ({meta['CFBundleVersion']})  {app}")
    if RECOVERY.is_dir():
        for record in RECOVERY.glob("wait-*/status"):
            if record.read_text().startswith(("waiting", "failed")):
                print(record.read_text(), record.parent)


def compatible_order(old, new):
    if old and old != new:
        previous, incoming = old[0], new[0]
        require(previous[1] < incoming[1] and tuple(map(int, previous[0].split("."))) <=
                tuple(map(int, incoming[0].split("."))), "Refusing downgrade or conflicting build number")


def inspect(release):
    require(release.parent == OUTPUT and re.fullmatch("MLX Pro " + VERSION, release.name) and owned(release),
            "Choose the versioned release directory under this project's dist.")
    with tempfile.TemporaryDirectory() as temp:
        new = verify(extract(release, "MLX Pro", Path(temp).resolve()))
    require(new[0][1] > 9, "Legacy app IDs are for recovery only. Choose a current MLX Pro release.")
    require(release.name == "MLX Pro " + new[0][0], "Release name differs from packaged version")
    old = verify(TARGET) if TARGET.exists() else None
    compatible_order(old, new)
    active = running()
    plan = {}
    print(f"Target {new[0]} at {TARGET}" + (" (busy)" if busy(TARGET, active) else ""))
    for app in candidates():
        if not app.exists():
            continue
        info, key = verify(app)
        require(info[1] <= new[0][1], f"Newer build found at {app}")
        if app.parent == release:
            require((info, key) == new, "Unpacked release differs from its ZIP")
        print("Defer" if busy(app, active) else "Archive", info, app)
        plan[str(app)] = key
    return dict(release=str(release), new=new[1], old=old[1] if old else None, copies=plan)


def execute(plan):
    active = running()
    current = verify(TARGET) if TARGET.exists() else None
    signature = current[1] if current else None
    if signature != plan["new"]:
        require(signature == plan["old"], "Another installation changed the target. Recheck the plan.")
        if busy(TARGET, active):
            # Idle, verified duplicates don't need to wait for an unrelated busy target.
            retire_copies(plan, active)
            return False
        # Stage on this volume, outside Applications. Keep displaced copies on any failure.
        stage = Path(tempfile.mkdtemp(prefix="stage-", dir=RECOVERY))
        release = Path(plan["release"])
        require(release.parent == OUTPUT and owned(release), "Unexpected release location")
        staged = extract(release, "MLX Pro", stage)
        new = verify(staged)
        require(new[1] == plan["new"], "Release changed since inspection")
        compatible_order(current, new)
        replace(staged, new, current, plan["zip_only"])
        if not any(stage.iterdir()):
            stage.rmdir()
    retire_copies(plan, active)
    register(TARGET, "-f")
    return not plan["copies"]


def retire_copies(plan, active):
    allowed = set(candidates())
    for name, key in list(plan["copies"].items()):
        app = Path(name)
        if not app.exists():
            del plan["copies"][name]
            continue
        require(app in allowed, f"Unexpected cleanup path {app}")
        if busy(app, active):
            continue
        entry = verify(app)
        require(entry[1] == key, f"Copy changed since inspection {app}")
        if archive_copy(app, entry, plan["zip_only"]):
            del plan["copies"][name]


def wait_once(folder):
    require(folder.parent == RECOVERY and folder.name.startswith("wait-") and owned(folder),
            "Unexpected deferred operation")
    status = folder / "status"
    plan = json.loads((folder / "plan.json").read_text())
    try:
        deadline = time.monotonic() + 86400
        while time.monotonic() < deadline:
            time.sleep(10)
            active = running()
            paths = [TARGET] if plan["new"] != plan["old"] else [Path(p) for p in plan["copies"]]
            if paths and all(busy(p, active) for p in paths):
                continue
            with lock():
                done = execute(plan)
                if TARGET.exists() and verify(TARGET)[1] == plan["new"]:
                    plan["old"] = plan["new"]
            if done:
                status.write_text("complete")
                print("Deferred installation verified.")
                return
        raise TimeoutError("24-hour wait expired. Re-run the installer.")
    except BaseException as error:
        status.write_text(f"failed: {error}")
        raise


def defer(plan):
    folder = Path(tempfile.mkdtemp(prefix="wait-", dir=RECOVERY))
    (folder / "plan.json").write_text(json.dumps(plan))
    with (folder / "log").open("w") as log:
        proc = subprocess.Popen([sys.executable, "-IBu", __file__, "--finish", folder],
                                cwd=ROOT, stdin=subprocess.DEVNULL, stdout=log, stderr=log,
                                start_new_session=True)
    (folder / "status").write_text(f"waiting, PID {proc.pid}")
    print(f"One-shot cleanup PID {proc.pid} will exit after quit or 24 hours. Status in {folder}")


def lock():
    require(owned(RECOVERY), "Recovery directory is not owned by this user")
    file = (RECOVERY / "install.lock").open("a")
    fcntl.flock(file, fcntl.LOCK_EX)
    return file


def main():
    arg = argparse.ArgumentParser(description=__doc__)
    arg.add_argument("--release", type=Path)
    arg.add_argument("--audit", action="store_true")
    arg.add_argument("--apply", action="store_true", help="Install and retire old project copies")
    arg.add_argument("--zip-only", action="store_true", help="Keep verified ZIPs instead of duplicate inert backups")
    arg.add_argument("--defer", action="store_true", help="Wait once in the background for busy bundles")
    arg.add_argument("--finish", type=Path, help=argparse.SUPPRESS)
    args = arg.parse_args()
    if args.finish:
        return wait_once(args.finish)
    if args.audit or not args.release:
        return audit()
    release = args.release.parent.resolve() / args.release.name
    if not args.apply:
        inspect(release)
        print("Preview only")
        return
    APPS.mkdir(exist_ok=True)
    RECOVERY.mkdir(parents=True, exist_ok=True, mode=0o700)
    require(owned(APPS) and owned(RECOVERY), "Unsafe install or recovery location")
    with lock():
        plan = inspect(release)
        plan["zip_only"] = args.zip_only
        done = execute(plan)
        if done:
            print("Verified single user installation.")
        elif args.defer:
            if TARGET.exists() and verify(TARGET)[1] == plan["new"]:
                plan["old"] = plan["new"]
            defer(plan)
        else:
            raise ValueError("Busy copies preserved. Retry after quitting or rerun with --defer.")


if __name__ == "__main__":
    try:
        main()
    except (ValueError, OSError, subprocess.CalledProcessError, zipfile.BadZipFile) as error:
        sys.exit(str(error))
