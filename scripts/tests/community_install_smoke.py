"""Exercise a clean install or replacement of the public Community DMG on disposable CI."""

import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import uuid

from community_update_vm import (
    BUNDLE_ID,
    CURRENT_PROFILE_KEY,
    EXECUTABLE,
    PROFILE_KEY,
    mounted,
    preferences,
    run,
    wait_until,
)
from community_dmg_metadata import (
    BASELINE_BUILD,
    BASELINE_SHA256,
    BASELINE_VERSION,
    TEST_VERSION,
    candidate_build,
    verify_bundle,
    verify_candidate_bundle,
    verify_receipt,
)


BASELINE_URL = (
    "https://github.com/PastFly/Selective-Remote/releases/download/"
    f"v{BASELINE_VERSION}/SelectiveRemote-{BASELINE_VERSION}-arm64.dmg"
)


def verified_image(package, expected):
    actual = hashlib.sha256(package.read_bytes()).hexdigest()
    if actual != expected:
        raise RuntimeError("The disk image SHA-256 did not match")
    run("/usr/bin/hdiutil", "verify", package, capture_output=True)
    return actual


def install(source, app):
    run("/usr/bin/ditto", source, app)
    run("/usr/bin/codesign", "--verify", "--deep", "--strict", app)


def build_window_probe(root):
    source = root / "window.swift"
    probe = root / "window"
    source.write_text(
        """
import CoreGraphics
import Foundation

let pid = Int(CommandLine.arguments[1])!
let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID)
    as? [[String: Any]] ?? []
let hasWindow = windows.contains { window in
    guard window[kCGWindowOwnerPID as String] as? Int == pid,
          window[kCGWindowLayer as String] as? Int == 0,
          let bounds = window[kCGWindowBounds as String] as? NSDictionary,
          let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary) else { return false }
    return rect.width >= 600 && rect.height >= 420
}
exit(hasWindow ? 0 : 1)
""",
        encoding="utf-8",
    )
    run("/usr/bin/xcrun", "swiftc", source, "-o", probe)
    return probe


def launch(app, probe, expected_profile):
    env = {key: os.environ[key] for key in ("HOME", "PATH", "TMPDIR")}
    policy = "(version 1) (allow default) (deny network*)"
    with subprocess.Popen(
        ["/usr/bin/sandbox-exec", "-p", policy, app / EXECUTABLE], env=env
    ) as process:
        try:
            wait_until(
                lambda: process.poll() is None
                and subprocess.run([probe, str(process.pid)], check=False).returncode == 0,
                "Installed app did not present a main window",
                timeout=45,
            )
            if expected_profile:
                def profile_survives():
                    profiles = json.loads(preferences().get(CURRENT_PROFILE_KEY, b"[]"))
                    return any(
                        all(item.get(key) == value for key, value in expected_profile.items())
                        for item in profiles
                    )

                wait_until(profile_survives, "The synthetic profile was lost", timeout=15)
        finally:
            if process.poll() is None:
                process.terminate()
                process.wait(timeout=10)


def main():
    if (os.environ.get("GITHUB_ACTIONS"), os.environ.get("RUNNER_ENVIRONMENT")) != (
        "true", "github-hosted"
    ) or sys.platform != "darwin":
        raise RuntimeError("This test requires a disposable GitHub-hosted macOS runner")

    folder, scenario = sys.argv[1:]
    if scenario not in ("clean", "upgrade"):
        raise ValueError("Unknown installation scenario")
    (candidate,) = Path(folder).resolve().glob("*.dmg")
    commit = run("git", "rev-parse", "HEAD", capture_output=True, text=True).stdout.strip()
    requested_commit = os.environ.get("SR_COMMUNITY_RELEASE_SHA")
    if requested_commit and requested_commit != commit:
        raise ValueError("Requested Community candidate SHA does not match the installation runner")
    release_candidate = bool(requested_commit)
    candidate_sha = verify_receipt(candidate, commit, release_candidate=release_candidate)
    run("/usr/bin/hdiutil", "verify", candidate, capture_output=True)
    if subprocess.run(["/usr/bin/defaults", "read", BUNDLE_ID], capture_output=True).returncode == 0:
        raise RuntimeError("The runner already has Selective Remote preferences")

    with tempfile.TemporaryDirectory(prefix="sr-install-", dir=os.environ["RUNNER_TEMP"]) as work:
        root = Path(work)
        app = root / "Selective Remote.app"
        with mounted(candidate, root / "candidate") as source:
            verify_candidate_bundle(source, release_candidate=release_candidate)
            probe = build_window_probe(root)
            profile = None
            if scenario == "upgrade":
                baseline = root / f"community-{BASELINE_BUILD}.dmg"
                run("/usr/bin/curl", "--fail", "--location", "--silent", "--show-error",
                    "--output", baseline, BASELINE_URL, timeout=120)
                verified_image(baseline, BASELINE_SHA256)
                with mounted(baseline, root / "baseline") as previous:
                    verify_bundle(previous, BASELINE_VERSION, BASELINE_BUILD)
                    install(previous, app)
                profile = {
                    "id": str(uuid.uuid4()).upper(),
                    "friendlyName": f"QA Community {BASELINE_BUILD}",
                    "host": "127.0.0.1",
                    "group": "QA/Finder migration",
                    "connectionType": "rdp",
                }
                run("/usr/bin/defaults", "write", BUNDLE_ID, PROFILE_KEY,
                    "-data", json.dumps([profile]).encode().hex())
                launch(app, probe, profile)
                app.rename(root / "Previous Selective Remote.app")
            install(source, app)
            launch(app, probe, profile)
        print(json.dumps({"scenario": scenario, "version": TEST_VERSION,
                          "build": candidate_build(release_candidate),
                          "source_commit": commit, "dmg_sha256": candidate_sha,
                          "baseline_build": BASELINE_BUILD if profile else None,
                          "retained_profile": profile is not None}), flush=True)


if __name__ == "__main__":
    main()
