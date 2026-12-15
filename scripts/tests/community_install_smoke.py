"""Exercise a real clean install or Community build 176 replacement on disposable CI."""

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
    app_info,
    mounted,
    preferences,
    run,
    wait_until,
)


BASELINE_URL = (
    "https://github.com/PastFly/Selective-Remote/releases/download/"
    "v0.32.13/SelectiveRemote-0.32.13-arm64.dmg"
)
BASELINE_SHA256 = "19317454ef501bb88286306d473cccfd88676c2ca7ddcfd41275c2d89d717f12"


def verified_image(package, expected):
    actual = hashlib.sha256(package.read_bytes()).hexdigest()
    if actual != expected:
        raise RuntimeError("The disk image SHA-256 did not match")
    run("/usr/bin/hdiutil", "verify", package, capture_output=True)
    return actual


def install(package, mountpoint, app):
    with mounted(package, mountpoint) as source:
        run("/usr/bin/ditto", source, app)
    run("/usr/bin/codesign", "--verify", "--deep", "--strict", app)
    return int(app_info(app)["CFBundleVersion"])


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
    (candidate,) = Path(folder).resolve().glob("*.dmg")
    candidate_sha = verified_image(candidate, candidate.with_suffix(".dmg.sha256").read_text().split()[0])
    if subprocess.run(["/usr/bin/defaults", "read", BUNDLE_ID], capture_output=True).returncode == 0:
        raise RuntimeError("The runner already has Selective Remote preferences")

    with tempfile.TemporaryDirectory(prefix="sr-install-", dir=os.environ["RUNNER_TEMP"]) as work:
        root = Path(work)
        app = root / "Selective Remote.app"
        probe = build_window_probe(root)
        profile = None
        if scenario == "upgrade":
            baseline = root / "community-176.dmg"
            run("/usr/bin/curl", "--fail", "--location", "--silent", "--show-error",
                "--output", baseline, BASELINE_URL, timeout=120)
            verified_image(baseline, BASELINE_SHA256)
            if install(baseline, root / "baseline", app) != 176:
                raise RuntimeError("The Community baseline is not build 176")
            profile = {
                "id": str(uuid.uuid4()).upper(),
                "friendlyName": "QA Community 176",
                "host": "127.0.0.1",
                "connectionType": "rdp",
            }
            run("/usr/bin/defaults", "write", BUNDLE_ID, PROFILE_KEY,
                "-data", json.dumps([profile]).encode().hex())
            launch(app, probe, profile)
            app.rename(root / "Previous Selective Remote.app")
        elif scenario != "clean":
            raise ValueError("Unknown installation scenario")
        build = install(candidate, root / "candidate", app)
        if build <= 176:
            raise RuntimeError("This candidate does not advance the build number")
        launch(app, probe, profile)
        print(json.dumps({"scenario": scenario, "build": build, "dmg_sha256": candidate_sha,
                          "baseline_build": 176 if profile else None,
                          "retained_profile": profile is not None}), flush=True)


if __name__ == "__main__":
    main()
