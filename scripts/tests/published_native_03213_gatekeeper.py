import hashlib
import json
import os
import platform
import plistlib
import socket
import subprocess
import tempfile
import time
import uuid
from pathlib import Path


NAME = "SelectiveRemote-0.32.13-arm64.dmg"
URL = "https://github.com/PastFly/Selective-Remote/releases/download/v0.32.13/"
DMG_SHA = "19317454ef501bb88286306d473cccfd88676c2ca7ddcfd41275c2d89d717f12"
SIDECAR_SHA = "dce0f86464fa2d9f3680822cbca112f1c21a0f694d682c7b54b9571f3aaed9da"
RELEASE_COMMIT = "db9a569c7cf2d5cde6c5de359b888a60608924c6"
CLOUD_HOST = "cloud.pastfly.ru"
BRANCH = "refs/heads/codex/native-release-03213-stock-validation"


def run(*args, check=True, timeout=45, input=None):
    return subprocess.run(args, check=check, timeout=timeout, input=input, text=True,
                          stdout=subprocess.PIPE, stderr=subprocess.STDOUT)


def sha256(path):
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def mask_cloud_in_disposable_runner():
    # The exact stock binary may probe its compiled default HTTPS endpoint.
    # This name override exists only in this ephemeral hosted runner.
    marker = f"\n127.254.32.13 {CLOUD_HOST} # isolated published native validation\n"
    run("/usr/bin/sudo", "/usr/bin/tee", "-a", "/etc/hosts", input=marker)
    addresses = {row[4][0] for row in socket.getaddrinfo(CLOUD_HOST, 443, type=socket.SOCK_STREAM)}
    assert addresses == {"127.254.32.13"}, "Cloud name must resolve only to the test loopback"
    with socket.socket() as blocked:
        blocked.settimeout(1)
        assert blocked.connect_ex(("127.254.32.13", 443)) != 0, "Cloud loopback must have no listener"


def make_window_probe(directory):
    swift = directory / "window-probe.swift"
    swift.write_text('''
import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

let bundle = URL(fileURLWithPath: CommandLine.arguments[1]).standardizedFileURL.path
let matching = NSWorkspace.shared.runningApplications.filter {
    !$0.isTerminated && $0.bundleURL?.standardizedFileURL.path == bundle
}
if CommandLine.arguments.count == 3 && CommandLine.arguments[2] == "--quit" {
    for app in matching { _ = app.terminate() }
}
let visible = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
    kCGNullWindowID) as? [[String: Any]] ?? []
let pids = Set(matching.map { Int($0.processIdentifier) })
let normal = visible.filter {
    guard let pid = $0[kCGWindowOwnerPID as String] as? Int,
          let layer = $0[kCGWindowLayer as String] as? Int else { return false }
    return pids.contains(pid) && layer == 0
}.count
let json = try JSONSerialization.data(withJSONObject: ["processes": matching.count, "normalWindows": normal,
    "ordinaryAccessibilityTrusted": AXIsProcessTrusted()])
print(String(data: json, encoding: .utf8)!)
''', encoding="utf-8")
    executable = directory / "window-probe"
    run("/usr/bin/xcrun", "swiftc", str(swift), "-o", str(executable), timeout=150)
    return executable


def check_bundle(app):
    with (app / "Contents/Info.plist").open("rb") as stream:
        bundle = plistlib.load(stream)
    assert bundle["CFBundleShortVersionString"] == "0.32.13" and bundle["CFBundleVersion"] == "176"
    run("/usr/bin/codesign", "--verify", "--deep", "--strict", str(app))
    metadata = run("/usr/bin/codesign", "-dv", "--verbose=4", str(app)).stdout
    fields = {}
    for line in metadata.splitlines():
        key, _, value = line.partition("=")
        if key in {"CDHash", "Signature", "TeamIdentifier"}:
            fields[key] = value
    assert fields.get("CDHash")
    return {**fields, "version": "0.32.13", "build": "176"}


def test():
    assert os.environ.get("GITHUB_ACTIONS") == "true" and os.environ.get("GITHUB_REF") == BRANCH
    assert platform.system() == "Darwin" and platform.machine() == "arm64"
    runner = Path(os.environ["RUNNER_TEMP"])
    receipt_path = runner / "published-native-03213-receipt.json"
    result = {
        "workflowCommit": os.environ["GITHUB_SHA"], "publishedRef": "v0.32.13", "releaseCommit": RELEASE_COMMIT,
        "runnerOS": run("/usr/bin/sw_vers", "-productVersion").stdout.strip(), "runnerArch": platform.machine(),
        "stockLaunch": "UNVERIFIED", "nativeAuthenticatedSync": "UNVERIFIED", "phase": "package",
    }
    app = probe = mount = None
    attached = False
    with tempfile.TemporaryDirectory(dir=runner, prefix="published-native-03213-") as temporary:
        directory = Path(temporary)
        try:
            dmg = directory / NAME
            sidecar = directory / (NAME + ".sha256")
            for path in (dmg, sidecar):
                run("/usr/bin/curl", "--fail", "--silent", "--show-error", "--location", "--proto", "=https",
                    "--retry", "3", "--output", str(path), URL + path.name, timeout=180)
            assert dmg.stat().st_size == 41261763 and sha256(dmg) == DMG_SHA and sha256(sidecar) == SIDECAR_SHA
            assert sidecar.read_text(encoding="ascii").split() == [DMG_SHA, NAME]
            result.update({"dmgSHA256": DMG_SHA, "dmgBytes": dmg.stat().st_size, "sidecarSHA256": SIDECAR_SHA})
            result["phase"] = "gatekeeper-preflight"
            assert run("/usr/sbin/spctl", "--status").stdout.strip() == "assessments enabled"
            result["assessmentsEnabledBefore"] = True
            mask_cloud_in_disposable_runner()
            result["productionCloudLoopbackOnly"] = True
            quarantine = f"0083;{int(time.time()):x};SelectiveRemoteHostedValidation;{uuid.uuid4()}"
            run("/usr/bin/xattr", "-w", "com.apple.quarantine", quarantine, str(dmg))
            mount = directory / "image"
            mount.mkdir()
            run("/usr/bin/hdiutil", "attach", str(dmg), "-readonly", "-nobrowse", "-noautoopen", "-mountpoint", str(mount))
            attached = True
            [original] = sorted(mount.glob("*.app"))
            app = directory / original.name
            run("/usr/bin/ditto", str(original), str(app))
            inherited = run("/usr/bin/xattr", "-p", "com.apple.quarantine", str(app), check=False)
            if inherited.returncode != 0:
                run("/usr/bin/xattr", "-w", "com.apple.quarantine", quarantine, str(app))
            assert run("/usr/bin/xattr", "-p", "com.apple.quarantine", str(app)).stdout.strip()
            result["quarantine"] = {
                "fixtureDownloadMarker": True, "appQuarantinedAfterCopy": True,
                "appMarkerInheritedFromImage": inherited.returncode == 0,
            }
            result["bundle"] = check_bundle(app)
            result["phase"] = "stock-launch"
            assessment = run("/usr/sbin/spctl", "--assess", "--type", "execute", "--verbose=2", str(app), check=False)
            result["assessmentExit"] = assessment.returncode
            result["assessment"] = "accepted" if assessment.returncode == 0 else "rejected" if "rejected" in assessment.stdout.lower() else "unknown"
            probe = make_window_probe(directory)
            before_launch = json.loads(run(str(probe), str(app)).stdout)
            assert before_launch["processes"] == before_launch["normalWindows"] == 0
            result["ordinaryAccessibilityTrusted"] = before_launch["ordinaryAccessibilityTrusted"]
            launch = subprocess.Popen(["/usr/bin/open", str(app)], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            samples = []
            try:
                for _ in range(26):
                    samples.append(json.loads(run(str(probe), str(app), timeout=5).stdout))
                    if len(samples) >= 3 and all(sample["normalWindows"] for sample in samples[-3:]):
                        break
                    time.sleep(1)
            finally:
                result["launchServicesExit"] = launch.poll()
                if launch.poll() is None:
                    launch.terminate()
                    launch.wait(timeout=5)
            result.update({
                "normalWindowObserved": any(sample["normalWindows"] for sample in samples),
                "processObserved": any(sample["processes"] for sample in samples),
                "lastObservation": samples[-1],
            })
            if len(samples) >= 3 and all(sample["normalWindows"] for sample in samples[-3:]):
                result["stockLaunch"] = "PASS"
            elif result["assessment"] == "rejected" and not result["normalWindowObserved"]:
                result["stockLaunch"] = "BLOCKED_GATEKEEPER"
            result["assessmentsEnabledAfter"] = run("/usr/sbin/spctl", "--status").stdout.strip() == "assessments enabled"
            assert result["assessmentsEnabledAfter"] and result["stockLaunch"] != "UNVERIFIED", "ambiguous launch evidence"
            result["phase"] = "complete"
        except Exception as error:
            result["failureClass"] = type(error).__name__
            raise
        finally:
            if app and probe:
                run(str(probe), str(app), "--quit", check=False)
            if attached:
                run("/usr/bin/hdiutil", "detach", str(mount), check=False)
            receipt_path.write_text(json.dumps(result, indent=2) + "\n", encoding="utf-8")
            print(json.dumps(result), flush=True)


if __name__ == "__main__":
    test()
