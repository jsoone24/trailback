#!/usr/bin/env python3
"""List or prune superseded local Trailback rollback bundles, including those made before the rename."""

import argparse
import plistlib
import re
import subprocess
from pathlib import Path


# Bundle identifier and executable of the app now, then of the app before it was renamed.
IDENTITIES = {"com.trailback.app": "Trailback", "com.journey.archive": "Journey"}


def journey_executable(bundle, identities=IDENTITIES):
    if bundle.is_symlink() or not bundle.is_dir():
        return None
    if {item.name for item in bundle.iterdir()} != {"Contents"}:
        return None
    plist = bundle / "Contents/Info.plist"
    if plist.resolve() != plist:
        return None
    try:
        info = plistlib.loads(plist.read_bytes())
    except (OSError, ValueError, plistlib.InvalidFileException):
        return None
    if not isinstance(info, dict):
        return None
    name = identities.get(info.get("CFBundleIdentifier"))
    if name is None or info.get("CFBundleExecutable") != name:
        return None
    executable = bundle / "Contents/MacOS" / name
    if executable.resolve() != executable or not executable.is_file():
        return None
    return executable


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--apply", action="store_true", help="Remove listed bundles; default only lists them.")
    args = parser.parse_args()
    root = Path(__file__).resolve().parents[1]
    build = root / ".build"
    if build.resolve() != build:
        parser.error("Expected a repository-local .build directory.")
    backups = []
    for stage in build.glob("journey-stage.*"):
        if stage.resolve() != stage or not re.fullmatch(r"journey-stage\.[A-Za-z0-9]{6}", stage.name):
            continue
        executable = journey_executable(stage / "previous")
        if executable:
            backups.append((stage, executable))
    backups.sort(key=lambda item: (item[0].stat().st_mtime_ns, item[0].name), reverse=True)
    keep, obsolete = backups[:3], backups[3:]
    for stage, _ in keep:
        print("Keep", stage.relative_to(root) / "previous")
    if not obsolete:
        print("No superseded rollback bundles.")
        return
    if args.apply:
        # Validate the ordinary app before reducing the number of rollback copies.
        installed = root / "dist/Trailback.app"
        if not journey_executable(installed, {"com.trailback.app": "Trailback"}):
            parser.error("The installed Trailback bundle was not found.")
        for bundle in [installed, *(stage / "previous" for stage, _ in keep)]:
            subprocess.run(["/usr/bin/codesign", "--verify", "--deep", "--strict", bundle], check=True)
    for stage, executable in obsolete:
        bundle = stage / "previous"
        if not args.apply:
            print("Would remove", bundle.relative_to(root))
            continue
        # macOS can hold a mapped resource or a file other than the executable.
        opened = subprocess.run(["/usr/sbin/lsof", "-nP", "-t", "+D", bundle], capture_output=True, text=True)
        if opened.stdout.strip() or opened.stderr.strip() or opened.returncode != 1:
            print("Keep in use or unavailable", bundle.relative_to(root))
            continue
        if stage.resolve() != stage or journey_executable(bundle) != executable:
            continue
        checked = subprocess.run(["/usr/bin/codesign", "--verify", "--deep", "--strict", bundle], capture_output=True)
        paths = sorted(bundle.rglob("*"), key=lambda p: len(p.parts), reverse=True)
        if checked.returncode or any(p.is_symlink() or not (p.is_file() or p.is_dir()) for p in paths):
            print("Keep unverified", bundle.relative_to(root))
            continue
        kib = sum(p.stat().st_blocks for p in [bundle, *paths]) // 2
        # Remove only enumerated entries. An unexpected new file prevents rmdir.
        for p in paths:
            if p.is_dir():
                p.rmdir()
            else:
                p.unlink()
        bundle.rmdir()
        print("Removed", bundle.relative_to(root), kib, "KiB allocated")
        if not any(stage.iterdir()):
            stage.rmdir()


if __name__ == "__main__":
    main()
